import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 문단 아래에 쌓인 중첩 표는 쪽 끝에서 **제 문단**을 따라간다. 뒤 문단이 음수 문단 간격으로 표와 같은 자리나 그 위로
    /// 올라오면 자리만으로는 어느 문단의 표인지 가릴 수 없다 (PR 리뷰).
    final class HwpTablePageEndStackedAnchorTests: XCTestCase {
        /// 한 줄 문단들 — `tables`는 문단마다 그 아래에 쌓을 표들의 높이고, `raises`는 문단을 위로 올리는 거리(pt)다.
        private static func row(
            tables: [[UInt32]], raises: [Int], height: UInt32 = 1000
        ) throws -> HwpTableRowFrame {
            var shapes: [UInt32: CoreHwp.HwpParaShape] = [:]
            let paragraphs = try tables.indices.map { number in
                let shape = UInt32(number + 1)
                // 저장값은 두 배다.
                shapes[shape] = CoreHwp.HwpParaShape(
                    property1: 0, marginLeft: 0, paragraphSpacingTop: Int32(raises[number]) * -200,
                    tabDefId: 0, lineSpacing2: 100
                )
                var paragraph = try HwpSynthetic.textParagraph("\(number)")
                paragraph.paraHeader = try HwpSynthetic.outlineParaHeader(
                    paraShapeId: UInt16(shape), paraStyleId: 0
                )
                paragraph.paraHeader.paraId = UInt32(number)
                paragraph.ctrlHeaderArray = tables[number].map {
                    .table(HwpSynthetic.table(
                        cellWidth: 5000, rowHeights: [$0], cellParagraphs: [[[]]]
                    ))
                }
                return paragraph
            }
            shapes[0] = shapes[1]
            return try XCTUnwrap(HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [height], cellParagraphs: [[paragraphs]]
                ), availableWidth: 400, index: HwpTablePageEndPieceTests.index(shapes: shapes)
            ).get().rows.first)
        }

        func testAStackedTableStaysWithItsParagraph() throws {
            // 10pt 표 뒤에 10pt 올라온 문단 — 표와 문단의 상단이 같다.
            let row = try Self.row(tables: [[], [1000], []], raises: [0, 0, 10])
            let cell = try XCTUnwrap(row.cells.first)
            expect(cell.paragraphs.map(\.rect.minY)) == [0, 10, 20]
            expect(cell.nestedTables.map(\.rect.minY)) == [20]
            // 표의 가운데에서 쪽이 끝난다 — 표가 안 들어가므로 앵커 문단부터 아래로 간다.
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: [row], remaining: 25))
            let top = try XCTUnwrap(fill.segment.first?.cells.first)
            let bottom = try XCTUnwrap(fill.replacements.first?.cells.first)
            expect(top.paragraphs.map(\.attributedString.string)) == ["0"]
            expect(top.nestedTables).to(beEmpty())
            expect(bottom.paragraphs.map(\.attributedString.string)) == ["1", "2"]
            expect(bottom.nestedTables.count) == 1
        }

        /// 뒤 문단이 어떻게 올라와도 표는 제 문단과 같은 조각에 온전히 실린다. 여러 조각으로 이어지면 제 글보다 앞 조각에
        /// 있지 않고, 글과 표는 한 번씩만 실린다.
        func testStackedTablesFollowTheirParagraphsInAnyArrangement() throws {
            var generator = HwpTableForcedSplitOverlapTests.SplitMix(state: 53)
            for seed in 0 ..< 400 {
                let count = Int.random(in: 2 ... 6, using: &generator)
                let tables = (0 ..< count).map { _ in
                    (0 ..< [0, 0, 1, 1, 2, 3].randomElement(using: &generator)!).map { _ in
                        UInt32(Int.random(in: 1 ... 6, using: &generator) * 1000)
                    }
                }
                let raises = (0 ..< count).map {
                    $0 == 0 ? 0 : [0, 0, 5, 10, 20, 40, 70].randomElement(using: &generator)!
                }
                let row = try Self.row(tables: tables, raises: raises)
                let remaining = CGFloat(Int.random(in: 15 ... 160, using: &generator))
                let label = "\(seed)번 \(tables) \(raises), \(remaining)pt"
                if let fill = HwpTableSplitter.fillToPageEnd(rows: [row], remaining: remaining),
                   let bottom = fill.replacements.first?.cells.first
                {
                    let top = try XCTUnwrap(fill.segment.first?.cells.first)
                    for piece in [top, bottom] {
                        let missing = Set(piece.nestedTables.map(Self.owner))
                            .subtracting(piece.paragraphs.compactMap(Self.number))
                        expect(missing).to(beEmpty(), description: label)
                    }
                    for table in top.nestedTables {
                        expect(table.rect.maxY).to(beLessThanOrEqualTo(remaining + 0.5), description: label)
                    }
                    expect(top.nestedTables.count + bottom.nestedTables.count)
                        .to(equal(tables.joined().count), description: label)
                }
                var rest = [row][...]
                var paragraphs: [Int: Int] = [:]
                var pieceOfTable: [(owner: Int, piece: Int)] = []
                var pieceCount = 0
                while !rest.isEmpty, pieceCount < 60 {
                    let fill = HwpTableSplitter.forcedPageEndFill(rows: rest, remaining: remaining)
                    for cell in fill.segment.flatMap(\.cells) {
                        for number in cell.paragraphs.compactMap(Self.number) {
                            expect(paragraphs[number]).to(beNil(), description: label)
                            paragraphs[number] = pieceCount
                        }
                        pieceOfTable += cell.nestedTables.map { (Self.owner($0), pieceCount) }
                    }
                    pieceCount += 1
                    fill.advance(&rest)
                }
                expect(paragraphs.count).to(equal(count), description: label)
                expect(pieceOfTable.count).to(equal(tables.joined().count), description: label)
                for (owner, piece) in pieceOfTable {
                    expect(piece).to(beGreaterThanOrEqualTo(paragraphs[owner] ?? .max), description: label)
                }
            }
        }

        private static func number(_ paragraph: HwpLaidOutParagraph) -> Int? {
            Int(paragraph.attributedString.string)
        }

        /// 표가 딸린 문단 — 문단 번호를 `paraId`에도 적어 두었다.
        private static func owner(_ table: HwpNestedTableFrame) -> Int {
            Int(table.paragraphId)
        }
    }
#endif
