@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 선택과 글자 모양처럼, 화면이 묻는 규칙과 명령이 쓰는 규칙이 어긋나지 않는가.
final class HwpEditableDocumentRuleTests: XCTestCase {
    private typealias Support = EditableDocumentSupport

    private func documents(_ id: String) throws -> [(name: String, document: HwpEditableDocument)] {
        try Support.samples().filter { $0.id == id }.map {
            try ($0.name, HwpEditableDocument(data: $0.data))
        }
    }

    private func at(_ paragraph: Int, _ offset: Int) -> HwpEditPosition {
        HwpEditPosition(path: HwpEditPath(section: 0, paragraph: paragraph), offset: offset)
    }

    private func isUnderlined(_ document: HwpEditableDocument, _ range: HwpEditRange) -> Bool? {
        document.charFormat(in: range)?.isUnderlined
    }

    /// 서식 막대가 보이는 모양과 실제로 넣는 글자의 모양이 캐럿의 모든 자리에서 같다.
    func testInsertionShapeIsTheShapeShownAtTheCaret() throws {
        var stops = 0
        for sample in try Support.samples() {
            var document = try HwpEditableDocument(data: sample.data)
            guard document.readOnlyReason == nil else { continue }
            for path in Support.paths(in: document) {
                let paragraph = try Support.unwrapped(document.paragraph(at: path))
                let source = try document.editableSource()
                try document.loadSection(path.section)
                let codec = source.codec(for: document.shapes.sources)
                let content = try codec.content(of: document.paragraphSource(at: path, codec: codec))
                var differing: [Int] = []
                for offset in HwpCaretStops(paragraph).offsets {
                    stops += 1
                    let used = try content.charShapeIdForInsertion(at: offset)
                    if paragraph.inheritedShapeId(at: offset).map(Int.init) != used {
                        differing.append(offset)
                    }
                }
                expect(differing).to(beEmpty(), description: "\(sample.name) \(path)")
            }
        }
        expect(stops) > 10000
    }

    /// 다음 문단의 처음에서 끝난 선택은 그 문단의 글자를 고르지 않았다.
    func testFormatIgnoresTheParagraphWhereTheSelectionOnlyEnds() throws {
        for (name, original) in try documents("noori") {
            var document = original
            let range = HwpEditRange(start: at(5, 0), end: at(6, 0))
            for isOn in [true, false, true] {
                let change = HwpCharShapeChange(isUnderlined: isOn)
                expect(try document.applyCharShape(change, in: range))
                    .toNot(beNil(), description: name)
                expect(self.isUnderlined(document, range)).to(equal(isOn), description: name)
            }
            expect(self.isUnderlined(document, HwpEditRange(start: self.at(6, 0), end: self.at(6, 1))))
                .to(beFalse(), description: name)
        }
    }

    /// 셀에서 시작해 표 바로 앞에서 끝난 선택도, 거꾸로 고른 것과 똑같이 표를 통째로 품는다.
    func testSelectionBetweenACellAndTheTableEdgeCoversTheTable() throws {
        for (name, original) in try documents("table-cell-spacing") {
            let cell = try XCTUnwrap(Support.paths(in: original).first { !$0.steps.isEmpty })
            let step = try XCTUnwrap(cell.steps.first)
            let host = HwpEditPath(section: cell.section, paragraph: cell.paragraph)
            let table = try XCTUnwrap(
                original.paragraph(at: host)?.editCharacters.first { $0.control == step.control }
            )
            let inside = HwpEditPosition(path: cell, offset: 1)
            let edge = HwpEditPosition(path: host, offset: table.offset)
            let whole = HwpEditRange(
                start: edge, end: HwpEditPosition(path: host, offset: table.end)
            )
            expect(original.range(from: inside, to: edge)).to(equal(whole), description: name)
            expect(original.range(from: edge, to: inside)).to(equal(whole), description: name)

            var document = original
            _ = try document.replace(document.range(from: inside, to: edge), with: "")
            expect(document.paragraph(at: cell)).to(beNil(), description: name)
            try Support.checkSaved(document, name)
        }
    }

