import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 자리를 비우고 남은 높이에서 행을 자를 때, 높이가 고르지 않은 줄과 칸을 다루는지.
    final class HwpCaptionedRowCutTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 본문의 위 끝. 한 단은 100pt다.
        private let top = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame.minY

        /// 높이 30pt인 개체가 글자처럼 놓인 문단.
        private func tall(prefix: String = "", suffix: String = "") -> CoreHwp.HwpParagraph {
            var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: prefix, suffix: suffix)
            paragraph.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 500, height: 3000)),
            ]
            return paragraph
        }

        /// 10pt 캡션이 `room`만큼 남긴 표의 쪽들.
        private func pages(
            _ table: CoreHwp.HwpTable, leaving room: CoreHwp.HWPUNIT16,
            paraShapes: [UInt32: CoreHwp.HwpParaShape] = [:]
        ) async throws -> [HwpPage] {
            var table = HwpSynthetic.placed(table, treatAsChar: false)
            table.caption = Support.caption(.top, gap: 9000 - room)
            return try await Support.pages(
                in: [Support.section(
                    [Support.host(table)], sectionDef: HwpSynthetic.sectionDef(pageHeight: 19920)
                )],
                index: HwpSynthetic.outlineIndex(paraShapes: paraShapes)
            )
        }

        /// 고정 줄 간격에서 첫 줄이나 가운데 줄이 마지막 줄보다 아래로 내려가도, 그 줄이 쪽 끝을 넘지 않게 자른다.
        func testTallLineDoesNotCrossThePageEnd() async throws {
            var shape = CoreHwp.HwpParaShape(
                property1: 1, marginLeft: 0, lineSpacing: 1600, tabDefId: 0, lineSpacing2: 1600
            )
            shape.property3 = 1
            for (prefix, suffix) in [("첫\n", "\n끝"), ("", "첫\n둘\n끝")] {
                for padding in [CoreHwp.HWPUNIT16(0), 400] {
                    for room in stride(from: CoreHwp.HWPUNIT16(1500), through: 6000, by: 300) {
                        var table = HwpSynthetic.table(
                            cellWidth: 10000, rowHeights: [9500],
                            cellParagraphs: [[[tall(prefix: prefix, suffix: suffix)]]]
                        )
                        table.cellArray[0].header.cellProperty?.marginArray = [0, 0, padding, 0]
                        table.cellArray[0].header.cellPropertyInfo.appliesInnerMargin = true
                        let pages = try await pages(table, leaving: room, paraShapes: [0: shape])
                        let name = "\(prefix.isEmpty) \(padding) \(room)"
                        var count = 0
                        for block in pages.flatMap(\.blocks) {
                            guard case let .table(drawn) = block.payload else { continue }
                            for paragraph in drawn.rows.flatMap(\.cells).flatMap(\.paragraphs) {
                                let lines = paragraph.frame.lines
                                count += lines.count
                                let bottom = lines.map { $0.origin.y - lines[0].origin.y + $0.boxHeight }
                                    .max() ?? 0
                                expect(block.frame.minY + paragraph.rect.minY + bottom)
                                    .to(beLessThanOrEqualTo(top + 100.01), description: name)
                            }
                        }
                        expect(count).to(equal(3), description: name)
                    }
                }
            }
        }

        /// 높은 줄이 아래쪽에 있는 칸은 첫 조각에서 자리를 안 쓴다. 다른 칸의 줄이 들어가면 캡션을 떼지 않는다.
        func testTallLineLowInAnotherCellKeepsTheCaption() async throws {
            for (height, column) in [(UInt32(12000), 0), (9500, 0), (9500, 1)] {
                var cells = [[try HwpSynthetic.textParagraph("위")], [tall()]]
                cells.swapAt(0, column)
                var table = HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [height], cellParagraphs: [cells]
                )
                table.cellArray[1 - column].header.propertyInfo.verticalAlignment = .bottom
                let placed = try await pages(table, leaving: 2500).map(Support.placed).filter { !$0.isEmpty }
                expect(placed.map { $0.map(\.kind) })
                    .to(equal([[.textbox, .table], [.table]]), description: "\(height) \(column)")
            }
        }
    }
#endif
