#if os(iOS)
    import CoreHwp
    import HwpKitCore
    @testable import HwpKitNative
    import Nimble
    import UIKit
    import XCTest

    /// 창에 올린 편집 뷰를 자판이 부르는 순서대로 움직여 본다.
    @MainActor
    final class HwpDocumentEditorUIViewTests: XCTestCase {
        private struct Screen {
            let editor: HwpDocumentEditor
            let view: HwpDocumentEditorUIView
            let window: UIWindow

            @MainActor
            func caret(_ paragraph: Int, _ offset: Int) throws -> HwpEditorCaretPlacement {
                try XCTUnwrap(editor.caretPlacement(at: HwpEditorPosition(
                    paragraph: HwpEditorFixture.path(paragraph), offset: offset
                )))
            }

            @MainActor
            func tap(_ placement: HwpEditorCaretPlacement) {
                let rect = view.contentRect(of: placement)
                view.handleTap(FixedTap(CGPoint(x: rect.minX + 1, y: rect.midY)))
            }
        }

        /// 정해 둔 자리를 누른 것으로 알리는 인식기.
        private final class FixedTap: UITapGestureRecognizer {
            private let point: CGPoint

            init(_ point: CGPoint) {
                self.point = point
                super.init(target: nil, action: nil)
            }

            override func location(in _: UIView?) -> CGPoint {
                point
            }
        }

        /// 자판이 받은 알림을 세는 대리자.
        private final class InputDelegate: NSObject, UITextInputDelegate {
            var selectionChanges = 0
            var textChanges = 0

            func selectionWillChange(_: (any UITextInput)?) {}
            func selectionDidChange(_: (any UITextInput)?) {
                selectionChanges += 1
            }

            func textWillChange(_: (any UITextInput)?) {}
            func textDidChange(_: (any UITextInput)?) {
                textChanges += 1
            }

            #if compiler(>=6.1)
                @available(iOS 18.4, *)
                func conversationContext(
                    _: UIConversationContext?, didChange _: (any UITextInput)?
                ) {}
            #endif
        }

        private func makeScreen(_ id: String, isHwpx: Bool = false) async throws -> Screen {
            let editor = try await HwpEditorFixture.editor(id, isHwpx: isHwpx)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
            let view = HwpDocumentEditorUIView(editor: editor)
            view.pasteboard = UIPasteboard.withUniqueName()
            view.frame = window.bounds
            window.addSubview(view)
            window.makeKeyAndVisible()
            view.layoutIfNeeded()
            addTeardownBlock { @MainActor in
                window.isHidden = true
                view.removeFromSuperview()
            }
            return Screen(editor: editor, view: view, window: window)
        }

        // MARK: 누르기

        func testTapPlacesCaretAndTypingRepaintsThePage() async throws {
            for isHwpx in [false, true] {
                let screen = try await makeScreen("noori", isHwpx: isHwpx)
                let target = try screen.caret(4, 8)
                screen.tap(target)
                expect(screen.view.isFirstResponder) == true
                expect(screen.editor.selection) == HwpEditorSelection(caret: HwpEditorPosition(
                    paragraph: HwpEditorFixture.path(4), offset: 8
                ))
                expect(screen.view.caretView.isHidden) == false
                let before = screen.view.caretView.frame
                let layer = try XCTUnwrap(screen.view.pageLayers[target.pageIndex])
                screen.view.insertText("한글")
                await screen.editor.waitForLayout()
                expect(screen.editor.bodyText(4)).to(beginWith("□ 과학기술정보한글통신부"))
                expect(screen.view.pageLayers[target.pageIndex]) === layer
                expect(screen.view.caretView.frame.minX) > before.minX
            }
        }

        func testRepeatedTapsSelectWordThenParagraph() async throws {
            let screen = try await makeScreen("noori")
            let target = try screen.caret(4, 4)
            screen.tap(target)
            screen.tap(target)
            expect(screen.editor.copy()).to(beginWith("과학기술정보통신부"))
            // 선택 핸들과 편집 메뉴는 화면의 선택을 본다.
            expect(screen.view.selectionController.hasSelection) == true
            expect(screen.view.selectionInteraction.startHandle?.alpha) == 1
            expect(screen.view.caretView.isHidden) == true
            screen.tap(target)
            expect(screen.editor.copy()) == screen.editor.bodyText(4)
        }

        /// 길게 누르기와 핸들은 화면의 선택을 바꾼다. 편집기가 그것을 따라간다.
        func testScreenSelectionDrivesEditor() async throws {
            let screen = try await makeScreen("noori")
            let start = try screen.caret(4, 2), end = try screen.caret(5, 6)
            let first = screen.view.contentRect(of: start), last = screen.view.contentRect(of: end)
            let controller = screen.view.selectionController
            controller.selectWord(at: try XCTUnwrap(screen.view.selectionPosition(
                at: CGPoint(x: first.minX + 1, y: first.midY)
            )))
            expect(screen.editor.copy()).to(beginWith("과학기술정보통신부"))
            controller.extend(to: try XCTUnwrap(screen.view.selectionPosition(
                at: CGPoint(x: last.minX, y: last.midY)
            )))
            expect(screen.editor.selection.focus) == HwpEditorPosition(
                paragraph: HwpEditorFixture.path(5), offset: 6
            )
            screen.view.deleteBackward()
            expect(controller.hasSelection) == false
            expect(screen.editor.bodyText(4)).to(beginWith("□ "))
        }

        // MARK: 자판

        func testTypingDeletingAndSplitting() async throws {
            let screen = try await makeScreen("plain-text-minimal", isHwpx: true)
            screen.view.becomeFirstResponder()
            screen.view.insertText("가")
            screen.view.insertText("\n")
            screen.view.insertText("나")
            screen.view.deleteBackward()
            expect(screen.editor.bodyText(0)) == "가"
            expect(screen.editor.bodyText(1)) == "Hello CoreHwp plain text fixture."
            screen.view.deleteBackward()
            expect(screen.editor.bodyText(0)) == "가Hello CoreHwp plain text fixture."
        }

        /// 한글 자판은 앞 글자를 지우고 새 글자를 넣으며 조합한다. 자판이 부른 변화를 되알리면
        /// 조합이 끊기므로 알리지 않고, 다른 데서 바뀐 것만 알린다.
        func testComposingHangulKeepsKeyboardQuiet() async throws {
            let screen = try await makeScreen("plain-text-minimal")
            screen.editor.toggleBold()
            let delegate = InputDelegate()
            screen.view.inputDelegate = delegate
            screen.view.insertText("ㅎ")
            for text in ["하", "한"] {
                screen.view.deleteBackward()
                screen.view.insertText(text)
            }
            expect(screen.editor.bodyText(0)).to(beginWith("한Hello"))
            expect(screen.editor.characterFormat.isBold) == true
            expect(delegate.textChanges) == 0
            expect(delegate.selectionChanges) == 0
            screen.editor.undo()
            expect(screen.editor.bodyText(0)) == "Hello CoreHwp plain text fixture."
            expect(screen.editor.canUndo) == false
            expect(delegate.textChanges) == 1
        }

        /// 실제 한글 자판이 부르는 차례다 (iOS 27 시뮬레이터에서 기록). 앞 글자까지 골라 지우고
        /// 하나씩 다시 넣는다. 모양과 실행 취소는 글자 하나를 친 것과 같아야 한다.
        func testKeyboardRewritingThePreviousWordKeepsFormats() async throws {
            let screen = try await makeScreen("plain-text-minimal")
            let view = screen.view
            let editor = screen.editor
            editor.moveCaret(.documentEnd)
            editor.toggleItalic()
            view.insertText("0")
            editor.toggleItalic()
            editor.toggleBold()
            view.insertText("ㄱ")
            for text in ["가", "간"] {
                let caret = try XCTUnwrap(view.selectedTextRange).end
                let start = try XCTUnwrap(view.position(from: caret, offset: -2))
                view.selectedTextRange = view.textRange(from: start, to: caret)
                view.deleteBackward()
                view.insertText("0")
                view.insertText(text)
            }
            let sample = "Hello CoreHwp plain text fixture."
            expect(editor.bodyText(0)) == sample + "0간"
            let end = 16 + sample.utf16.count
            editor.selectRange((0, end), (0, end + 1))
            expect(editor.characterFormat.isItalic) == true
            expect(editor.characterFormat.isBold) == false
            editor.selectRange((0, end + 1), (0, end + 2))
            expect(editor.characterFormat.isItalic) == false
            expect(editor.characterFormat.isBold) == true
            editor.undo()
            expect(editor.bodyText(0)) == sample
            expect(editor.canUndo) == false
        }

        func testMarkedText() async throws {
            let screen = try await makeScreen("noori", isHwpx: true)
            screen.editor.placeCaret(4, 2)
            screen.view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0))
            screen.view.setMarkedText("かん", selectedRange: NSRange(location: 2, length: 0))
            let marked = try XCTUnwrap(screen.view.markedTextRange)
            expect(screen.view.text(in: marked)) == "かん"
            screen.view.insertText("漢")
            expect(screen.view.markedTextRange).to(beNil())
            expect(screen.editor.bodyText(4)).to(beginWith("□ 漢과학기술"))
        }

        func testTextPositions() async throws {
            let screen = try await makeScreen("noori")
            screen.editor.placeCaret(4, 2)
            let view = screen.view
            let caret = try XCTUnwrap(view.selectedTextRange)
            expect(caret.isEmpty) == true
            let end = try XCTUnwrap(view.position(from: caret.start, offset: 4))
            expect(view.offset(from: caret.start, to: end)) == 4
            expect(view.compare(caret.start, to: end)) == .orderedAscending
            let range = try XCTUnwrap(view.textRange(from: end, to: caret.start))
            expect(view.text(in: range)) == "과학기술"
            expect(view.selectionRects(for: range)).toNot(beEmpty())
            expect(view.caretRect(for: end).minX) > view.caretRect(for: caret.start).minX
            expect(view.compare(view.beginningOfDocument, to: view.endOfDocument))
                == .orderedAscending
            view.replace(range, withText: "말")
            expect(screen.editor.bodyText(4)).to(beginWith("□ 말정보통신부"))
            let left = try XCTUnwrap(view.position(from: end, in: .left, offset: 2))
            expect(view.offset(from: left, to: end)) == 2
            let rect = view.caretRect(for: caret.start)
            let closest = try XCTUnwrap(view.closestPosition(
                to: CGPoint(x: rect.minX, y: rect.midY)
            ))
            expect(view.compare(closest, to: caret.start)) == .orderedSame
        }

        func testHardwareKeyCommands() async throws {
            let screen = try await makeScreen("noori")
            screen.editor.placeCaret(4, 0)
            let commands = try XCTUnwrap(screen.view.keyCommands)
            let extend = try XCTUnwrap(commands.first {
                $0.input == UIKeyCommand.inputRightArrow && $0.modifierFlags == [.alternate, .shift]
            })
            screen.view.arrowPressed(extend)
            expect(screen.editor.copy()).toNot(beEmpty())
            let down = try XCTUnwrap(commands.first {
                $0.input == UIKeyCommand.inputDownArrow && $0.modifierFlags == .command
            })
            screen.view.arrowPressed(down)
            expect(screen.editor.selection.focus) == screen.editor.documentSelection.focus
        }

        func testParagraphArrowsCrossParagraphs() async throws {
            let screen = try await makeScreen("noori")
            let commands = try XCTUnwrap(screen.view.keyCommands)
            for (input, order) in [
                (UIKeyCommand.inputUpArrow, [5, 4, 3]), (UIKeyCommand.inputDownArrow, [5, 6, 7]),
            ] {
                let command = try XCTUnwrap(commands.first {
                    $0.input == input && $0.modifierFlags == [.alternate, .shift]
                })
                screen.editor.placeCaret(5, 6)
                for paragraph in order {
                    screen.view.arrowPressed(command)
                    expect(screen.editor.selection.focus.paragraph)
                        == HwpEditorFixture.path(paragraph)
                }
                expect(screen.editor.selection.anchor.offset) == 6
            }
        }

        // MARK: 시스템의 실행 취소

        /// 세 손가락 쓸기와 흔들기는 응답자의 `undoManager`를 부른다.
        func testSystemUndoReachesTheEditor() async throws {
            let screen = try await makeScreen("plain-text-minimal")
            let undo = #selector(HwpDocumentEditorUIView.undo(_:))
            let manager = try XCTUnwrap(screen.view.undoManager)
            expect(manager.canUndo) == false
            expect(screen.view.canPerformAction(undo, withSender: nil)) == false
            screen.view.insertText("가")
            expect(manager.canUndo) == true
            expect(screen.view.canPerformAction(undo, withSender: nil)) == true
            manager.undo()
            expect(screen.editor.bodyText(0)) == "Hello CoreHwp plain text fixture."
            expect(manager.canRedo) == true
            manager.redo()
            expect(screen.editor.bodyText(0)).to(beginWith("가Hello"))
        }

        // MARK: 메뉴

        func testCuttingAPictureKeepsTheClipboard() async throws {
            let screen = try await makeScreen("inline-object-baseline")
            screen.view.pasteboard.string = "이전 글"
            expect(screen.editor.selectFirstObject()) == true
            expect(screen.view.canPerformAction(#selector(UIView.cut(_:)), withSender: nil))
                == false
            screen.view.copy(nil)
            screen.view.cut(nil)
            expect(screen.view.pasteboard.string) == "이전 글"
            expect(screen.editor.hasUnsavedChanges) == false
        }

        func testCutCopyPaste() async throws {
            let screen = try await makeScreen("plain-text-minimal")
            let view = screen.view
            expect(view.canPerformAction(#selector(UIView.copy(_:)), withSender: nil)) == false
            screen.editor.moveCaret(.wordForward, extendingSelection: true)
            expect(view.canPerformAction(#selector(UIView.cut(_:)), withSender: nil)) == true
            view.cut(nil)
            expect(screen.editor.bodyText(0)) == " CoreHwp plain text fixture."
            screen.editor.moveCaret(.documentEnd)
            expect(view.canPerformAction(#selector(UIView.paste(_:)), withSender: nil)) == true
            view.paste(nil)
            expect(screen.editor.bodyText(0)) == " CoreHwp plain text fixture.Hello"
            view.select(nil)
            expect(screen.editor.copy()) == "Hello"
            view.toggleBoldface(nil)
            expect(screen.editor.characterFormat.isBold) == true
        }

        // MARK: 읽기 전용

        func testReadOnlyDocumentShowsNoKeyboard() async throws {
            let screen = try await makeScreen("track-changes")
            screen.view.becomeFirstResponder()
            expect(screen.view.inputView).toNot(beNil())
            screen.view.insertText("글")
            screen.view.deleteBackward()
            expect(screen.editor.hasUnsavedChanges) == false
            expect(screen.editor.lastError).to(beNil())
            expect(screen.view.caretView.isHidden) == true
            screen.view.selectAll(nil)
            expect(screen.view.selectionController.hasSelection) == true
            expect(screen.view.canPerformAction(#selector(UIView.copy(_:)), withSender: nil)) == true
            expect(screen.view.canPerformAction(#selector(UIView.paste(_:)), withSender: nil))
                == false
            expect(screen.view.canPerformAction(
                #selector(HwpDocumentEditorUIView.undo(_:)), withSender: nil
            )) == false
            expect(screen.view.undoManager).toNot(beAKindOf(HwpEditorUndoManager.self))
        }
    }
#endif
