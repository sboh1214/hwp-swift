@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 병합 칸을 가를 행 경계를 찾는 비용(`HwpTableSplitter.lastRowBottom`)은 경계 수와 칸의 개체 수를 곱한 만큼 들지
    /// 않아야 한다 (PR 리뷰) — 막힌 경계는 어디에나 있을 수 있어 하나씩 보는데, 그때마다 칸의 개체를 모두 다시
    /// 늘어놓으면 그만큼 든다.
    ///
    /// 기본 (CI): 개체 2,000개 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 8,000개 실측.
    final class TableRowBoundaryPerformanceTests: XCTestCase {
        func testFindingARowBoundaryDoesNotRelistTheObjects() throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let count = full ? 8000 : 2000
            let rowCount = 1200
            func shape(height: UInt32) -> CoreHwp.HwpCtrlId {
                var shape = HwpSynthetic.floatingShapeObject(
                    width: 500, height: height, textWrap: .inFrontOfText
                )
                shape.commonCtrlProperty.propertyInfo.restrictInPage = true
                return .genShapeObject(shape)
            }
            // 큰 도형 하나가 모든 경계에 걸친다.
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = (0 ..< count).map { _ in shape(height: 10) }
                + [shape(height: 60000)]
            var table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: Array(repeating: 50, count: rowCount),
                cellParagraphs: (0 ..< rowCount).map { [$0 == 0 ? [anchor] : [], []] }
            )
            table.cellArray[0].header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 0, rowAddress: 0, rowSpan: UInt16(rowCount), width: 20000,
                height: UInt32(rowCount * 50)
            )
            table.cellArray = table.cellArray.enumerated()
                .filter { $0.offset == 0 || $0.offset % 2 == 1 }.map(\.element)
            let rows = try HwpTableRows(HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows)
            let height: CGFloat = 500
            expect(rows.rowBottoms(within: height).count) == 1000

            let clock = ContinuousClock()
            let start = clock.now
            let bottom = HwpTableSplitter.lastRowBottom(rows, within: height)
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print(
                "HWP_PERF table row boundary: objects=\(count) "
                    + "time=\(String(format: "%.3f", seconds))s"
            )
            expect(bottom).to(beNil())
            expect(seconds) < (full ? 2.0 : 1.0)
        }
    }
#endif
