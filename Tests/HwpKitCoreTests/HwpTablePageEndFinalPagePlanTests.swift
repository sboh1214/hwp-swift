import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 문서의 마지막 쪽(`maximumPages`)에 놓는 표는 남은 단들과 제 각주를 함께 보고 가장 많이 그린다 — 넘긴 행은 그려지지
    /// 않는다 (PR 리뷰).
    final class HwpTablePageEndFinalPagePlanTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        private typealias Page = HwpTablePageEndFinalPageTests

        /// 단이 `columns`개인 한 쪽짜리 문서에 앞 글 `lead`줄과 표를 놓는다.
        private static func pages(
            columns: Int = 1, lead: Int, _ host: CoreHwp.HwpParagraph
        ) async throws -> [HwpPage] {
            try await Page.pages(columns: columns, maximumPages: 1, Support.lines("글", lead) + [host])
        }

        /// 뒤 단에 높이는 들어가도 제 각주까지는 안 들어가는 묶음은 넘기지 않고 앞 단에서 가른다 — 넘기면 거기서 갈려 끝 행이
        /// 사라진다.
        func testAGroupThatDoesNotFitALaterColumnWithItsNotesIsCutHere() async throws {
            for (label, lead, host, expected) in try [
                ("행 뒤의 묶음", 0, Page.host([(40, 0), (80, 0), (85, 3)], spans: [(1, 2)]), [[0, 1], [2]]),
                ("제목 묶음", 1, Page.host([(130, 1), (52, 0), (57, 0)], headerRowCount: 2), [[0], [1, 2]]),
            ] {
                let pages = try await Self.pages(columns: 2, lead: lead, host)
                expect(Page.rows(pages)).to(equal(expected), description: label)
                expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: label)
            }
        }

        /// 묶음의 끝 행 각주가 앞 단의 조각 아래에 안 들어가도 남은 단을 비우지 않고, 각주를 실을 수 있는 행까지 그린다.
        func testANoteThatDoesNotFitUnderTheFirstPieceDoesNotEmptyTheColumns() async throws {
            let rows: [Page.Row] = [(80, 0), (30, 0), (30, 0), (30, 3)]
            for (columns, expected) in [(2, [[0], [1, 2]]), (3, [[0], [1, 2, 3]])] {
                let pages = try await Self.pages(
                    columns: columns, lead: 4, Page.host(rows, spans: [(1, 3)])
                )
                expect(Page.rows(pages)).to(equal(expected), description: "\(columns)단")
                expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: "\(columns)단")
            }
        }

        /// 첫 단에 둔 첫 행이 다음 행의 각주 자리를 막으면, 그 단을 비우고 다음 단에서 시작해 모두 그린다.
        func testARowThatBlocksTheNotesOfLaterRowsStartsInTheNextColumn() async throws {
            for columns in [2, 3] {
                let pages = try await Self.pages(
                    columns: columns, lead: 6, Page.host([(40, 0), (30, 3), (30, 0), (30, 0)])
                )
                expect(Page.rows(pages)).to(equal([[0, 1, 2, 3]]), description: "\(columns)단")
                expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: "\(columns)단")
            }
        }

        /// 뒤 단에 올 행의 각주는 앞 단 조각의 아래 바깥 여백과 겹쳐도 된다 — 여백까지 비우면 그 행을 못 놓는다.
        func testNotesOfALaterColumnMayReachIntoTheMarginBelowThePiece() async throws {
            let pages = try await Self.pages(
                columns: 2, lead: 0, Page.host([(55, 0), (54, 10)], headerRowCount: 2, margin: 2650)
            )
            expect(Page.rows(pages)).to(equal([[0], [1]]))
            expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5))
        }

        /// 각주를 못 싣는 행 앞에서 그치는 표의 마지막 조각도 단 끝까지 채운다 — 닿은 행의 바닥에서 그치면 거기서 한 줄도 못
        /// 보이는 병합 칸이 빈 칸으로 남는다.
        func testTheLastPieceBeforeARowWhoseNotesDoNotFitReachesTheColumnEnd() async throws {
            var host = try Page.host([(27, 0), (57, 0), (11, 0), (100, 12)], spans: [(0, 3)])
            guard case var .table(table)? = host.ctrlHeaderArray?.first else { return fail("표가 없다") }
            let span = try XCTUnwrap(table.cellArray.indices.last)
            table.cellArray[span].header.cellPropertyInfo.appliesInnerMargin = true
            table.cellArray[span].header.cellProperty?.marginArray = [0, 0, 1500, 0]
            host.ctrlHeaderArray = [.table(table)]
            var band = try HwpSynthetic.textParagraph("띠")
            band.ctrlHeaderArray = [.column(HwpSynthetic.column(count: 2, spacing: 1134))]
            let pages = try await Page.pages(
                maximumPages: 1, Support.lines("앞", 9) + [band] + Support.lines("글", 1) + [host]
            )
            expect(Page.rows(pages)).to(equal([[0]]))
            expect(pages.flatMap(Support.cellTexts).filter { $0.hasPrefix("병합") }).to(haveCount(1))
        }

        /// 마지막 쪽에서 다 못 그린 표 뒤의 글은 그 쪽에 이어 놓지 않는다 — 남은 행들 뒤에 올 글이다.
        func testTextAfterATableCutOffAtTheFinalPageIsNotPlacedBelowIt() async throws {
            for mode in [1, 2] as [UInt32] {
                for (label, rows) in [
                    ("각주를 못 싣는 행", [(17, 0), (30, 9), (60, 0)]), ("쪽보다 큰 표", [(17, 0), (150, 0)]),
                ] as [(String, [Page.Row])] {
                    let pages = try await Page.pages(maximumPages: 1, Support.lines("앞", 8) + [
                        Page.host(rows, mode: mode),
                    ] + Support.lines("뒤", 2))
                    let label = "\(label), 나눔 \(mode)"
                    expect(Page.rows(pages).first?.first).to(equal(0), description: label)
                    expect(pages.flatMap(Support.texts).filter { $0.hasPrefix("뒤") })
                        .to(beEmpty(), description: label)
                }
            }
        }

        /// '나눔' 표는 칸 각주가 있어도 제목 묶음을 풀어 들어가는 행을 그린다 — 각주가 없을 때와 같다.
        func testAHeaderGroupWithNotesIsCutOnTheFinalPage() async throws {
            for (columns, lead) in [(1, 8), (2, 20)] {
                for noted in [nil, 0, 1, 2, 3] as [Int?] {
                    let host = try Page.host(
                        (0 ..< 4).map { (30, $0 == noted ? 1 : 0) }, mode: 2, headerRowCount: 2, margin: 283
                    )
                    let pages = try await Self.pages(columns: columns, lead: lead, host)
                    let label = "\(columns)단, 각주 \(String(describing: noted))행"
                    expect(Page.rows(pages).flatMap { $0 }.first).to(equal(0), description: label)
                    expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: label)
                }
            }
        }

        /// 바깥 여백만 빼면 앵커 자리에 들어가는 글 앞으로 표는 통째로 둔다.
        func testAFloatingTableThatFitsWithoutItsMarginsStaysWhole() async throws {
            for columns in [1, 2] {
                for (mode, margin) in [
                    (0, 283), (0, 1500), (1, 11000), (2, 11000),
                ] as [(UInt32, CoreHwp.HWPUNIT16)] {
                    let host = try Page.host(
                        Array(repeating: (30, 0), count: 5), mode: mode, wrap: .inFrontOfText, margin: margin
                    )
                    // 마지막 단에 앵커가 온다.
                    let lead = columns == 1 ? 2 : 14
                    let pages = try await Self.pages(columns: columns, lead: lead, host)
                    expect(Page.rows(pages)).to(
                        equal([[0, 1, 2, 3, 4]]), description: "\(columns)단, 나눔 \(mode), 여백 \(margin)"
                    )
                }
            }
        }

        /// 글 앞으로 표의 묶음을 넘길지는 뒤 단에서 바깥 여백을 뺀 자리로 정한다 — 앞 내용이 있는 단에서는 여백을 안 버린다.
        func testAFloatingGroupIsNotMovedWhereItsMarginsDoNotFit() async throws {
            for margin in [0, 1000] as [CoreHwp.HWPUNIT16] {
                for lead in 0 ... 1 {
                    // 쪽 가운데에서 시작하는 두 단 — 뒤 단도 쪽 맨 위가 아니다.
                    var band = try HwpSynthetic.textParagraph("띠")
                    band.ctrlHeaderArray = [.column(HwpSynthetic.column(count: 2, spacing: 1134))]
                    let pages = try await Page.pages(maximumPages: 1, [
                        Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 3),
                    ] + Support.lines("앞", 2) + [band] + Support.lines("글", lead) + [Page.host(
                        Array(repeating: (25, 0), count: 3), spans: [(0, 3)], wrap: .inFrontOfText,
                        margin: margin
                    )])
                    expect(Page.rows(pages).flatMap { $0 })
                        .to(equal([0, 1, 2]), description: "여백 \(margin), 앞 \(lead)줄")
                }
            }
        }
    }
#endif
