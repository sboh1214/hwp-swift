import CoreHwp
import Foundation
import HwpKit
import HwpKitCore
import Nimble
import Observation
import XCTest

/// 고른 모양이 다음에 칠 글자까지 이어지는가, 바꾼 것이 없는 명령이 편집으로 남지 않는가.
/// 두 포맷에서 **공개 API만** 쓴다.
@MainActor
final class HwpDocumentEditorTypingFormatTests: XCTestCase {
    /// 문단의 글자를 하나씩 골라 굵은 것 뒤에 별표를 붙인다.
    private func marked(_ editor: HwpDocumentEditor, _ paragraph: Int, from start: Int) -> String {
        let selection = editor.selection
        defer { editor.select(selection) }
        var result = ""
        for (offset, character) in (editor.bodyText(paragraph) ?? "").enumerated() {
            editor.selectRange((paragraph, start + offset), (paragraph, start + offset + 1))
            result += String(character) + (editor.characterFormat.isBold == true ? "*" : "")
        }
        return result
    }

    private func forEachFormat(
        _ body: (HwpDocumentEditor) async throws -> Void
    ) async throws {
        for format in HwpEditorFileFormat.allCases {
            try await body(HwpDocumentEditor(newDocument: format))
        }
    }

    func testFormatChosenAfterDeletingCoversAllTypedText() async throws {
        try await forEachFormat { editor in
            editor.insertText("앞\n말 단어")
            editor.selectRange((1, 2), (1, 4))
            editor.deleteBackward()
            editor.toggleBold()
            for character in "도움말" {
                editor.insertText(String(character))
                expect(editor.characterFormat.isBold) == true
            }
            expect(self.marked(editor, 1, from: 0)) == "말 도*움*말*"
        }
    }

    func testComposedTextFollowsTheDeletedText() async throws {
        try await forEachFormat { editor in
            editor.insertText("본문")
            editor.insertParagraphBreak()
            editor.applyCharacterFormat(.init(isBold: true, fontSize: 20))
            editor.insertText("가")
            editor.deleteBackward()
            // 거둔 조합은 지운 글자의 모양을 잊게 하지 않는다.
            editor.setMarkedText("ㄷ")
            editor.setMarkedText("")
            for state in ["ㄴ", "나"] {
                editor.setMarkedText(state)
            }
            editor.insertText("나")
            expect(editor.characterFormat.fontSize) == 20
            expect(self.marked(editor, 1, from: 0)) == "나*"
        }
    }

    func testCancelledCompositionKeepsTheChosenFormat() async throws {
        try await forEachFormat { editor in
            editor.insertText("앞\n가")
            editor.toggleBold()
            editor.setMarkedText("ㄷ")
            editor.setMarkedText("")
            expect(editor.characterFormat.isBold) == true
            editor.setMarkedText("라")
            editor.commitMarkedText()
            expect(self.marked(editor, 1, from: 0)) == "가라*"
        }
    }

    func testChosenFormatCrossesAParagraphBreak() async throws {
        try await forEachFormat { editor in
            editor.insertText("가")
            editor.toggleBold()
            editor.insertParagraphBreak()
            expect(editor.characterFormat.isBold) == true
            editor.insertText("나")
            expect(self.marked(editor, 1, from: 0)) == "나*"
            editor.undo()
            editor.undo()
            expect(editor.bodyText(1)).to(beNil())
        }
    }

    /// 확정은 글도 선택도 바꾸지 않지만, 조합 구간을 보던 화면은 알아야 한다.
    func testCommittingUpdatesObserversOfTheMarkedText() async throws {
        try await forEachFormat { editor in
            editor.setMarkedText("가")
            let notified = expectation(description: "조합 구간의 변화를 알린다")
            withObservationTracking {
                _ = editor.markedSelection
            } onChange: {
                notified.fulfill()
            }
            editor.commitMarkedText()
            await fulfillment(of: [notified], timeout: 1)
        }
    }

    /// 한글이 "취소선만"을 가운데 밑줄로 적은 글자도 켜고 끌 수 있다.
    func testLinesOfAStruckTextToggleIndependently() async throws {
        try await HwpEditorRoundTrip.check("compat-decorations") { editor in
            editor.selectRange((7, 0), (7, 2))
            expect(editor.characterFormat.isStruckThrough) == true
            expect(editor.characterFormat.isUnderlined) == false
            editor.toggleUnderline()
            expect(editor.characterFormat.isStruckThrough) == true
            expect(editor.characterFormat.isUnderlined) == true
            editor.toggleStrikethrough()
        } verify: { editor in
            editor.selectRange((7, 0), (7, 2))
            expect(editor.characterFormat.isStruckThrough) == false
            expect(editor.characterFormat.isUnderlined) == true
        }
    }

