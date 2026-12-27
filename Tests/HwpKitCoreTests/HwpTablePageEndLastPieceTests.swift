import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// '셀 단위로 나눔' 표에 더 낼 조각이 없으면, 높이가 들어가는 행은 병합 칸을 가르고라도 모두 그리는가 (PR 리뷰).
    final class HwpTablePageEndLastPieceTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 표가 한 조각(`pieces`를 주면 그 수)에서 그치는 까닭
        private enum Limit: CaseIterable {
            case segments, pages, budget
        }

        private static func pages(
            columns: Int = 1, limit: Limit, pieces: Int = 1, _ paragraphs: [CoreHwp.HwpParagraph]
        ) async throws -> [HwpPage] {
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: columns, pageHeight: 30000, bodyParagraphs: paragraphs
            )
            switch limit {
            case .segments: await paginator.overrideMaximumTableSegments(pieces)
            case .pages: await paginator.overrideMaximumPages(pieces)
            case .budget: await paginator.overrideTableBudget(.init(floatingFragments: 0))
            }
            var pages: [HwpPage] = []
            while let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        /// 30pt 행 `rowCount`개의 첫 열에 글이 한 줄씩 있고, 그 뒤 열마다 병합 칸 하나(시작 행, 행 수)가 선다. `notes`는
        /// 각주를 다는 행이다.
        private static func host(
            rowCount: Int, spans: [(start: Int, count: Int)], notes: [Int] = [],
            wrap: CoreHwp.HwpCommonCtrlTextWrap
        ) throws -> CoreHwp.HwpParagraph {
            var cells = try Support.lines("행", rowCount).map { [$0] }
            for row in notes {
                cells[row][0] = try Support.noted(cells[row][0])
            }
            return try Support.host(
                rowHeights: Array(repeating: 3000, count: rowCount), cells: cells,
                pageBreakProperty: 1, textWrap: wrap
            ) { table in
                table.tableProperty.columnCount = UInt16(1 + spans.count)
                for (column, span) in spans.enumerated() {
                    var cell = table.cellArray[span.start]
                    cell.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: UInt16(1 + column), rowAddress: UInt16(span.start),
                        rowSpan: UInt16(span.count), width: 3000, height: 3000 * UInt32(span.count)
                    )
                    cell.paragraphArray = (try? Support.lines("병합 \(column)", 1)) ?? []
                    table.cellArray.append(cell)
                }
            }
        }

        private static func rowTexts(_ pages: [HwpPage]) -> [String] {
            pages.flatMap(Support.cellTexts(on:)).filter { $0.hasPrefix("행") }
        }

        private static func wraps(for limit: Limit) -> [CoreHwp.HwpCommonCtrlTextWrap] {
            limit == .budget ? [.inFrontOfText] : [.topAndBottom, .inFrontOfText]
        }

        /// 병합 칸이 조각의 끝을 넘는 행도 제 높이는 들어간다 — 그 앞에서 끝내면 남긴 행은 그려지지 않는다. 첫 쪽에는 구역
        /// 문단 아래로 30pt 행이 다섯 들어간다. 첫 병합 칸이 안 들어가는 글 앞으로 표는 다음 쪽에서 시작해 여섯이다.
        func testRowsWhoseSpanOverflowsAreDrawnInTheLastPiece() async throws {
            for limit in Limit.allCases {
                for wrap in Self.wraps(for: limit) {
                    for lead in 0 ... 4 {
                        for spans in [[(lead, 7)], [(lead, 2), (lead + 1, 6)]] {
                            let pages = try await Self.pages(limit: limit, [Self.host(
                                rowCount: lead + 7, spans: spans, wrap: wrap
                            )])
                            let startsLater = lead == 0 && wrap == .inFrontOfText && limit != .pages
                            expect(Self.rowTexts(pages).count).to(
                                equal(startsLater ? 6 : 5), description: "\(limit), \(wrap), 앞 \(lead)행, 병합 \(spans)"
                            )
                            // 조각에서 시작한 병합 칸의 글도 보이고, 칸은 조각 안에서 끝난다.
                            for piece in pages.flatMap({ Support.tables(on: $0) }) {
                                for cell in piece.table.rows.flatMap(\.cells) {
                                    expect(cell.paragraphs).toNot(beEmpty())
                                    expect(cell.cellFrame.maxY)
                                        .to(beLessThanOrEqualTo(piece.frame.height + 0.5))
                                }
                            }
                        }
                    }
                }
            }
        }

        /// 되풀이할 제목이나 바깥 여백 때문에만 안 들어가는 묶음은 마지막 조각에서도 가르지 않는다 — 그것부터 뺀다.
        func testTheLastPieceDropsItsHeaderAndMarginsBeforeCuttingAGroup() async throws {
            for limit in [Limit.segments, .pages] {
                for (wrap, isNoted) in [(.topAndBottom, false), (.topAndBottom, true), (.inFrontOfText, false)]
                    as [(CoreHwp.HwpCommonCtrlTextWrap, Bool)]
                {
                    // 단은 200.8pt, 제목은 40pt, 바깥 여백은 위아래로 2.83pt씩, 각주는 24.7pt다.
                    for height in stride(from: 140, through: isNoted ? 175 : 200, by: 5) {
                        var cells = try Support.lines("행", 9).map { [$0] }
                        if isNoted {
                            cells[2][0] = try Support.noted(cells[2][0])
                        }
                        let rest = CoreHwp.HWPUNIT(height - 60) * 100
                        let pages = try await Self.pages(limit: limit, pieces: 2, [Support.host(
                            rowHeights: [4000, 10000, 3000, 3000, rest, 3000, 3000, 3000, 3000],
                            cells: cells, pageBreakProperty: 1, headerRowCount: 1, textWrap: wrap
                        ) { table in
                            table.tableProperty.columnCount = 2
                            var cell = table.cellArray[2]
                            cell.header.cellProperty = CoreHwp.HwpTableCellProperty(
                                columnAddress: 1, rowAddress: 2, rowSpan: 3, width: 3000,
                                height: 6000 + rest
                            )
                            cell.paragraphArray = (try? Support.lines("병합", 1)) ?? []
                            table.cellArray.append(cell)
                        }])
                        let last = try XCTUnwrap(
                            pages.flatMap { Support.tables(on: $0) }.last, "\(limit) \(height)"
                        )
                        let texts = last.table.rows.flatMap(\.cells).flatMap(\.paragraphs)
                            .map(\.attributedString.string)
                        expect(["행 2", "행 3", "행 4"].filter { row in
                            texts.contains { $0.hasPrefix(row) }
                        }).to(
                            equal(["행 2", "행 3", "행 4"]),
                            description: "\(limit), \(wrap), 각주 \(isNoted), 묶음 \(height)pt"
                        )
                    }
                }
            }
        }

        /// 뒤 단이 남아 있으면 묶음은 통째로 거기 간다. 그러면 끝 행들이 안 들어갈 때만 앞 단에서 가른다 (PR 리뷰).
        func testAGroupStillMovesToTheNextColumnOfTheLastPage() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for lead in 3 ... 5 {
                    for (count, expected) in [(2, [lead, 6]), (5, [5, 6])] {
                        let pages = try await Self.pages(columns: 2, limit: .pages, [Self.host(
                            rowCount: lead + 4 + count, spans: [(lead, 4), (lead + 4, count)], wrap: wrap
                        )])
                        let pieces = pages.flatMap { Support.tables(on: $0) }
                        expect(pieces.map(\.table.rows.count)).to(
                            equal(expected), description: "\(wrap), 앞 \(lead)행, 뒤 \(count)행"
                        )
                    }
                }
            }
        }

        /// 그 행들의 각주도 함께 놓이고 조각을 덮지 않는다 — 앞에 글이 있어도 마지막 쪽을 떠나지 않는다.
        func testTheLastPieceKeepsRoomForTheNotesOfThoseRows() async throws {
            // 쪽보다 큰 묶음과, 빈 쪽에는 들어가는 묶음(조각 상한이면 다음 쪽으로 옮긴다)
            for (limit, span, lines) in [
                (.segments, 7, 0 ... 3), (.pages, 7, 0 ... 3), (.pages, 5, 0 ... 7),
            ] as [(Limit, Int, ClosedRange<Int>)] {
                for before in lines {
                    for lead in 0 ... 5 {
                        let pages = try await Self.pages(limit: limit, Support.lines("앞", before) + [
                            Self.host(
                                rowCount: lead + 7, spans: [(lead, span)], notes: [lead],
                                wrap: .topAndBottom
                            ),
                        ])
                        try Self.expectFull(
                            pages, notedRow: lead,
                            "\(limit), 병합 \(span)행, 앞 \(before)줄, \(lead)행"
                        )
                    }
                }
            }
        }

        /// 첫 조각이 제 각주 위까지(각주가 없으면 본문 끝까지) 찼는가.
        private static func expectFull(
            _ pages: [HwpPage], notedRow: Int, _ label: String
        ) throws {
            let page = try XCTUnwrap(pages.first { !Support.tables(on: $0).isEmpty }, label)
            let piece = try XCTUnwrap(Support.tables(on: page).first)
            let rows = rowTexts([page]).count
            // 각주가 그려지는 자리는 구분선부터다.
            let notes = page.blocks.compactMap { block -> CGFloat? in
                guard case let .footnote(note)? = block.payload else { return nil }
                return min(block.frame.minY, note.separatorLine.minY)
            }.min()
            expect(notes != nil).to(equal(rows > notedRow), description: label)
            let bottom = notes ?? Support.bodyBottom(of: page)
            expect(piece.frame.maxY).to(beLessThanOrEqualTo(bottom + 0.5), description: label)
            // 행이 하나 더 들어가지는 않는다 — 각주를 단 행이면 그 각주(한 줄 16pt)까지다. 바깥 여백은 2.83pt, 구분선 위 여백은
            // 8.5pt다.
            let next = 30 + 2.83 + (rows >= notedRow ? 8.5 : 0) + (rows == notedRow ? 16 : 0)
            expect(piece.frame.maxY + next).to(beGreaterThan(bottom - 0.5), description: label)
        }
    }
#endif
