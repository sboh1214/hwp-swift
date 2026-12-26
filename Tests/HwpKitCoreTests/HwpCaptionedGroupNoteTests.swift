import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션을 뗄지는 첫 덩어리와 그 각주가 온전한 단에 캡션과 함께 들어가는지로 정한다. 첫 단은 84pt, 뒤 단은
    /// 100pt고 한 줄짜리 첫 각주는 24pt를 쓴다.
    final class HwpCaptionedGroupNoteTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 두 칸짜리 표. `merged` 행부터 두 행의 첫 칸을 합치고 둘째 칸에 각주를 단다.
        private func table(
            _ heights: [CGFloat], merged: Int, headerRowCount: Int = 0,
            caption: Support.Direction, height: CGFloat
        ) throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000, rowHeights: heights.map { UInt32($0 * 100) },
                property: 2 | (headerRowCount > 0 ? 1 << 2 : 0), headerRowCount: headerRowCount,
                cellParagraphs: try heights.indices.map { row in
                    [[try HwpSynthetic.textParagraph("\(row)")], [
                        try row == merged ? Support.noted("", note: [HwpSynthetic.textParagraph("각주")])
                            : HwpSynthetic.textParagraph(""),
                    ]]
                }
            ), treatAsChar: false)
            table.cellArray[merged * 2].header.cellProperty?.rowSpan = 2
            table.cellArray[merged * 2].header.cellProperty?.height *= 2
            table.cellArray.remove(at: (merged + 1) * 2)
            // 캡션은 10pt 한 줄과 간격이다.
            table.caption = Support.caption(caption, gap: CoreHwp.HWPUNIT16((height - 10) * 100))
            return table
        }

        /// 쪽마다 놓인 것. 표의 조각은 행의 수다.
        private func placed(_ table: CoreHwp.HwpTable, columns: Int = 1) async throws -> [[String]] {
            let controls: [CoreHwp.HwpCtrlId] = [
                .section(HwpSynthetic.sectionDef(pageHeight: 19920)),
                .column(HwpSynthetic.column(count: columns, spacing: 1000)),
            ]
            return try await Support.pages(in: [HwpSynthetic.section(
                firstParagraphControls: Array(controls.prefix(columns)),
                bodyParagraphs: [Support.host(table, suffix: "")]
            )]).map { page in
                Support.placed(on: page).map { $0.kind == .table ? "\($0.rowCount)" : "캡션" }
            }
        }

        /// 떼어 놓을 위 캡션은 쪽을 넘기기 전에 놓는다.
        func testDetachedTopCaptionStaysOnThePageBefore() async throws {
            let table = try table([25, 25], merged: 0, caption: .top, height: 40)
            let placed = try await placed(table)
            expect(placed) == [["캡션"], ["2"]]
        }

        /// 다음 덩어리가 제 각주 때문에 캡션을 떼어 내면, 이 조각은 캡션 자리 없이 채운다.
        func testGroupWhoseNoteDetachesTheCaptionStaysWithTheHeader() async throws {
            let table = try table([14, 22.5, 22.5], merged: 1, headerRowCount: 1, caption: .bottom, height: 35)
            let placed = try await placed(table)
            expect(placed) == [["3"], ["캡션"]]
        }

        /// 제 각주 때문에 어느 단에서도 캡션을 떼는 덩어리도 뒤 단에 실릴 수 있다고 본다.
        func testLaterColumnHoldsTheGroupWhoseNoteDetachesTheCaption() async throws {
            let table = try table([20, 20, 20, 20, 35, 35], merged: 4, caption: .bottom, height: 18)
            let placed = try await placed(table, columns: 3)
            expect(placed.first?.compactMap(Int.init).reduce(0, +)) == 6
        }
    }
#endif
