#if os(macOS)
    import AppKit
    import CoreHwp
    import HwpKitCore
    @testable import HwpKitNative
    import Nimble
    import XCTest

    /// 창에 올린 편집 뷰를 실제 이벤트로 움직여 본다.
    @MainActor
    final class HwpDocumentEditorNSViewTests: XCTestCase {
        /// 테스트 프로세스의 창은 키 창이 되지 못해, 캐럿 표시 조건만 대신 채운다.
        private final class KeyWindow: NSWindow {
            override var isKeyWindow: Bool {
                true
            }
        }

        private struct Screen {
            let editor: HwpDocumentEditor
            let view: HwpDocumentEditorNSView
            let window: NSWindow

            @MainActor
            func windowPoint(page: Int, _ point: CGPoint) -> NSPoint {
                let origin = view.frameForPage(at: page).origin
                return view.documentContentView.convert(
                    NSPoint(x: origin.x + point.x, y: origin.y + point.y), to: nil
                )
            }

            @MainActor
            func mouse(
                _ type: NSEvent.EventType, page: Int, _ point: CGPoint, clicks: Int = 1,
                modifiers: NSEvent.ModifierFlags = []
            ) throws {
                let location = windowPoint(page: page, point)
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: clicks, pressure: 1
                ))
                // 활성화되지 않은 테스트 프로세스에서는 창이 첫 누름을 삼키므로, 창이 고를 뷰에
                // 바로 건넨다. 거기서부터 응답자 사슬을 타고 편집 뷰에 닿는 길은 앱과 같다.
                let target = try XCTUnwrap(window.contentView?.superview?.hitTest(location))
                switch type {
                case .leftMouseDown: target.mouseDown(with: event)
                case .leftMouseDragged: target.mouseDragged(with: event)
                default: target.mouseUp(with: event)
                }
            }

            @MainActor
            func click(
                page: Int, _ point: CGPoint, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []
            ) throws {
                for click in 1 ... clicks {
                    try mouse(.leftMouseDown, page: page, point, clicks: click, modifiers: modifiers)
                    try mouse(.leftMouseUp, page: page, point, clicks: click, modifiers: modifiers)
                }
            }

            @MainActor
            func press(
                _ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []
            ) throws {
                try window.sendEvent(XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
                )))
            }

            /// 문단의 자리가 화면에 그려진 곳.
            @MainActor
            func caret(_ paragraph: Int, _ offset: Int) throws -> HwpEditorCaretPlacement {
                try XCTUnwrap(editor.caretPlacement(at: HwpEditorPosition(
                    paragraph: HwpEditorFixture.path(paragraph), offset: offset
                )))
            }
        }

        private func makeScreen(_ id: String, isHwpx: Bool = false) async throws -> Screen {
            let editor = try await HwpEditorFixture.editor(id, isHwpx: isHwpx)
            let view = HwpDocumentEditorNSView(editor: editor)
            view.pasteboard = NSPasteboard(name: .init("hwp-editor-test-\(UUID().uuidString)"))
            let window = KeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 900),
                styleMask: [.titled, .resizable], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            window.makeFirstResponder(view)
            addTeardownBlock { @MainActor in window.close() }
            return Screen(editor: editor, view: view, window: window)
        }

        private func point(in rect: CGRect) -> CGPoint {
            CGPoint(x: rect.minX + 1, y: rect.midY)
        }

        // MARK: 마우스

        func testClickPlacesCaretAndTypingRepaintsThePage() async throws {
            for isHwpx in [false, true] {
                let screen = try await makeScreen("noori", isHwpx: isHwpx)
                let target = try screen.caret(4, 8)
                screen.view.scrollToPage(at: target.pageIndex)
                try screen.click(page: target.pageIndex, point(in: target.rect))
                expect(screen.editor.selection) == HwpEditorSelection(caret: HwpEditorPosition(
                    paragraph: HwpEditorFixture.path(4), offset: 8
                ))
                expect(screen.view.caretIndicator.isHidden) == false
                let before = screen.view.caretIndicator.frame

                let layer = try XCTUnwrap(screen.view.pageLayers[target.pageIndex])
                let picture = try Self.pixels(of: layer)
                screen.view.insertText("한글", replacementRange: NSRange(location: NSNotFound, length: 0))
                await screen.editor.waitForLayout()
                expect(screen.editor.bodyText(4)).to(beginWith("□ 과학기술정보한글통신부"))
                expect(screen.view.pageLayers[target.pageIndex]) === layer
                expect(try Self.pixels(of: layer) == picture) == false
                expect(screen.view.caretIndicator.frame.minX) > before.minX
            }
        }

        func testDoubleAndTripleClickSelectWordAndParagraph() async throws {
            let screen = try await makeScreen("noori")
            let target = try screen.caret(4, 4)
            try screen.click(page: target.pageIndex, point(in: target.rect), clicks: 2)
            expect(screen.editor.copy()).to(beginWith("과학기술정보통신부"))
            expect(screen.view.selectionLayers[target.pageIndex]).toNot(beNil())
            expect(screen.view.caretIndicator.isHidden) == true
            try screen.click(page: target.pageIndex, point(in: target.rect), clicks: 3)
            expect(screen.editor.copy()) == screen.editor.bodyText(4)
        }

        func testDragAndShiftClickExtendSelection() async throws {
            let screen = try await makeScreen("noori")
            let start = try screen.caret(4, 2)
            let end = try screen.caret(5, 6)
            try screen.mouse(.leftMouseDown, page: start.pageIndex, point(in: start.rect))
            try screen.mouse(.leftMouseDragged, page: end.pageIndex, point(in: end.rect))
            try screen.mouse(.leftMouseUp, page: end.pageIndex, point(in: end.rect))
            expect(screen.editor.selection.anchor) == HwpEditorPosition(
                paragraph: HwpEditorFixture.path(4), offset: 2
            )
            expect(screen.editor.selection.focus) == HwpEditorPosition(
                paragraph: HwpEditorFixture.path(5), offset: 6
            )
            let shorter = try screen.caret(4, 5)
            try screen.click(page: shorter.pageIndex, point(in: shorter.rect), modifiers: .shift)
            expect(screen.editor.copy()) == "과학기"
        }

        // MARK: 자판

        func testKeyboardCommands() async throws {
            let screen = try await makeScreen("noori")
            screen.editor.placeCaret(4, 0)
            screen.view.doCommand(by: #selector(NSResponder.moveRight(_:)))
            screen.view.doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))
            expect(screen.editor.copy()) == " "
            screen.view.doCommand(by: #selector(NSResponder.moveToEndOfParagraph(_:)))
            screen.view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            expect(screen.editor.bodyText(5)) == ""
            screen.view.doCommand(by: #selector(NSResponder.insertTab(_:)))
            expect(screen.editor.bodyText(5)) == "\t"
            screen.view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            screen.view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            expect(screen.editor.bodyText(5)).to(beginWith("  o 한국형발사체는"))
            screen.view.doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
            expect(screen.editor.selection.focus.paragraph) == HwpEditorFixture.path(0)
        }

        func testRealKeyEventsReachTheEditor() async throws {
            let screen = try await makeScreen("plain-text-minimal")
            try screen.press("a", code: 0)
            try screen.press("b", code: 11)
            expect(screen.editor.bodyText(0)).to(beginWith("abHello"))
            try screen.press("\u{F703}", code: 124, modifiers: [.shift, .numericPad, .function])
            expect(screen.editor.copy()) == "H"
            try screen.press("b", code: 11, modifiers: .command)
            expect(screen.editor.characterFormat.isBold) == true
            try screen.press("z", code: 6, modifiers: .command)
            expect(screen.editor.characterFormat.isBold) == false
            try screen.press("\u{7F}", code: 51)
            expect(screen.editor.bodyText(0)).to(beginWith("abello"))
        }

        // MARK: 입력기

        func testComposingHangulThroughInputClient() async throws {
            let screen = try await makeScreen("noori", isHwpx: true)
            let none = NSRange(location: NSNotFound, length: 0)
            screen.editor.placeCaret(4, 2)
            for text in ["ㅎ", "하", "한"] {
                screen.view.setMarkedText(
                    text, selectedRange: NSRange(location: 1, length: 0), replacementRange: none
                )
                expect(screen.view.hasMarkedText()) == true
                expect(screen.view.markedRange()) == NSRange(location: 2, length: 1)
                expect(screen.view.selectedRange()) == NSRange(location: 3, length: 0)
            }
            await screen.editor.waitForLayout()
            let page = try screen.caret(4, 2).pageIndex
            expect(screen.editor.markedRects(forPage: page)).toNot(beEmpty())
            let area = screen.view.firstRect(
                forCharacterRange: screen.view.markedRange(), actualRange: nil
            )
            expect(area.height) > 0
            expect(screen.view.characterIndex(
                for: NSPoint(x: area.minX + 1, y: area.midY)
            )) == 2
            screen.view.insertText("한", replacementRange: none)
            expect(screen.view.hasMarkedText()) == false
            expect(screen.editor.bodyText(4)).to(beginWith("□ 한과학기술"))
            // 한자 변환처럼 이미 넣은 글자를 바꾼다.
            screen.view.insertText("韓", replacementRange: NSRange(location: 2, length: 1))
            expect(screen.editor.bodyText(4)).to(beginWith("□ 韓과학기술"))
            expect(screen.view.attributedSubstring(
                forProposedRange: NSRange(location: 0, length: 4), actualRange: nil
            )?.string) == "□ 韓과"
        }

        func testClickingAwayCommitsComposition() async throws {
            let screen = try await makeScreen("noori")
            screen.editor.placeCaret(4, 2)
            screen.view.setMarkedText(
                "하", selectedRange: NSRange(location: 1, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            let target = try screen.caret(5, 3)
            try screen.click(page: target.pageIndex, point(in: target.rect))
            expect(screen.view.hasMarkedText()) == false
            expect(screen.editor.bodyText(4)).to(beginWith("□ 하과학기술"))
            screen.window.makeFirstResponder(nil)
            expect(screen.view.caretIndicator.isHidden) == true
        }

        // MARK: 메뉴

        func testCutCopyPasteThroughPasteboard() async throws {
            let screen = try await makeScreen("plain-text-minimal")
            let copy = NSMenuItem(title: "", action: #selector(NSText.copy(_:)), keyEquivalent: "")
            let undo = NSMenuItem(title: "", action: #selector(HwpDocumentEditorNSView.undo(_:)), keyEquivalent: "")
            expect(screen.view.validateUserInterfaceItem(copy)) == false
            expect(screen.view.validateUserInterfaceItem(undo)) == false
            screen.editor.moveCaret(.wordForward, extendingSelection: true)
            expect(screen.view.validateUserInterfaceItem(copy)) == true
            screen.view.copy(nil)
            expect(screen.view.pasteboard.string(forType: .string)) == "Hello"
            expect(screen.view.pasteboard.data(forType: .rtf)).toNot(beNil())
            screen.view.cut(nil)
            expect(screen.editor.bodyText(0)) == " CoreHwp plain text fixture."
            screen.editor.moveCaret(.documentEnd)
            screen.view.paste(nil)
            expect(screen.editor.bodyText(0)) == " CoreHwp plain text fixture.Hello"
            expect(screen.view.validateUserInterfaceItem(undo)) == true
            screen.view.undo(nil)
            screen.view.undo(nil)
            expect(screen.editor.bodyText(0)) == "Hello CoreHwp plain text fixture."
            screen.view.redo(nil)
            expect(screen.editor.bodyText(0)) == " CoreHwp plain text fixture."
            screen.view.selectAll(nil)
            expect(screen.editor.selection) == screen.editor.documentSelection
        }

        // MARK: 화면

        /// 굵기만 바뀐 문서는 `==`로 같다고 나온다. 그래도 화면은 바뀌어야 한다.
        func testFormatOnlyChangeRepaints() async throws {
            let screen = try await makeScreen("plain-text-minimal")
            let layer = try XCTUnwrap(screen.view.pageLayers[0])
            screen.editor.selectAll()
            screen.editor.applyCharacterFormat(
                HwpEditorCharacterFormat(textColor: HwpEditorColor(red: 255, green: 0, blue: 0))
            )
            await screen.editor.waitForLayout()
            expect(screen.view.pageLayers[0]) === layer
            expect(try Self.redInk(of: layer)) > 20
        }

        private static func redInk(of layer: HwpPageLayer) throws -> Int {
            let bytes = try [UInt8](pixels(of: layer))
            var count = 0
            for start in stride(from: 0, to: bytes.count, by: 4) {
                let isRed = bytes[start] > 180 && bytes[start + 1] < 90 && bytes[start + 2] < 90
                count += isRed ? 1 : 0
            }
            return count
        }

        private static func pixels(of layer: HwpPageLayer) throws -> Data {
            let width = Int(layer.bounds.width), height = Int(layer.bounds.height)
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            layer.draw(in: context)
            return try Data(bytes: XCTUnwrap(context.data), count: width * height * 4)
        }

        func testTypingScrollsToCaret() async throws {
            let screen = try await makeScreen("noori")
            screen.editor.moveCaret(.documentEnd)
            let caret = try XCTUnwrap(screen.view.caretRect)
            expect(screen.view.scrollView.contentView.bounds.contains(
                CGPoint(x: caret.midX, y: caret.midY)
            )) == true
            screen.view.scrollToPage(at: 0)
            screen.view.insertText("끝", replacementRange: NSRange(location: NSNotFound, length: 0))
            await screen.editor.waitForLayout()
            let moved = try XCTUnwrap(screen.view.caretRect)
            expect(screen.view.scrollView.contentView.bounds.contains(
                CGPoint(x: moved.midX, y: moved.midY)
            )) == true
        }

        func testReadOnlyDocumentBehavesLikeViewer() async throws {
            let screen = try await makeScreen("track-changes")
            expect(screen.editor.readOnlyReason) == .containsDisplayText
            screen.view.insertText("글", replacementRange: NSRange(location: NSNotFound, length: 0))
            expect(screen.editor.hasUnsavedChanges) == false
            expect(screen.editor.lastError).to(beNil())
            expect(screen.view.caretIndicator.isHidden) == true
            screen.view.selectAll(nil)
            expect(screen.view.selectionController.hasSelection) == true
            screen.view.copy(nil)
            expect(screen.view.pasteboard.string(forType: .string)).toNot(beEmpty())
        }
    }
#endif
