import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 긴 문서의 앞쪽을 고친 뒤 곧바로 먼 쪽을 고칠 때. 화면에는 어림잡은 쪽과 옛 쪽이 섞여 있다.
@MainActor
final class HwpEditorLayoutLagTests: XCTestCase {
    private final class Watcher: HwpDocumentEditorObserver {
        var onUpdate: (() -> Void)?

        func editor(_: HwpDocumentEditor, didUpdatePages _: IndexSet) {
            onUpdate?()
        }

        func editorDidChangeSelection(_: HwpDocumentEditor) {}
        func editorDidEndComposition(_: HwpDocumentEditor) {}

        func next() async {
            await withCheckedContinuation { continuation in
                onUpdate = { [weak self] in
                    self?.onUpdate = nil
                    continuation.resume()
                }
            }
        }
    }

    private struct Screen {
        let editor: HwpDocumentEditor
        let watcher: Watcher
        /// 문서 뒤쪽의 한 쪽.
        let far: Int

        @MainActor
        func placeCaret(_ paragraph: Int, _ offset: Int = 0) {
            editor.select(HwpEditorSelection(caret: HwpEditorPosition(
                paragraph: HwpParagraphPath(sectionIndex: 0, paragraphIndex: paragraph),
                offset: offset
            )))
        }

        @MainActor
        func text(_ paragraph: Int) -> String? {
            editor.text(of: HwpParagraphPath(sectionIndex: 0, paragraphIndex: paragraph))
        }

        @MainActor
        var caretParagraph: Int {
            editor.selection.focus.paragraph.paragraph.paragraphIndex
        }

        @MainActor
        func paragraphs(onPage page: Int) -> [Int] {
            editor.document.pages[page].blocks.compactMap {
                $0.source?.paragraphKey?.paragraphIndex
            }
        }

        @MainActor
        func shows(_ text: String, onPage page: Int) -> Bool {
            editor.document.pages[page].blocks.contains {
                $0.attributedString?.string.contains(text) ?? false
            }
        }
    }

    private func makeScreen(
        paragraphs: Int = 3000, text: (Int) -> String = { "문단 \($0)번." }
    ) async throws -> Screen {
        let editor = try HwpDocumentEditor(newDocument: .hwp, fontResolver: .testDeterministic)
        editor.paste((0 ..< paragraphs).map(text).joined(separator: "\n"))
        await editor.waitForLayout()
        let watcher = Watcher()
        editor.addObserver(watcher)
        return Screen(
            editor: editor, watcher: watcher, far: editor.document.pages.count * 3 / 4
        )
    }

    /// 어림잡은 쪽을 눌러도 그 자리에 그려진 문단이 잡힌다.
    func testClicksOnAnEstimatedPageHitTheDrawnParagraph() async throws {
        let screen = try await makeScreen { $0.isMultiple(of: 2) ? "문단 \($0)번." : "" }
        let firstOfNext = try XCTUnwrap(screen.paragraphs(onPage: screen.far + 1).first)
        screen.placeCaret(100)
        screen.editor.paste("하나\n\n둘\n\n셋\n\n")
        await screen.watcher.next()
        screen.placeCaret(firstOfNext + 6)
        screen.editor.insertText("가")
        await screen.watcher.next()
        expect(screen.editor.isLayoutComplete) == false

        let blocks = screen.editor.document.pages[screen.far].blocks
        var hits = 0
        for (above, block) in zip(blocks, blocks.dropFirst()) {
            let drawn = try XCTUnwrap(above.attributedString?.string)
            guard drawn.contains("번"), let position = screen.editor.position(
                at: CGPoint(x: block.frame.midX, y: block.frame.midY), pageIndex: screen.far
            ) else { continue }
            let paragraph = position.paragraph.paragraph.paragraphIndex
            expect(drawn).to(contain(screen.text(paragraph - 1) ?? "없음"))
            hits += 1
        }
        expect(hits) > 10
        await screen.editor.waitForLayout()
    }

