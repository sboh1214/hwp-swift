import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에서 가를 수 없는 병합 칸 때문에 조각의 끝을 앞 행으로 물리는 비용은 행 수에 비례해야 한다 (PR 리뷰) —
    /// 두 행짜리 칸이 엇갈려 이어지면 한 행씩 물러나므로, 그때마다 앞 행을 모두 훑으면 이차다.
    ///
    /// 기본 (CI): 4,000행 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 20,000행 실측.
    final class TablePageEndBacktrackPerformanceTests: XCTestCase {
        func testBackingUpStaggeredSpansIsLinearInRowCount() throws {
            let rowCount = ProcessInfo.processInfo.environment["HWP_PERF"] != nil ? 20000 : 4000
            for spansWholeTable in [false, true] {
                let rows = HwpTableRows(try Self.staggeredRows(
                    rowCount: rowCount, freeRowCount: 10, spansWholeTable: spansWholeTable
                ))
                let clock = ContinuousClock()
                let start = clock.now
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                    rows: rows, remaining: CGFloat(rowCount) - 1.5
                ))
                let seconds = (clock.now - start) / .seconds(1)
                print("HWP_PERF staggered spans: rows=\(rowCount) whole=\(spansWholeTable) time=\(seconds)s")
                expect(fill.consumed) == 10
                expect(fill.segment.count) == 10
                expect(seconds) < Double(rowCount) / 4000
            }
        }

        /// 1pt 행들 — 앞의 `freeRowCount`행 뒤로는 행마다 다음 행까지 덮는 칸이 있고, 그 칸의 그림이 표 끝까지 내려온다.
        /// `spansWholeTable`이면 첫 행에 표 끝까지 뻗은, 가를 수 있는 칸이 하나 더 있다.
        private static func staggeredRows(
            rowCount: Int, freeRowCount: Int, spansWholeTable: Bool
        ) throws -> [HwpTableRowFrame] {
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [1000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("줄")]]]
            )
            let model = try XCTUnwrap(HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows.first?.cells.first)
            func cell(row: Int, column: Int, rowSpan: Int, images: [HwpCellImage]) -> HwpTableCellFrame {
                HwpTableCellFrame(
                    cellFrame: CGRect(
                        x: CGFloat(column) * 10, y: CGFloat(row), width: 10, height: CGFloat(rowSpan)
                    ),
                    row: row, column: column, rowSpan: rowSpan, columnSpan: 1, paragraphs: [],
                    borders: model.borders, fillColor: nil,
                    nestedTables: [], images: images, shapes: [], textboxes: []
                )
            }
            return (0 ..< rowCount).map { row in
                var cells = [cell(row: row, column: 0, rowSpan: 1, images: [])]
                if row >= freeRowCount, row + 1 < rowCount {
                    cells.append(cell(row: row, column: 1 + row % 2, rowSpan: 2, images: [HwpCellImage(
                        rect: CGRect(x: 0, y: row, width: 5, height: rowCount - row),
                        binItemId: 1, style: nil, sourceOrder: 0, controlInstanceId: 0,
                        controlIndex: 0, paragraphId: UInt32(row)
                    )]))
                }
                if spansWholeTable, row == 0 {
                    cells.append(cell(row: 0, column: 3, rowSpan: rowCount, images: []))
                }
                return HwpTableRowFrame(
                    rowFrame: CGRect(x: 0, y: CGFloat(row), width: 400, height: 1), cells: cells
                )
            }
        }
    }
#endif
