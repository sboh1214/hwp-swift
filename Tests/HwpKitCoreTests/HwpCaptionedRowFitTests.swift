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

        /// 캡션을 표에서 떼어야 하는 묶음은 앞 행과 한 조각에 놓는다 — 같은 단에서 갈라 제목을 두 번 그리지
        /// 않는다.
        func testMergedCellsThatDetachTheCaptionStayWithTheHeader() async throws {
            let lines = try (0 ..< 6).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            for margin in [CoreHwp.HWPUNIT16(0), 300] {
                for plainRows in [0, 2] {
                    let half = UInt32((content.height - 60 - CGFloat(plainRows) * 5) * 50)
                    let count = plainRows + 3
                    var table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 10000,
                        rowHeights: [1500] + Array(repeating: 500, count: plainRows) + [half, half],
                        property: 2 | 1 << 2, headerRowCount: 1,
                        cellParagraphs: try (0 ..< count).map { row in
                            try ["왼", "오"].map {
                                [try HwpSynthetic.textParagraph(row == 0 ? "\($0)제목" : "\($0)\(row)")]
                            }
                        }
                    ), treatAsChar: false, margins: [0, 0, margin, margin])
                    let merged = (count - 2) * 2
                    table.cellArray[merged].header.cellProperty?.rowSpan = 2
                    table.cellArray[merged].header.cellProperty?.height = half * 2
                    table.cellArray.remove(at: merged + 2)
                    table.caption = Support.caption(.bottom, paragraphs: lines)
                    let placed = try await Support.pages([Support.host(table)])
                        .map(Support.placed)
                    let name = "\(margin) \(plainRows)"
                    expect(placed.map { $0.map(\.kind) })
                        .to(equal([[.table], [.textbox]]), description: name)
                    expect(placed.first?.first?.rowCount).to(equal(count), description: name)
                }
            }
        }

        /// 캡션 자리를 거두고 조각을 다시 채워도, 다음 행이 들어갈 자리를 남기지 않는 높은 제목은 반복하지
        /// 않는다.
        func testRefilledFragmentDoesNotRepeatATallHeader() async throws {
            let lines = try (0 ..< 6).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            // 제목과 마지막 행에는 캡션과 한 쪽에 못 들어가는 줄이 있어 캡션 자리를 거둔다.
            let cells = try ["제목", "일", "이", "높음"].enumerated().map { row, text in
                guard row == 0 || row == 3 else { return [try HwpSynthetic.textParagraph(text)] }
                var tall = HwpSynthetic.paragraphWithInlineControl(prefix: text, suffix: "")
                tall.ctrlHeaderArray = [.genShapeObject(HwpSynthetic.inlineShapeObject(
                    width: 800, height: UInt32((content.height - 60) * 100)
                ))]
                return [tall]
            }
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000,
                rowHeights: [
                    UInt32((content.height - 20) * 100), 25000, 25000,
                    UInt32((content.height - 50) * 100),
                ],
                property: 2 | 1 << 2, headerRowCount: 1, cellParagraphs: cells.map { [$0] }
            ), treatAsChar: false)
            table.caption = Support.caption(.bottom, paragraphs: lines)
            let tables = try await Support.pages([Support.host(table)]).map { page in
                Support.placed(on: page).filter { $0.kind == .table }.map(\.text)
            }.filter { !$0.isEmpty }
            expect(tables.count) == 3
            expect(tables.dropFirst().first) == ["일이"]
        }
    }
#endif