    /// 다음 쪽을 이어 고쳐도 방금 친 글자가 화면에서 사라지지 않는다.
    func testTypedTextStaysWhileTypingOnTheNextPage() async throws {
        let screen = try await makeScreen()
        let target = screen.paragraphs(onPage: screen.far)[20] + 1
        let next = try XCTUnwrap(screen.paragraphs(onPage: screen.far + 1).first) + 1
        screen.placeCaret(100)
        screen.editor.insertParagraphBreak()
        await screen.watcher.next()
        screen.placeCaret(target)
        screen.editor.insertText("친글자")
        await screen.watcher.next()
        expect(screen.shows("친글자", onPage: screen.far)) == true
        screen.placeCaret(next)
        screen.editor.insertText("다음쪽")
        await screen.watcher.next()
        expect(screen.editor.isLayoutComplete) == false
        if screen.editor.layout.isCurrent(page: screen.far) {
            expect(screen.shows("친글자", onPage: screen.far)) == true
        }
        await screen.editor.waitForLayout()
        expect(screen.shows("친글자", onPage: screen.far)) == true
    }

    /// 문단이 많이 늘거나 준 뒤에도, 먼 쪽을 고친 첫 화면부터 캐럿과 클릭이 듣는다.
    func testCaretIsThereFromTheFirstUpdateOfAFarEdit() async throws {
        for (removed, pasted) in [(60, 0), (0, 60)] {
            let screen = try await makeScreen()
            let editor = screen.editor
            screen.placeCaret(100)
            if removed > 0 {
                let start = editor.selection.focus
                screen.placeCaret(100 + removed)
                editor.select(HwpEditorSelection(anchor: start, focus: editor.selection.focus))
                editor.deleteBackward()
            } else {
                editor.paste(String(repeating: "새 문단\n", count: pasted))
            }
            await screen.watcher.next()
            let middle = CGPoint(x: 200, y: 400)
            expect(editor.beginSelection(at: middle, pageIndex: screen.far)) == true
            editor.insertText("가")
            var updates = 0
            var missing = 0
            screen.watcher.onUpdate = {
                updates += 1
                if !editor.isCaretPlacementCurrent
                    || editor.position(at: middle, pageIndex: screen.far) == nil
                {
                    missing += 1
                }
            }
            await editor.waitForLayout()
            expect(updates) > 1
            expect(missing) == 0
        }
    }

    /// 옛 쪽과 맞닿은 줄에서 위아래로 옮겨도 이웃 문단으로 간다.
    func testVerticalMovementIntoAnOldPage() async throws {
        for isDown in [false, true] {
            let screen = try await makeScreen()
            let paragraphs = screen.paragraphs(onPage: screen.far)
            let edge = try XCTUnwrap(isDown ? paragraphs.last : paragraphs.first) + 2
            screen.placeCaret(100)
            screen.editor.insertText("\n\n")
            await screen.watcher.next()
            screen.placeCaret(edge)
            screen.editor.insertText("가")
            await screen.watcher.next()
            expect(screen.editor.isLayoutComplete) == false
            expect(screen.editor.moveCaret(isDown ? .lineDown : .lineUp)) == true
            expect(screen.caretParagraph) == edge + (isDown ? 1 : -1)
            await screen.editor.waitForLayout()
        }
    }

    /// 어림잡은 자리는 앞쪽이 확정되면 밀릴 수 있다.
    func testEstimatedPlacementIsNotFinal() async throws {
        let screen = try await makeScreen()
        screen.placeCaret(100)
        screen.editor.paste(String(repeating: "긴 글 ", count: 1500))
        await screen.watcher.next()
        screen.placeCaret(screen.paragraphs(onPage: screen.far)[5])
        screen.editor.insertText("가")
        await screen.watcher.next()
        let early = try XCTUnwrap(screen.editor.caretPlacement)
        expect(screen.editor.isCaretPlacementCurrent) == true
        expect(screen.editor.isCaretPlacementFinal) == false
        await screen.editor.waitForLayout()
        expect(screen.editor.caretPlacement?.pageIndex) > early.pageIndex
        expect(screen.editor.isCaretPlacementFinal) == true
    }
}
