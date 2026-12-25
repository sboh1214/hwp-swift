import CoreHwp
import Foundation
import HwpKit
import HwpKitCore
import Nimble
import XCTest

/// 편집 항목마다 본문과 셀 양쪽에서 편집 → 실행 취소 → 저장 → 다시 열기를 견디는지 본다.
/// `RoundTrip`·`Cell` 스위트가 한쪽에서만 보던 항목을 채운다.
@MainActor
final class HwpDocumentEditorMatrixTests: XCTestCase {
    /// `noori` 넷째 문단의 표 — 셀 하나에 문단 넷이 있다.
    private func cell(_ child: Int) -> HwpParagraphPath {
        HwpEditorRoundTrip.path(0, 3).appending(controlIndex: 0, childIndex: child)
    }

    private func select(
        _ editor: HwpDocumentEditor, _ start: (Int, Int), _ end: (Int, Int)
    ) {
        let selection = HwpEditorSelection(
            anchor: HwpEditorPosition(paragraph: cell(start.0), offset: start.1),
            focus: HwpEditorPosition(paragraph: cell(end.0), offset: end.1)
        )
        expect(editor.select(selection)) == true
    }

    private func placeCaret(_ editor: HwpDocumentEditor, _ child: Int, _ offset: Int) {
        select(editor, (child, offset), (child, offset))
    }

    private func cellTexts(_ editor: HwpDocumentEditor) -> [String] {
        (0 ..< 8).compactMap { editor.text(of: cell($0)) }
    }

    private let original = [
        "우리가 독자 개발하여 최초 발사하는 한국형발사체,",
        "국민이 정한 그 이름은 ｢누리｣",
        "“세상”의 옛말로, 우주까지 확장된 새로운 세상을 연다는 의미 -",
        "명칭공모전에 1만건 이상 응모, 뜨거운 관심 보여 -",
    ]

    // MARK: 셀 — 문단

    func testMergingParagraphsInCell() async throws {
        for isForward in [false, true] {
            try await HwpEditorRoundTrip.check("noori", edit: { editor in
                expect(self.cellTexts(editor)) == self.original
                if isForward {
                    self.placeCaret(editor, 0, self.original[0].utf16.count)
                    expect(editor.deleteForward()) == true
                } else {
                    self.placeCaret(editor, 1, 0)
                    expect(editor.deleteBackward()) == true
                }
            }, verify: { editor in
                expect(self.cellTexts(editor)) == [
                    self.original[0] + self.original[1], self.original[2], self.original[3],
                ]
            })
        }
    }

