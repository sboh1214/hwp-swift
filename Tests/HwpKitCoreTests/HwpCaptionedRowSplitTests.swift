import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 있는 표를 쪽에 나눌 때 합친 칸과 글줄이 조각 밖으로 넘치지 않는지.
    final class HwpCaptionedRowSplitTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame

        /// 두 칸짜리 행들. `plainRows` 뒤에 왼쪽은 첫 두 행, 오른쪽은 뒤 두 행을 합친 세 행이 온다.
        private func chained(plainRows: Int, height: UInt32) throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000, rowHeights: Array(repeating: height, count: plainRows + 3),
                cellParagraphs: try (0 ..< plainRows + 3).map { row in
                    try ["왼", "오"].map { [try HwpSynthetic.textParagraph("\($0)\(row)")] }
                }
            ), treatAsChar: false)
            let first = plainRows * 2
            for index in [first, first + 3] {
                table.cellArray[index].header.cellProperty?.rowSpan = 2
                table.cellArray[index].header.cellProperty?.height = height * 2
            }
            table.cellArray.remove(at: first + 5)
            table.cellArray.remove(at: first + 2)
            return table
        }

        /// 걸친 행이 서로 이어지는 합친 칸들은 한 덩어리다 — 하나만 들어가는 자리에 나눠 놓지 않는다.
        func testChainedMergedCellsStayTogether() async throws {
            func height(rows: CGFloat) -> UInt32 {
                UInt32((content.height - 10) * 100 / rows)
            }
            for direction in [Support.Direction.top, .bottom] {
                for (plainRows, height) in [
                    (0, height(rows: 3)), (1, height(rows: 3)), (1, height(rows: 4)),
                    (2, height(rows: 4)), (1, height(rows: 3.4)), (2, height(rows: 4.4)),
                    (5, height(rows: 7.3)), (20, height(rows: 10)),
                ] {
                    for leading in [0, 1, 3] {
                        var table = try chained(plainRows: plainRows, height: height)
                        table.caption = Support.caption(direction)
                        let before = try (0 ..< leading).map {
                            try HwpSynthetic.textParagraph("앞 \($0)")
                        }
                        let pages = try await Support.pages(before + [Support.host(table)])
                        let name = "\(direction) \(plainRows) \(height) \(leading)"
                        let blocks = pages.flatMap(\.blocks).filter { $0.kind == .table }
                        expect(blocks).notTo(beEmpty(), description: name)
                        for block in blocks {
                            guard case let .table(drawn) = block.payload else { continue }
                            expect(block.frame.maxY)
                                .to(beLessThanOrEqualTo(content.maxY + 0.01), description: name)
                            expect(drawn.rows.flatMap(\.cells).map(\.cellFrame.maxY).max()).to(
                                beLessThanOrEqualTo(block.frame.height + 0.01), description: name
                            )
                        }
                    }
                }
            }
        }

        /// 한 줄짜리 문단은 나누지 못한다 — 캡션이 남긴 자리에 안 들어가면 다음 쪽으로 보내고, 첫 줄부터
        /// 안 들어가면 캡션을 따로 놓는다.
        func testSingleLinesDoNotCrossThePageEnd() async throws {
            let lines = try (0 ..< Int(content.height / 16) - 4).map {
                try HwpSynthetic.textParagraph("캡션 \($0)")
            }
            let height = try await Support.single([Support.host(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.bottom, paragraphs: lines, gap: 0)),
                treatAsChar: false
            ))]).caption.frame.height
            // 캡션이 남긴 자리와 칸의 위 여백, 문단 수. 줄은 10~16pt다.
            for direction in [Support.Direction.top, .bottom] {
                for (room, padding, count) in [
                    (18, 1200, 1), (11, 1200, 1), (18, 0, 1), (30, 1200, 1),
                    (18, 0, 2), (18, 0, 4), (40, 0, 4), (40, 1200, 4), (18, 1200, 4), (24, 700, 3),
                ] as [(CGFloat, CoreHwp.HWPUNIT16, Int)] {
                    let words = (0 ..< count).map { "칸 \($0)" }
                    var table = HwpSynthetic.placed(try Support.table(
                        caption: Support.caption(
                            direction, paragraphs: lines,
                            gap: CoreHwp.HWPUNIT16((content.height - height - room) * 100)
                        ),
                        cell: words.map(HwpSynthetic.textParagraph)
                    ), treatAsChar: false)
                    table.cellArray[0].header.cellProperty?.height = 9000
                    table.cellArray[0].header.cellProperty?.marginArray = [0, 0, padding, 0]
                    table.cellArray[0].header.cellPropertyInfo.appliesInnerMargin = true
                    let pages = try await Support.pages([Support.host(table)])
                    let name = "\(direction) \(room) \(padding) \(count)"
                    var texts: [String] = []
                    for block in pages.flatMap(\.blocks) {
                        guard case let .table(drawn) = block.payload else { continue }
                        for paragraph in drawn.rows.flatMap(\.cells).flatMap(\.paragraphs) {
                            texts.append(Support.text(of: paragraph))
                            expect(block.frame.minY + paragraph.rect.minY + 10)
                                .to(beLessThanOrEqualTo(content.maxY + 0.01), description: name)
                            expect(paragraph.rect.minY + 10)
                                .to(beLessThanOrEqualTo(block.frame.height + 0.01), description: name)
                        }
                    }
                    expect(texts).to(equal(words), description: name)
                }
            }
        }
    }
#endif
