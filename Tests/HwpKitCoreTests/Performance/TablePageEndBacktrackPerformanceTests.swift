import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 병합 칸이나 떨어져 놓인 개체가 많은 표를 쪽 끝에서 가르는 비용 (PR 리뷰).
    ///
    /// 기본 (CI): 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 다섯 배 크기 실측.
    final class TablePageEndBacktrackPerformanceTests: XCTestCase {
        /// 가를 수 없는 병합 칸 때문에 조각의 끝을 앞 행으로 물리는 비용은 행 수에 비례한다 — 두 행짜리 칸이 엇갈려
        /// 이어지면 한 행씩 물러나므로, 그때마다 앞 행을 모두 훑으면 이차다.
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

        /// 칸의 첫 문단에 걸고 칸 바닥까지 내려 놓은 그림이 많아도, 쪽마다 그 그림들을 다시 훑지 않는다. 조각에 담기는
        /// 순서는 원본 그대로다.
        func testObjectsFarBelowTheirAnchorsAreNotRescannedOnEveryPage() throws {
            let count = ProcessInfo.processInfo.environment["HWP_PERF"] != nil ? 20000 : 4000
            for interleaved in [false, true] {
                var row = try Self.displacedRow(count: count, interleaved: interleaved)
                let clock = ContinuousClock()
                let start = clock.now
                var orders: [[Int]] = []
                while true {
                    let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: [row][...], remaining: 50))
                    orders.append(fill.segment.flatMap(\.cells).flatMap(\.images).map(\.sourceOrder))
                    guard let rest = fill.replacements.first else { break }
                    row = rest
                }
                let seconds = (clock.now - start) / .seconds(1)
                print(
                    "HWP_PERF displaced objects: count=\(count) interleaved=\(interleaved) "
                        + "fragments=\(orders.count) time=\(seconds)s"
                )
                expect(orders.map { $0.sorted() }) == orders
                expect(orders.flatMap { $0 }.sorted()) == Array(0 ..< count * 2)
                expect(orders.last?.count) >= count
                expect(seconds) < Double(count) / 1000
            }
        }

        /// 글이 끝난 칸에 떠 있는 개체만 줄지어 남아도, 쪽마다 뒤의 개체를 모두 다시 훑지 않는다.
        func testFloatingObjectsLeftWithoutTextAreNotRescannedOnEveryPage() throws {
            let count = ProcessInfo.processInfo.environment["HWP_PERF"] != nil ? 20000 : 4000
            for isTable in [false, true] {
                var cell = try Self.floatingObjectsCell(count: count, isTable: isTable)
                let clock = ContinuousClock()
                let start = clock.now
                var orders: [Int] = []
                var fragmentCount = 0
                while true {
                    let pieces = HwpTableCellPieces(cell, cutAt: 50, sendsCrossing: true)
                    orders += pieces.top.images.map(\.sourceOrder)
                        + pieces.top.nestedTables.map(\.sourceOrder)
                    fragmentCount += 1
                    guard pieces.hasBottomContent else { break }
                    cell = pieces.bottomFrame(minY: 0, maxY: pieces.bottomHeight)
                }
                let seconds = (clock.now - start) / .seconds(1)
                print(
                    "HWP_PERF floating objects: count=\(count) isTable=\(isTable) "
                        + "fragments=\(fragmentCount) time=\(seconds)s"
                )
                expect(orders) == Array(0 ..< count)
                expect(fragmentCount) >= count / 5
                expect(seconds) < Double(count) / 1000
            }
        }

        /// 저마다 다른 행에서 끝나는 병합 칸들이 모두 제 끝 행을 늘려도, 칸마다 늘어난 행을 모두 다시 더하지 않는다.
        func testGrowingSpansEndingInDifferentRowsAreLinear() throws {
            // 칸 높이 상한(`HwpTableLayout.maximumCellHeight`)에 걸리지 않는 크기까지만 늘린다.
            let count = ProcessInfo.processInfo.environment["HWP_PERF"] != nil ? 8000 : 4000
            let rows = HwpTableRows(try Self.growingRows(count: count))
            let clock = ContinuousClock()
            let start = clock.now
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 50))
            var rest = rows
            fill.advance(&rest)
            let seconds = (clock.now - start) / .seconds(1)
            print("HWP_PERF growing spans: count=\(count) time=\(seconds)s")
            // 행마다 10pt씩 늘어난다 — 병합 칸은 저마다 덮는 행들과 함께 끝난다.
            let head = try XCTUnwrap(rest.first)
            for index in [10, count / 2, count - 1] {
                let cell = try XCTUnwrap(head.cells.first { $0.column == index + 1 })
                expect(cell.cellFrame.maxY)
                    .to(beCloseTo(rest.rowFrame(at: index).maxY, within: 0.01), description: "\(index)")
                expect(rest.rowFrame(at: index).height)
                    .to(beCloseTo(index == rest.startIndex ? head.rowFrame.height : 30, within: 0.01))
            }
            expect(seconds) < Double(count) / 2000
        }

        /// 20pt 문단 `count`개가 줄 안 그림을 하나씩 든 한 칸 행 — 그림 `count`개가 더 있고 그것들은 마지막 문단 옆까지
        /// 내려 놓였다. `interleaved`면 두 그림이 번갈아 온다.
        private static func displacedRow(count: Int, interleaved: Bool) throws -> HwpTableRowFrame {
            let model = try model()
            let line = try XCTUnwrap(model.paragraphs.first)
            let frame = CGRect(x: 0, y: 0, width: 400, height: CGFloat(count) * 20)
            var placement = HwpTableCellContentPlacement()
            func image(_ order: Int, y: Int) -> HwpCellImage {
                HwpCellImage(
                    rect: CGRect(x: 0, y: y, width: 5, height: 5), binItemId: 1, style: nil,
                    sourceOrder: order, controlInstanceId: 0, controlIndex: 0, paragraphId: 0
                )
            }
            let images = (0 ..< count * 2).map { order in
                let isLine = interleaved ? order % 2 == 1 : order >= count
                let index = interleaved ? order / 2 : order % count
                if isLine {
                    placement.lineObjects[order] = .init(paragraph: index, line: 0)
                }
                return image(order, y: isLine ? index * 20 + 1 : count * 20 - 10)
            }
            return HwpTableRowFrame(rowFrame: frame, cells: [HwpTableCellFrame(
                cellFrame: frame, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                paragraphs: (0 ..< count).map { paragraph(line, y: CGFloat($0) * 20) },
                borders: model.borders, fillColor: nil,
                nestedTables: [], images: images, shapes: [], textboxes: []
            ).withContentPlacement(placement)])
        }

        /// 한 줄 문단에 걸고 10pt마다 하나씩 아래로 내려 놓은 5pt 그림이나 중첩 표 `count`개를 든 칸
        private static func floatingObjectsCell(
            count: Int, isTable: Bool
        ) throws -> HwpTableCellFrame {
            let model = try model()
            let line = try XCTUnwrap(model.paragraphs.first)
            let frame = CGRect(x: 0, y: 0, width: 400, height: CGFloat(count) * 10 + 60)
            func rect(_ order: Int) -> CGRect {
                CGRect(x: 0, y: CGFloat(order) * 10 + 55, width: 5, height: 5)
            }
            let empty = HwpTableFrame(
                outerFrame: CGRect(x: 0, y: 0, width: 5, height: 5), rows: [],
                borderColor: HwpRGBColor(red: 0, green: 0, blue: 0), borderWidth: 0
            )
            return HwpTableCellFrame(
                cellFrame: frame, row: 0, column: 0, rowSpan: 2, columnSpan: 1,
                paragraphs: [paragraph(line, y: 0)], borders: model.borders, fillColor: nil,
                nestedTables: (0 ..< (isTable ? count : 0)).map { order in
                    var table = HwpNestedTableFrame(
                        rect: rect(order), table: empty, controlInstanceId: 0, sourceOrder: order
                    )
                    table.overlay = .init(
                        paragraph: 0, offsetY: rect(order).minY, bottomMargin: 0
                    )
                    return table
                },
                images: (0 ..< (isTable ? 0 : count)).map { order in
                    HwpCellImage(
                        rect: rect(order), binItemId: 1, style: nil, sourceOrder: order,
                        controlInstanceId: 0, controlIndex: 0, paragraphId: 0
                    )
                },
                shapes: [], textboxes: []
            )
        }

        /// 20pt 행 `count`개 — 첫 행에서 시작하는 병합 칸 `count`개가 차례로 한 행씩 더 덮고, 칸마다 내용이 덮는 행들보다
        /// 행마다 10pt씩 더 높다.
        private static func growingRows(count: Int) throws -> [HwpTableRowFrame] {
            let model = try model()
            let line = try XCTUnwrap(model.paragraphs.first)
            func cell(row: Int, column: Int, rowSpan: Int) -> HwpTableCellFrame {
                let height = CGFloat(rowSpan) * 20
                return HwpTableCellFrame(
                    cellFrame: CGRect(
                        x: CGFloat(column) * 10, y: CGFloat(row) * 20, width: 10, height: height
                    ),
                    row: row, column: column, rowSpan: rowSpan, columnSpan: 1,
                    paragraphs: rowSpan > 1
                        ? [paragraph(line, y: 0), paragraph(line, y: 50)]
                        : [paragraph(line, y: CGFloat(row) * 20)],
                    borders: model.borders, fillColor: nil, nestedTables: [],
                    images: rowSpan > 2 ? [HwpCellImage(
                        rect: CGRect(x: 0, y: 50, width: 5, height: height * 1.5 - 50),
                        binItemId: 1, style: nil, sourceOrder: 0, controlInstanceId: 0,
                        controlIndex: 0, paragraphId: 0
                    )] : [],
                    shapes: [], textboxes: []
                )
            }
            return (0 ..< count).map { row in
                HwpTableRowFrame(
                    rowFrame: CGRect(x: 0, y: CGFloat(row) * 20, width: 400, height: 20),
                    cells: [cell(row: row, column: 0, rowSpan: 1)] + (row > 0 ? [] : (1 ..< count).map {
                        cell(row: 0, column: $0 + 1, rowSpan: $0 + 1)
                    })
                )
            }
        }

        private static func paragraph(_ line: HwpLaidOutParagraph, y: CGFloat) -> HwpLaidOutParagraph {
            HwpLaidOutParagraph(
                attributedString: line.attributedString, frame: line.frame,
                rect: CGRect(origin: CGPoint(x: 0, y: y), size: line.rect.size),
                paragraphId: 0, hyperlinkURL: nil, heightIsMeasured: true
            )
        }

        private static func model() throws -> HwpTableCellFrame {
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [1000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("줄")]]]
            )
            return try XCTUnwrap(HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows.first?.cells.first)
        }

        /// 1pt 행들 — 앞의 `freeRowCount`행 뒤로는 행마다 다음 행까지 덮는 칸이 있고, 그 칸의 그림이 표 끝까지 내려온다.
        /// `spansWholeTable`이면 첫 행에 표 끝까지 뻗은, 가를 수 있는 칸이 하나 더 있다.
        private static func staggeredRows(
            rowCount: Int, freeRowCount: Int, spansWholeTable: Bool
        ) throws -> [HwpTableRowFrame] {
            let model = try model()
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
