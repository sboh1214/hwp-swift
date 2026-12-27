import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 문서의 마지막 쪽에서 미리 정한 조각이 실제로 놓인 것과 어긋나지 않는다 (PR 리뷰) — 어긋나면 그리지 않은 행의 각주만
    /// 남거나, 표가 없는 다음 쪽으로 가 사라진다.
    final class HwpTablePageEndFinalPagePlacementTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        private typealias Page = HwpTablePageEndFinalPageTests

        /// 이 쪽에 실린 각주의 행 번호
        private static func notedRows(_ pages: [HwpPage]) -> Set<Int> {
            Set(pages.flatMap(\.blocks).flatMap { block -> [Int] in
                guard case let .footnote(note)? = block.payload else { return [] }
                return note.paragraphs.compactMap { paragraph in
                    paragraph.attributedString.string.split(separator: " ").first
                        .flatMap { Int($0.filter(\.isNumber)) }
                }
            })
        }

        /// 각주 글이 제 행 번호로 시작하는 표
        private static func host(
            _ rows: [Page.Row], spans: [Page.Span] = [], mode: UInt32,
            wrap: Page.Wrap = .topAndBottom, margin: CoreHwp.HWPUNIT16 = 0,
            spacing: CoreHwp.HWPUNIT16 = 0
        ) throws -> CoreHwp.HwpParagraph {
            var host = try Page.host(rows, spans: spans, mode: mode, wrap: wrap, margin: margin)
            guard case var .table(table)? = host.ctrlHeaderArray?.first else { return host }
            table.tableProperty.cellSpacing = spacing
            for (index, row) in rows.enumerated() where row.note > 0 {
                table.cellArray[index].paragraphArray = try [Support.noted(
                    HwpSynthetic.textParagraph("행 \(index)"), "\(index)행", lineCount: row.note
                )]
            }
            host.ctrlHeaderArray = [.table(table)]
            return host
        }

        /// 뒤 단이 실은 각주만큼만 비우면 바깥 여백을 되찾는데, 계획이 더 비우고 셈했으면 그 행까지 못 그린다.
        func testNotesOfTheFinalPageBelongToDrawnRows() async throws {
            for (label, columns, host, expected) in try [
                ("셀 단위", 3, Self.host(
                    [(60, 0), (50, 0), (48, 0), (60, 5)], mode: 1, margin: 1000
                ), [[0], [1, 2], [3]]),
                ("나눔", 2, Self.host(
                    [(85, 0), (126, 0), (20, 1), (60, 2)], mode: 2, margin: 2000
                ), [[0, 1], [2]]),
            ] {
                let pages = try await Page.pages(columns: columns, maximumPages: 1, [host])
                let rows = Page.rows(pages)
                expect(Set(rows.flatMap { $0 }))
                    .to(equal(Set(expected.flatMap { $0 })), description: "\(label): \(rows)")
                let last = expected.flatMap { $0 }.last
                expect(Self.notedRows(pages)).to(equal(Set([last].compactMap { $0 })), description: label)
                expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: label)
            }
        }

        /// 첫 행의 글도 병합 칸의 글도 안 들어가는 자리에 빈 띠와 그 행의 각주만 남기지 않는다.
        func testNothingIsDrawnWhereNoTextFits() async throws {
            for (note, lead) in [(1, 10), (0, 11)] {
                for spans in [[], [(0, 3)]] as [[Page.Span]] {
                    let pages = try await Page.pages(maximumPages: 1, Support.lines("글", lead) + [
                        Self.host([(29, note), (57, 0), (27, 0), (98, 0)], spans: spans, mode: 2),
                    ])
                    let label = "각주 \(note)줄, 병합 칸 \(spans.count)개"
                    expect(pages.flatMap { Support.tables(on: $0) }.count).to(equal(0), description: label)
                    expect(Self.notedRows(pages)).to(beEmpty(), description: label)
                }
            }
        }

        /// 각주를 못 싣는 행 앞에서 그쳐도 거기까지 뻗은 병합 칸은 쪽 끝까지 이어 그린다 — 그 행이 이 쪽에서 시작하지 못할 때와
        /// 같다.
        func testAMergedCellContinuesPastTheLastRowItsNotesAllow() async throws {
            for lead in 4 ... 6 {
                var host = try Self.host([(40, 0), (60, 12)], spans: [(0, 2)], mode: 2)
                guard case var .table(table)? = host.ctrlHeaderArray?.first else { return fail("표가 없다") }
                table.cellArray[2].paragraphArray = try Support.lines("줄", 5)
                host.ctrlHeaderArray = [.table(table)]
                let pages = try await Page.pages(maximumPages: 1, Support.lines("글", lead) + [host])
                let label = "앞 글 \(lead)줄"
                expect(Page.rows(pages)).to(equal([[0]]), description: label)
                let texts = Support.cellTexts(on: pages[0]).map { $0.filter { $0 != "\r" } }
                expect(texts.filter { $0.hasPrefix("줄") }.count).to(equal(5), description: label)
                expect(Self.notedRows(pages)).to(beEmpty(), description: label)
                for piece in Support.tables(on: pages[0]) {
                    for cell in piece.table.rows.flatMap(\.cells) {
                        expect(cell.cellFrame.maxY).to(beLessThanOrEqualTo(piece.frame.height + 0.5))
                        expect(cell.paragraphs.map(\.rect.maxY).max() ?? 0)
                            .to(beLessThanOrEqualTo(piece.frame.height + 0.5), description: label)
                    }
                }
            }
        }

        /// 각주가 다 차지한 마지막 쪽의 단에는 표를 놓지 않는다 — 놓으면 1pt 조각의 글이 각주 위에 그려진다. 자리가 조금이라도 남은
        /// 단에는 놓는다.
        func testNothingIsDrawnOverTheNotesOfTheFinalPage() async throws {
            for mode in [1, 2] as [UInt32] {
                for lead in 5 ... 8 {
                    var band = try HwpSynthetic.textParagraph("띠")
                    band.ctrlHeaderArray = [.column(HwpSynthetic.column(count: 3, spacing: 1134))]
                    let noted = try Support.noted(HwpSynthetic.textParagraph("뒤"), lineCount: 9)
                    let pages = try await Page.pages(
                        maximumPages: 1, Support.lines("앞", lead) + [band, noted]
                            + [Self.host([(30, 0), (30, 0)], mode: mode)]
                    )
                    let label = "나눔 \(mode), 앞 글 \(lead)줄"
                    expect(Support.notes(on: pages[0])).toNot(beEmpty(), description: label)
                    expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: label)
                    expect(Support.tables(on: pages[0]).isEmpty).to(equal(lead > 5), description: label)
                }
            }
        }

        /// 글 앞으로 표가 셀 간격 하나 때문에 통째로는 안 들어가도 다음 쪽이 있을 때만큼은 그리고, 뒤 글도 남는다.
        func testAFloatingTableWithCellSpacingIsNotSentPastTheFinalPage() async throws {
            for (rows, lead) in [
                ([(81, 0), (51, 0)], 3), ([(30, 0), (22, 0), (56, 0), (20, 0), (28, 0)], 1),
            ] as [([Page.Row], Int)] {
                for mode in [1, 2] as [UInt32] {
                    let paragraphs = try Support.lines("글", lead) + [
                        Self.host(rows, mode: mode, wrap: .inFrontOfText, spacing: 300),
                    ] + Support.lines("뒤", 2)
                    let free = try await Page.pages(paragraphs)
                    let capped = try await Page.pages(maximumPages: 1, paragraphs)
                    let label = "\(rows.count)행, 나눔 \(mode)"
                    expect(Page.rows(free).flatMap { $0 }.count).to(equal(rows.count), description: label)
                    expect(Page.rows(capped)).to(equal(Page.rows([free[0]])), description: label)
                    expect(Support.texts(on: capped[0]))
                        .to(equal(Support.texts(on: free[0])), description: label)
                }
            }
        }

        /// 같은 행까지 그리면 못 놓은 높이로 견주는데, 병합 칸이 다 덮은 뒤 행의 나머지도 센다.
        func testTextLeftInACoveredRowCounts() async throws {
            // 어느 쪽이든 행의 빈 끝까지는 못 놓는다.
            var host = try Self.host([(60, 0), (120, 0)], spans: [(0, 2)], mode: 2)
            guard case var .table(table)? = host.ctrlHeaderArray?.first else { return fail("표가 없다") }
            // 두 칸이 두 행을 다 덮는다. 첫 칸은 여백이 커 앞 단의 자리에서 시작하지 못한다.
            table.cellArray.remove(at: 1)
            table.cellArray[0].header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 0, rowAddress: 0, rowSpan: 2, width: 3000, height: 18000
            )
            table.cellArray[0].header.cellPropertyInfo.appliesInnerMargin = true
            table.cellArray[0].header.cellProperty?.marginArray = [141, 141, 3000, 2000]
            table.cellArray[1].paragraphArray = try Support.lines("줄", 6)
            host.ctrlHeaderArray = [.table(table)]
            var band = try HwpSynthetic.textParagraph("띠")
            band.ctrlHeaderArray = [.column(HwpSynthetic.column(count: 2, spacing: 1134))]
            let pages = try await Page.pages(maximumPages: 1, [
                Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 7), band, host,
            ])
            let texts = pages.flatMap(Support.cellTexts)
                .map { $0.filter { $0 != "\r" } }.filter { !$0.isEmpty }
            expect(Set(texts)) == Set(["행 0"] + (0 ..< 6).map { "줄 \($0)" })
        }
    }
#endif
