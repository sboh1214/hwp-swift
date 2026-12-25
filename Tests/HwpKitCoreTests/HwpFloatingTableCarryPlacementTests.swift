import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝을 넘는 글 앞·뒤로 표가 **어디에** 이어지는가 — 기준·정렬, 각주·미주, 새 구역, 조각 상한.
    /// 한글 12.30 미리보기 실측(2026-12-25). 나누는 규칙 자체는 `HwpFloatingTableCarryTests`다.
    final class HwpFloatingTableCarryPlacementTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        private static func host(
            rowCount: Int,
            pageBreakProperty: UInt32 = 2,
            verticalRelativeTo: CoreHwp.HwpCommonCtrlVerticalRelativeTo = .paragraph,
            verticalAlignment: CoreHwp.HwpCommonCtrlRelativeAlignment = .topOrLeft,
            horizontalRelativeTo: CoreHwp.HwpCommonCtrlHorizontalRelativeTo = .paragraph,
            verticalOffset: Int32 = 0
        ) throws -> CoreHwp.HwpParagraph {
            try Support.host(
                rowHeights: Array(repeating: 3000, count: rowCount),
                cells: try Support.lines("행", rowCount).map { [$0] },
                pageBreakProperty: pageBreakProperty, textWrap: .inFrontOfText,
                verticalRelativeTo: verticalRelativeTo,
                horizontalRelativeTo: horizontalRelativeTo, verticalOffset: verticalOffset
            ) { table in
                table.commonCtrlProperty.propertyInfo.verticalAlignment = verticalAlignment
                table.commonCtrlProperty.propertyInfo.verticalAlignmentRawValue
                    = verticalAlignment.rawValue
            }
        }

        // MARK: 쪽 기준

        /// 세로 기준이 쪽인 가운데·아래 정렬 표는 넘쳐도 나누지 않는다 — 쪽 하단에 붙인 서명란이 바깥
        /// 여백만큼 넘친다고 다음 쪽으로 가면 안 된다.
        func testPageRelativeTableAlignedToTheMiddleOrBottomStaysWhole() async throws {
            for alignment: CoreHwp.HwpCommonCtrlRelativeAlignment in [.center, .bottomOrRight] {
                for (rowCount, mode) in [(1, UInt32(1)), (3, 1), (3, 2), (8, 2)] {
                    let pages = try await Support.pages(bodyParagraphs: [try Self.host(
                        rowCount: rowCount, pageBreakProperty: mode,
                        verticalRelativeTo: .page, verticalAlignment: alignment
                    )])
                    expect(pages.count) == 1
                    let tables = Support.tables(on: pages[0])
                    expect(tables.map(\.table.rows.count))
                        .to(equal([rowCount]), description: "\(alignment) \(rowCount)행")
                    if alignment == .bottomOrRight, rowCount < 6 {
                        expect(tables.first?.frame.maxY)
                            .to(beCloseTo(Support.bodyBottom(of: pages[0]), within: 0.01))
                    }
                }
            }
        }

        /// 위 정렬이면 나뉘고, 나머지는 남은 단이 아니라 **다음 쪽**의 같은 가로 자리로 간다.
        func testPageRelativeTableContinuesOnTheNextPage() async throws {
            let pages = try await Support.pages(columns: 2, bodyParagraphs: [
                try Self.host(rowCount: 16, verticalRelativeTo: .page),
            ])
            expect(pages.map { Support.tables(on: $0).count }).to(equal([1, 1, 1]))
            let origins = pages.compactMap { Support.tables(on: $0).first?.frame.minX }
            expect(Set(origins.map { ($0 * 100).rounded() }).count) == 1
            expect(pages.flatMap { Support.cellTexts(on: $0) })
                .to(equal((0 ..< 16).map { "행 \($0)" }))
        }

        /// 적합 판정은 위·아래 바깥 여백까지 센다 — 문단 기준과 쪽 기준이 같다.
        func testOuterMarginsCountTowardsTheFit() async throws {
            // 본문 200.8pt, 표 90 + 여백 5.66 — 오프셋 105.1이면 딱 들어가고 107이면 넘친다.
            for (offset, count) in [(Int32(10510), 1), (10700, 2)] {
                let pages = try await Support.pages(bodyParagraphs: [try Self.host(
                    rowCount: 3, pageBreakProperty: 1, verticalRelativeTo: .page,
                    verticalOffset: offset
                )])
                expect(pages.count).to(equal(count), description: "오프셋 \(offset)")
            }
        }

        /// 세로 기준이 문단이고 가로 기준이 쪽이면 다음 단의 조각도 같은 가로 자리라 앞 조각과 겹친다 —
        /// 한글이 그렇게 그린다.
        func testParagraphRelativeTableKeepsItsPageRelativeXInTheNextColumn() async throws {
            let pages = try await Support.pages(columns: 2, bodyParagraphs: [
                try Self.host(rowCount: 9, horizontalRelativeTo: .page),
            ])
            expect(pages.count) == 1
            let frames = Support.tables(on: pages[0]).map(\.frame)
            expect(frames.count) == 2
            expect(frames.last?.minX).to(beCloseTo(frames.first?.minX ?? 0, within: 0.01))
        }

        // MARK: 각주·미주

        /// 절대 캐시 문서에서 첫 조각은 본문이 아니다 — 뒤 문단의 각주를 다음 쪽으로 밀지 않는다. 각주는
        /// 조각 위에 겹쳐 그려진다 (한글도 조각을 다시 자르지 않는다).
        func testFirstFragmentDoesNotEvictLaterFootnotesInCachedDocuments() async throws {
            var host = try HwpSynthetic.lineSegParagraph(
                "앵커", segments: [(location: 1600, height: 1000)]
            )
            host.ctrlHeaderArray = try Self.host(rowCount: 30).ctrlHeaderArray
            let noted = try Support.noted(HwpSynthetic.lineSegParagraph(
                "각주 문단", segments: [(location: 3200, height: 1000)]
            ))
            let tail = try (3 ... 5).map {
                try HwpSynthetic.lineSegParagraph(
                    "꼬리 \($0)", segments: [(location: 1600 * Int32($0), height: 1000)]
                )
            }
            let pages = try await Support.pages(
                pageHeight: 84188, bodyParagraphs: [host, noted] + tail
            )
            expect(pages.count) == 2
            expect(pages.map { !Support.notes(on: $0).isEmpty }).to(equal([true, false]))
            expect(pages.map { Support.tables(on: $0).count }).to(equal([1, 1]))
        }

        /// 문서 끝 미주는 이어지는 조각과 같은 쪽 상단에서 시작한다 — 한글도 둘을 겹쳐 놓는다.
        func testEndnotesStartOnThePageOfTheRemainingFragment() async throws {
            var noted = try HwpSynthetic.textParagraph("미주 문단")
            noted.ctrlHeaderArray = [.endnote(HwpSynthetic.listControl(
                ctrlId: .endnote, paragraphs: try Support.lines("미주", 2)
            ))]
            let pages = try await Support.pages(bodyParagraphs: [
                try Self.host(rowCount: 9), noted,
            ])
            expect(pages.count) == 2
            expect(pages.last.map { !Support.notes(on: $0).isEmpty }) == true
            expect(pages.last.map { Support.tables(on: $0).count }) == 1
        }

        // MARK: 끝까지 내기

        /// 새 구역도 남은 조각을 다 낸 뒤에 시작한다.
        func testNewSectionWaitsForTheRemainingFragments() async throws {
            let sections = [
                HwpSynthetic.section(
                    firstParagraphControls: [.section(HwpSynthetic.sectionDef(pageHeight: 30000))],
                    bodyParagraphs: [try Self.host(rowCount: 14)]
                ),
                HwpSynthetic.section(
                    firstParagraphControls: [.section(HwpSynthetic.sectionDef(pageHeight: 30000))],
                    bodyParagraphs: [try HwpSynthetic.textParagraph("새 구역")]
                ),
            ]
            let paginator = HwpPaginator(
                sections: sections, index: HwpIndex(from: CoreHwp.HwpFile()),
                fontResolver: .testDeterministic
            )
            var pages: [HwpPage] = []
            while pages.count < 10, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            expect(pages.map { Support.tables(on: $0).count }).to(equal([1, 1, 1, 0]))
            expect(pages.last.map { Support.texts(on: $0) }).to(equal(["새 구역"]))
        }

        /// 셀 단위 나눔 표는 행을 자르지 않고 이어진다.
        func testRowModeTableContinuesWithWholeRows() async throws {
            let pages = try await Support.pages(bodyParagraphs: [
                try Self.host(rowCount: 14, pageBreakProperty: 1),
            ])
            expect(pages.map { Support.cellTexts(on: $0).count }).to(equal([5, 6, 3]))
            expect(pages.flatMap { Support.cellTexts(on: $0) })
                .to(equal((0 ..< 14).map { "행 \($0)" }))
            for table in pages.flatMap({ Support.tables(on: $0) }) {
                expect(table.table.rows.map(\.rowFrame.height)).to(allPass(beCloseTo(30, within: 0.01)))
            }
        }

        /// 조각 상한에 걸려 그리지 못한 행의 책갈피는 목록에 없다 — 표의 나머지가 뒤 쪽에서 나가더라도
        /// 앵커 문단의 목록을 만들 때 이미 안다. 그 뒤의 온전한 같은 표에는 새지 않는다.
        func testSegmentCapHidesBookmarksOfUndrawnRows() async throws {
            let rowCount = 40
            var host = try Self.host(rowCount: rowCount)
            guard case var .table(table)? = host.ctrlHeaderArray?.first else {
                fail("표 컨트롤이 없다")
                return
            }
            for row in 0 ..< rowCount {
                table.cellArray[row].paragraphArray[0].ctrlHeaderArray = [
                    HwpSynthetic.bookmarkControl("BM\(row)"),
                ]
            }
            host.ctrlHeaderArray = [.table(table)]
            let paginator = HwpSynthetic.outlinePaginator(
                bodyParagraphs: [host] + (try Support.lines("뒤", 60)),
                index: HwpSynthetic.outlineIndex(), pageHeight: 30000
            )
            await paginator.overrideMaximumTableSegments(2)
            var drawn: [String] = []
            for index in await 0 ..< paginator.totalPages() {
                let page = try await paginator.page(at: index)
                drawn += page.map { Support.cellTexts(on: $0) } ?? []
            }
            let outline = await paginator.outline()
            expect(drawn.count) > 5
            expect(drawn.count) < rowCount
            expect(outline.map(\.title)).to(equal((0 ..< drawn.count).map { "BM\($0)" }))
        }

        /// 조각 상한은 **실제로 낸 조각**으로 센다 — 상한 안에 걸친 행이 쪽보다 훨씬 커도 더 내지 않는다.
        func testSegmentCapCountsTheFragmentsActuallyPlaced() async throws {
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: [try Support.host(
                    rowHeights: [90000], cells: [try Support.lines("줄", 50)],
                    textWrap: .inFrontOfText
                ), try HwpSynthetic.textParagraph("뒤")]
            )
            await paginator.overrideMaximumTableSegments(2)
            var fragments = 0
            for index in await 0 ..< paginator.totalPages() {
                fragments += try await paginator.page(at: index).map { Support.tables(on: $0).count } ?? 0
            }
            expect(fragments) == 2
        }

        /// 본문에는 들어가도 먼저 온 각주의 자리에 걸리면 각주 위에서 나눈다. 나눔이 없는 표는 통째로 다음
        /// 단으로 간다.
        func testTableReachingTheReservedNotesIsSplitAboveThem() async throws {
            let noted = try Support.noted(HwpSynthetic.textParagraph("참조"), lineCount: 3)
            for (columns, mode, rowCounts) in [
                (1, UInt32(2), [4, 1]), (2, 2, [4, 1]), (1, 1, [3, 1]), (2, 0, [4]),
            ] {
                let pages = try await Support.pages(columns: columns, bodyParagraphs: [
                    noted, try Self.host(rowCount: 4, pageBreakProperty: mode),
                ])
                expect(pages.count).to(
                    equal(columns == 1 ? 2 : 1), description: "단 \(columns), 나눔 \(mode)"
                )
                let tables = pages.flatMap { Support.tables(on: $0) }
                expect(tables.map(\.table.rows.count))
                    .to(equal(rowCounts), description: "단 \(columns), 나눔 \(mode)")
                let noteTop = Support.notes(on: pages[0]).map(\.frame.minY).min() ?? 0
                for table in Support.tables(on: pages[0]) {
                    expect(table.frame.maxY) <= noteTop
                }
                if mode == 0 {
                    expect(tables.first?.frame.minX) > pages[0].size.width / 2
                }
            }
        }

        /// 셀 간격이 있는 표는 첫 행 앞과 끝 행 뒤에도 간격을 두고, 그 높이로 쪽에 들어가는지 본다 — 조각마다
        /// 그렇다 (한글 12.30 실측 2026-12-25: 30pt 두 행·간격 15pt 표가 남은 104pt에서 나뉜다).
        func testSpacedTableKeepsItsOuterCellSpacing() async throws {
            for mode in [UInt32(1), 2] {
                for precedingLines in 4 ... 7 {
                    let label = "나눔 \(mode), 앞 글 \(precedingLines)줄"
                    let host = try Support.host(
                        rowHeights: [3000, 3000],
                        cells: [Support.lines("칸", 1), Support.lines("칸", 1)],
                        pageBreakProperty: mode, textWrap: .inFrontOfText
                    ) { $0.tableProperty.cellSpacing = 1500 }
                    let pages = try await Support.pages(
                        bodyParagraphs: Support.lines("앞", precedingLines) + [host]
                    )
                    let first = try XCTUnwrap(pages.first)
                    let top = Support.bodyTop(of: first)
                    // 구역 정의 줄까지 줄마다 16pt, 바깥 여백은 위·아래 2.83pt씩
                    let used = CGFloat(precedingLines + 1) * 16
                    let room = Support.bodyBottom(of: first) - top - used
                    let table = try XCTUnwrap(Support.tables(on: first).first, label)
                    let bottom = try XCTUnwrap(table.table.rows.last?.rowFrame.maxY)
                    expect(table.frame.minY + bottom + 15 + 2.83)
                        .to(beLessThanOrEqualTo(top + used + room + 0.02), description: label)
                    guard 75 + 30 + 5.66 > room else {
                        expect(table.table.rows.count).to(equal(2), description: label)
                        continue
                    }
                    expect(table.frame.minY)
                        .to(beCloseTo(top + used + 2.83 + 15, within: 0.02), description: label)
                    // '나눔' 표는 끝 행의 빈 높이만 잘려 앞쪽에서 끝날 수 있다.
                    guard table.table.rows.count == 1 else { continue }
                    let rest = try XCTUnwrap(
                        pages.dropFirst().lazy.compactMap { Support.tables(on: $0).first }.first, label
                    )
                    expect(rest.frame.minY)
                        .to(beCloseTo(top + 2.83 + 15, within: 0.02), description: label)
                }
            }
        }

        /// 되풀이한 제목과 그 아래 첫 본문 행 사이에도 셀 간격을 둔다 — 나누는 자리도 그 높이로 정한다 (한글
        /// 12.30 실측 2026-12-25).
        func testRepeatedHeaderKeepsTheCellSpacingBelowIt() async throws {
            for mode in [UInt32(1), 2] {
                let host = try Support.host(
                    rowHeights: Array(repeating: 2000, count: 13),
                    cells: Support.lines("칸", 13).map { [$0] },
                    pageBreakProperty: mode, headerRowCount: 1, textWrap: .inFrontOfText
                ) { $0.tableProperty.cellSpacing = 1500 }
                let pages = try await Support.pages(bodyParagraphs: [host])
                let continued = pages.dropFirst().flatMap { page in
                    Support.tables(on: page).map { (page, $0) }
                }
                expect(continued.count) >= 2
                for (page, table) in continued {
                    let rows = table.table.rows.map(\.rowFrame)
                    expect(rows.count) >= 2
                    for (row, next) in zip(rows, rows.dropFirst()) {
                        expect(next.minY - row.maxY)
                            .to(beCloseTo(15, within: 0.01), description: "나눔 \(mode)")
                    }
                    // 끝 행 뒤의 간격과 바깥 여백까지 쪽 안이다.
                    expect(table.frame.maxY + 15 + 2.83) <= Support.bodyBottom(of: page) + 0.02
                }
            }
        }

        /// 바깥 여백이 빈 쪽을 거의 다 차지해도 남은 자리에 표가 들어가면 여백을 지킨다 (한글 12.30 실측
        /// 2026-12-25). 아무 행도 안 들어갈 때만 버린다.
        func testWideMarginsAreKeptWhileARowFits() async throws {
            // 본문 200.8pt, 여백 95 + 95pt — 남는 자리는 10.8pt다.
            for (rowHeight, top) in [(UInt32(1000), CGFloat(95)), (3000, 0)] {
                for mode in [UInt32(0), 1, 2] {
                    let host = try Support.host(
                        rowHeights: [rowHeight], cells: [Support.lines("칸", 1)],
                        pageBreakProperty: mode, textWrap: .inFrontOfText
                    ) { $0.commonCtrlProperty.marginArray = [283, 283, 9500, 9500] }
                    let pages = try await Support.pages(
                        bodyParagraphs: Support.lines("앞", 5) + [host]
                    )
                    let (page, table) = try XCTUnwrap(pages.lazy.compactMap { page in
                        Support.tables(on: page).first.map { (page, $0) }
                    }.first)
                    expect(table.frame.minY - Support.bodyTop(of: page)).to(
                        beCloseTo(top, within: 0.02), description: "행 \(rowHeight), 나눔 \(mode)"
                    )
                }
            }
        }

        /// 첫 행이 안 들어가 통째로 다음 쪽으로 간 표는 앵커가 있는 쪽의 단 균형에 끼지 않는다 — 그 쪽의 글은
        /// 표가 없을 때와 같은 자리다.
        func testTableCarriedWholeLeavesTheColumnsBalanced() async throws {
            func frames(_ anchor: CoreHwp.HwpParagraph) async throws -> [CGRect] {
                let pages = try await Support.pages(
                    columns: 2,
                    bodyParagraphs: Support.lines("앞", 3) + [anchor] + Support.lines("뒤", 3)
                )
                let page = try XCTUnwrap(pages.first)
                expect(Support.tables(on: page).count) == 0
                return page.blocks.filter { $0.role == .body && $0.kind == .text }.map(\.frame)
            }
            let host = try Self.host(
                rowCount: 3, verticalRelativeTo: .page, verticalOffset: 19000
            )
            let expected = try await frames(HwpSynthetic.textParagraph("앵커"))
            expect(Set(expected.map(\.minX)).count) == 2
            let actual = try await frames(host)
            expect(actual) == expected
        }
    }
#endif
