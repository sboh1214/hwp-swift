import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 각주까지는 안 들어가는 표를 어디서 끝낼지 찾는 비용 (PR 리뷰). 끝낼 수 없는 행이 이어져도 그 앞의 각주를 행마다 모두
    /// 다시 재지 않는다.
    ///
    /// 기본 (CI): 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 큰 크기 실측.
    final class TableNoteCutPerformanceTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        private static let isFull = ProcessInfo.processInfo.environment["HWP_PERF"] != nil

        /// 각주가 없으면 한 쪽에 들어가지만 각주까지는 안 들어가는 제목 묶음과, 가르지 못하는 병합 칸
        func testUnsplittableNotedRowsAreNotMeasuredOneByOne() async throws {
            let count = Self.isFull ? 4000 : 800
            for isHeader in [true, false] {
                let lines = try Support.lines("행", count).map {
                    try Support.noted($0, "주", lineCount: 1)
                }
                let host = try Support.host(
                    rowHeights: Array(repeating: 1700, count: count), cells: lines.map { [$0] },
                    headerRowCount: isHeader ? count - 1 : 0
                ) { table in
                    guard !isHeader else { return }
                    table.tableProperty.columnCount = 2
                    var span = table.cellArray[0]
                    span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: 1, rowAddress: 0, rowSpan: UInt16(count), width: 5000,
                        height: CoreHwp.HWPUNIT(1700 * count)
                    )
                    span.paragraphArray[0].ctrlHeaderArray = [
                        .genShapeObject(HwpSynthetic.inlinePictureObject(
                            width: 3000, height: CoreHwp.HWPUNIT(1700 * count - 1000), binItemId: 1
                        )),
                    ]
                    table.cellArray.insert(span, at: 1)
                }
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: UInt32(1700 * count + 14170), bodyParagraphs: [host]
                )
                let clock = ContinuousClock()
                let start = clock.now
                let page = try await paginator.page(at: 0)
                let elapsed = clock.now - start
                print("HWP_PERF noted rows: header=\(isHeader) rows=\(count) time=\(elapsed)")
                expect(page).toNot(beNil())
                expect(elapsed) < .seconds(Self.isFull ? 60 : 10)
            }
        }

        /// 단이 많은 쪽의 '셀 단위로 나눔' 표는 단마다 뒤 단들을 내다보며 각주를 잰다 — 그때마다 각주 없는 칸까지 모두 다시
        /// 훑으면 한 쪽의 조판이 단 수의 세제곱으로 는다.
        func testManyColumnsDoNotRescanTheTableForNotes() async throws {
            let columnCount = Self.isFull ? 128 : 64
            let rowCount = 30 * columnCount
            let lines = try (0 ..< rowCount).map { row in
                let line = try HwpSynthetic.textParagraph("")
                return row == rowCount - 1 ? try Support.noted(line) : line
            }
            let host = try Support.host(
                rowHeights: Array(repeating: 1500, count: rowCount), cells: lines.map { [$0] },
                pageBreakProperty: 1
            )
            let paginator = HwpPaginator(
                sections: [HwpSynthetic.section(
                    firstParagraphControls: [
                        .section(HwpSynthetic.sectionDef(pageHeight: 60000)),
                        .column(HwpSynthetic.column(count: columnCount, spacing: 0)),
                    ],
                    bodyParagraphs: [host]
                )],
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            let clock = ContinuousClock()
            let start = clock.now
            _ = try await paginator.page(at: 0)
            let elapsed = clock.now - start
            print("HWP_PERF many columns: columns=\(columnCount) time=\(elapsed)")
            expect(elapsed) < .seconds(Self.isFull ? 12 : 4)
        }

        /// 갈린 각주가 있는 칸이 행 차례로 저장되지 않은 표는 들어가는 행을 아래부터 하나씩 찾는다 — 바닥마다 조각을 다시
        /// 만들지 않는다 (PR 리뷰).
        func testUnorderedCellsDoNotRebuildThePieceForEachRow() async throws {
            func elapsed(storesInRowOrder: Bool) async throws -> Duration {
                let clock = ContinuousClock()
                let start = clock.now
                // 쪽의 높이는 200인치까지다. 둘째 행의 각주가 그 반을 차지한다.
                let pages = try await HwpTableStoredOrderNoteTests.pages(
                    columns: 1, pageHeight: 1_440_000, rowHeight: 600, rowCount: 1500, longRow: 0,
                    splitRow: 1, longLines: 2, splitLines: 600, storesInRowOrder: storesInRowOrder
                )
                let elapsed = clock.now - start
                let rows = Support.tables(on: try XCTUnwrap(pages.first)).flatMap(\.table.rows).count
                expect(rows) < 1000
                return elapsed
            }
            let ordered = try await elapsed(storesInRowOrder: true)
            let unordered = try await elapsed(storesInRowOrder: false)
            print("HWP_PERF unordered notes: ordered=\(ordered) unordered=\(unordered)")
            // 바닥마다 조각을 다시 만들면 네 배쯤 든다.
            expect(unordered) < ordered * 2 + .milliseconds(500)
        }

        /// 각주가 있는지 조각마다 표의 칸을 모두 다시 훑지 않는다 (PR 리뷰).
        func testPiecesDoNotRescanTheTableForNotes() async throws {
            let rowCount = Self.isFull ? 4000 : 1500
            func elapsed(lastCell lineCount: Int, pageBreak: UInt32) async throws -> Duration {
                var cells = try Support.lines("행", rowCount).map { [$0] }
                cells.append(try Support.lines("줄", lineCount))
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: [try Support.host(
                        rowHeights: Array(repeating: 15000, count: rowCount) + [3000], cells: cells,
                        pageBreakProperty: pageBreak
                    )]
                )
                let clock = ContinuousClock()
                let start = clock.now
                _ = try await paginator.page(at: rowCount / 2)
                return clock.now - start
            }
            for pageBreak in [1, 2] as [UInt32] {
                let long = Self.isFull ? 30000 : 12000
                let small = try await elapsed(lastCell: 1, pageBreak: pageBreak)
                let large = try await elapsed(lastCell: long, pageBreak: pageBreak)
                print("HWP_PERF note scan: 나눔=\(pageBreak) small=\(small) large=\(large)")
                // 마지막 칸의 조판은 1초 안쪽이다. 조각마다 훑으면 열 배가 든다.
                expect(large).to(
                    beLessThan((small + .seconds(Self.isFull ? 4 : 2)) * 2), description: "나눔 \(pageBreak)"
                )
            }
        }
    }
#endif