    func testDeletingAcrossParagraphsInCell() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            self.select(editor, (0, 3), (2, 4))
            expect(editor.deleteBackward()) == true
        }, verify: { editor in
            expect(self.cellTexts(editor)) == [
                "우리가의 옛말로, 우주까지 확장된 새로운 세상을 연다는 의미 -", self.original[3],
            ]
        })
    }

    func testReplacingAcrossParagraphsInCell() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            // 거꾸로 고른 구간도 같다.
            self.select(editor, (3, 6), (1, 3))
            expect(editor.insertText("새 글\n둘째")) == true
        }, verify: { editor in
            expect(self.cellTexts(editor)) == [
                self.original[0], "국민이새 글", "둘째 1만건 이상 응모, 뜨거운 관심 보여 -",
            ]
        })
    }

    func testComposingOverSelectionInCell() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            self.select(editor, (0, 3), (1, 3))
            for state in ["ㅎ", "하", "한"] {
                expect(editor.setMarkedText(state)) == true
            }
            editor.insertText("한")
        }, verify: { editor in
            expect(self.cellTexts(editor)) == [
                "우리가한 정한 그 이름은 ｢누리｣", self.original[2], self.original[3],
            ]
        })
    }

    // MARK: 셀 — 복사와 캐럿

    func testCopyCutPasteInCell() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            self.select(editor, (0, 0), (1, 4))
            let text = self.original[0] + "\n국민이 "
            expect(editor.copy()) == text
            expect(editor.cut()) == text
            self.placeCaret(editor, 2, self.original[3].utf16.count)
            expect(editor.paste("\n" + text)) == true
        }, verify: { editor in
            expect(self.cellTexts(editor)) == [
                "정한 그 이름은 ｢누리｣", self.original[2], self.original[3], self.original[0],
                "국민이 ",
            ]
        })
    }

    func testTypingWhereTheCaretWasMovedInCell() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            self.placeCaret(editor, 0, 0)
            editor.moveCaret(.paragraphEnd)
            editor.moveCaret(.characterForward)
            expect(editor.selection.focus.paragraph) == self.cell(1)
            editor.insertText("가")
            editor.moveCaret(.wordForward)
            editor.moveCaret(.wordBackward, extendingSelection: true)
            expect(editor.selection.isCaret) == false
            editor.insertText("나")
            // 셀 처음과 끝에서도 셀 하나를 모두 고른다.
            editor.selectAll()
            expect(editor.copy()?.split(separator: "\n").count) == 4
            editor.moveCaret(.characterForward)
            editor.insertText("끝")
        }, verify: { editor in
            expect(self.cellTexts(editor)) == [
                self.original[0], "나 정한 그 이름은 ｢누리｣", self.original[2],
                self.original[3] + "끝",
            ]
        })
    }

    // MARK: 셀 — 모양

    func testCharacterFormatsInCell() async throws {
        let formats: [HwpEditorCharacterFormat] = [
            .init(isBold: true), .init(isItalic: true), .init(isUnderlined: true),
            .init(isStruckThrough: true), .init(fontSize: 21),
            .init(textColor: HwpEditorColor(red: 200, green: 30, blue: 40)),
        ]
        for format in formats {
            try await HwpEditorRoundTrip.check("noori", edit: { editor in
                self.select(editor, (0, 2), (1, 3))
                expect(editor.applyCharacterFormat(format)) == true
            }, verify: { editor in
                expect(self.cellTexts(editor)) == self.original
                self.select(editor, (0, 2), (1, 3))
                self.expectFormat(format, in: editor)
                // 고른 구간 바깥은 그대로다.
                for (start, end) in [((0, 0), (0, 2)), ((1, 3), (1, 10))] {
                    self.select(editor, start, end)
                    self.expectFormat(.init(), in: editor)
                }
            })
        }
    }

    private func expectFormat(_ format: HwpEditorCharacterFormat, in editor: HwpDocumentEditor) {
        let actual = editor.characterFormat
        expect(actual.isBold) == format.isBold ?? false
        expect(actual.isItalic) == format.isItalic ?? false
        expect(actual.isUnderlined) == format.isUnderlined ?? false
        expect(actual.isStruckThrough) == format.isStruckThrough ?? false
        expect(actual.fontSize) == format.fontSize ?? 18
        expect(actual.textColor) == format.textColor ?? HwpEditorColor(red: 0, green: 0, blue: 0)
    }

    func testParagraphAlignmentsInCell() async throws {
        for alignment in HwpEditorAlignment.allCases where alignment != .center {
            try await HwpEditorRoundTrip.check("noori", edit: { editor in
                self.select(editor, (1, 2), (2, 1))
                expect(editor.alignment) == .center
                expect(editor.setAlignment(alignment)) == true
            }, verify: { editor in
                let expected: [HwpEditorAlignment] = [.center, alignment, alignment, .center]
                for (child, value) in expected.enumerated() {
                    self.placeCaret(editor, child, 0)
                    expect(editor.alignment) == value
                }
            })
        }
    }

    /// 표를 걸친 구간은 화면에서 표 전체가 골라진다. 모양도 셀 글자까지 바뀌어야 한다.
    func testFormattingSelectedTable() async throws {
        let cells = { (child: Int) in
            HwpEditorRoundTrip.path(0, 1).appending(controlIndex: 0, childIndex: child)
        }
        for selectsAll in [false, true] {
            try await HwpEditorRoundTrip.check("noori", edit: { editor in
                if selectsAll {
                    editor.selectAll()
                } else {
                    editor.select(HwpEditorSelection(
                        anchor: HwpEditorPosition(paragraph: cells(0), offset: 1),
                        focus: HwpEditorPosition(paragraph: cells(1), offset: 4)
                    ))
                }
                expect(editor.toggleUnderline()) == true
                expect(editor.setAlignment(.right)) == true
                expect(editor.characterFormat.isUnderlined) == true
                expect(editor.alignment) == .right
            }, verify: { editor in
                for child in 0 ..< 6 {
                    editor.select(HwpEditorSelection(
                        anchor: HwpEditorPosition(paragraph: cells(child), offset: 0),
                        focus: HwpEditorPosition(paragraph: cells(child), offset: 4)
                    ))
                    expect(editor.characterFormat.isUnderlined) == true
                    expect(editor.alignment) == .right
                }
            })
        }
    }

    // MARK: 본문

    func testTypingWhereTheCaretWasMovedInBody() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            editor.placeCaret(4, 0)
            editor.moveCaret(.characterForward)
            editor.insertText("가")
            editor.moveCaret(.paragraphEnd)
            editor.insertText("나")
            editor.moveCaret(.characterForward)
            expect(editor.selection.focus.paragraph) == HwpEditorRoundTrip.path(0, 5)
            editor.moveCaret(.characterBackward)
            editor.moveCaret(.characterBackward, extendingSelection: true)
            expect(editor.copy()) == "나"
            editor.insertText("다")
            editor.moveCaret(.documentEnd)
            editor.insertText("끝")
        }, verify: { editor in
            expect(editor.bodyText(4)).to(beginWith("□가 과학기술정보통신부"))
            expect(editor.bodyText(4)).to(endWith("다"))
            expect(editor.text(in: editor.documentSelection)).to(endWith("끝"))
        })
    }

    /// 양쪽 정렬은 기본값이라, 다른 정렬에서 되돌아오는 것으로만 확인된다.
    func testJustifyingAnotherAlignment() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            editor.selectRange((4, 0), (6, 0))
            editor.setAlignment(.right)
            editor.selectRange((5, 0), (5, 0))
            expect(editor.setAlignment(.justified)) == true
        }, verify: { editor in
            let expected: [HwpEditorAlignment] = [.right, .justified, .right]
            for (index, value) in expected.enumerated() {
                editor.placeCaret(4 + index, 0)
                expect(editor.alignment) == value
            }
        })
    }
}
