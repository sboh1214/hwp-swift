import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽보다 큰 물리 행을 그 자리에서 자르는 비용(`HwpTableSplitter.fillSegment`) — '셀 단위로 나눔' 표가 쪽마다 쓴다
    /// (PR 리뷰). 쪽마다 남은 줄·문단·개체를 다시 훑으면 쪽 수 × 남은 내용이 된다.
    ///
    /// 기본 (CI): 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 큰 크기 실측.
    final class TableForcedSplitPerformanceTests: XCTestCase {
        private typealias Support = TablePageEndCutPerformanceTests

        private static let isFull = ProcessInfo.processInfo.environment["HWP_PERF"] != nil

        /// 문단이나 문단마다 붙은 개체가 많은 칸
        func testForcedCutsDoNotRescanTheRemainingContent() throws {
            let count = Self.isFull ? 20000 : 8000
            for content in [Support.CellContent.text, .nestedTables, .lineImages, .floatingImages] {
                let row = try Support.row(paragraphCount: count, content: content)
                let carried = Self.carry(row, remaining: 50, label: "\(content)")
                let cells = carried.cells
                expect(cells.flatMap(\.paragraphs).map(\.paragraphId)) == Array(0 ..< UInt32(count))
                expect(cells.flatMap(\.images).map(\.sourceOrder))
                    == Array(0 ..< (row.cells.first?.images.count ?? 0))
                expect(cells.flatMap(\.nestedTables).map(\.paragraphId))
                    == Array(0 ..< UInt32(row.cells.first?.nestedTables.count ?? 0))
                expect(carried.fragments) >= count / 3
                expect(carried.seconds)
                    .to(beLessThan(Self.isFull ? 6 : 3), description: "\(content)")
            }
        }

        /// 줄이 아주 많은 문단 하나 — 줄마다 그림이 있어도 같다.
        func testForcedCutsDoNotRescanTheLinesOfOneParagraph() throws {
            for hasImages in [false, true] {
                let row = try Self.longParagraphRow(
                    characters: Self.isFull ? 200_000 : 100_000, hasImages: hasImages
                )
                let whole = try XCTUnwrap(row.cells.first?.paragraphs.first)
                let carried = Self.carry(row, remaining: 50, label: "lines images=\(hasImages)")
                let pieces = carried.cells.flatMap(\.paragraphs)
                expect(pieces.map(\.attributedString.string).joined() == whole.attributedString.string)
                    == true
                expect(pieces.reduce(0) { $0 + $1.frame.lines.count }) == whole.frame.lines.count
                expect(carried.cells.flatMap(\.images).map(\.sourceOrder))
                    == Array(0 ..< (hasImages ? whole.frame.lines.count : 0))
                expect(carried.fragments) >= whole.frame.lines.count / 4
                expect(carried.seconds)
                    .to(beLessThan(Self.isFull ? 6 : 3), description: "그림 \(hasImages)")
            }
        }

        /// 문단 위 간격이 여러 쪽에 걸친 긴 문단은 첫 줄이 들어갈 쪽까지 줄을 재지 않는다 (PR 리뷰) — 쪽마다 재면 간격이
        /// 걸친 쪽 수 × 줄 수가 된다.
        func testCutsAboveALongParagraphDoNotMeasureItsLines() throws {
            let row = try Self.longParagraphRow(
                characters: Self.isFull ? 400_000 : 200_000, hasImages: false
            )
            let cell = try XCTUnwrap(row.cells.first)
            let gap: CGFloat = 80000
            func lowered(_ frame: CGRect) -> CGRect {
                CGRect(x: 0, y: frame.minY, width: frame.width, height: frame.height + gap)
            }
            var rows = HwpTableRows([HwpTableRowFrame(
                rowFrame: lowered(row.rowFrame), cells: [HwpTableCellFrame(
                    cellFrame: lowered(cell.cellFrame), row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                    paragraphs: cell.paragraphs.map { $0.offsetBy(deltaY: gap) },
                    borders: cell.borders, fillColor: nil, nestedTables: [], images: [], shapes: [],
                    textboxes: []
                )]
            )])
            var fragments = 0
            let clock = ContinuousClock()
            let elapsed = clock.measure {
                while !rows.isEmpty, fragments < 2000 {
                    let fill = HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 100)
                        ?? HwpTableSplitter.forcedPageEndFill(rows: rows, remaining: 100)
                    guard fill.segment.flatMap(\.cells).allSatisfy(\.paragraphList.isEmpty) else { break }
                    fragments += 1
                    fill.advance(&rows)
                }
            }
            print("HWP_PERF cuts above a long paragraph: fragments=\(fragments) time=\(elapsed)")
            expect(fragments) >= Int(gap / 100) - 5
            expect(elapsed) < .seconds(Self.isFull ? 2 : 1)
        }

        /// 칸 하나인 `row`를 끝까지 강제로 가른 조각들과 걸린 시간
        private static func carry(
            _ row: HwpTableRowFrame, remaining: CGFloat, label: String
        ) -> (cells: [HwpTableCellFrame], fragments: Int, seconds: Double) {
            var rows = HwpTableRows([row])
            var cells: [HwpTableCellFrame] = []
            var fragments = 0
            let clock = ContinuousClock()
            let start = clock.now
            while !rows.isEmpty {
                let fill = HwpTableSplitter.fillSegment(rows: rows, remaining: remaining)
                // 쪽에 싣는 조각처럼 제 내용만 담는다.
                cells += fill.segment.flatMap(\.cells).map { $0.offsetBy(deltaY: 0) }
                fragments += 1
                fill.advance(&rows)
            }
            let seconds = (clock.now - start) / .seconds(1)
            print("HWP_PERF forced table cut: \(label) fragments=\(fragments) time=\(seconds)s")
            return (cells, fragments, seconds)
        }

        private static func longParagraphRow(
            characters: Int, hasImages: Bool
        ) throws -> HwpTableRowFrame {
            let table = HwpSynthetic.table(
                cellWidth: 10000, rowHeights: [1000], cellParagraphs: [[[
                    try HwpSynthetic.textParagraph(
                        String(repeating: "가나다라마바사아자차", count: characters / 10)
                    ),
                ]]]
            )
            let row = try XCTUnwrap(HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows.first)
            guard hasImages else { return row }
            let cell = try XCTUnwrap(row.cells.first)
            let whole = try XCTUnwrap(cell.paragraphs.first)
            let base = try XCTUnwrap(whole.frame.lines.first).origin.y
            var placement = cell.contentPlacement
            let images = whole.frame.lines.enumerated().map { index, line in
                placement.lineObjects[index] = .init(paragraph: 0, line: index)
                return HwpCellImage(
                    rect: CGRect(
                        x: 0, y: whole.rect.minY + line.origin.y - base + 1, width: 5, height: 5
                    ),
                    binItemId: 1, style: nil, sourceOrder: index, controlInstanceId: 0,
                    controlIndex: index, paragraphId: whole.paragraphId
                )
            }
            return HwpTableRowFrame(rowFrame: row.rowFrame, cells: [HwpTableCellFrame(
                cellFrame: cell.cellFrame, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                paragraphs: [whole], borders: cell.borders, fillColor: nil,
                nestedTables: [], images: images, shapes: [], textboxes: []
            ).withContentPlacement(placement)])
        }
    }
#endif
