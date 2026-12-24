#if os(macOS)
    import AppKit
    import HwpKitCore

    /// 문서를 화면에서 고치는 뷰. 쪽 그리기·스크롤·배율은 `HwpDocumentNSView`가 그대로 맡고,
    /// 여기서는 입력을 편집기의 명령으로 바꾸고 캐럿·선택을 그린다.
    ///
    /// 읽기 전용 문서면 입력을 모두 상위 뷰에 넘겨 뷰어처럼 동작한다.
    package final class HwpDocumentEditorNSView: HwpDocumentNSView {
        package let editor: HwpDocumentEditor

        let caretIndicator = NSTextInsertionIndicator(frame: .zero)
        private var markedLayers: [Int: CAShapeLayer] = [:]
        private var caretReveal = HwpEditorCaretReveal()
        /// 입력기가 스스로 조합을 끝내는 중이다. 이때 입력기에 다시 끝내라고 하면 안 된다.
        var isInputMethodCommitting = false
        /// 보조 기술에 마지막으로 알린 문단의 글.
        var announcedText: String?

        package init(editor: HwpDocumentEditor) {
            self.editor = editor
            super.init(frame: .zero)
            caretIndicator.isHidden = true
            caretIndicator.wantsLayer = true
            caretIndicator.layer?.zPosition = HwpOverlayZ.markedText + 1
            documentContentView.addSubview(caretIndicator)
            // 링크를 따라가는 클릭 인식기가 마우스 누름을 늦추면 캐럿이 뗄 때에야 움직인다.
            for gestureRecognizer in documentContentView.gestureRecognizers {
                gestureRecognizer.delaysPrimaryMouseButtonEvents = false
            }
            if editor.isEditable {
                scrollView.documentCursor = .iBeam
            }
            editor.addObserver(self)
            if let geometry = editor.screenGeometry {
                replaceEdited(
                    with: editor.document, geometry: geometry,
                    changedPages: IndexSet(editor.document.pages.indices)
                )
            }
            let center = NotificationCenter.default
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                center.addObserver(
                    self, selector: #selector(windowKeyStatusDidChange(_:)), name: name, object: nil
                )
            }
        }

        @available(*, unavailable)
        package required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        // MARK: 캐럿과 하이라이트

        @objc override func updateSelectionOverlays() {
            guard editor.isEditable else {
                super.updateSelectionOverlays()
                return
            }
            HwpDocumentViewSupport.updateSelectionOverlays(
                pageLayers: pageLayers, selectionLayers: &selectionLayers,
                highlightRects: editor.highlightRects(forPage:),
                fillColor: NSColor.selectedTextBackgroundColor.withAlphaComponent(0.4).cgColor
            )
            HwpDocumentViewSupport.updateMarkedTextLayers(
                pageLayers: pageLayers, markedLayers: &markedLayers,
                markedRects: editor.markedRects(forPage:)
            )
            updateCaret()
        }

        /// 콘텐츠 뷰 좌표의 캐럿.
        var caretRect: CGRect? {
            editor.caretPlacement.map(contentRect)
        }

        func contentRect(of placement: HwpEditorCaretPlacement) -> CGRect {
            let origin = frameForPage(at: placement.pageIndex).origin
            return placement.rect.offsetBy(dx: origin.x, dy: origin.y)
        }

        private func updateCaret() {
            guard editor.isEditable, editor.selection.isCaret, let window, window.isKeyWindow,
                  window.firstResponder === self, let caretRect
            else {
                caretIndicator.isHidden = true
                return
            }
            // 확대해도 캐럿은 화면에서 같은 굵기다.
            let width = 2 / max(zoomScale, 0.25)
            let frame = CGRect(
                x: caretRect.minX - width / 2, y: caretRect.minY,
                width: width, height: caretRect.height
            )
            if caretIndicator.frame != frame {
                caretIndicator.frame = frame
            }
            caretIndicator.isHidden = false
        }

        private func revealCaretIfNeeded() {
            guard let caretRect, caretReveal.isNeeded(at: scrollView.contentView.bounds.origin)
            else { return }
            // 전체 선택은 문서 끝으로 끌고 가지 않는다.
            if editor.selection != editor.documentSelection {
                documentContentView.scrollToVisible(caretRect.insetBy(dx: -8, dy: -8))
            }
            caretReveal.didReveal(
                at: scrollView.contentView.bounds.origin, isFinal: editor.isCaretPlacementFinal
            )
        }

        @objc private func windowKeyStatusDidChange(_ notification: Notification) {
            guard notification.object as? NSWindow === window else { return }
            updateCaret()
        }

        // MARK: 포커스

        override package func becomeFirstResponder() -> Bool {
            defer { DispatchQueue.main.async { [weak self] in self?.updateCaret() } }
            return super.becomeFirstResponder()
        }

        override package func resignFirstResponder() -> Bool {
            editor.commitMarkedText()
            caretIndicator.isHidden = true
            return super.resignFirstResponder()
        }

        // MARK: 마우스

        override package func mouseDown(with event: NSEvent) {
            guard editor.isEditable else {
                super.mouseDown(with: event)
                return
            }
            window?.makeFirstResponder(self)
            guard let location = pageLocation(of: event) else { return }
            // 조합 중인 글자를 누른 것은 입력기의 몫이다. 다른 곳이면 조합을 끝내고 캐럿을 옮긴다.
            if editor.markedRects(forPage: location.pageIndex).contains(where: {
                $0.contains(location.point)
            }), inputContext?.handleEvent(event) == true {
                return
            }
            let unit: HwpEditorSelectionUnit = switch event.clickCount {
            case ...1: .character
            case 2: .word
            default: .paragraph
            }
            editor.beginSelection(
                at: location.point, pageIndex: location.pageIndex, unit: unit,
                isExtending: event.modifierFlags.contains(.shift)
            )
        }

        override package func mouseDragged(with event: NSEvent) {
            guard editor.isEditable else {
                super.mouseDragged(with: event)
                return
            }
            documentContentView.autoscroll(with: event)
            guard let location = pageLocation(of: event) else { return }
            editor.extendSelection(to: location.point, pageIndex: location.pageIndex)
        }

        override package func mouseUp(with event: NSEvent) {
            // 상위 뷰는 글자를 고르지 않은 선택을 지우지만, 편집기에서는 그것이 캐럿이다.
            guard !editor.isEditable else {
                editor.endSelection()
                return
            }
            super.mouseUp(with: event)
        }

        override package func menu(for event: NSEvent) -> NSMenu? {
            guard editor.isEditable else { return super.menu(for: event) }
            window?.makeFirstResponder(self)
            if let location = pageLocation(of: event),
               !editor.isSelected(location.point, pageIndex: location.pageIndex)
            {
                editor.beginSelection(at: location.point, pageIndex: location.pageIndex)
            }
            let menu = NSMenu()
            for (title, action) in [
                (NSLocalizedString("Cut", comment: ""), #selector(cut(_:))),
                (NSLocalizedString("Copy", comment: ""), #selector(copy(_:))),
                (NSLocalizedString("Paste", comment: ""), #selector(paste(_:))),
            ] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            }
            return menu
        }

        private func pageLocation(of event: NSEvent) -> (pageIndex: Int, point: CGPoint)? {
            pagePosition(nearest: documentContentView.convert(event.locationInWindow, from: nil))
        }
    }

    // MARK: - 편집기의 변화

    extension HwpDocumentEditorNSView: HwpDocumentEditorObserver {
        package func editor(_ editor: HwpDocumentEditor, didUpdatePages changedPages: IndexSet) {
            guard let geometry = editor.screenGeometry else { return }
            replaceEdited(with: editor.document, geometry: geometry, changedPages: changedPages)
            revealCaretIfNeeded()
            inputContext?.invalidateCharacterCoordinates()
        }

        package func editorDidChangeSelection(_: HwpDocumentEditor) {
            caretReveal.request()
            updateSelectionOverlays()
            revealCaretIfNeeded()
            inputContext?.invalidateCharacterCoordinates()
            announceSelectionChange()
        }

        package func editorDidEndComposition(_: HwpDocumentEditor) {
            // 확정만 하면 내용도 선택도 그대로라, 조합 밑줄을 걷을 다른 알림이 없다.
            updateSelectionOverlays()
            guard !isInputMethodCommitting else { return }
            inputContext?.discardMarkedText()
        }
    }
#endif
