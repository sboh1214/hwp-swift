import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝을 넘는 글 앞·뒤로 표들이 문서 전체에서 나눠 쓰는 이어지는 조각의 상한과, 이어질 각주의 자리.
    final class HwpFloatingTableCarryBudgetTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 30pt 행마다 책갈피 `T표-행`이 있는 글 앞으로 표.
        private static func host(table: Int, rowCount: Int) throws -> CoreHwp.HwpParagraph {
            try Support.host(
                rowHeights: Array(repeating: 3000, count: rowCount),
                cells: (0 ..< rowCount).map { row in
                    var line = try HwpSynthetic.textParagraph("T\(table)-\(row)")
                    line.ctrlHeaderArray = [HwpSynthetic.bookmarkControl("T\(table)-\(row)")]
                    return [line]
                },
                textWrap: .inFrontOfText
            )
        }

        private struct Result {
            var fragments = 0
            var drawn: Set<String> = []
            var listed: Set<String> = []
        }

        private static func result(of paginator: HwpPaginator) async throws -> Result {
            var result = Result()
            for index in await 0 ..< paginator.totalPages() {
                guard let page = try await paginator.page(at: index) else { continue }
                result.fragments += Support.tables(on: page).count
                result.drawn.formUnion(Support.cellTexts(on: page))
            }
            result.listed = await Set(paginator.outline().map(\.title))
            return result
        }

        /// 이어지는 조각은 문서 전체에서 센다 — 표마다 상한이 따로면 긴 표를 나란히 둔 작은 문서가 표 수 × 쪽
        /// 수만큼 조각을 만든다. 예산이 다하면 뒤 표는 첫 조각만 놓이고, 안 그린 행의 책갈피는 목록에 없다.
        func testContinuationsShareADocumentWideBudget() async throws {
            for (budget, fragments) in [(5, 9), (0, 4), (1000, 20)] {
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: try (0 ..< 4).map {
                        try Self.host(table: $0, rowCount: 26)
                    }
                )
                await paginator.overrideTableBudget(.init(floatingFragments: budget))
                let result = try await Self.result(of: paginator)
                expect(result.fragments).to(equal(fragments), description: "예산 \(budget)")
                expect(result.listed).to(equal(result.drawn), description: "예산 \(budget)")
            }
        }

        /// 문서의 몫이 다하면 남은 표를 그 자리에서 접는다 — 그릴 것 없는 빈 쪽을 하나 더 만들지 않는다.
        func testExhaustedBudgetAddsNoBlankPage() async throws {
            for tableCount in [1, 2] {
                for budget in 0 ... 4 {
                    let paginator = FloatingTablePrecedesTextSupport.paginator(
                        pageHeight: 30000, bodyParagraphs: try (0 ..< tableCount).map {
                            try Self.host(table: $0, rowCount: 60)
                        }
                    )
                    await paginator.overrideTableBudget(.init(floatingFragments: budget))
                    let label = "표 \(tableCount)개, 예산 \(budget)"
                    for number in await 0 ..< paginator.totalPages() {
                        let rendered = try await paginator.page(at: number)
                        let page = try XCTUnwrap(rendered)
                        expect(page.blocks).toNot(beEmpty(), description: "\(label), \(number)쪽")
                    }
                    let result = try await Self.result(of: paginator)
                    expect(result.fragments).to(equal(tableCount + budget), description: label)
                    expect(result.listed).to(equal(result.drawn), description: label)
                }
            }
        }

        /// 칸이 많은 제목 한 줄과 칸이 많은 큰 행 하나(높이 3,000pt)로 된 글 앞으로 표. 뒤에 30pt 행 `마지막`이 온다.
        private static func wideHost(cellCount: Int) throws -> CoreHwp.HwpParagraph {
            let line = [try HwpSynthetic.textParagraph("칸")]
            let table = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 4000, rowHeights: [3000, 300_000, 3000], property: 2 | 4,
                    headerRowCount: 1, cellParagraphs: [
                        Array(repeating: [try HwpSynthetic.textParagraph("제목")], count: cellCount),
                        Array(repeating: line, count: cellCount),
                        Array(repeating: [try HwpSynthetic.textParagraph("마지막")], count: cellCount),
                    ]
                ),
                treatAsChar: false, textWrap: .inFrontOfText, margins: [283, 283, 283, 283]
            )
            var host = try HwpSynthetic.textParagraph("앵커")
            host.ctrlHeaderArray = [.table(table)]
            return host
        }

        /// 조각 수가 남아도 되풀이하는 칸이 몫을 다 쓰면 더 복제하지 않는다 (PR 리뷰) — 칸이 많은 제목이나 큰 행 하나가
        /// 쪽마다 통째로 다시 만들어진다. 제목은 빼고 글을 끝까지 내고, 이어진 행은 거기서 표를 접는다.
        func testRepeatedCellsShareADocumentWideBudget() async throws {
            for (header, continued) in [(1 << 16, 1 << 16), (25, 1 << 16), (9, 1 << 16), (1 << 16, 25)] {
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000,
                    bodyParagraphs: [try Self.wideHost(cellCount: 10), try Self.wideHost(cellCount: 10)]
                )
                await paginator.overrideTableBudget(
                    .init(headerCells: header, continuedCells: continued)
                )
                var headers = 0
                var continuations = 0
                var last = 0
                for index in await 0 ..< paginator.totalPages() {
                    let rendered = try await paginator.page(at: index)
                    let page = try XCTUnwrap(rendered)
                    let label = "제목 \(header)칸, 이어진 행 \(continued)칸, \(index)쪽"
                    expect(page.blocks).toNot(beEmpty(), description: label)
                    let tables = Support.tables(on: page).map(\.table)
                    headers += tables.flatMap(\.rows).filter { $0.cells.first?.row == 0 }.count
                    continuations += index > 0 ? tables.count : 0
                    last += Support.cellTexts(on: page).filter { $0 == "마지막" }.count
                }
                let label = "제목 \(header)칸, 이어진 행 \(continued)칸"
                if continued == 25 {
                    // 25칸이면 세 번째 조각에서 다한다.
                    expect(continuations).to(equal(3), description: label)
                    expect(last).to(equal(0), description: label)
                } else {
                    expect(continuations).to(beGreaterThan(20), description: label)
                    expect(last).to(equal(20), description: label)
                    // 첫 제목 둘은 되풀이가 아니다.
                    let repeated = min(continuations, header / 10)
                    expect(headers).to(equal(2 + repeated), description: label)
                }
            }
        }

        /// 자리 차지 표도 쪽 끝마다 병합 칸들을 다시 만들므로 같은 몫을 쓴다 (PR 리뷰) — 몫이 다하면 조각 상한에 걸린 것처럼
        /// 행을 가르던 표만 거기서 그친다. 행 사이에서 나뉘는 표는 겹치는 칸이 없어 끝까지 간다.
        func testFlowTablesDrawTheirContinuedCellsFromTheBudget() async throws {
            for (budget, fragments) in [(1 << 17, 16), (25, 4)] {
                let line = [try HwpSynthetic.textParagraph("칸")]
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 3000, rowHeights: [3000, 300_000], property: 2, cellParagraphs: [
                        Array(repeating: line, count: 10), Array(repeating: line, count: 10),
                    ]
                ), treatAsChar: false, margins: [283, 283, 283, 283])
                table.cellArray.removeSubrange(10 ..< 19)
                for column in 0 ..< 9 {
                    table.cellArray[column].header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: UInt16(column), rowAddress: 0, rowSpan: 2,
                        width: 3000, height: 303_000
                    )
                }
                var host = try HwpSynthetic.textParagraph("앵커")
                host.ctrlHeaderArray = [.table(table)]
                let short = try Support.host(
                    rowHeights: Array(repeating: 3000, count: 20),
                    cells: (0 ..< 20).map { [try HwpSynthetic.textParagraph("짧은 행 \($0)")] },
                    pageBreakProperty: 1
                )
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: [
                        try Self.host(table: 0, rowCount: 200), host, short,
                    ]
                )
                await paginator.overrideTableBudget(.init(continuedCells: budget))
                var counts: [Int] = []
                var texts: [String] = []
                for index in await 0 ..< paginator.totalPages() {
                    let rendered = try await paginator.page(at: index)
                    let page = try XCTUnwrap(rendered)
                    // 이어지던 글 앞으로 표도 같은 몫이라 함께 그친다 — 그릴 것 없는 쪽을 남기지 않는다.
                    expect(page.blocks).toNot(beEmpty(), description: "\(index)쪽")
                    counts += Support.tables(on: page).map {
                        $0.table.rows.flatMap(\.cells).filter { $0.columnSpan == 1 }.count
                    }
                    texts += Support.cellTexts(on: page)
                }
                let label = "몫 \(budget)칸"
                expect(counts.filter { $0 >= 10 }.count).to(equal(fragments), description: label)
                expect(texts).to(contain("짧은 행 19"), description: label)
            }
        }

        /// 자리 차지 표의 되풀이한 제목도 같은 몫이다 — 모자라면 그 뒤 조각의 제목만 빼고 행은 모두 낸다.
        func testFlowTablesDropRepeatedHeadersBeyondTheBudget() async throws {
            // 첫 쪽은 본문 한 줄 뒤라 행 넷, 그 뒤로 쪽마다 다섯이다 — 조각 13개.
            for (budget, headers) in [(1 << 17, 13), (3, 4), (0, 1)] {
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: [try Support.host(
                        rowHeights: Array(repeating: 3000, count: 61),
                        cells: (0 ... 60).map { [try HwpSynthetic.textParagraph("행 \($0)")] },
                        pageBreakProperty: 1, headerRowCount: 1
                    )]
                )
                await paginator.overrideTableBudget(.init(headerCells: budget))
                var texts: [String] = []
                for index in await 0 ..< paginator.totalPages() {
                    let rendered = try await paginator.page(at: index)
                    texts += try Support.cellTexts(on: XCTUnwrap(rendered))
                }
                let label = "제목 \(budget)칸"
                expect(texts.filter { $0 == "행 0" }.count).to(equal(headers), description: label)
                expect(Set(texts).count).to(equal(61), description: label)
            }
        }

        /// 뒤에 온 각주로 쪽이 좁아져 모의보다 조각이 더 들어도 문서 예산을 넘지 않는다.
        func testContinuationsBeyondTheEstimateDrawOnTheBudget() async throws {
            for budget in [4, 6, 9] {
                let hosts = try (0 ..< 3).map { try Self.host(table: $0, rowCount: 26) }
                let noted = try (0 ..< 30).map {
                    try Support.noted(HwpSynthetic.textParagraph("글 \($0)"), lineCount: 6)
                }
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: hosts + noted
                )
                await paginator.overrideTableBudget(.init(floatingFragments: budget))
                let result = try await Self.result(of: paginator)
                expect(result.fragments)
                    .to(beLessThanOrEqualTo(3 + budget), description: "예산 \(budget)")
            }
        }

        /// 앵커 쪽에서 이어지는 각주는 문단째 넘어가므로 쪽마다 남는 자리가 고르지 않다 — 실제 배치와 같은
        /// 규칙으로 봐야 상한에 걸릴 행을 맞게 센다.
        func testCarriedNotesKeepWholeParagraphsWhenCountingRows() async throws {
            for lines in 2 ... 5 {
                for count in 2 ... 6 {
                    var noted = try HwpSynthetic.textParagraph("참조")
                    noted.ctrlHeaderArray = [.footnote(HwpSynthetic.listControl(
                        ctrlId: .footnote, paragraphs: try (0 ..< count).map { _ in
                            try HwpSynthetic.textParagraph(String(repeating: "각", count: lines * 40))
                        }
                    ))]
                    for cap in [2, 3] {
                        let paginator = FloatingTablePrecedesTextSupport.paginator(
                            pageHeight: 30000,
                            bodyParagraphs: [noted, try Self.host(table: 0, rowCount: 40)]
                        )
                        await paginator.overrideMaximumTableSegments(cap)
                        let result = try await Self.result(of: paginator)
                        expect(result.listed).to(
                            equal(result.drawn), description: "\(count)문단, \(lines)줄, 상한 \(cap)"
                        )
                    }
                }
            }
        }

        /// 절대 캐시 배치의 각주는 본문이 없는 쪽에서 절반 상한 없이 놓인다 — 상한이 있다고 보면 자리를 크게
        /// 어림해 안 그린 행의 책갈피가 목록에 남는다.
        func testCarriedNotesInCachedDocumentsFillThePageWithoutBody() async throws {
            for count in [12, 16, 20, 24, 30] {
                var noted = try HwpSynthetic.lineSegParagraph("참조", segments: [(1600, 1000)])
                noted.ctrlHeaderArray = [.footnote(HwpSynthetic.listControl(
                    ctrlId: .footnote, paragraphs: try Support.lines("각주", count)
                ))]
                var host = try HwpSynthetic.lineSegParagraph("앵커", segments: [(3200, 1000)])
                host.ctrlHeaderArray = try Self.host(table: 0, rowCount: 40).ctrlHeaderArray
                for cap in [2, 3, 4] {
                    let paginator = FloatingTablePrecedesTextSupport.paginator(
                        pageHeight: 30000, bodyParagraphs: [noted, host]
                    )
                    await paginator.overrideMaximumTableSegments(cap)
                    let result = try await Self.result(of: paginator)
                    expect(result.listed)
                        .to(equal(result.drawn), description: "각주 \(count)줄, 상한 \(cap)")
                }
            }
        }

        /// 뒤 본문의 각주로 쪽이 좁아져 조각이 어림보다 적은 행에서 끊겨도, 안 그린 행의 책갈피는 목록에 없다.
        /// 이미 낸 목록은 그 뒤로도 앞부분 그대로다.
        func testBookmarksFollowTheRowsActuallyDrawnAfterLaterNotes() async throws {
            for (cap, pageCap, budget) in [
                (3, 50, 1000), (4, 50, 1000), (50, 3, 1000), (50, 50, 2), (50, 50, 1000),
            ] {
                let noted = try (0 ..< 24).map {
                    try Support.noted(HwpSynthetic.textParagraph("글 \($0)"), lineCount: 5)
                }
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: try [
                        Self.host(table: 0, rowCount: 40), Self.host(table: 1, rowCount: 30),
                    ] + noted + [Self.host(table: 2, rowCount: 3)]
                )
                await paginator.overrideMaximumTableSegments(cap)
                await paginator.overrideMaximumPages(pageCap)
                await paginator.overrideTableBudget(.init(floatingFragments: budget))
                let label = "조각 \(cap), 쪽 \(pageCap), 예산 \(budget)"
                var partial: [[HwpOutlineItem]] = []
                while try await paginator.page(at: partial.count) != nil {
                    await partial.append(paginator.outline())
                }
                let result = try await Self.result(of: paginator)
                expect(result.listed).to(equal(result.drawn), description: label)
                let whole = await paginator.outline()
                expect(whole.map(\.ordinal)).to(equal(Array(whole.indices)), description: label)
                for items in partial {
                    expect(items).to(equal(Array(whole.prefix(items.count))), description: label)
                }
            }
        }

        /// 내용이 똑같은 표 둘 가운데 뒤 표만 잘려도, 앞 표의 책갈피는 그린 행 전부다. 두 표가 한 문단에 나란해도,
        /// 글상자 안의 문단에 있어도 같다 — 같은 표인지는 내용이 아니라 문서에서의 자리로 가린다 (PR 리뷰).
        func testIdenticalTablesKeepTheirOwnRowLimits() async throws {
            let host = try Self.host(table: 0, rowCount: 26)
            var both = host
            both.ctrlHeaderArray = (host.ctrlHeaderArray ?? []) + (host.ctrlHeaderArray ?? [])
            func boxed(_ paragraphs: [CoreHwp.HwpParagraph]) throws -> CoreHwp.HwpParagraph {
                var object = HwpSynthetic.floatingShapeObject(width: 10000, height: 3000)
                object.shapeComponentArray[0].textBoxListArray = [CoreHwp.HwpListControlList(
                    header: CoreHwp.HwpListHeader(), headerRawPayload: Data(),
                    headerUnknownChildren: [], paragraphArray: paragraphs
                )]
                var anchor = try HwpSynthetic.textParagraph("글상자")
                anchor.ctrlHeaderArray = [.genShapeObject(object)]
                return anchor
            }
            for (name, paragraphs) in try [
                ("두 문단", [host, host]), ("한 문단", [both]),
                ("글상자의 두 문단", [boxed([host, host])]), ("글상자의 한 문단", [boxed([both])]),
            ] {
                for (budget, cap) in [
                    (1, 50), (2, 50), (3, 50), (4, 50), (1000, 50), (1000, 1), (1000, 2), (1000, 5),
                ] {
                    let paginator = FloatingTablePrecedesTextSupport.paginator(
                        pageHeight: 30000, bodyParagraphs: paragraphs
                    )
                    await paginator.overrideTableBudget(.init(floatingFragments: budget))
                    await paginator.overrideMaximumTableSegments(cap)
                    var drawn: [String] = []
                    for index in await 0 ..< paginator.totalPages() {
                        let page = try await paginator.page(at: index)
                        drawn += page.map { Support.cellTexts(on: $0) } ?? []
                    }
                    let listed = await paginator.outline().map(\.title)
                    expect(listed.sorted())
                        .to(equal(drawn.sorted()), description: "\(name), 예산 \(budget), 상한 \(cap)")
                }
            }
        }
    }
#endif
