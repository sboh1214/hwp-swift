#if os(macOS)
    import AppKit
    import HwpKitCore

    // MARK: - 키보드와 메뉴 명령

    extension HwpDocumentEditorNSView: NSUserInterfaceValidations {
        /// 캐럿을 옮기는 표준 명령. `true`는 선택을 늘린다.
        private static let movements: [Selector: (HwpEditorMovement, Bool)] = [
            #selector(moveLeft(_:)): (.characterBackward, false),
            #selector(moveRight(_:)): (.characterForward, false),
            #selector(moveBackward(_:)): (.characterBackward, false),
            #selector(moveForward(_:)): (.characterForward, false),
            #selector(moveUp(_:)): (.lineUp, false),
            #selector(moveDown(_:)): (.lineDown, false),
            #selector(moveWordLeft(_:)): (.wordBackward, false),
            #selector(moveWordRight(_:)): (.wordForward, false),
            #selector(moveWordBackward(_:)): (.wordBackward, false),
            #selector(moveWordForward(_:)): (.wordForward, false),
            #selector(moveToBeginningOfLine(_:)): (.lineStart, false),
            #selector(moveToEndOfLine(_:)): (.lineEnd, false),
            #selector(moveToLeftEndOfLine(_:)): (.lineStart, false),
            #selector(moveToRightEndOfLine(_:)): (.lineEnd, false),
            #selector(moveToBeginningOfParagraph(_:)): (.paragraphStart, false),
            #selector(moveToEndOfParagraph(_:)): (.paragraphEnd, false),
            #selector(moveToBeginningOfDocument(_:)): (.documentStart, false),
            #selector(moveToEndOfDocument(_:)): (.documentEnd, false),
            #selector(moveLeftAndModifySelection(_:)): (.characterBackward, true),
            #selector(moveRightAndModifySelection(_:)): (.characterForward, true),
            #selector(moveBackwardAndModifySelection(_:)): (.characterBackward, true),
            #selector(moveForwardAndModifySelection(_:)): (.characterForward, true),
            #selector(moveUpAndModifySelection(_:)): (.lineUp, true),
            #selector(moveDownAndModifySelection(_:)): (.lineDown, true),
            #selector(moveWordLeftAndModifySelection(_:)): (.wordBackward, true),
            #selector(moveWordRightAndModifySelection(_:)): (.wordForward, true),
            #selector(moveWordBackwardAndModifySelection(_:)): (.wordBackward, true),
            #selector(moveWordForwardAndModifySelection(_:)): (.wordForward, true),
            #selector(moveToBeginningOfLineAndModifySelection(_:)): (.lineStart, true),
            #selector(moveToEndOfLineAndModifySelection(_:)): (.lineEnd, true),
            #selector(moveToLeftEndOfLineAndModifySelection(_:)): (.lineStart, true),
            #selector(moveToRightEndOfLineAndModifySelection(_:)): (.lineEnd, true),
            #selector(moveToBeginningOfParagraphAndModifySelection(_:)): (.paragraphStart, true),
            #selector(moveToEndOfParagraphAndModifySelection(_:)): (.paragraphEnd, true),
            #selector(moveToBeginningOfDocumentAndModifySelection(_:)): (.documentStart, true),
            #selector(moveToEndOfDocumentAndModifySelection(_:)): (.documentEnd, true),
        ]

        /// 캐럿에서 그 자리까지 지우는 표준 명령.
        private static let deletions: [Selector: HwpEditorMovement] = [
            #selector(deleteWordBackward(_:)): .wordBackward,
            #selector(deleteWordForward(_:)): .wordForward,
            #selector(deleteToBeginningOfLine(_:)): .lineStart,
            #selector(deleteToEndOfLine(_:)): .lineEnd,
            #selector(deleteToBeginningOfParagraph(_:)): .paragraphStart,
            #selector(deleteToEndOfParagraph(_:)): .paragraphEnd,
        ]

        override package func keyDown(with event: NSEvent) {
            guard editor.isEditable, !performShortcut(event) else {
                if !editor.isEditable {
                    super.keyDown(with: event)
                }
                return
            }
            NSCursor.setHiddenUntilMouseMoves(true)
            interpretKeyEvents([event])
        }

        override package func doCommand(by selector: Selector) {
            guard editor.isEditable else {
                super.doCommand(by: selector)
                return
            }
            if let (movement, isExtending) = Self.movements[selector] {
                editor.moveCaret(movement, extendingSelection: isExtending)
                return
            }
            if let movement = Self.deletions[selector] {
                editor.delete(movement)
                return
            }
            switch selector {
            case #selector(moveParagraphBackwardAndModifySelection(_:)):
                editor.moveCaretByParagraph(forward: false, extendingSelection: true)
            case #selector(moveParagraphForwardAndModifySelection(_:)):
                editor.moveCaretByParagraph(forward: true, extendingSelection: true)
            case #selector(deleteBackward(_:)), #selector(deleteBackwardByDecomposingPreviousCharacter(_:)):
                editor.deleteBackward()
            case #selector(deleteForward(_:)):
                editor.deleteForward()
            case #selector(insertNewline(_:)), #selector(insertNewlineIgnoringFieldEditor(_:)),
                 #selector(insertParagraphSeparator(_:)):
                editor.insertParagraphBreak()
            case #selector(insertLineBreak(_:)):
                editor.insertLineBreak()
            case #selector(insertTab(_:)), #selector(insertTabIgnoringFieldEditor(_:)):
                editor.insertText("\t")
            default:
                super.doCommand(by: selector)
            }
        }

        /// 편집 메뉴가 없는 호스트에서도 익숙한 단축키가 듣게 한다. 메뉴가 있으면 메뉴가 먼저 받아
        /// 여기까지 오지 않고, 뷰가 포커스를 가졌을 때만 온다.
        private func performShortcut(_ event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers == .command || modifiers == [.command, .shift],
                  // 한글 자판의 `charactersIgnoringModifiers`는 "ㅠ"다. Command를 누른 채 나온 글자를 본다.
                  let key = event.characters?.lowercased()
            else { return false }
            switch (key, modifiers.contains(.shift)) {
            case ("z", false): undo(nil)
            case ("z", true): redo(nil)
            case ("x", false): cut(nil)
            case ("c", false): copy(nil)
            case ("v", false): paste(nil)
            case ("a", false): selectAll(nil)
            case ("b", false): editor.toggleBold()
            case ("i", false): editor.toggleItalic()
            case ("u", false): editor.toggleUnderline()
            default: return false
            }
            return true
        }

        // MARK: 메뉴

        @objc package func undo(_: Any?) {
            editor.undo()
        }

        @objc package func redo(_: Any?) {
            editor.redo()
        }

        @objc package func cut(_: Any?) {
            let formatted = copiedRTF()
            guard let text = editor.cut() else { return }
            write(text, rtf: formatted)
        }

        @objc override package func copy(_ sender: Any?) {
            guard editor.isEditable else {
                super.copy(sender)
                return
            }
            guard let text = editor.copy() else { return }
            write(text, rtf: copiedRTF())
        }

        @objc package func paste(_: Any?) {
            guard let text = pasteboard.string(forType: .string) else { return }
            editor.paste(text)
        }

        override package func selectAll(_ sender: Any?) {
            guard editor.isEditable else {
                super.selectAll(sender)
                return
            }
            editor.selectAll()
        }

        package func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            switch item.action {
            case #selector(undo(_:)): editor.canUndo
            case #selector(redo(_:)): editor.canRedo
            case #selector(cut(_:)): editor.isEditable && editor.hasTextToCopy
            case #selector(copy(_:)):
                editor.isEditable ? editor.hasTextToCopy : selectionController.hasSelection
            case #selector(paste(_:)):
                editor.isEditable && pasteboard.availableType(from: [.string]) != nil
            default: true
            }
        }

        private func write(_ text: String, rtf: Data?) {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            if let rtf {
                pasteboard.setData(rtf, forType: .rtf)
            }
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
