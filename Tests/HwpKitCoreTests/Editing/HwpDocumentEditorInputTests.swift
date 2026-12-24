import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 운영체제 입력기와 화면이 편집기에 묻고 시키는 통로.
@MainActor
final class HwpDocumentEditorInputTests: XCTestCase {
    private static let missing = HwpEditorPosition(
        paragraph: HwpParagraphPath(sectionIndex: 0, paragraphIndex: 999), offset: 0
    )

    private func editor(_ text: String) async throws -> HwpDocumentEditor {
        let editor = try HwpDocumentEditor(newDocument: .hwp, fontResolver: .testDeterministic)
        editor.paste(text)
        await editor.waitForLayout()
        return editor
    }

    private func at(_ paragraph: Int, _ offset: Int) -> HwpEditorPosition {
        HwpEditorPosition(
            paragraph: HwpParagraphPath(sectionIndex: 0, paragraphIndex: paragraph), offset: offset
        )
    }

    func testTextIsCountedInParagraphs() async throws {
        let editor = try await editor("가나다\n라마바\n사")
        let first = editor.inputBounds.anchor
        expect(editor.inputBounds.focus) == at(2, 1)
        let second = at(1, 2)
        let selection = HwpEditorSelection(anchor: first, focus: second)
        expect(editor.inputText(in: selection)) == "가나다\n라마"
        expect(editor.inputDistance(from: first, to: second)) == 6
        expect(editor.inputDistance(from: second, to: first)) == -6
        expect(editor.position(from: first, inputDistance: 6)) == second
        expect(editor.position(from: second, inputDistance: 99)).to(beNil())
        expect(editor.order(of: first, relativeTo: second)) < 0
        expect(editor.order(of: second, relativeTo: second)) == 0
        expect(editor.position(from: second, moving: .characterForward)) == at(1, 3)
        expect(editor.position(from: second, moving: .documentStart)) == first
        expect(editor.selection.focus) == at(2, 1)
    }

    func testPositionsThatAreGone() async throws {
        let editor = try await editor("가나다")
        let start = editor.inputBounds.anchor
        let selection = HwpEditorSelection(anchor: start, focus: Self.missing)
        expect(editor.inputText(in: selection)) == ""
        expect(editor.inputDistance(from: start, to: Self.missing)) == 0
        expect(editor.order(of: Self.missing, relativeTo: start)) == 0
        expect(editor.position(from: Self.missing, inputDistance: 1)).to(beNil())
        expect(editor.position(from: Self.missing, moving: .characterForward)).to(beNil())
        expect(editor.inputRange(of: selection).location) == NSNotFound
        expect(editor.rects(of: selection, forPage: 0)).to(beEmpty())
        let before = editor.selection
        expect(editor.select(selection)) == false
        expect(editor.selectForInput(selection)) == false
        expect(editor.selection) == before
    }

    func testRangesAreClampedToTheParagraph() async throws {
        let editor = try await editor("가나다\n라마바")
        expect(editor.selectInput(NSRange(location: 1, length: 1))) == true
        expect(editor.copy()) == "마"
        for range in [
            NSRange(location: NSNotFound, length: 0), NSRange(location: 2, length: 2),
            NSRange(location: -1, length: 1), NSRange(location: 1, length: .max),
            NSRange(location: 1, length: -1), NSRange(location: 9, length: 0),
        ] {
            expect(editor.selectInput(range)).to(beFalse(), description: "\(range)")
        }
        expect(editor.copy()) == "마"
        expect(editor.inputText(in: NSRange(location: 1, length: .max))?.text) == "마바"
        expect(editor.inputText(in: NSRange(location: 9, length: 1))?.range)
            == NSRange(location: 3, length: 0)
        expect(editor.inputText(in: NSRange(location: NSNotFound, length: 0))).to(beNil())
        // 다른 문단까지 고르면 캐럿이 든 문단에 걸친 몫만 센다.
        editor.select(HwpEditorSelection(anchor: editor.inputBounds.anchor, focus: at(1, 2)))
        expect(editor.inputRange(of: editor.selection)) == NSRange(location: 0, length: 2)
    }

    func testLinesFollowTheScreen() async throws {
        let editor = try await editor(Array(repeating: "가나다라마바사", count: 30).joined(separator: " "))
        let lines = editor.inputLines
        expect(lines.count) > 3
        expect(lines.first?.location) == 0
        expect(zip(lines, lines.dropFirst()).allSatisfy { NSMaxRange($0) == $1.location }) == true
        let end = editor.inputBounds.focus.offset
        expect(lines.last.map(NSMaxRange)) == end
    }

    /// 조합 글자 안에서 고른 자리에 캐럿이 서고, 그대로 확정하거나 거둘 수 있다.
    func testSelectionInsideMarkedText() async throws {
        let editor = try await editor("가")
        expect(editor.setMarkedText("")) == false
        expect(editor.markedSelection).to(beNil())
        editor.setMarkedText("나\n다라", selecting: NSRange(location: 1, length: 2))
        let marked = try XCTUnwrap(editor.markedSelection)
        let start = marked.anchor
        expect(editor.isComposing) == true
        expect(editor.inputText(in: marked)) == "나 다라"
        expect(editor.selection.anchor.offset) == start.offset + 1
        expect(editor.selection.focus.offset) == start.offset + 3
        await editor.waitForLayout()
        expect(editor.markedRects(forPage: 0)).toNot(beEmpty())
        editor.setMarkedText("")
        expect(editor.isComposing) == false
        expect(editor.markedRects(forPage: 0)).to(beEmpty())
        expect(editor.text(of: start.paragraph)) == "가"
    }

