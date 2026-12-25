import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에서 행 하나를 자르는 비용(`HwpTableSplitter.fillToPageEnd`)은 칸의 문단·중첩 표 수에 비례해야
    /// 한다 (PR 리뷰) — 문단마다 남은 문단을 베끼거나 중첩 표를 처음부터 다시 훑으면 이차다.
    ///
    /// 기본 (CI): 문단 4,000개 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 20,000개 실측.
    final class TablePageEndCutPerformanceTests: XCTestCase {
        func testCuttingACellIsLinearInParagraphCount() throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let count = full ? 20000 : 4000
            let row = try Self.row(paragraphCount: count)
            let clock = ContinuousClock()
            let start = clock.now
            // 문단 대부분을 지나 자른다 — 앞쪽에서 멈추면 훑는 비용이 드러나지 않는다.
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                rows: [row][...], remaining: row.rowFrame.height - 100
            ))
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print(
                "HWP_PERF table page-end cut: paragraphs=\(count) "
                    + "time=\(String(format: "%.3f", seconds))s"
            )
            let top = fill.segment.flatMap(\.cells).flatMap(\.paragraphs).count
            let bottom = fill.replacements.flatMap(\.cells).flatMap(\.paragraphs).count
            expect(top) > count - 20
            expect(top + bottom) == count
            expect(seconds) < (full ? 3.0 : 1.5)
        }

        /// 한 칸을 쪽마다 다시 갈라도 남은 문단을 베끼거나 옮기지 않는다 (PR 리뷰) — 베끼면 쪽 수 × 문단 수가 된다.
        func testCarryingALongCellDoesNotCopyTheRemainingParagraphs() throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let count = full ? 20000 : 8000
            var row = try Self.row(paragraphCount: count, hasNestedTables: false)
            let clock = ContinuousClock()
            let start = clock.now
            var fragmentCount = 0
            var carried = 0
            while true {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                    rows: [row][...], remaining: 50
                ))
                fragmentCount += 1
                carried += fill.segment.flatMap(\.cells).flatMap(\.paragraphs).count
                guard let rest = fill.replacements.first else { break }
                row = rest
            }
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print(
                "HWP_PERF table cell carried: paragraphs=\(count) fragments=\(fragmentCount) "
                    + "time=\(String(format: "%.3f", seconds))s"
            )
            expect(carried) == count
            expect(fragmentCount) >= count / 3
            expect(seconds) < (full ? 3.0 : 1.5)
        }

        /// 표 끝까지 뻗은 병합 칸이 많아도 조각마다 남은 행 전부를 다시 훑지 않는다 (PR 리뷰) — 칸마다 덮는 마지막
        /// 행을 앞에서부터 찾으면 칸 수 × 행 수 × 쪽 수가 된다.
        func testCarryingSpansDoesNotRescanTheRemainingRows() throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let rowCount = full ? 20000 : 4000
            var rows = try Self.spannedRows(rowCount: rowCount, spanCount: 39)
            let clock = ContinuousClock()
            let start = clock.now
            var cursor = 0
            var fragmentCount = 0
            while cursor < rows.count {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                    rows: rows[cursor...], remaining: 100
                ))
                cursor += fill.consumed
                rows.replaceSubrange(
                    cursor ..< cursor + fill.replacements.count, with: fill.replacements
                )
                fragmentCount += 1
            }
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print(
                "HWP_PERF table spans carried: rows=\(rowCount) fragments=\(fragmentCount) "
                    + "time=\(String(format: "%.3f", seconds))s"
            )
            expect(fragmentCount) >= rowCount / 5
            expect(seconds) < (full ? 10.0 : 3.0)
        }

        /// 20pt 행 `rowCount`개 — 첫 열은 행마다 한 칸이고 나머지 `spanCount`열은 첫 행에서 표 끝까지 뻗은 칸이다.
        private static func spannedRows(rowCount: Int, spanCount: Int) throws -> [HwpTableRowFrame] {
            let model = try XCTUnwrap(Self.row(paragraphCount: 1).cells.first)
            let line = try XCTUnwrap(model.paragraphs.first)
            func cell(row: Int, column: Int, rowSpan: Int) -> HwpTableCellFrame {
                let frame = CGRect(
                    x: CGFloat(column) * 10, y: CGFloat(row) * 20,
                    width: 10, height: CGFloat(rowSpan) * 20
                )
                return HwpTableCellFrame(
                    cellFrame: frame, row: row, column: column, rowSpan: rowSpan, columnSpan: 1,
                    paragraphs: [HwpLaidOutParagraph(
                        attributedString: line.attributedString, frame: line.frame,
                        rect: CGRect(origin: frame.origin, size: line.rect.size),
                        paragraphId: UInt32(row), hyperlinkURL: nil, heightIsMeasured: true
                    )],
                    borders: model.borders, fillColor: nil,
                    nestedTables: [], images: [], shapes: [], textboxes: []
                )
            }
            return (0 ..< rowCount).map { row in
                HwpTableRowFrame(
                    rowFrame: CGRect(x: 0, y: CGFloat(row) * 20, width: 400, height: 20),
                    cells: [cell(row: row, column: 0, rowSpan: 1)] + (row > 0 ? [] : (
                        1 ... spanCount
                    ).map { cell(row: 0, column: $0, rowSpan: rowCount) })
                )
            }
        }

        /// 한 줄짜리 문단 `paragraphCount`개와, 문단마다 하나씩 붙은 중첩 표를 담은 한 칸 행.
        private static func row(
            paragraphCount: Int, hasNestedTables: Bool = true
        ) throws -> HwpTableRowFrame {
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [1000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("줄")]]]
            )
            let laidOut = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get()
            let cell = try XCTUnwrap(laidOut.rows.first?.cells.first)
            let pitch: CGFloat = 20
            let frame = CGRect(
                x: 0, y: 0, width: cell.cellFrame.width, height: CGFloat(paragraphCount) * pitch
            )
            let line = try XCTUnwrap(cell.paragraphs.first)
            let paragraphs = (0 ..< paragraphCount).map { index in
                HwpLaidOutParagraph(
                    attributedString: line.attributedString, frame: line.frame,
                    rect: line.rect.offsetBy(dx: 0, dy: CGFloat(index) * pitch),
                    paragraphId: UInt32(index), hyperlinkURL: nil, heightIsMeasured: true
                )
            }
            let nested = (0 ..< (hasNestedTables ? paragraphCount : 0)).map { index in
                HwpNestedTableFrame(
                    rect: CGRect(x: 0, y: CGFloat(index) * pitch + 16, width: 10, height: 2),
                    table: HwpTableFrame(
                        outerFrame: CGRect(x: 0, y: 0, width: 10, height: 2), rows: [],
                        borderColor: laidOut.borderColor, borderWidth: 0
                    ),
                    controlInstanceId: 0,
                    // 감싼 링크 조회는 서수가 있는 개체만 문단을 훑는다 (`wrapperHyperlinkIndex`).
                    controlIndex: 0,
                    paragraphId: UInt32(index)
                )
            }
            return HwpTableRowFrame(rowFrame: frame, cells: [HwpTableCellFrame(
                cellFrame: frame, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                paragraphs: paragraphs, borders: cell.borders, fillColor: nil,
                nestedTables: nested, images: [], shapes: [], textboxes: []
            )])
        }
    }
#endif
