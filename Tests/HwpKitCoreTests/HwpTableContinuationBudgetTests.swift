import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 이어지는 조각의 몫(`HwpTableContinuationBudget`)을 무엇에 얼마나 떼는가.
    final class HwpTableContinuationBudgetTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        private static let wraps: [CoreHwp.HwpCommonCtrlTextWrap] = [.topAndBottom, .inFrontOfText]

        private static func pages(
            columns: Int = 1, _ hosts: [CoreHwp.HwpParagraph], budget: HwpTableContinuationBudget
        ) async throws -> [HwpPage] {
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: columns, pageHeight: 30000, bodyParagraphs: hosts
            )
            await paginator.overrideTableBudget(budget)
            var pages: [HwpPage] = []
            while pages.count < 50, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        private static func headerCount(_ pages: [HwpPage], text: String = "제목") -> Int {
            pages.flatMap { Support.cellTexts(on: $0) }.filter { $0.hasPrefix(text) }.count
        }

        /// 제목 칸 하나에 칸 여덟 개짜리 표가 들어 있으면 되풀이마다 그 칸들도 그린다 (PR 리뷰).
        func testRepeatedHeadersCountTheirNestedCells() async throws {
            for wrap in Self.wraps {
                var title = HwpSynthetic.paragraphWithInlineControl(prefix: "제목", suffix: "")
                title.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    HwpSynthetic.table(
                        cellWidth: 1000, rowHeights: [1500], property: 0, cellParagraphs: [
                            Array(repeating: [try HwpSynthetic.textParagraph("속")], count: 8),
                        ]
                    ), treatAsChar: true
                ))]
                let host = try Support.host(
                    rowHeights: Array(repeating: 3000, count: 40),
                    cells: [[title]] + Support.lines("행", 39).map { [$0] },
                    headerRowCount: 1, textWrap: wrap
                )
                let pages = try await Self.pages([host], budget: .init(headerCells: 20))
                // 되풀이마다 아홉 칸 — 20칸이면 두 번이다.
                expect(Self.headerCount(pages)).to(equal(3), description: "\(wrap)")
                expect(pages.flatMap { Support.cellTexts(on: $0) })
                    .to(contain("행 38"), description: "\(wrap)")
            }
        }

        /// 쪽이 행 사이에서 끝나면 이어진 병합 칸만 센다 — 다음 행의 새 칸은 처음 그리는 것이다 (PR 리뷰).
        func testRowBoundariesChargeOnlyTheMergedCells() async throws {
            for wrap in Self.wraps {
                // 첫 쪽은 본문 한 줄 뒤라 그만큼 낮다.
                let host = try Support.host(
                    rowHeights: [17800, 19000, 19000, 19000, 19000],
                    cells: Support.lines("행", 5).map { [$0] }, textWrap: wrap
                ) { table in
                    var span = table.cellArray[0]
                    span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: 1, rowAddress: 0, rowSpan: 5, width: 5000, height: 93800
                    )
                    table.cellArray.insert(span, at: 1)
                    table.tableProperty.columnCount = 2
                }
                let pages = try await Self.pages([host], budget: .init(continuedCells: 4))
                expect(pages.flatMap { Support.cellTexts(on: $0) })
                    .to(contain("행 4"), description: "\(wrap)")
            }
        }

        /// 이어진 행의 몫이 다해 안 그릴 행의 각주는 싣지 않는다 (PR 리뷰). `끝`까지 가려면 갈린 행을 세 번 잇는다.
        func testNotesOfRowsBeyondTheCellBudgetAreNotPlaced() async throws {
            for budget in 0 ... 3 {
                let last = try Support.noted(HwpSynthetic.textParagraph("끝"), lineCount: 2)
                let host = try Support.host(
                    rowHeights: [30000, 30000, 3000],
                    cells: [Support.lines("가", 14), Support.lines("나", 14), [last]]
                )
                let pages = try await Self.pages(
                    columns: 4, [host], budget: .init(continuedCells: budget)
                )
                let drawn = pages.flatMap { Support.cellTexts(on: $0) }.contains("끝")
                expect(drawn).to(equal(budget == 3), description: "몫 \(budget)칸")
                expect(pages.flatMap { Support.notes(on: $0) }.isEmpty)
                    .to(equal(!drawn), description: "몫 \(budget)칸")
            }
        }

        /// 같은 자리에 겹쳐 놓인 칸은 열 수보다 많이 이어진다 — 그 수로 한도를 가늠해야 앞 단부터 각주 자리를 비운다
        /// (PR 리뷰).
        func testNotesAreReservedWhenOverlappingCellsSpendTheBudget() async throws {
            for overlaps in 1 ... 4 {
                let host = try Support.host(
                    rowHeights: [90000], cells: [[Support.noted(
                        HwpSynthetic.textParagraph("행 0"), lineCount: 2
                    )] + Support.lines("줄", 30)]
                ) { table in
                    var twin = table.cellArray[0]
                    twin.paragraphArray = [twin.paragraphArray[1]]
                    table.cellArray += Array(repeating: twin, count: overlaps - 1)
                }
                for budget in 1 ... 6 {
                    let pages = try await Self.pages(
                        columns: 3, [host], budget: .init(continuedCells: budget)
                    )
                    let label = "겹친 칸 \(overlaps)개, 몫 \(budget)칸"
                    expect(pages.flatMap { Support.notes(on: $0) })
                        .toNot(beEmpty(), description: label)
                    for page in pages {
                        let top = Support.notes(on: page).map(\.frame.minY).min() ?? .infinity
                        expect(Support.tables(on: page).map(\.frame.maxY).max() ?? 0)
                            .to(beLessThanOrEqualTo(top + 0.5), description: label)
                    }
                }
            }
        }

        /// 제목의 몫이 다하면 뒤 단의 조각은 제목 없이 끝난다 — 앞 단부터 각주 자리를 비운다 (PR 리뷰).
        func testNotesAreReservedWhenTheHeaderBudgetIsGone() async throws {
            for height in stride(from: CoreHwp.HWPUNIT(3000), through: 10000, by: 500) {
                let last = try Support.noted(HwpSynthetic.textParagraph("끝"), lineCount: 2)
                let host = try Support.host(
                    rowHeights: [6000, 12000, 8000, height],
                    cells: Support.lines("행", 3).map { [$0] } + [[last]],
                    headerRowCount: 1
                )
                for budget in [0, 1 << 17] {
                    let pages = try await Self.pages(
                        columns: 2, [host], budget: .init(headerCells: budget)
                    )
                    for (index, page) in pages.enumerated() {
                        let label = "행 \(height), 몫 \(budget)칸, \(index)쪽"
                        let top = Support.notes(on: page).map(\.frame.minY).min() ?? .infinity
                        expect(Support.tables(on: page).map(\.frame.maxY).max() ?? 0)
                            .to(beLessThanOrEqualTo(top + 0.5), description: label)
                    }
                }
            }
        }

        /// 문서의 마지막 쪽에 걸린 표는 거기까지 그린 행의 각주를 그 쪽에 싣는다 (PR 리뷰) — 이어질 쪽이 없는데 끝나는 쪽을
        /// 기다리면 각주가 문서에서 사라진다.
        func testNotesOfTheDrawnRowsArePlacedOnTheLastPermittedPage() async throws {
            for (columns, pageCap) in [(1, 1), (1, 2), (2, 1), (2, 2)] {
                let host = try Support.host(
                    rowHeights: Array(repeating: 3000, count: 60),
                    cells: (0 ..< 60).map { row in
                        [try Support.noted(HwpSynthetic.textParagraph("행 \(row)"), "주 \(row)행")]
                    }
                )
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    columns: columns, pageHeight: 30000, bodyParagraphs: [host]
                )
                await paginator.overrideMaximumPages(pageCap)
                var pages: [HwpPage] = []
                while pages.count < 50, let page = try await paginator.page(at: pages.count) {
                    pages.append(page)
                }
                let label = "\(columns)단, 쪽 상한 \(pageCap)"
                expect(pages.count).to(equal(pageCap), description: label)
                let notes = Support.notes(on: try XCTUnwrap(pages.last))
                expect(notes.compactMap { $0.attributedString?.string }.joined())
                    .to(contain("주 0행"), description: label)
                expect(Support.tables(on: try XCTUnwrap(pages.last)).map(\.frame.maxY).max() ?? 0)
                    .to(beLessThanOrEqualTo((notes.map(\.frame.minY).min() ?? 0) + 0.5), description: label)
            }
        }

        /// 같은 쪽들에 이어지는 글 앞으로 표가 자리 차지 표의 몫을 축내지 않는다 — 쪽을 넘기는 사이에 몫이 줄어 허락한 것보다
        /// 많이 그렸다 (PR 리뷰).
        func testFloatingTablesDoNotSpendTheFlowTablesBudget() async throws {
            func host(_ name: String, _ wrap: CoreHwp.HwpCommonCtrlTextWrap) throws -> CoreHwp.HwpParagraph {
                try Support.host(
                    rowHeights: Array(repeating: 3000, count: 24),
                    cells: Support.lines(name, 24).map { [$0] }, headerRowCount: 1, textWrap: wrap
                )
            }
            for budget in 0 ... 4 {
                let limits = HwpTableContinuationBudget(headerCells: budget)
                let flow = try host("흐름", .topAndBottom)
                let alone = try await Self.pages([flow], budget: limits)
                let both = try await Self.pages([host("뜬", .inFrontOfText), flow], budget: limits)
                let label = "몫 \(budget)칸"
                let expected = Self.headerCount(alone, text: "흐름 0")
                expect(expected).to(beLessThanOrEqualTo(1 + budget), description: label)
                expect(Self.headerCount(both, text: "흐름 0")).to(equal(expected), description: label)
                expect(Self.headerCount(both, text: "뜬 0"))
                    .to(beLessThanOrEqualTo(1 + budget), description: label)
            }
        }
    }
#endif