    /// Shift+↓로 고른 문단은 다음 문단의 처음에서 끝난다.
    func testTogglingAWholeParagraphTurnsOffAgain() async throws {
        for document in HwpEditorTestDocument.pair("noori") {
            let editor = try await HwpDocumentLoader().loadEditor(from: document.url)
            editor.selectRange((5, 0), (6, 0))
            for isOn in [true, false, true] {
                editor.toggleUnderline()
                expect(editor.characterFormat.isUnderlined) == isOn
            }
        }
    }

    // MARK: 바꾼 것이 없는 명령

    func testCommandsThatChangeNothingAreNotEdits() async throws {
        for document in HwpEditorTestDocument.pair("noori") {
            let editor = try await HwpDocumentLoader().loadEditor(from: document.url)
            let original = try await editor.fileForSaving()
            editor.placeCaret(4, 3)
            editor.insertText("글")
            editor.undo()
            editor.selectRange((4, 3), (4, 4))
            let format = editor.characterFormat
            let alignment = try XCTUnwrap(editor.alignment)
            expect(format.fontSize).toNot(beNil())
            expect(format.textColor).toNot(beNil())
            expect(editor.setAlignment(alignment)) == false
            expect(editor.applyCharacterFormat(.init())) == false
            expect(editor.applyCharacterFormat(.init(fontSize: format.fontSize))) == false
            expect(editor.applyCharacterFormat(.init(textColor: format.textColor))) == false
            editor.placeCaret(4, 3)
            expect(editor.insertText("\u{FEFF}")) == false
            expect(editor.paste("\u{1}")) == false
            expect(editor.setMarkedText("\u{FEFF}")) == false
            expect(editor.markedSelection).to(beNil())
            expect(editor.lastError).to(beNil())
            expect(editor.canUndo) == false
            expect(editor.canRedo) == true
            expect(editor.hasUnsavedChanges) == false
            let saved = try await editor.fileForSaving()
            expect(saved.data == original.data) == true
        }
    }

    /// 호스트의 입력란에서 온 크기는 무엇이든 받아 낸다.
    func testOutOfRangeFontSizes() async throws {
        try await forEachFormat { editor in
            let size = editor.characterFormat.fontSize
            editor.applyCharacterFormat(.init(fontSize: .nan))
            expect(editor.characterFormat.fontSize) == size
            for (given, used) in [(99999.0, 4096.0), (.infinity, 4096), (-5, 1)] {
                editor.applyCharacterFormat(.init(fontSize: given))
                expect(editor.characterFormat.fontSize) == used
            }
            editor.insertText("글")
            expect(editor.characterFormat.fontSize) == 1
            editor.selectAll()
            expect(editor.applyCharacterFormat(.init(fontSize: .nan))) == false
            expect(editor.characterFormat.fontSize) == 1
        }
    }

    /// 글이 없는 개체는 클립보드로 옮길 수 없으므로 잘라내기가 지우지 않는다.
    func testCuttingAnObjectWithoutTextKeepsIt() async throws {
        for document in HwpEditorTestDocument.pair("inline-object-baseline") {
            let editor = try await HwpDocumentLoader().loadEditor(from: document.url)
            // 개체 바로 앞에서 지우면 먼저 개체를 고른다.
            var isSelected = false
            editor.moveCaret(.documentStart)
            for _ in 0 ..< 500 where !isSelected {
                isSelected = !editor.deleteForward() && !editor.selection.isCaret
                if !isSelected {
                    editor.undo()
                    editor.moveCaret(.characterForward)
                }
            }
            expect(isSelected) == true
            expect(editor.copy()).to(beNil())
            expect(editor.cut()).to(beNil())
            expect(editor.hasUnsavedChanges) == false
            expect(editor.deleteForward()) == true
        }
    }

    func testMovementReportsWhetherTheCaretMoved() async throws {
        try await forEachFormat { editor in
            editor.insertText("첫째\n둘째")
            await editor.waitForLayout()
            editor.moveCaret(.documentEnd)
            for movement in [HwpEditorMovement.lineDown, .characterForward, .paragraphEnd] {
                expect(editor.moveCaret(movement)) == false
            }
            expect(editor.moveCaret(.lineUp)) == true
            editor.moveCaret(.documentStart)
            for movement in [HwpEditorMovement.lineUp, .characterBackward, .lineStart] {
                expect(editor.moveCaret(movement)) == false
            }
            // 고른 것을 푸는 것도 움직인 것이다.
            editor.selectAll()
            expect(editor.moveCaret(.documentEnd)) == true
        }
    }
}