    /// 끄는 동안 처음 누른 단위는 늘 선택에 남는다.
    func testDraggingKeepsTheFirstUnit() async throws {
        let editor = try await editor("하나 둘 셋\n넷 다섯")
        func point(_ paragraph: Int, _ offset: Int) throws -> CGPoint {
            let start = paragraph == 0 ? editor.inputBounds.anchor.offset : 0
            let place = try XCTUnwrap(editor.caretPlacement(at: at(paragraph, start + offset)))
            return CGPoint(x: place.rect.midX + 1, y: place.rect.midY)
        }
        try editor.beginSelection(at: point(0, 3), pageIndex: 0, unit: .word)
        expect(editor.copy()) == "둘"
        try editor.extendSelection(to: point(1, 3), pageIndex: 0)
        expect(editor.copy()) == "둘 셋\n넷 다섯"
        try editor.extendSelection(to: point(0, 0), pageIndex: 0)
        expect(editor.copy()) == "하나 둘"
        try editor.extendSelection(to: point(0, 3), pageIndex: 0)
        expect(editor.copy()) == "둘"
        try expect(editor.isSelected(point(0, 3), pageIndex: 0)) == true
        try expect(editor.isSelected(point(1, 0), pageIndex: 0)) == false
        editor.endSelection()
        expect(try editor.extendSelection(to: point(1, 3), pageIndex: 0)) == false
        try editor.beginSelection(at: point(1, 1), pageIndex: 0, isExtending: true)
        expect(editor.copy()) == "둘 셋\n넷"
        // 화면의 글자 자리로 잡은 선택도 같은 구간이 된다.
        let screenSelection = try XCTUnwrap(editor.textSelection)
        editor.moveCaret(.documentStart)
        expect(editor.select(screenSelection)) == true
        expect(editor.copy()) == "둘 셋\n넷"
    }

    func testSelectingAndDeletingByUnit() async throws {
        let editor = try await editor("하나 둘 셋")
        let start = editor.inputBounds.anchor
        let word = at(0, start.offset + 4)
        expect(editor.selectWord(at: word)) == true
        expect(editor.copy()) == "둘"
        expect(editor.selectWord(at: Self.missing)) == false
        let first = HwpEditorSelection(anchor: start, focus: at(0, start.offset + 2))
        expect(editor.text(in: first)) == "하나"
        expect(editor.text(in: HwpEditorSelection(anchor: start, focus: Self.missing))).to(beNil())
        // 고른 것이 있으면 움직임과 상관없이 고른 것만 지운다.
        expect(editor.delete(.documentStart)) == true
        expect(editor.text(of: start.paragraph)) == "하나  셋"
        expect(editor.delete(.wordBackward)) == true
        expect(editor.text(of: start.paragraph)) == " 셋"
        expect(editor.delete(.wordBackward)) == false
        expect(editor.undo()) == true
        expect(editor.text(of: start.paragraph)) == "하나  셋"
    }

    /// 쓰지 못하면 저장된 것으로 치지 않는다.
    func testFailedWriteLeavesTheDocumentUnsaved() async throws {
        let editor = try await editor("가")
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("문서.hwp")
        do {
            try await editor.save(to: missing)
            fail("없는 폴더에 저장했다")
        } catch {
            guard case HwpEditorError.cannotSave = error else {
                fail("\(error)")
                return
            }
        }
        expect(editor.hasUnsavedChanges) == true
    }

    func testErrorsKeepTheirKind() {
        struct Unknown: LocalizedError {
            var errorDescription: String? {
                "디스크가 가득 찼습니다"
            }
        }
        let readOnly = HwpEditError.readOnly(.containsViewText)
        expect(HwpEditorError(editing: readOnly)) == .readOnly(.containsDisplayText)
        expect(HwpEditorError(saving: readOnly)) == .readOnly(.containsDisplayText)
        let kept = HwpEditorError.cannotEdit("가")
        expect(HwpEditorError(editing: kept)) == kept
        expect(HwpEditorError(saving: kept)) == kept
        expect(HwpEditorError(editing: Unknown())) == .cannotEdit("디스크가 가득 찼습니다")
        expect(HwpEditorError(saving: Unknown())) == .cannotSave("디스크가 가득 찼습니다")
        // 종류를 두 번 말하지 않는다.
        for error in [
            HwpEditError.invalidPosition("까닭"), .unsupportedContent("까닭"),
            .integrityViolation("까닭"), .outputLimitExceeded("까닭"),
        ] {
            expect(error.description).to(endWith(": 까닭"))
            expect(HwpEditorError(saving: error)) == .cannotSave("까닭")
        }
        expect(HwpEditorError.cannotSave("까닭").localizedDescription)
            == "문서를 저장하지 못했습니다: 까닭"
        expect(HwpEditorError(editing: readOnly).description).to(beginWith("읽기 전용 문서입니다: "))
        expect(readOnly.description).to(beginWith("읽기 전용 문서입니다: "))
    }
}
