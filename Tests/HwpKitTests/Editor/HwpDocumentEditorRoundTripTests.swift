import CoreHwp
import Foundation
import HwpKit
import HwpKitCore
import Nimble
import XCTest

/// 편집 기능 하나하나가 두 포맷에서 편집 → 실행 취소 → 저장 → 다시 열기를 견디는지 본다.
/// macOS와 iOS에서 같은 테스트가 돈다.
@MainActor
final class HwpDocumentEditorRoundTripTests: XCTestCase {
    /// 구역·단 정의가 앞에 있어 첫 문단의 글은 16에서 시작한다.
    private let firstOffset = 16
    private let sample = "Hello CoreHwp plain text fixture."

    // MARK: 글자

    func testTypingInBody() async throws {
        try await HwpEditorRoundTrip.check("plain-text-minimal", edit: { editor in
            editor.placeCaret(0, self.firstOffset + 5)
            for character in ", 한글 😀" {
                editor.insertText(String(character))
            }
        }, verify: { editor in
            expect(editor.bodyText(0)) == "Hello, 한글 😀 CoreHwp plain text fixture."
        })
    }

    func testDeletingBackwardAndForward() async throws {
        try await HwpEditorRoundTrip.check("plain-text-minimal", edit: { editor in
            editor.placeCaret(0, self.firstOffset + 5)
            editor.deleteBackward()
            editor.deleteBackward()
            editor.deleteForward()
            editor.moveCaret(.documentEnd)
            editor.delete(.wordBackward)
        }, verify: { editor in
            expect(editor.bodyText(0)) == "HelCoreHwp plain text "
        })
    }

    func testLineBreakStaysInParagraph() async throws {
        try await HwpEditorRoundTrip.check("plain-text-minimal", edit: { editor in
            editor.placeCaret(0, self.firstOffset + 5)
            editor.insertLineBreak()
        }, verify: { editor in
            expect(editor.bodyText(0)) == "Hello\n CoreHwp plain text fixture."
            expect(editor.bodyText(1)).to(beNil())
        })
    }

    // MARK: 문단

    func testSplittingParagraphs() async throws {
        try await HwpEditorRoundTrip.check("plain-text-minimal", edit: { editor in
            editor.placeCaret(0, self.firstOffset + 5)
            editor.insertParagraphBreak()
            editor.moveCaret(.documentEnd)
            editor.insertParagraphBreak()
            editor.insertText("셋째")
        }, verify: { editor in
            expect(editor.bodyText(0)) == "Hello"
            expect(editor.bodyText(1)) == " CoreHwp plain text fixture."
            expect(editor.bodyText(2)) == "셋째"
            expect(editor.bodyText(3)).to(beNil())
        })
    }

