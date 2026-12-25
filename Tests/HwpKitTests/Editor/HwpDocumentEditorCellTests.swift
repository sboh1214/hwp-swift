import CoreHwp
import Foundation
import HwpKit
import HwpKitCore
import Nimble
import XCTest

/// 표 셀 안 편집이 두 포맷에서 편집 → 실행 취소 → 저장 → 다시 열기를 견디는지 본다.
@MainActor
final class HwpDocumentEditorCellTests: XCTestCase {
    /// `noori` 둘째 문단의 첫 표에서 글이 있는 첫 셀 문단.
    private func cell(of _: HwpDocumentEditor, child: Int = 0) -> HwpParagraphPath {
        HwpEditorRoundTrip.path(0, 1).appending(controlIndex: 0, childIndex: child)
    }

    private func placeCaret(
        in editor: HwpDocumentEditor, child: Int = 0, offset: Int
    ) {
        let position = HwpEditorPosition(paragraph: cell(of: editor, child: child), offset: offset)
        expect(editor.select(HwpEditorSelection(caret: position))) == true
    }

    func testTypingAndDeletingInCell() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            self.placeCaret(in: editor, offset: 2)
            editor.insertText("한글")
            editor.placeCaret(1, 0)
            self.placeCaret(in: editor, offset: 1)
            editor.deleteBackward()
        }, verify: { editor in
            expect(editor.text(of: self.cell(of: editor))) == "도한글일시"
            expect(editor.bodyText(1)).to(beginWith("도한글일시\t2018. 9. 4."))
        })
    }

    func testSplittingAndMergingInCell() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            self.placeCaret(in: editor, offset: 2)
            editor.insertParagraphBreak()
            editor.insertParagraphBreak()
            editor.deleteBackward()
        }, verify: { editor in
            expect(editor.text(of: self.cell(of: editor))) == "보도"
            expect(editor.text(of: self.cell(of: editor, child: 1))) == "일시"
            expect(editor.text(of: self.cell(of: editor, child: 2))).to(beginWith("2018. 9. 4."))
        })
    }

    func testComposingAndFormattingInCell() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            self.placeCaret(in: editor, offset: 0)
            for state in ["ㄱ", "가", "각"] {
                editor.setMarkedText(state)
            }
            editor.commitMarkedText()
            let path = self.cell(of: editor)
            editor.select(HwpEditorSelection(
                anchor: HwpEditorPosition(paragraph: path, offset: 0),
                focus: HwpEditorPosition(paragraph: path, offset: 1)
            ))
            editor.toggleStrikethrough()
            editor.setAlignment(.right)
        }, verify: { editor in
            let path = self.cell(of: editor)
            expect(editor.text(of: path)) == "각보도일시"
            editor.select(HwpEditorSelection(
                anchor: HwpEditorPosition(paragraph: path, offset: 0),
                focus: HwpEditorPosition(paragraph: path, offset: 1)
            ))
            expect(editor.characterFormat.isStruckThrough) == true
            expect(editor.alignment) == .right
        })
    }

    func testPastingSeveralParagraphsIntoCell() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            self.placeCaret(in: editor, offset: 4)
            editor.paste("하나\n둘\n셋")
        }, verify: { editor in
            expect(editor.text(of: self.cell(of: editor))) == "보도일시하나"
            expect(editor.text(of: self.cell(of: editor, child: 1))) == "둘"
            expect(editor.text(of: self.cell(of: editor, child: 2))) == "셋"
        })
    }

    /// 셀 하나를 지운 뒤에도 셀에는 문단이 하나 남는다.
    func testEmptyingCellKeepsOneParagraph() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            let path = self.cell(of: editor)
            editor.select(HwpEditorSelection(
                anchor: HwpEditorPosition(paragraph: path, offset: 0),
                focus: HwpEditorPosition(paragraph: path, offset: 4)
            ))
            editor.deleteForward()
            editor.deleteBackward()
        }, verify: { editor in
            expect(editor.text(of: self.cell(of: editor))) == ""
            expect(editor.text(of: self.cell(of: editor, child: 1))).to(beginWith("2018. 9. 4."))
        })
    }

    /// 표를 걸친 선택은 표째 지운다.
    func testDeletingAcrossTable() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            editor.selectRange((1, 0), (4, 2))
            editor.deleteBackward()
        }, verify: { editor in
            expect(editor.bodyText(1)).to(beginWith("과학기술정보통신부"))
            expect(editor.text(of: self.cell(of: editor))).to(beNil())
        })
    }
}
