#if os(macOS)
    import AppKit
    import CoreHwp
    import HwpKitCore
    @testable import HwpKitNative
    import Nimble
    import XCTest

    /// 한글 입력기·자판 배열·클립보드·보조 기술처럼 시스템이 뷰를 부르는 길.
    @MainActor
    final class HwpDocumentEditorNSViewSystemTests: XCTestCase {
        private let none = NSRange(location: NSNotFound, length: 0)

        // MARK: 한글

        /// 두벌식은 조합 표시 없이 앞 글자를 바꿔 넣는다. 그래도 이어서 친 글이다.
        func testHangulTypedByReplacementIsOneUndoStep() async throws {
            for isHwpx in [false, true] {
                let screen = try await HwpEditorNSScreen.make(
                    self, "plain-text-minimal", isHwpx: isHwpx
                )
                let original = screen.editor.bodyText(0)
                screen.editor.moveCaret(.documentEnd)
                screen.editor.toggleBold()
                let start = screen.view.selectedRange().location
                for (index, states) in [["ㅎ", "하", "한"], ["ㄱ", "그", "글"]].enumerated() {
                    screen.view.insertText(states[0], replacementRange: none)
                    for state in states.dropFirst() {
                        screen.view.insertText(
                            state, replacementRange: NSRange(location: start + index, length: 1)
                        )
                    }
                }
                expect(screen.editor.bodyText(0)).to(endWith("fixture.한글"))
                expect(screen.editor.characterFormat.isBold) == true
                screen.view.undo(nil)
                expect(screen.editor.bodyText(0)) == original
                expect(screen.editor.canUndo) == false
            }
        }

        /// 한글 자판에서는 Command를 뺀 글자가 자모다.
        func testShortcutsWorkOnAHangulKeyboard() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "plain-text-minimal")
            screen.editor.selectAll()
            try screen.press("b", ignoringModifiers: "ㅠ", code: 11, modifiers: .command)
            try screen.press("i", ignoringModifiers: "ㅑ", code: 34, modifiers: .command)
            try screen.press("u", ignoringModifiers: "ㅕ", code: 32, modifiers: .command)
            let format = screen.editor.characterFormat
            expect([format.isBold, format.isItalic, format.isUnderlined]) == [true, true, true]
            try screen.press("z", ignoringModifiers: "ㅋ", code: 6, modifiers: .command)
            expect(screen.editor.characterFormat.isUnderlined) == false
            try screen.press("z", ignoringModifiers: "ㅋ", code: 6, modifiers: [.command, .shift])
            expect(screen.editor.characterFormat.isUnderlined) == true
        }

        func testCommittingRemovesTheUnderline() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "plain-text-minimal")
            for commit in [
                { screen.view.unmarkText() }, { _ = screen.view.resignFirstResponder() },
            ] {
                screen.view.setMarkedText(
                    "가", selectedRange: NSRange(location: 1, length: 0), replacementRange: none
                )
                await screen.editor.waitForLayout()
                expect(screen.underlineCount) == 1
                commit()
                expect(screen.view.hasMarkedText()) == false
                expect(screen.underlineCount) == 0
            }
        }

        // MARK: 고르기

        func testParagraphSelectionCrossesParagraphs() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "noori")
            let backward = #selector(NSResponder.moveParagraphBackwardAndModifySelection(_:))
            let forward = #selector(NSResponder.moveParagraphForwardAndModifySelection(_:))
            func focus(after selector: Selector) -> HwpEditorPosition {
                screen.view.doCommand(by: selector)
                return screen.editor.selection.focus
            }
            screen.editor.placeCaret(5, 6)
            for paragraph in [5, 4, 3] {
                expect(focus(after: backward)) == HwpEditorPosition(
                    paragraph: HwpEditorFixture.path(paragraph), offset: 0
                )
            }
            screen.editor.placeCaret(5, 6)
            for paragraph in [5, 6, 7] {
                expect(focus(after: forward)) == HwpEditorPosition(
                    paragraph: HwpEditorFixture.path(paragraph),
                    offset: screen.editor.bodyText(paragraph)?.utf16.count ?? 0
                )
            }
            expect(screen.editor.selection.anchor.offset) == 6
        }

        /// 각주에서 시작한 끌기는 앞서 누른 자리에서 이어지지 않는다.
        func testDraggingFromAFootnoteLeavesTheSelection() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "footnote-endnote")
            let height = screen.view.frameForPage(at: 0).height
            let footnote = try XCTUnwrap(stride(from: 0, to: height, by: 4).lazy
                .map { CGPoint(x: 150, y: $0) }
                .first { screen.editor.position(at: $0, pageIndex: 0) == nil })
            screen.editor.moveCaret(.documentEnd)
            screen.editor.insertText("곧 되돌릴 글")
            await screen.editor.waitForLayout()
            let typed = try XCTUnwrap(screen.editor.caretPlacement)
            try screen.click(page: typed.pageIndex, HwpEditorNSScreen.point(in: typed.rect))
            screen.editor.undo()
            screen.editor.moveCaret(.documentStart)
            await screen.editor.waitForLayout()
            let caret = screen.editor.selection
            let body = try screen.caret(0, 27)
            try screen.mouse(.leftMouseDown, page: 0, footnote)
            try screen.mouse(
                .leftMouseDragged, page: body.pageIndex, HwpEditorNSScreen.point(in: body.rect)
            )
            try screen.mouse(
                .leftMouseUp, page: body.pageIndex, HwpEditorNSScreen.point(in: body.rect)
            )
            expect(screen.editor.selection) == caret
            screen.view.insertText("글", replacementRange: none)
            expect(screen.editor.lastError).to(beNil())
        }

        // MARK: 클립보드

        func testCuttingAPictureKeepsTheClipboard() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "inline-object-baseline")
            let cut = NSMenuItem(title: "", action: #selector(NSText.cut(_:)), keyEquivalent: "")
            screen.view.pasteboard.clearContents()
            screen.view.pasteboard.setString("이전 글", forType: .string)
            expect(screen.editor.selectFirstObject()) == true
            expect(screen.view.validateUserInterfaceItem(cut)) == false
            screen.view.copy(nil)
            screen.view.cut(nil)
            expect(screen.view.pasteboard.string(forType: .string)) == "이전 글"
            expect(screen.editor.hasUnsavedChanges) == false
            // 글이 함께 있으면 옮길 수 있다.
            screen.editor.selectAll()
            expect(screen.view.validateUserInterfaceItem(cut)) == true
        }

        // MARK: 캐럿 따라가기

        /// 앞쪽이 확정되며 캐럿의 쪽이 밀리면 화면도 따라간다. 사용자가 다른 곳을 보러 갔으면 둔다.
        func testViewFollowsTheCaretUntilItsPageIsFinal() async throws {
            for scrollsAway in [false, true] {
                let editor = try HwpDocumentEditor(newDocument: .hwp, fontResolver: .testDeterministic)
                editor.paste((0 ..< 3000).map { "문단 \($0)번." }.joined(separator: "\n"))
                await editor.waitForLayout()
                let screen = HwpEditorNSScreen.make(self, editor, height: 500)
                editor.placeCaret(100, 0)
                editor.paste(String(repeating: "긴 글 ", count: 3000))
                try await Task.sleep(nanoseconds: 40_000_000)
                editor.placeCaret(2200, 0)
                editor.insertText("가")
                while !editor.isCaretPlacementCurrent {
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                expect(editor.isCaretPlacementFinal) == false
                if scrollsAway {
                    screen.view.scrollToPage(at: 0)
                }
                await editor.waitForLayout()
                let caret = try XCTUnwrap(screen.view.caretRect)
                let visible = screen.view.scrollView.contentView.bounds
                expect(visible.contains(CGPoint(x: caret.midX, y: caret.midY))) == !scrollsAway
            }
        }

        // MARK: 보조 기술

        func testFocusedEditorIsATextArea() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "noori")
            let view = screen.view
            screen.editor.selectRange((4, 2), (4, 6))
            expect(view.isAccessibilityElement()) == true
            expect(view.accessibilityRole()) == .textArea
            expect(view.isAccessibilityFocused()) == true
            expect(view.accessibilityValue() as? String) == screen.editor.bodyText(4)
            expect(view.accessibilityNumberOfCharacters()) == screen.editor.bodyText(4)?.utf16.count
            expect(view.accessibilitySelectedText()) == "과학기술"
            expect(view.accessibilitySelectedTextRange()) == NSRange(location: 2, length: 4)
            view.setAccessibilitySelectedTextRange(NSRange(location: 6, length: 2))
            expect(screen.editor.copy()) == "정보"
            // 숨은 제어 문자는 읽지 않되 자리는 지킨다.
            screen.editor.moveCaret(.documentStart)
            let hidden = view.accessibilityString(for: NSRange(location: 0, length: 16))
            expect(hidden) == String(repeating: "\u{200B}", count: 16)
        }

        func testAccessibilityLinesFollowTheLayout() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "noori")
            let view = screen.view
            screen.editor.placeCaret(4, 0)
            screen.editor.moveCaret(.lineDown)
            expect(screen.editor.selection.focus.paragraph) == HwpEditorFixture.path(4)
            let second = view.accessibilityRange(forLine: 1)
            expect(view.accessibilityInsertionPointLineNumber()) == 1
            expect(second.location) == screen.editor.selection.focus.offset
            let first = view.accessibilityRange(forLine: 0)
            expect(first) == NSRange(location: 0, length: second.location)
            expect(view.accessibilityLine(for: second.location - 1)) == 0
            expect(view.accessibilityRange(forLine: 99).location) == NSNotFound
            let frame = view.accessibilityFrame(for: first)
            expect(frame.width) > 100
            expect(frame.minY) > view.accessibilityFrame(for: second).minY
        }

        func testReadOnlyDocumentIsNotATextArea() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "track-changes")
            expect(screen.view.isAccessibilityElement()) == false
            expect(screen.view.accessibilityRole()) != .textArea
        }
    }
#endif