    func testMergingParagraphs() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            editor.placeCaret(5, 0)
            editor.deleteBackward()
            editor.placeCaret(5, 0)
            editor.moveCaret(.paragraphEnd)
            editor.deleteForward()
        }, verify: { editor in
            expect(editor.bodyText(4)).to(beginWith("□ 과학기술정보통신부"))
            expect(editor.bodyText(4)).to(contain("  o 한국형발사체는 1.5톤급"))
            expect(editor.bodyText(5)).to(beginWith("  o 올해 10월에는"))
            expect(editor.bodyText(5)).to(contain("□ 과기정통부는 한국항공우주연구원"))
        })
    }

    func testDeletingAcrossParagraphs() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            editor.selectRange((4, 8), (7, 8))
            editor.deleteBackward()
        }, verify: { editor in
            expect(editor.bodyText(4)).to(beginWith("□ 과학기술정보 한국항공우주연구원"))
            expect(editor.bodyText(5)).to(beginWith("  o 4월 27일부터"))
        })
    }

    func testReplacingAcrossParagraphs() async throws {
        try await HwpEditorRoundTrip.check("noori", edit: { editor in
            editor.selectRange((7, 8), (4, 8))
            editor.insertText("를 바꾼 글\n둘째 문단")
        }, verify: { editor in
            expect(editor.bodyText(4)) == "□ 과학기술정보를 바꾼 글"
            expect(editor.bodyText(5)).to(beginWith("둘째 문단 한국항공우주연구원"))
        })
    }

    // MARK: 한글 조합

    func testComposingHangul() async throws {
        try await HwpEditorRoundTrip.check("plain-text-minimal", edit: { editor in
            editor.placeCaret(0, self.firstOffset)
            for syllable in [["ㅎ", "하", "한"], ["ㄱ", "그", "글"]] {
                for state in syllable {
                    editor.setMarkedText(state)
                    expect(editor.markedSelection).toNot(beNil())
                }
                editor.insertText(syllable[2])
                expect(editor.markedSelection).to(beNil())
            }
        }, verify: { editor in
            expect(editor.bodyText(0)) == "한글" + self.sample
        })
    }

    func testComposingOverSelectionUndoesInOneStep() async throws {
        for document in HwpEditorTestDocument.pair("plain-text-minimal") {
            let editor = try await HwpDocumentLoader().loadEditor(from: document.url)
            editor.selectRange((0, firstOffset), (0, firstOffset + 5))
            for state in ["ㅇ", "아", "안"] {
                editor.setMarkedText(state)
            }
            editor.commitMarkedText()
            expect(editor.bodyText(0)) == "안 CoreHwp plain text fixture."
            editor.undo()
            expect(editor.bodyText(0)) == sample
            expect(editor.canUndo) == false
        }
    }

    func testCancelledCompositionLeavesNoTrace() async throws {
        for document in HwpEditorTestDocument.pair("plain-text-minimal") {
            let editor = try await HwpDocumentLoader().loadEditor(from: document.url)
            editor.setMarkedText("ㅎ")
            editor.setMarkedText("")
            expect(editor.bodyText(0)) == sample
            expect(editor.canUndo) == false
            expect(editor.hasUnsavedChanges) == false
        }
    }

    // MARK: 캐럿과 선택

    func testCaretMovement() async throws {
        for document in HwpEditorTestDocument.pair("noori") {
            let editor = try await HwpDocumentLoader().loadEditor(from: document.url)
            await editor.waitForLayout()
            editor.placeCaret(4, 0)
            editor.moveCaret(.characterForward)
            expect(editor.selection.focus.offset) == 1
            editor.moveCaret(.wordForward, extendingSelection: true)
            expect(editor.copy()).toNot(beEmpty())
            editor.moveCaret(.paragraphEnd)
            let end = editor.selection.focus
            expect(end.offset) == editor.bodyText(4)?.utf16.count
            editor.moveCaret(.characterForward)
            expect(editor.selection.focus.paragraph) == HwpEditorRoundTrip.path(0, 5)
            editor.moveCaret(.lineUp)
            expect(editor.selection.focus.paragraph) == HwpEditorRoundTrip.path(0, 4)
            editor.moveCaret(.lineStart)
            let lineStart = editor.selection.focus
            editor.moveCaret(.lineEnd)
            expect(editor.selection.focus.offset) > lineStart.offset
            editor.moveCaret(.documentStart)
            expect(editor.selection.focus.paragraph) == HwpEditorRoundTrip.path(0, 0)
            editor.selectAll()
            expect(editor.selection) == editor.documentSelection
        }
    }

    // MARK: 복사와 붙여넣기

    func testCopyCutPaste() async throws {
        try await HwpEditorRoundTrip.check("plain-text-minimal", edit: { editor in
            editor.selectRange((0, self.firstOffset), (0, self.firstOffset + 6))
            expect(editor.copy()) == "Hello "
            expect(editor.cut()) == "Hello "
            editor.moveCaret(.documentEnd)
            editor.paste("\r\n둘째\t줄\r\n셋째 줄\u{0}")
        }, verify: { editor in
            expect(editor.bodyText(0)) == "CoreHwp plain text fixture."
            expect(editor.bodyText(1)) == "둘째\t줄"
            expect(editor.bodyText(2)) == "셋째 줄"
        })
    }

    // MARK: 모양

    func testCharacterFormats() async throws {
        let format = HwpEditorCharacterFormat(
            isBold: true, isItalic: true, isUnderlined: true, isStruckThrough: true,
            fontSize: 24, textColor: HwpEditorColor(red: 200, green: 30, blue: 90)
        )
        try await HwpEditorRoundTrip.check("plain-text-minimal", edit: { editor in
            editor.selectRange((0, self.firstOffset + 6), (0, self.firstOffset + 13))
            editor.toggleBold()
            editor.toggleItalic()
            editor.toggleUnderline()
            editor.toggleStrikethrough()
            editor.applyCharacterFormat(HwpEditorCharacterFormat(fontSize: 24))
            editor.applyCharacterFormat(HwpEditorCharacterFormat(textColor: format.textColor))
        }, verify: { editor in
            expect(editor.bodyText(0)) == self.sample
            editor.selectRange((0, self.firstOffset + 6), (0, self.firstOffset + 13))
            expect(editor.characterFormat) == format
            editor.selectRange((0, self.firstOffset), (0, self.firstOffset + 6))
            expect(editor.characterFormat.isBold) == false
            expect(editor.characterFormat.fontSize) != 24
            editor.selectAll()
            expect(editor.characterFormat.isBold).to(beNil())
        })
    }

    func testTurningFormatsOffAgain() async throws {
        try await HwpEditorRoundTrip.check("plain-text-minimal", edit: { editor in
            editor.selectAll()
            for _ in 0 ..< 2 {
                editor.toggleBold()
                editor.toggleItalic()
                editor.toggleUnderline()
                editor.toggleStrikethrough()
            }
            editor.applyCharacterFormat(HwpEditorCharacterFormat(fontSize: 7.5))
        }, verify: { editor in
            editor.selectAll()
            let format = editor.characterFormat
            expect(format.isBold) == false
            expect(format.isItalic) == false
            expect(format.isUnderlined) == false
            expect(format.isStruckThrough) == false
            expect(format.fontSize) == 7.5
        })
    }

    func testFormatChosenAtCaretAppliesToTyping() async throws {
        try await HwpEditorRoundTrip.check("plain-text-minimal", edit: { editor in
            editor.moveCaret(.documentEnd)
            editor.toggleBold()
            expect(editor.characterFormat.isBold) == true
            editor.insertText("굵")
            editor.insertText("게")
        }, verify: { editor in
            expect(editor.bodyText(0)) == self.sample + "굵게"
            let end = self.firstOffset + self.sample.utf16.count
            editor.selectRange((0, end), (0, end + 2))
            expect(editor.characterFormat.isBold) == true
            editor.selectRange((0, self.firstOffset), (0, end))
            expect(editor.characterFormat.isBold) == false
        })
    }

    /// iOS 한글 자판은 조합할 때마다 앞 글자를 지우고 다시 넣는다. 켠 모양이 그 사이에
    /// 사라지면 안 된다.
    func testFormatSurvivesDeletingAndTypingAgain() async throws {
        try await HwpEditorRoundTrip.check("plain-text-minimal", edit: { editor in
            editor.moveCaret(.documentEnd)
            editor.insertParagraphBreak()
            editor.applyCharacterFormat(.init(isBold: true, fontSize: 20))
            editor.insertText("ㄱ")
            editor.deleteBackward()
            expect(editor.characterFormat.isBold) == true
            editor.insertText("가")
            // 골라서 지운 뒤에도 바로 치면 골라 놓고 친 것과 같다.
            editor.selectRange((1, 0), (1, 1))
            editor.delete(.characterBackward)
            editor.insertText("나")
            // 캐럿을 옮기면 지운 글자는 잊는다.
            editor.selectRange((0, self.firstOffset), (0, self.firstOffset + 1))
        }, verify: { editor in
            expect(editor.bodyText(1)) == "나"
            editor.selectRange((1, 0), (1, 1))
            expect(editor.characterFormat.isBold) == true
            expect(editor.characterFormat.fontSize) == 20
            editor.placeCaret(0, self.firstOffset + 1)
            expect(editor.characterFormat.isBold) == false
        })
    }

    func testMovingTheCaretForgetsTheDeletedFormat() throws {
        for format in HwpEditorFileFormat.allCases {
            let editor = try HwpDocumentEditor(newDocument: format)
            editor.toggleBold()
            editor.insertText("가")
            editor.toggleBold()
            editor.insertText("나")
            // 지운 "나"는 보통이고 왼쪽 "가"는 굵다.
            editor.deleteBackward()
            expect(editor.characterFormat.isBold) == false
            editor.moveCaret(.characterBackward)
            editor.moveCaret(.characterForward)
            expect(editor.characterFormat.isBold) == true
        }
    }

    func testParagraphAlignments() async throws {
        for alignment in HwpEditorAlignment.allCases where alignment != .justified {
            try await HwpEditorRoundTrip.check("noori", edit: { editor in
                editor.selectRange((4, 3), (6, 1))
                editor.setAlignment(alignment)
            }, verify: { editor in
                for paragraph in 4 ... 6 {
                    editor.placeCaret(paragraph, 0)
                    expect(editor.alignment) == alignment
                }
                editor.placeCaret(7, 0)
                expect(editor.alignment) == .justified
            })
        }
    }

    // MARK: 새 문서

    func testNewDocument() async throws {
        for format in HwpEditorFileFormat.allCases {
            let editor = try HwpDocumentEditor(newDocument: format)
            expect(editor.hasUnsavedChanges) == false
            try await HwpEditorRoundTrip.check(editor, format: format, edit: { editor in
                editor.insertText("첫 문단\n둘째 문단")
                editor.selectRange((1, 0), (1, 2))
                editor.toggleBold()
            }, verify: { editor in
                expect(editor.bodyText(0)) == "첫 문단"
                expect(editor.bodyText(1)) == "둘째 문단"
                editor.selectRange((1, 0), (1, 2))
                expect(editor.characterFormat.isBold) == true
            })
        }
    }

    // MARK: 저장 상태

    func testTypingWhileSavingStaysUnsaved() async throws {
        for document in HwpEditorTestDocument.pair("plain-text-minimal") {
            let editor = try await HwpDocumentLoader().loadEditor(from: document.url)
            editor.insertText("하나")
            let file = try await editor.fileForSaving()
            editor.insertText("둘")
            editor.markSaved(file)
            expect(editor.hasUnsavedChanges) == true
            editor.undo()
            expect(editor.hasUnsavedChanges) == false
            editor.undo()
            expect(editor.hasUnsavedChanges) == true
        }
    }
}
