@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 캡션이 붙은 표의 칸을 고친다. 칸 번호는 `HwpTable.cellArray`의 번호이고 캡션은 세지 않는다.
final class CaptionedTableEditTests: XCTestCase {
    private typealias Samples = CaptionedTableSamples
    private typealias Support = EditableDocumentSupport

    private func documents() throws -> [(name: String, data: Data)] {
        try [("hwp", Samples.hwp()), ("hwpx", Samples.hwpx())]
    }

    private func cellPath(
        _ cell: Int, in document: HwpEditableDocument
    ) throws -> HwpEditPath {
        var (path, control, _) = try Samples.firstTable(in: document.file)
        path.steps = [.init(control: control, cell: cell, paragraph: 0)]
        return path
    }

    /// 모든 칸을 하나씩 고쳐도 그 칸만 바뀌고, 저장한 파일이 규칙을 지키며, 캡션이 그대로다.
    func testEveryCellCanBeEditedAndSaved() throws {
        for (name, data) in try documents() {
            let original = try HwpEditableDocument(data: data)
            expect(original.readOnlyReason).to(beNil(), description: name)
            let table = try Samples.firstTable(in: original.file).table
            expect(table.caption).toNot(beNil(), description: name)
            let texts = table.cellArray.map { $0.paragraphArray.map(\.plainText) }
            for cell in table.cellArray.indices {
                var document = original
                let path = try cellPath(cell, in: document)
                let caret = HwpEditPosition(path: path, offset: 0)
                _ = try document.replace(HwpEditRange(caret: caret), with: "셀\n글")

                let edited = try Samples.firstTable(in: document.file).table
                var expected = texts
                expected[cell][0] = "글" + texts[cell][0]
                expected[cell].insert("셀", at: 0)
                expect(edited.cellArray.map { $0.paragraphArray.map(\.plainText) })
                    .to(equal(expected), description: "\(name) \(cell)")
                expect(edited.caption == table.caption)
                    .to(beTrue(), description: "\(name) \(cell) 캡션")
                try Support.checkSaved(document, "\(name) \(cell)")

                while document.undo() != nil {}
                let isRestored = try Support.parts(
                    of: document.verifiedFileData(), format: document.format
                ) == Support.parts(of: data, format: document.format)
                expect(isRestored).to(beTrue(), description: "\(name) \(cell) 실행 취소")
            }
        }
    }

    /// 표를 통째로 골라 서식을 바꾸면 모든 칸이 바뀐다. 캡션은 고치지 않는다.
    func testFormattingTheWholeTableLeavesTheCaptionAlone() throws {
        for (name, data) in try documents() {
            var document = try HwpEditableDocument(data: data)
            let (path, _, table) = try Samples.firstTable(in: document.file)
            let range = document.paragraphRange(at: path)
            _ = try document.applyCharShape(HwpCharShapeChange(isBold: true), in: range)

            let edited = try Samples.firstTable(in: document.file).table
            expect(edited.caption == table.caption).to(beTrue(), description: name)
            for (cell, value) in edited.cellArray.enumerated() {
                let inside = HwpEditRange(caret: HwpEditPosition(
                    path: try cellPath(cell, in: document), offset: 0
                ))
                expect(value.paragraphArray).toNot(beEmpty())
                expect(document.charFormat(in: inside)?.isBold)
                    .to(beTrue(), description: "\(name) \(cell)")
            }
            try Support.checkSaved(document, name)
        }
    }

    /// 표를 글로 복사하면 캡션이 놓이는 쪽에 한 줄로 붙는다.
    func testPlainTextPlacesTheCaptionOnItsSide() throws {
        let cells = "가\t나"
        for (side, expected) in [
            ("TOP", "표 \n" + cells), ("LEFT", "표 \n" + cells), ("BOTTOM", cells + "\n표 "),
            ("RIGHT", cells + "\n표 "),
        ] {
            let caption = Samples.hwpxCaption
                .replacingOccurrences(of: "\"TOP\"", with: "\"\(side)\"")
            let file = try HwpFile(fromData: Samples.hwpx(caption: caption))
            let path = try Samples.firstTable(in: file).path
            expect(file.sectionArray[0].paragraph[path.paragraph].plainText(in: 0 ..< .max))
                .to(equal(expected), description: side)
        }
    }

    /// 글이 없는 캡션이나 칸은 빈 줄을 남기지 않는다.
    func testPlainTextSkipsEmptyPartsOfACaptionedTable() throws {
        let file = try HwpFile(fromData: Samples.hwpx())
        var (path, control, table) = try Samples.firstTable(in: file)
        var paragraph = file.sectionArray[0].paragraph[path.paragraph]
        func plainText(caption: [HwpParagraph], cells: [HwpTableCell]) -> String {
            table.caption?.paragraphArray = caption
            table.cellArray = cells
            paragraph.ctrlHeaderArray?[control] = .table(table)
            return paragraph.plainText(in: 0 ..< .max)
        }
        let caption = try XCTUnwrap(table.caption).paragraphArray
        let cells = table.cellArray
        expect(plainText(caption: [], cells: cells)) == "가\t나"
        expect(plainText(caption: caption, cells: [])) == "표 "
        expect(plainText(caption: [], cells: [])).to(beEmpty())
        let blank = HwpParagraph()
        expect(plainText(caption: [blank, blank], cells: cells)) == "가\t나"
        expect(plainText(caption: caption + [blank], cells: [])) == "표  "
    }

    /// 캡션 안의 캡션을 겹마다 두 번 읽으면 스무 겹에 백만 번이 된다.
    func testPlainTextOfNestedCaptionsReadsEachOnce() throws {
        let file = try HwpFile(fromData: Samples.hwpx())
        let (path, control, table) = try Samples.firstTable(in: file)
        var paragraph = file.sectionArray[0].paragraph[path.paragraph]
        for _ in 0 ..< 20 {
            var outer = table
            outer.caption?.paragraphArray = [paragraph]
            paragraph.ctrlHeaderArray?[control] = .table(outer)
        }
        let start = ContinuousClock.now
        let text = paragraph.plainText(in: 0 ..< .max)
        expect(ContinuousClock.now - start) < .seconds(2)
        expect(text.components(separatedBy: "가\t나").count) == 22
    }
}
