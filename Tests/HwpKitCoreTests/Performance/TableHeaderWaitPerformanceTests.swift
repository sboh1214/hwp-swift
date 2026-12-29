import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 이어진 각주가 물러나기를 기다리는 표는 쪽마다 첫 행들의 높이를 다시 묻는다 — 칸이 많은 제목 행이라도 물을 때마다
    /// 칸을 모두 훑지 않는다 (PR 리뷰).
    final class TableHeaderWaitPerformanceTests: XCTestCase {
        /// 칸 `cellCount`개가 나란한 100pt 제목 행과 100pt 행 셋 — `spans`면 제목의 마지막 칸이 끝 행까지 뻗는다.
        private static func rows(cellCount: Int, spans: Bool) throws -> HwpTableRows {
            let model = try XCTUnwrap(try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [1000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("줄")]]]
                ), availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows.first?.cells.first)
            return HwpTableRows((0 ..< 4).map { row in
                let frame = CGRect(x: 0, y: CGFloat(row) * 100, width: 400, height: 100)
                return HwpTableRowFrame(
                    rowFrame: frame, cells: (0 ..< (row == 0 ? cellCount : 1)).map { column in
                        let rowSpan = spans && row == 0 && column == cellCount - 1 ? 4 : 1
                        return HwpTableCellFrame(
                            cellFrame: CGRect(
                                x: 0, y: frame.minY, width: 10, height: CGFloat(rowSpan) * 100
                            ),
                            row: row, column: column, rowSpan: rowSpan, columnSpan: 1,
                            paragraphs: model.paragraphs, borders: model.borders, fillColor: nil
                        )
                    }
                )
            })
        }

        func testWaitingPagesDoNotScanTheHeaderCells() throws {
            for spans in [false, true] {
                let rows = try Self.rows(cellCount: 10000, spans: spans)
                let room: CGFloat = spans ? 150 : 50
                let elapsed = ContinuousClock().measure {
                    for _ in 0 ..< 1000 {
                        _ = HwpTableSplitter.headerHeight(rows.prefix(1), in: room)
                        _ = HwpTableSplitter.unsplittableHeight(rows, headerRowCount: 1, limit: 500)
                        _ = HwpTableSplitter.fillToPageEnd(
                            rows: rows, remaining: room, headerRowCount: 1
                        )
                    }
                }
                print("HWP_PERF header wait (\(spans)): \(elapsed)")
                expect(elapsed).to(beLessThan(.seconds(1)), description: "\(spans)")
            }
        }
    }
#endif
