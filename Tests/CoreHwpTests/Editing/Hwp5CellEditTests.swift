@testable import CoreHwp
import Foundation
import Nimble
import XCTest

final class Hwp5CellEditTests: XCTestCase {
    /// 셀 문단을 고치고, 나누고, 도로 합친다. 문단 수 필드·마지막 표시·바깥 문단이 모두 맞아야 한다.
    func testEditingSplittingAndMergingInsideACell() throws {
        var bench = try Hwp5SectionBench("inline-table-actual-height")
        let codec = bench.codec
        let (index, control, table) = try bench.firstTable()
        let host = bench.source.paragraphs[index]
        let cell = table.cellArray.count - 1
        let original = try codec.cellParagraphs(in: host, control: control, cell: cell)
        let first = try codec.content(of: original[0])

        var edited = first
        try edited.insert("셀 글자", at: 0)
        var (head, tail) = try edited.split(
            at: 2, tailHeader: codec.headerForSplit(from: edited.header)
        )
        let paragraphs = try [
            codec.markingLast(false, in: codec.source(of: head)),
            codec.markingLast(original.count == 1, in: codec.source(of: tail)),
        ] + original.dropFirst()
        bench.source.paragraphs[index] = try codec.replacingCellParagraphs(
            in: host, control: control, cell: cell, with: paragraphs
        )

        let texts = try cellTexts(bench.verify().paragraph[index], control)
        var expected = table.cellArray.map { $0.paragraphArray.map(\.plainText) }
        expected[cell][0] = "글자" + first.plainText
        expected[cell].insert("셀 ", at: 0)
        expect(texts) == expected

        // 합치고 넣은 글자를 지우면 줄 캐시만 빠진 원본이다.
        head.append(tail)
        try head.remove(0 ..< 4, protection: .none)
        let merged = try codec.markingLast(original.count == 1, in: codec.source(of: head))
        bench.source.paragraphs[index] = try codec.replacingCellParagraphs(
            in: bench.source.paragraphs[index], control: control, cell: cell,
            with: [merged] + original.dropFirst()
        )
        try bench.verify()
        tail = try codec.content(of: codec.cellParagraphs(
            in: bench.source.paragraphs[index], control: control, cell: cell
        )[0])
        expect(tail.lineCache).to(beNil())
        expect(tail.plainText) == first.plainText
        expect(merged) == (try codec.removingLineCache(from: original[0]))
    }

    /// 바깥 문단의 줄 캐시만 지운다. 셀 안 문단의 캐시까지 지우면 표 높이를 잃는다.
    func testRemovingTheHostLineCacheKeepsTheCellCaches() throws {
        var bench = try Hwp5SectionBench("inline-table-actual-height")
        let (index, control, table) = try bench.firstTable()
        let host = bench.source.paragraphs[index]
        bench.source.paragraphs[index] = try bench.codec.removingLineCache(from: host)

        let paragraph = try bench.verify().paragraph[index]
        expect(paragraph.paraLineSeg.paraLineSegInternalArray).to(beEmpty())
        guard case let .table(edited) = try XCTUnwrap(paragraph.ctrlHeaderArray)[control] else {
            return fail("table is gone")
        }
        expect(edited == table).to(beTrue())
        let hasCache = table.cellArray.contains { cell in
            cell.paragraphArray.contains { !$0.paraLineSeg.paraLineSegInternalArray.isEmpty }
        }
        expect(hasCache) == true
        expect(try bench.codec.removingLineCache(from: bench.source.paragraphs[index]))
            == bench.source.paragraphs[index]
    }

    func testInvalidCellRequestsThrow() throws {
        let bench = try Hwp5SectionBench("inline-table-actual-height")
        let codec = bench.codec
        let (index, control, table) = try bench.firstTable()
        let host = bench.source.paragraphs[index]
        for (badControl, badCell) in [
            (-1, 0), (99, 0), (control, -1), (control, table.cellArray.count),
        ] {
            expect { try codec.cellParagraphs(in: host, control: badControl, cell: badCell) }
                .to(throwError(errorType: HwpEditError.self))
        }
        // 구역 정의는 표가 아니다.
        let first = try Hwp5SectionBench("plain-text-minimal")
        expect {
            try codec.cellParagraphs(in: first.source.paragraphs[0], control: 0, cell: 0)
        }.to(throwError(HwpEditError.invalidPosition("control 0 is not a table")))
        // 빈 셀, 본문 깊이의 문단, 두 문단을 하나로 이어 붙인 바이트
        let paragraph = try codec.cellParagraphs(in: host, control: control, cell: 0)[0]
        for paragraphs in [[], [first.source.paragraphs[0]], [paragraph + paragraph]] {
            expect {
                try codec.replacingCellParagraphs(
                    in: host, control: control, cell: 0, with: paragraphs
                )
            }.to(throwError(errorType: HwpEditError.self))
        }
    }

    /// 셀 머리가 적은 문단 수와 실제가 다르거나 TABLE보다 앞에 있으면, 어느 문단이 셀의 것인지
    /// 모르므로 고치지 않는다.
    func testMalformedCellListsAreRefused() throws {
        let bench = try Hwp5SectionBench("inline-table-actual-height")
        let codec = bench.codec
        let (index, control, _) = try bench.firstTable()
        let records = try Hwp5TestRecord.records(of: bench.source.paragraphs[index])
        let list = try XCTUnwrap(records.firstIndex { $0.tag == .listHeader })
        let table = try XCTUnwrap(records.firstIndex { $0.tag == .table })

        var changes: [[Hwp5TestRecord]] = []
        for delta in [-1, 1] {
            var changed = records
            changed[list].set(UInt16(Int(changed[list].uint16(at: 0)) + delta), at: 0)
            changes.append(changed)
        }
        var short = records
        short[list].payload = short[list].payload.prefix(30)
        changes.append(short)
        var nested = records
        nested.insert(Hwp5TestRecord(tag: .shapeComponent, level: 3, payload: Data()), at: list + 1)
        changes.append(nested)
        // 셀 머리만큼 긴 캡션 — TABLE을 둘째 LIST_HEADER 앞으로 옮긴다.
        var caption = records
        let property = caption.remove(at: table)
        let second = try XCTUnwrap(caption.indices.first {
            $0 >= list && caption[$0].tag == .listHeader
        })
        caption.insert(property, at: second)
        changes.append(caption)

        for (number, changed) in changes.enumerated() {
            let host = Hwp5TestRecord.stream(changed)
            expect { try codec.cellParagraphs(in: host, control: control, cell: 0) }.to(
                throwError { error in
                    guard case HwpEditError.unsupportedContent = error else {
                        return fail("\(error)")
                    }
                }, description: "change \(number)"
            )
        }
    }

    private func cellTexts(_ paragraph: HwpParagraph, _ control: Int) throws -> [[String]] {
        guard case let .table(table) = try XCTUnwrap(paragraph.ctrlHeaderArray)[control] else {
            return []
        }
        return table.cellArray.map { $0.paragraphArray.map(\.plainText) }
    }
}
