#if os(macOS)
    import AppKit
    import CoreHwp
    import HwpKitCore
    @testable import HwpKitNative
    import Nimble
    import XCTest

    /// 상황 메뉴와 보조 기술, 그리고 읽기 전용일 때 뷰어로 되돌아가는 갈래.
    @MainActor
    final class HwpDocumentEditorNSViewViewerTests: XCTestCase {
        private func event(
            _ screen: HwpEditorNSScreen, _ type: NSEvent.EventType, _ point: CGPoint
        ) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: screen.windowPoint(page: 0, point), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: screen.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1
            ))
        }

        /// 고른 글 위에서 연 메뉴는 선택을 두고, 다른 곳에서 열면 그 자리로 캐럿을 옮긴다.
        func testContextMenuKeepsTheSelectionUnderIt() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "noori")
            screen.editor.selectRange((6, 0), (6, 4))
            let selection = screen.editor.selection
            let inside = try HwpEditorNSScreen.point(in: screen.caret(6, 2).rect)
            let menu = try XCTUnwrap(screen.view.menu(for: event(screen, .rightMouseDown, inside)))
            expect(menu.items.compactMap(\.action)) == [
                #selector(screen.view.cut(_:)), #selector(screen.view.copy(_:)),
                #selector(screen.view.paste(_:)),
            ]
            expect(screen.editor.selection) == selection
            let outside = try HwpEditorNSScreen.point(in: screen.caret(7, 1).rect)
            _ = try screen.view.menu(for: event(screen, .rightMouseDown, outside))
            expect(screen.editor.selection.isCaret) == true
            expect(screen.editor.selection.focus.paragraph) == HwpEditorFixture.path(7)
        }

        func testMenuItemsFollowTheEditor() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "plain-text-minimal")
            func isEnabled(_ action: Selector) -> Bool {
                screen.view.validateUserInterfaceItem(
                    NSMenuItem(title: "", action: action, keyEquivalent: "")
                )
            }
            let undo = #selector(screen.view.undo(_:))
            let redo = #selector(screen.view.redo(_:))
            let copy = #selector(screen.view.copy(_:))
            let paste = #selector(screen.view.paste(_:))
            expect([undo, redo, copy, paste].map(isEnabled)) == [false, false, false, false]
            screen.view.pasteboard.setString("글", forType: .string)
            screen.editor.selectAll()
            expect([copy, paste].map(isEnabled)) == [true, true]
            screen.view.paste(nil)
            expect(isEnabled(undo)) == true
            screen.view.undo(nil)
            expect([undo, redo].map(isEnabled)) == [false, true]
            screen.view.redo(nil)
            expect(screen.editor.bodyText(0)) == "글"
            expect(isEnabled(#selector(NSResponder.selectAll(_:)))) == true
        }

        func testAccessibilityEditsLikeATextArea() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "noori")
            let view = screen.view
            screen.editor.placeCaret(6, 0)
            let text = try XCTUnwrap(view.accessibilityValue() as? String)
            expect(text) == screen.editor.bodyText(6)
            expect(view.accessibilityVisibleCharacterRange())
                == NSRange(location: 0, length: text.utf16.count)
            view.setAccessibilitySelectedTextRange(NSRange(location: 1, length: 3))
            expect(view.accessibilitySelectedTextRange()) == NSRange(location: 1, length: 3)
            let selected = (text as NSString).substring(with: NSRange(location: 1, length: 3))
            expect(view.accessibilitySelectedText()) == selected
            expect(view.accessibilityAttributedString(for: NSRange(location: 1, length: 3))?.string)
                == selected
            let nowhere = NSRange(location: NSNotFound, length: 0)
            expect(view.accessibilityAttributedString(for: nowhere)).to(beNil())
            screen.window.makeFirstResponder(nil)
            expect(view.isAccessibilityFocused()) == false
            view.setAccessibilityFocused(false)
            expect(screen.window.firstResponder) !== view
            view.setAccessibilityFocused(true)
            expect(view.isAccessibilityFocused()) == true
        }

        /// 읽기 전용 문서는 누르기·끌기·메뉴·키·보조 기술이 모두 뷰어와 같다.
        func testReadOnlyViewAnswersLikeTheViewer() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "track-changes")
            let viewer = HwpDocumentNSView(frame: screen.view.frame)
            let view = screen.view
            let range = NSRange(location: 0, length: 1)
            expect(view.accessibilityNumberOfCharacters()) == viewer.accessibilityNumberOfCharacters()
            expect(view.accessibilityVisibleCharacterRange())
                == viewer.accessibilityVisibleCharacterRange()
            expect(view.accessibilitySelectedTextRange()) == viewer.accessibilitySelectedTextRange()
            expect(view.accessibilitySelectedText()).to(beNil())
            expect(view.accessibilityString(for: range)).to(beNil())
            expect(view.accessibilityAttributedString(for: range)).to(beNil())
            expect(view.accessibilityFrame(for: range)) == viewer.accessibilityFrame(for: range)
            expect(view.accessibilityInsertionPointLineNumber())
                == viewer.accessibilityInsertionPointLineNumber()
            expect(view.accessibilityLine(for: 0)) == viewer.accessibilityLine(for: 0)
            expect(view.accessibilityRange(forLine: 0)) == viewer.accessibilityRange(forLine: 0)
            view.setAccessibilitySelectedTextRange(range)

            // 끌면 뷰어의 선택이 생기고, 누르기만 하면 사라진다.
            let page = try XCTUnwrap(view.document?.pages.first)
            let block = try XCTUnwrap(page.blocks.first { $0.attributedString?.length ?? 0 > 4 })
            let start = CGPoint(x: block.frame.minX + 1, y: block.frame.minY + 6)
            let end = CGPoint(x: block.frame.maxX - 1, y: block.frame.maxY - 2)
            try screen.mouse(.leftMouseDown, page: 0, start)
            try screen.mouse(.leftMouseDragged, page: 0, end)
            try screen.mouse(.leftMouseUp, page: 0, end)
            expect(view.selectionController.hasSelection) == true
            expect(view.validateUserInterfaceItem(NSMenuItem(
                title: "", action: #selector(view.copy(_:)), keyEquivalent: ""
            ))) == true
            view.cut(nil)
            view.paste(nil)
            try screen.press("가", code: 0)
            view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            view.setMarkedText(
                "가", selectedRange: range,
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            expect(screen.editor.isComposing) == false
            expect(screen.editor.hasUnsavedChanges) == false
            expect(screen.editor.lastError).to(beNil())
        }

        func testKeysForBreaksAndTabs() throws {
            let screen = try HwpEditorNSScreen.make(
                self, HwpDocumentEditor(newDocument: .hwp, fontResolver: .testDeterministic)
            )
            for selector in [
                #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)),
                #selector(NSResponder.insertTab(_:)),
            ] {
                screen.view.insertText("가", replacementRange: NSRange(location: NSNotFound, length: 0))
                screen.view.doCommand(by: selector)
            }
            screen.editor.selectAll()
            expect(screen.editor.copy()) == "가\n가\n가\t"
            screen.view.doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
            screen.view.doCommand(by: #selector(NSResponder.deleteForward(_:)))
            expect(screen.editor.bodyText(0)) == ""
        }

        /// 캐럿은 뷰가 포커스를 가진 동안에만 보인다.
        func testCaretFollowsTheFocus() async throws {
            let screen = try await HwpEditorNSScreen.make(self, "plain-text-minimal")
            await expect(screen.view.caretIndicator.isHidden).toEventually(beFalse())
            screen.window.makeFirstResponder(nil)
            expect(screen.view.caretIndicator.isHidden) == true
            screen.window.makeFirstResponder(screen.view)
            NotificationCenter.default.post(
                name: NSWindow.didBecomeKeyNotification, object: screen.window
            )
            expect(screen.view.caretIndicator.isHidden) == false
        }
    }
#endif
