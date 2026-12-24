#if os(macOS)
    import AppKit
    import HwpKitCore

    // MARK: - 입력기

    /// 입력기에는 캐럿이 든 문단 하나를 글 전체로 보인다. 한글·한자 변환은 문단을 넘지 않고, 긴
    /// 문서의 앞뒤를 세지 않아도 된다.
    extension HwpDocumentEditorNSView: NSTextInputClient {
        package func insertText(_ string: Any, replacementRange: NSRange) {
            guard editor.isEditable else { return }
            if !editor.isComposing, replacementRange.location != NSNotFound {
                // 한글 입력기는 자모를 칠 때마다 앞 글자를 바꿔 넣는다. 글자 하나를 치는 것이다.
                editor.selectInput(replacementRange, isRewriting: true)
            }
            editor.insertText(Self.plainText(string))
        }

        package func setMarkedText(
            _ string: Any, selectedRange: NSRange, replacementRange: NSRange
        ) {
            guard editor.isEditable else { return }
            if !editor.isComposing, replacementRange.location != NSNotFound {
                editor.selectInput(replacementRange)
            }
            editor.setMarkedText(
                Self.plainText(string),
                selecting: selectedRange.location == NSNotFound ? nil : selectedRange
            )
        }

        package func unmarkText() {
            isInputMethodCommitting = true
            editor.commitMarkedText()
            isInputMethodCommitting = false
        }

        package func hasMarkedText() -> Bool {
            editor.isComposing
        }

        package func markedRange() -> NSRange {
            editor.markedSelection.map(editor.inputRange(of:))
                ?? NSRange(location: NSNotFound, length: 0)
        }

        package func selectedRange() -> NSRange {
            editor.isEditable
                ? editor.inputRange(of: editor.selection) : NSRange(location: NSNotFound, length: 0)
        }

        package func validAttributesForMarkedText() -> [NSAttributedString.Key] {
            []
        }

        package func attributedSubstring(
            forProposedRange range: NSRange, actualRange: NSRangePointer?
        ) -> NSAttributedString? {
            guard let result = editor.inputText(in: range) else { return nil }
            actualRange?.pointee = result.range
            return NSAttributedString(string: result.text)
        }

        package func firstRect(
            forCharacterRange range: NSRange, actualRange: NSRangePointer?
        ) -> NSRect {
            actualRange?.pointee = range
            let position = HwpEditorPosition(
                paragraph: editor.selection.focus.paragraph, offset: range.location
            )
            guard let window, let placement = editor.caretPlacement(at: position) else {
                return .zero
            }
            return window.convertToScreen(
                documentContentView.convert(contentRect(of: placement), to: nil)
            )
        }

        package func characterIndex(for point: NSPoint) -> Int {
            guard let window else { return NSNotFound }
            let contentPoint = documentContentView.convert(
                window.convertPoint(fromScreen: point), from: nil
            )
            guard let (pageIndex, pagePoint) = pagePosition(nearest: contentPoint),
                  let position = editor.position(at: pagePoint, pageIndex: pageIndex),
                  position.paragraph == editor.selection.focus.paragraph
            else { return NSNotFound }
            return position.offset
        }

        private static func plainText(_ string: Any) -> String {
            (string as? NSAttributedString)?.string ?? string as? String ?? ""
        }
    }
#endif
