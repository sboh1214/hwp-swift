import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if os(macOS) || os(iOS)
    /// 단보다 긴 합친 칸으로 시작하는 캡션 표. 캡션이 없는 표처럼 행마다 갈리고 남은 자리를 채운다.
    final class HwpCaptionedLongMergeTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 20pt 행 60개. 왼쪽 칸은 첫 행부터 끝까지 이어진다.
        private func table(
            noteRow: Int, noteLines: Int = 1, mergedLines: Int = 1, _ caption: CoreHwp.HwpCaption?
        ) throws -> CoreHwp.HwpTable {
            let note = try (0 ..< noteLines).map { try HwpSynthetic.textParagraph("각주\($0)") }
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000, rowHeights: Array(repeating: 2000, count: 60),
                cellParagraphs: try (0 ..< 60).map { row in
                    [try (0 ..< mergedLines).map { try HwpSynthetic.textParagraph("왼\(row)-\($0)") }, [
                        try row == noteRow
                            ? Support.noted("오\(row)", note: note)
                            : HwpSynthetic.textParagraph("오\(row)"),
                    ]]
                }
            ), treatAsChar: false)
            table.cellArray[0].header.cellProperty?.rowSpan = 60
            table.cellArray[0].header.cellProperty?.height = 120_000
            table.cellArray = table.cellArray.enumerated()
                .filter { $0.offset == 0 || $0.offset % 2 == 1 }.map(\.element)
            table.caption = caption
            return table
        }

        /// 첫 쪽 첫 단에 실린 행의 수.
        private func rowsInFirstColumn(
            noteRow: Int, columns: Int, _ caption: CoreHwp.HwpCaption?
        ) async throws -> Int {
            let column = CoreHwp.HwpCtrlId.column(HwpSynthetic.column(count: columns, spacing: 1000))
            let pages = try await Support.pages(in: [HwpSynthetic.section(
                firstParagraphControls: [.section(HwpSynthetic.sectionDef())] + (columns > 1 ? [column] : []),
                bodyParagraphs: [Support.host(table(noteRow: noteRow, caption), suffix: "")]
            )])
            let tables = Support.placed(on: try XCTUnwrap(pages.first)).filter { $0.kind == .table }
            let left = try XCTUnwrap(tables.map(\.frame.minX).min())
            return tables.filter { abs($0.frame.minX - left) < 1 }.map(\.rowCount).reduce(0, +)
        }

        /// 합친 칸의 아래로 뻗은 자리는 같은 단에 이어 싣는 행의 각주를 막지 않는다.
        func testNoteBesideALongMergedCellLeavesTheRowsOnThePage() async throws {
            for noteRow in [1, 5] {
                let plain = try await rowsInFirstColumn(noteRow: noteRow, columns: 1, nil)
                expect(plain) > 30
                for direction in [Support.Direction.top, .bottom, .left] {
                    let rows = try await rowsInFirstColumn(noteRow: noteRow, columns: 1, Support.caption(direction))
                    expect(rows).to(beGreaterThanOrEqualTo(plain - 2), description: "\(noteRow) \(direction)")
                }
            }
        }

        /// 합친 칸의 글이 조각 아래로 내려오면 이어 싣는 행의 각주가 그 글을 덮지 않는다.
        func testNoteDoesNotCoverTheTextOfALongMergedCell() async throws {
            for direction in [Support.Direction.top, .bottom, .left] {
                let table = try table(noteRow: 1, noteLines: 12, mergedLines: 38, Support.caption(direction))
                let pages = try await Support.pages([Support.host(table, suffix: "")])
                let page = try XCTUnwrap(pages.first)
                let text = page.blocks.flatMap { block -> [CGFloat] in
                    guard case let .table(frame) = block.payload else { return [] }
                    return frame.rows.flatMap(\.cells).filter { $0.rowSpan > 1 }.flatMap(\.paragraphs)
                        .map { block.frame.minY + $0.rect.maxY }
                }
                let bottom = try XCTUnwrap(text.max())
                expect(bottom) > 600
                let notes = page.blocks.filter { $0.kind == .footnote }.map(\.frame.minY)
                expect(notes.min() ?? .infinity).to(beGreaterThan(bottom - 0.5), description: "\(direction)")
                let all = pages.flatMap(\.blocks).filter { $0.kind == .footnote }
                expect(all.count).to(beGreaterThanOrEqualTo(12), description: "\(direction)")
            }
        }

        /// 합친 칸 때문에 끝낸 조각 아래에는 다음 행을 잇는다.
        func testLongMergedCellFillsTheFirstColumn() async throws {
            let plain = try await rowsInFirstColumn(noteRow: 40, columns: 2, nil)
            expect(plain) > 25
            for direction in [Support.Direction.top, .bottom] {
                let rows = try await rowsInFirstColumn(noteRow: 40, columns: 2, Support.caption(direction))
                expect(rows).to(beGreaterThan(25), description: "\(direction)")
            }
        }

        /// 캡션이 없는 표는 제목 행 사이에서 쪽을 넘겨도 종전대로 제목을 모두 되풀이한다.
        func testUncaptionedTableRepeatsTheHeaderAfterABreakInsideIt() async throws {
            func texts(_ caption: CoreHwp.HwpCaption?) async throws -> [String] {
                let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [2000, 10000] + Array(repeating: 2000, count: 60),
                    property: 2 | 1 << 2, headerRowCount: 2,
                    cellParagraphs: try (0 ..< 62).map {
                        [[try HwpSynthetic.textParagraph($0 < 2 ? "제목\($0)" : "칸 \($0)")]]
                    }
                ), treatAsChar: false)
                table.caption = caption
                // 첫 제목(20pt)만 들어갈 자리를 남긴다.
                let before = try (0 ..< Int((content.height - 40) / 16) - 1).map {
                    try HwpSynthetic.textParagraph("앞 \($0)")
                }
                return try await Support.pages(before + [Support.host(table)])
                    .flatMap(Support.placed).filter { $0.kind == .table }.map(\.text)
            }
            let plain = try await texts(nil)
            expect(plain.first) == "제목0"
            expect(plain.dropFirst().first).to(beginWith("제목0제목1"))
        }
    }
#endif
