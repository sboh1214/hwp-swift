#if os(iOS)
    import HwpKitCore
    import UIKit
    import UniformTypeIdentifiers

    // MARK: - 하드웨어 키보드와 편집 메뉴

    package extension HwpDocumentEditorUIView {
        /// 화살표 키가 캐럿을 옮기는 법. 자판의 화살표는 이 뷰까지 저절로 오지 않는다.
        private static let arrows: [(String, UIKeyModifierFlags, HwpEditorMovement)] = [
            (UIKeyCommand.inputLeftArrow, [], .characterBackward),
            (UIKeyCommand.inputRightArrow, [], .characterForward),
            (UIKeyCommand.inputUpArrow, [], .lineUp),
            (UIKeyCommand.inputDownArrow, [], .lineDown),
            (UIKeyCommand.inputLeftArrow, .alternate, .wordBackward),
            (UIKeyCommand.inputRightArrow, .alternate, .wordForward),
            (UIKeyCommand.inputLeftArrow, .command, .lineStart),
            (UIKeyCommand.inputRightArrow, .command, .lineEnd),
            (UIKeyCommand.inputUpArrow, .command, .documentStart),
            (UIKeyCommand.inputDownArrow, .command, .documentEnd),
        ]

        override var keyCommands: [UIKeyCommand]? {
            let inherited = super.keyCommands ?? []
            guard editor.isEditable else { return inherited }
            let paragraphArrows = [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow].map {
                ($0, UIKeyModifierFlags.alternate)
            }
            let arrows = Self.arrows.map { ($0.0, $0.1) } + paragraphArrows
            var commands = arrows.flatMap { input, modifiers in
                [modifiers, modifiers.union(.shift)].map {
                    UIKeyCommand(input: input, modifierFlags: $0, action: #selector(arrowPressed(_:)))
                }
            }
            let others: [(String, UIKeyModifierFlags, Selector)] = [
                ("z", .command, #selector(undo(_:))),
                ("z", [.command, .shift], #selector(redo(_:))),
                ("b", .command, #selector(toggleBoldface(_:))),
                ("i", .command, #selector(toggleItalics(_:))),
                ("u", .command, #selector(toggleUnderline(_:))),
                (UIKeyCommand.inputDelete, [], #selector(forwardDeletePressed)),
                ("\r", .shift, #selector(lineBreakPressed)),
            ]
            for (input, modifiers, action) in others {
                commands.append(UIKeyCommand(input: input, modifierFlags: modifiers, action: action))
            }
            commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
            return commands + inherited
        }

        @objc internal func arrowPressed(_ command: UIKeyCommand) {
            let isExtending = command.modifierFlags.contains(.shift)
            let modifiers = command.modifierFlags.intersection([.alternate, .command])
            if let movement = Self.arrows.first(where: {
                $0.0 == command.input && $0.1 == modifiers
            })?.2 {
                editor.moveCaret(movement, extendingSelection: isExtending)
            } else {
                editor.moveCaretByParagraph(
                    forward: command.input == UIKeyCommand.inputDownArrow,
                    extendingSelection: isExtending
                )
            }
        }

        @objc func undo(_: Any?) {
            editor.undo()
        }

        @objc func redo(_: Any?) {
            editor.redo()
        }

        @objc private func forwardDeletePressed() {
            editor.deleteForward()
        }

        @objc private func lineBreakPressed() {
            editor.insertLineBreak()
        }

        // MARK: 편집 메뉴

        private static let editingActions: Set<Selector> = [
            #selector(cut(_:)), #selector(paste(_:)), #selector(select(_:)),
            #selector(toggleBoldface(_:)), #selector(toggleItalics(_:)),
            #selector(toggleUnderline(_:)), #selector(undo(_:)), #selector(redo(_:)),
        ]

        override func canPerformAction(
            _ action: Selector, withSender sender: Any?
        ) -> Bool {
            guard editor.isEditable else {
                // 여기서 재정의한 명령은 상위 뷰가 언제나 할 수 있다고 답한다.
                return !Self.editingActions.contains(action)
                    && super.canPerformAction(action, withSender: sender)
            }
            let hasSelection = !editor.selection.isCaret
            switch action {
            case #selector(undo(_:)): return editor.canUndo
            case #selector(redo(_:)): return editor.canRedo
            case #selector(cut(_:)), #selector(copy(_:)): return editor.hasTextToCopy
            case #selector(paste(_:)): return pasteboard.hasStrings
            case #selector(select(_:)): return !hasSelection
            case #selector(selectAll(_:)): return true
            case #selector(toggleBoldface(_:)), #selector(toggleItalics(_:)),
                 #selector(toggleUnderline(_:)): return true
            default: return super.canPerformAction(action, withSender: sender)
            }
        }

        override func cut(_: Any?) {
            let formatted = copiedRTF()
            guard let text = editor.cut() else { return }
            write(text, rtf: formatted)
        }

        override func copy(_ sender: Any?) {
            guard editor.isEditable else {
                super.copy(sender)
                return
            }
            guard let text = editor.copy() else { return }
            write(text, rtf: copiedRTF())
        }

        override func paste(_: Any?) {
            guard editor.isEditable, let text = pasteboard.string else { return }
            editor.paste(text)
        }

        override func select(_ sender: Any?) {
            guard editor.isEditable, let placement = editor.caretPlacement else {
                super.select(sender)
                return
            }
            editor.beginSelection(
                at: CGPoint(x: placement.rect.midX, y: placement.rect.midY),
                pageIndex: placement.pageIndex, unit: .word
            )
        }

        override func selectAll(_ sender: Any?) {
            guard editor.isEditable else {
                super.selectAll(sender)
                return
            }
            editor.selectAll()
        }

        override func toggleBoldface(_: Any?) {
            editor.toggleBold()
        }

        override func toggleItalics(_: Any?) {
            editor.toggleItalic()
        }

        override func toggleUnderline(_: Any?) {
            editor.toggleUnderline()
        }

        private func write(_ text: String, rtf: Data?) {
            var item: [String: Any] = [UTType.utf8PlainText.identifier: text]
            if let rtf {
                item[UTType.rtf.identifier] = rtf
            }
            pasteboard.items = [item]
        }

        /// 고른 구간의 서식 있는 글. 고친 쪽이 아직 조판되지 않았으면 평문만 복사한다.
        private func copiedRTF() -> Data? {
            guard editor.isLayoutComplete, !editor.selection.isCaret,
                  let geometry = editor.screenGeometry, let selection = editor.textSelection
            else { return nil }
            return HwpSelectionRTF.rtfData(from: geometry.attributedText(for: selection))
        }
    }
#endif
