#if os(iOS)
    import HwpKitCore
    import UIKit

    /// 문서를 화면에서 고치는 뷰. 쪽 그리기·스크롤·배율·선택 핸들은 `HwpDocumentUIView`가 그대로
    /// 맡고, 여기서는 입력을 편집기의 명령으로 바꾸고 캐럿을 그린다.
    ///
    /// 읽기 전용 문서면 자판을 띄우지 않고 뷰어처럼 동작한다.
    package final class HwpDocumentEditorUIView: HwpDocumentUIView {
        package let editor: HwpDocumentEditor
        package weak var inputDelegate: (any UITextInputDelegate)?
        package private(set) lazy var tokenizer: any UITextInputTokenizer =
            UITextInputStringTokenizer(textInput: self)
        package var markedTextStyle: [NSAttributedString.Key: Any]?

        let caretView = HwpEditorCaretView()
        private var markedLayers: [Int: CAShapeLayer] = [:]
        private var caretReveal = HwpEditorCaretReveal()
        /// 자판이 부른 명령이 도는 중이다. 자판이 이미 아는 변화를 되알리면 한글 조합이 끊긴다.
        private var isHandlingInput = false
        /// 편집기와 화면의 선택을 맞추는 중이다. 한쪽을 고친 것이 되돌아오지 않게 한다.
        private var isSyncingSelection = false
        private var lastTap: (time: TimeInterval, point: CGPoint, count: Int)?
        private var laidOutSize = CGSize.zero
        /// 읽기 전용 문서에서 자판 대신 쓰는 빈 화면.
        private let emptyInputView = UIView()
        var floatingCursorOrigin: (point: CGPoint, caret: CGPoint)?

        package init(editor: HwpDocumentEditor) {
            self.editor = editor
            super.init(frame: .zero)
            caretView.isHidden = true
            caretView.layer.zPosition = HwpOverlayZ.markedText + 1
            contentView.addSubview(caretView)
            selectionController.onSelectionChanged = { [weak self] in
                self?.screenSelectionDidChange()
            }
            editor.addObserver(self)
            if let geometry = editor.screenGeometry {
                replaceEdited(
                    with: editor.document, geometry: geometry,
                    changedPages: IndexSet(editor.document.pages.indices)
                )
            }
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
                fillColor: UIColor.systemBlue.withAlphaComponent(0.3).cgColor
            )
            HwpDocumentViewSupport.updateMarkedTextLayers(
                pageLayers: pageLayers, markedLayers: &markedLayers,
                markedRects: editor.markedRects(forPage:)
            )
            updateSelectionHandles()
            updateCaret()
        }

        /// 콘텐츠 뷰 좌표의 캐럿.
        var caretRect: CGRect? {
            editor.caretPlacement.map(contentRect)
        }

        func contentRect(of placement: HwpEditorCaretPlacement) -> CGRect {
            let origin = selectionPageFrame(at: placement.pageIndex).origin
            return placement.rect.offsetBy(dx: origin.x, dy: origin.y)
        }

        private func updateCaret() {
            guard editor.isEditable, editor.selection.isCaret, isFirstResponder, let caretRect
            else {
                caretView.isHidden = true
                return
            }
            // 확대해도 캐럿은 화면에서 같은 굵기다.
            let width = 2 / max(zoomScale, 0.25)
            caretView.show(at: CGRect(
                x: caretRect.minX - width / 2, y: caretRect.minY,
                width: width, height: caretRect.height
            ))
        }

        private func revealCaretIfNeeded() {
            guard isFirstResponder, let caretRect,
                  caretReveal.isNeeded(at: scrollView.contentOffset)
            else { return }
            // 전체 선택은 문서 끝으로 끌고 가지 않는다.
            if editor.selection != editor.documentSelection {
                scrollView.scrollRectToVisible(
                    contentView.convert(caretRect.insetBy(dx: -8, dy: -8), to: scrollView),
                    animated: false
                )
            }
            caretReveal.didReveal(
                at: scrollView.contentOffset, isFinal: editor.isCaretPlacementFinal
            )
        }

        override package func layoutSubviews() {
            super.layoutSubviews()
            guard laidOutSize != bounds.size else { return }
            laidOutSize = bounds.size
            // 자판이 올라와 화면이 줄면 캐럿이 그 뒤로 숨는다.
            caretReveal.request()
            revealCaretIfNeeded()
        }

        // MARK: 선택 맞추기

        /// 길게 누르기와 핸들이 화면의 선택을 바꾸면 편집기가 따라간다.
        private func screenSelectionDidChange() {
            guard editor.isEditable else {
                updateSelectionOverlays()
                return
            }
            guard !isSyncingSelection, let selection = selectionController.selection else { return }
            isSyncingSelection = true
            let isAccepted = editor.select(selection)
            isSyncingSelection = false
            if !isAccepted {
                // 각주처럼 고칠 수 없는 곳으로는 선택이 넘어가지 않는다.
                syncScreenSelection()
            }
        }

        /// 편집기의 선택을 화면의 선택에 옮긴다. 핸들과 편집 메뉴가 이것을 본다.
        private func syncScreenSelection() {
            isSyncingSelection = true
            selectionController.setSelection(editor.selection.isCaret ? nil : editor.textSelection)
            isSyncingSelection = false
        }

        /// 자판이 부른 명령을 돌린다.
        func handleInput<Result>(_ body: () -> Result) -> Result {
            let wasHandling = isHandlingInput
            isHandlingInput = true
            defer { isHandlingInput = wasHandling }
            return body()
        }

        // MARK: 포커스

        private lazy var editorUndoManager = HwpEditorUndoManager(editor: editor)

        /// 세 손가락 쓸기와 흔들기, 메뉴 막대의 실행 취소가 이것을 부른다.
        override package var undoManager: UndoManager? {
            editor.isEditable ? editorUndoManager : super.undoManager
        }

        override package var inputView: UIView? {
            editor.isEditable ? nil : emptyInputView
        }

        override package func becomeFirstResponder() -> Bool {
            let isAccepted = super.becomeFirstResponder()
            updateCaret()
            return isAccepted
        }

        override package func resignFirstResponder() -> Bool {
            editor.commitMarkedText()
            let isAccepted = super.resignFirstResponder()
            updateCaret()
            return isAccepted
        }

        // MARK: 누르기

        @objc override func handleTap(_ gesture: UITapGestureRecognizer) {
            guard editor.isEditable else {
                super.handleTap(gesture)
                return
            }
            let wasFirstResponder = isFirstResponder
            becomeFirstResponder()
            let point = gesture.location(in: contentView)
            guard let (pageIndex, pagePoint) = pagePositionNearest(point) else { return }
            let count = tapCount(at: point)
            let previous = editor.selection
            let unit: HwpEditorSelectionUnit = switch count {
            case 1: .character
            case 2: .word
            default: .paragraph
            }
            editor.beginSelection(at: pagePoint, pageIndex: pageIndex, unit: unit)
            if count > 1 {
                presentEditMenuIfNeeded(at: point)
            } else if wasFirstResponder, editor.selection == previous, previous.isCaret {
                // 캐럿을 다시 누르면 붙여넣기 메뉴를 보인다.
                selectionInteraction.editMenuInteraction?.presentEditMenu(
                    with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point)
                )
            }
        }

        /// 두 번 누르기를 따로 인식하면 캐럿이 그만큼 늦게 움직이므로, 이어진 누르기를 직접 센다.
        private func tapCount(at point: CGPoint) -> Int {
            let now = ProcessInfo.processInfo.systemUptime
            let isRepeated = lastTap.map {
                now - $0.time < 0.35 && hypot($0.point.x - point.x, $0.point.y - point.y) < 24
            } ?? false
            let count = isRepeated ? (lastTap?.count ?? 0) + 1 : 1
            lastTap = (now, point, count)
            return count
        }
    }

    // MARK: - 편집기의 변화

    extension HwpDocumentEditorUIView: HwpDocumentEditorObserver {
        package func editor(_ editor: HwpDocumentEditor, didUpdatePages changedPages: IndexSet) {
            guard let geometry = editor.screenGeometry else { return }
            replaceEdited(with: editor.document, geometry: geometry, changedPages: changedPages)
            if editor.isEditable {
                syncScreenSelection()
                updateSelectionOverlays()
            }
            revealCaretIfNeeded()
        }

        package func editorDidChangeSelection(_: HwpDocumentEditor) {
            if !isHandlingInput {
                inputDelegate?.selectionWillChange(self)
                inputDelegate?.textWillChange(self)
                inputDelegate?.textDidChange(self)
                inputDelegate?.selectionDidChange(self)
            }
            if !isSyncingSelection {
                syncScreenSelection()
                caretReveal.request()
            }
            updateSelectionOverlays()
            revealCaretIfNeeded()
        }

        package func editorDidEndComposition(_: HwpDocumentEditor) {
            // 확정만 하면 내용도 선택도 그대로라, 조합 밑줄을 걷을 다른 알림이 없다.
            updateSelectionOverlays()
            guard !isHandlingInput else { return }
            inputDelegate?.textWillChange(self)
            inputDelegate?.textDidChange(self)
        }
    }

    /// 깜빡이는 캐럿. 움직이면 잠깐 켜진 채로 있어 자리를 놓치지 않게 한다.
    final class HwpEditorCaretView: UIView {
        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .tintColor
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func show(at frame: CGRect) {
            guard isHidden || self.frame != frame else { return }
            isHidden = false
            self.frame = frame
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = [1, 1, 0, 0, 1]
            blink.keyTimes = [0, 0.5, 0.6, 0.9, 1]
            blink.duration = 1.1
            blink.repeatCount = .infinity
            // 앱이 뒤로 갔다 와도 계속 깜빡인다.
            blink.isRemovedOnCompletion = false
            layer.add(blink, forKey: "blink")
        }
    }
#endif
