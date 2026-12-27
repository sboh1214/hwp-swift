import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 병합 칸들이 다 덮어 시작하는 칸이 없는 행 — 앞 행과 한 행처럼 이어진다. 그 앞 행의 높이는 내용과 상관없이 1pt가 되기도
    /// 해서, 거기서 가르면 빈 띠와 각주만 남고 글은 다음 쪽으로 간다 (PR 리뷰).
    final class HwpTableCoveredRowTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 칸 하나 — 시작 행, 행 수, 각주의 줄 수
        private typealias Cell = (row: Int, count: Int, note: Int)

        /// 열마다 칸들을 준 '셀 단위로 나눔' 표. 칸의 글은 `행.열` 한 줄이다.
        private static func host(
            _ heights: [Int], columns: [[Cell]], wrap: CoreHwp.HwpCommonCtrlTextWrap = .topAndBottom,
            headerRowCount: Int = 0
        ) throws -> CoreHwp.HwpParagraph {
            try Support.host(
                rowHeights: heights.map { CoreHwp.HWPUNIT($0 * 100) },
                cells: Support.lines("칸", heights.count).map { [$0] },
                pageBreakProperty: 1, headerRowCount: headerRowCount, textWrap: wrap
            ) { table in
                let model = table.cellArray[0]
                table.commonCtrlProperty.marginArray = [283, 283, 0, 0]
                table.tableProperty.columnCount = UInt16(columns.count)
                table.cellArray = columns.enumerated().flatMap { column, cells in
                    cells.map { (column, $0) }
                }.sorted { ($0.1.row, $0.0) < ($1.1.row, $1.0) }.map { column, cell in
                    var copy = model
                    let height = heights[cell.row ..< cell.row + cell.count].reduce(0, +)
                    copy.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: UInt16(column), rowAddress: UInt16(cell.row),
                        rowSpan: UInt16(cell.count), width: 5000, height: CoreHwp.HWPUNIT(height * 100)
                    )
                    let text = (try? HwpSynthetic.textParagraph("\(cell.row).\(column)"))
                        ?? CoreHwp.HwpParagraph()
                    copy.paragraphArray = [
                        cell.note > 0 ? (try? Support.noted(text, lineCount: cell.note)) ?? text : text,
                    ]
                    return copy
                }
            }
        }

        private static func pages(
            segments: Int? = nil, _ paragraphs: [CoreHwp.HwpParagraph]
        ) async throws -> [HwpPage] {
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: 1, pageHeight: 30000, bodyParagraphs: paragraphs
            )
            if let segments { await paginator.overrideMaximumTableSegments(segments) }
            var pages: [HwpPage] = []
            while pages.count < 20, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        /// 조각마다 글이 있고, 각주는 그 칸의 글이 시작하는 쪽에 실리며, 조각이 각주를 덮지 않는다.
        private static func expectText(
            of noted: String?, in pages: [HwpPage], _ label: String
        ) {
            for page in pages {
                let texts = Support.cellTexts(on: page).map { $0.filter { $0 != "\r" } }
                let top = page.blocks.compactMap { block -> CGFloat? in
                    guard case let .footnote(note)? = block.payload else { return nil }
                    return min(block.frame.minY, note.separatorLine.minY)
                }.min() ?? Support.bodyBottom(of: page)
                for piece in Support.tables(on: page) {
                    expect(piece.frame.height).to(beGreaterThan(9), description: label)
                    expect(piece.frame.maxY).to(beLessThanOrEqualTo(top + 0.5), description: label)
                }
                if let noted, !Support.notes(on: page).isEmpty {
                    expect(texts).to(contain(noted), description: label)
                }
            }
        }

        /// 두 행을 덮은 칸 하나뿐인 묶음은 그 사이에서 갈리지 않는다.
        func testAPairOfCoveredRowsIsOneRow() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for (heights, note) in [([20, 70, 60], 4), ([20, 150, 50], 0), ([20, 150, 50], 1), ([20, 200, 90], 0)] {
                    let note = wrap == .topAndBottom ? note : 0
                    let pages = try await Self.pages([Self.host(
                        heights, columns: [[(0, 1, 0), (1, 2, note)]], wrap: wrap
                    )])
                    let label = "\(wrap), \(heights), 각주 \(note)"
                    Self.expectText(of: note > 0 ? "1.0" : nil, in: pages, label)
                    // 한 쪽에 들어가는 묶음은 한 조각이다.
                    if heights[1] + heights[2] <= 200, note == 0 {
                        expect(pages.flatMap { Support.tables(on: $0) }.count)
                            .to(beLessThanOrEqualTo(2), description: label)
                    }
                }
            }
        }

        /// 첫 행의 병합 칸이 첫 경계까지 한 줄도 못 보이면 그 아래에서 가른다 — 거기 담기는 뒤 행의 각주 자리도 비우고, 뒤가
        /// 없는 조각도 그렇다.
        func testABoundaryThatShowsNoTextIsSkipped() async throws {
            for segments in [nil, 1] as [Int?] {
                for note in [0, 3, 11] {
                    for lead in 0 ... 3 {
                        // 첫 열의 칸이 세 행을 덮고, 둘째 열의 칸은 둘째 행부터다: 첫 행은 1pt다.
                        let pages = try await Self.pages(segments: segments, Support.lines("앞", lead) + [Self.host(
                            [43, 44, 222], columns: [[(0, 3, note)], [(1, 2, 2)]]
                        )])
                        let label = "상한 \(String(describing: segments)), 각주 \(note), 앞 \(lead)줄"
                        Self.expectText(of: nil, in: pages, label)
                        let first = try XCTUnwrap(
                            pages.first { !Support.tables(on: $0).isEmpty }, label
                        )
                        expect(Support.cellTexts(on: first).map { $0.filter { $0 != "\r" } })
                            .to(contain("0.0"), description: label)
                    }
                }
            }
        }

        /// 칸이 끝나거나 시작하는 경계는 그대로 가르는 자리다.
        func testRowsWithTheirOwnCellsStayApart() {
            func row(_ index: Int, spans: [Int]) -> HwpTableRowFrame {
                HwpTableRowFrame(
                    rowFrame: CGRect(x: 0, y: CGFloat(index) * 10, width: 100, height: 10),
                    cells: spans.enumerated().map { column, span in
                        HwpTableCellFrame(
                            cellFrame: CGRect(
                                x: CGFloat(column) * 50, y: CGFloat(index) * 10, width: 50,
                                height: CGFloat(span) * 10
                            ),
                            row: index, column: column, rowSpan: span, columnSpan: 1, paragraphs: [],
                            borders: HwpBorderChainingTests.borders(), fillColor: nil
                        )
                    }
                )
            }
            // 0행: 칸 둘이 1행까지, 2행: 3행까지와 5행까지, 3행: 빈 행(첫 칸이 거기서 끝난다), 4·5행: 빈 행
            let rows = HwpTableRows(
                [row(0, spans: [2, 2]), row(1, spans: []), row(2, spans: [2, 4]), row(3, spans: []),
                 row(4, spans: []), row(5, spans: [])], joinsCovered: true
            )
            expect((0 ..< 6).map { rows.unitEnd(at: $0) }) == [1, 1, 3, 3, 5, 5]
            expect(rows.rowBottoms(within: 55)) == [20, 40]
            expect(HwpTableSplitter.minimumRowHeight(rows)) == 20
            expect(rows.prefix(1).unitEnd(at: 0)) == 0
        }
    }
#endif
