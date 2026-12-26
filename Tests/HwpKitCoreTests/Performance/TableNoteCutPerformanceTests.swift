import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 마지막 쪽에서 그치는 표가 어느 행까지 제 각주와 함께 그릴지 찾는 비용 (PR 리뷰). 끝낼 수 없는 행이 이어지면 후보마다
    /// 그 앞의 각주를 모두 다시 재지 않는다.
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
                await paginator.overrideMaximumPages(1)
                let clock = ContinuousClock()
                let start = clock.now
                let page = try await paginator.page(at: 0)
                let elapsed = clock.now - start
                print("HWP_PERF noted rows: header=\(isHeader) rows=\(count) time=\(elapsed)")
                expect(page).toNot(beNil())
                expect(elapsed) < .seconds(Self.isFull ? 60 : 10)
            }
        }
    }
#endif
