import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 있는 표의 조각에 행을 얼마나 싣는지.
    final class HwpCaptionedRowFitTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame

        /// 앞 행 뒤에 오는 묶음도 꼭 맞으면 소수점 오차가 있어도 앞 행과 함께 놓는다.
        func testRoundingKeepsMergedCellsWithThePrecedingRow() async throws {
            for step in 0 ..< 140 {
                let (first, second) = (4005 + UInt32(step) * 7, 6020 + UInt32(step) * 11)
                let gap = 1000 + CoreHwp.HWPUNIT16(step)
                // 앞 글줄은 16pt, 캡션은 10pt, 위·아래 여백은 3.33pt다.
                let total = UInt32((content.height * 100).rounded()) - 3266 - UInt32(gap)
                let heights = [first, second, total - first - second]
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: heights,
                    cellParagraphs: try (0 ..< 3).map { row in
                        try ["왼", "오"].map { [try HwpSynthetic.textParagraph("\($0)\(row)")] }
                    }
                ), treatAsChar: false, margins: [0, 0, 333, 333])
                table.cellArray[2].header.cellProperty?.rowSpan = 2
                table.cellArray[2].header.cellProperty?.height = heights[1] + heights[2]
                table.cellArray.remove(at: 4)
                table.caption = Support.caption(.top, gap: gap)
                let tables = try await Support.pages([Support.host(table)])
                    .flatMap(Support.placed).filter { $0.kind == .table }
                expect(tables.map(\.rowCount)).to(equal([3]), description: "\(step)")
            }
        }
    }
#endif
