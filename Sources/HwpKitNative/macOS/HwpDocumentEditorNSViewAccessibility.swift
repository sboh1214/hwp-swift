#if os(macOS)
    import AppKit
    import HwpKitCore

    // MARK: - 화면 읽기 프로그램

    /// 보조 기술에도 입력기처럼 캐럿이 든 문단 하나를 글상자의 글 전체로 보인다. 문서 전체는 쪽의
    /// 접근성 요소로 읽는다. 읽기 전용이면 뷰어 그대로다.
    package extension HwpDocumentEditorNSView {
        override func isAccessibilityElement() -> Bool {
            editor.isEditable || super.isAccessibilityElement()
        }

        override func accessibilityRole() -> NSAccessibility.Role? {
            editor.isEditable ? .textArea : super.accessibilityRole()
        }

        override func isAccessibilityFocused() -> Bool {
            editor.isEditable ? window?.firstResponder === self : super.isAccessibilityFocused()
        }

        override func setAccessibilityFocused(_ isFocused: Bool) {
            guard editor.isEditable else {
                super.setAccessibilityFocused(isFocused)
                return
            }
            if isFocused {
                window?.makeFirstResponder(self)
            }
        }

        override func accessibilityValue() -> Any? {
            editor.isEditable ? paragraphText : super.accessibilityValue()
        }

        override func accessibilityNumberOfCharacters() -> Int {
            editor.isEditable ? paragraphText.utf16.count : super.accessibilityNumberOfCharacters()
        }

        override func accessibilityVisibleCharacterRange() -> NSRange {
            editor.isEditable
                ? NSRange(location: 0, length: paragraphText.utf16.count)
                : super.accessibilityVisibleCharacterRange()
        }

        // MARK: 캐럿과 선택

        override func accessibilitySelectedTextRange() -> NSRange {
            editor.isEditable ? selectedRange() : super.accessibilitySelectedTextRange()
        }

        override func setAccessibilitySelectedTextRange(_ range: NSRange) {
            guard editor.isEditable else {
                super.setAccessibilitySelectedTextRange(range)
                return
            }
            editor.selectInput(range)
        }

        override func accessibilitySelectedText() -> String? {
            editor.isEditable
                ? accessibilityString(for: selectedRange()) : super.accessibilitySelectedText()
        }

        // MARK: 구간과 줄

        override func accessibilityString(for range: NSRange) -> String? {
            editor.isEditable ? text(in: range) : super.accessibilityString(for: range)
        }

        override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
            editor.isEditable
                ? text(in: range).map { NSAttributedString(string: $0) }
                : super.accessibilityAttributedString(for: range)
        }

        override func accessibilityFrame(for range: NSRange) -> NSRect {
            guard editor.isEditable else {
                return super.accessibilityFrame(for: range)
            }
            let caret = firstRect(forCharacterRange: range, actualRange: nil)
            let paragraph = editor.selection.focus.paragraph
            let start = HwpEditorPosition(paragraph: paragraph, offset: range.location)
            guard let window, let page = editor.caretPlacement(at: start)?.pageIndex else {
                return caret
            }
            let end = HwpEditorPosition(paragraph: paragraph, offset: NSMaxRange(range))
            let origin = frameForPage(at: page).origin
            return editor.rects(of: HwpEditorSelection(anchor: start, focus: end), forPage: page)
                .map {
                    window.convertToScreen(documentContentView.convert(
                        $0.offsetBy(dx: origin.x, dy: origin.y), to: nil
                    ))
                }
                .reduce(caret) { $0.union($1) }
        }

        override func accessibilityInsertionPointLineNumber() -> Int {
            guard editor.isEditable else {
                return super.accessibilityInsertionPointLineNumber()
            }
            return accessibilityLine(for: editor.selection.focus.offset)
        }

        override func accessibilityLine(for index: Int) -> Int {
            guard editor.isEditable else {
                return super.accessibilityLine(for: index)
            }
            let lines = editor.inputLines
            return lines.firstIndex { index < NSMaxRange($0) } ?? max(0, lines.count - 1)
        }

        override func accessibilityRange(forLine line: Int) -> NSRange {
            guard editor.isEditable else {
                return super.accessibilityRange(forLine: line)
            }
            let lines = editor.inputLines
            return lines.indices.contains(line)
                ? lines[line] : NSRange(location: NSNotFound, length: 0)
        }

        // MARK: 알림

        /// 글이나 캐럿이 바뀐 것을 알린다. 글이 그대로인데 바뀌었다고 하면 문단을 다시 읽는다.
        internal func announceSelectionChange() {
            guard editor.isEditable else { return }
            let text = paragraphText
            if text != announcedText {
                announcedText = text
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
            NSAccessibility.post(element: self, notification: .selectedTextChanged)
        }

        private var paragraphText: String {
            text(in: NSRange(location: 0, length: .max)) ?? ""
        }

        /// 숨은 제어 문자의 자리는 소리 나지 않는 글자로 채운다. 자리를 세는 법은 그대로다.
        private func text(in range: NSRange) -> String? {
            editor.inputText(in: range)?.text
                .replacingOccurrences(of: "\u{FFFC}", with: "\u{200B}")
        }
    }
#endif