    /// 단 정의로 시작하는 문단을 앞과 합친 뒤에도 같은 자리에서 다시 나눌 수 있다. 합친 문단의 단
    /// 정의는 언제나 하나다.
    func testParagraphsStartingWithAColumnDefinitionCanBeSplitAgain() throws {
        func definitions(_ document: HwpEditableDocument, _ path: HwpEditPath) -> Int {
            document.paragraph(at: path)?.ctrlHeaderArray?.filter { control in
                if case .column = control { true } else { false }
            }.count ?? 0
        }
        var count = 0
        var kept = 0
        for (name, original) in try documents("Column") + documents("dash-patterns") {
            for index in original.file.sectionArray[0].paragraph.indices.dropFirst() {
                let start = at(index, 0)
                let first = original.paragraph(at: start.path)?.editCharacters.first
                guard first?.kind == .definition else { continue }
                count += 1
                // `.hwp`는 이런 문단의 머리에 다단 나누기 표시를 함께 적는다.
                let flag = try XCTUnwrap(original.paragraph(at: start.path)).paraHeader.columnType & 2
                expect(flag).to(equal(original.format == .hwp ? 2 : 0), description: name)
                var document = original
                let joint = at(index - 1, document.length(of: at(index - 1, 0).path))
                _ = try document.replace(HwpEditRange(start: joint, end: start), with: "")
                // 앞 문단에 단 정의가 있으면 그것만 남는다. 둘이면 한글이 열지 못하는 일이 있다.
                let keepsDefinition = definitions(original, joint.path) == 0
                expect(definitions(document, joint.path)).to(equal(1), description: name)
                try Support.checkSaved(document, name)
                kept += keepsDefinition ? 1 : 0
                let outcome = try document.replace(HwpEditRange(caret: joint), with: "\n")
                expect(outcome?.selection.start.path).to(equal(start.path), description: name)
                expect(document.paragraph(at: start.path)?.paraHeader.columnType)
                    .to(equal(keepsDefinition ? flag : 0), description: name)
                for path in [joint.path, start.path] {
                    expect(document.paragraph(at: path)?.plainText(in: 0 ..< .max)).to(equal(
                        original.paragraph(at: path)?.plainText(in: 0 ..< .max)
                    ), description: "\(name) \(path)")
                }
                try Support.checkSaved(document, name)
            }
        }
        expect(count) >= 4
        expect(kept) > 0
        expect(kept) < count
    }

    /// 캐럿에 넣을 수 있는 글자가 하나도 없으면 편집이 아니다. 고른 글이 있으면 지운다.
    func testTextWithoutInsertableCharactersIsNotAnEdit() throws {
        for (name, original) in try documents("noori") {
            for text in ["", "\u{FEFF}", "\u{1}\u{FFFC}"] {
                var document = original
                expect(try document.replace(HwpEditRange(caret: self.at(4, 3)), with: text))
                    .to(beNil(), description: name)
                expect(document.canUndo).to(beFalse(), description: name)
                let range = HwpEditRange(start: at(4, 3), end: at(4, 5))
                let length = document.length(of: range.start.path)
                expect(try document.replace(range, with: text)).toNot(beNil(), description: name)
                expect(document.length(of: range.start.path)).to(equal(length - 2), description: name)
            }
        }
    }

    /// 하이픈(24)은 평문에 없다 — 제어 문자도, 다시 붙여넣으면 늘 보이는 U+00AD도 남기지 않는다.
    /// 묶음 빈칸(30)·고정폭 빈칸(31)은 빈칸이다.
    func testPlainTextHasNoSoftHyphen() {
        var paragraph = HwpParagraph()
        paragraph.paraText = HwpParaText(
            rawPayload: Data(),
            charArray: "하이\u{18}픈\u{1E}과\u{1F}칸\u{0D}".utf16.map { HwpChar(type: .char, value: $0) }
        )
        expect(paragraph.plainText(in: 0 ..< .max)) == "하이픈 과 칸"
        expect(paragraph.plainText(in: 2 ..< 3)) == ""
    }
}
