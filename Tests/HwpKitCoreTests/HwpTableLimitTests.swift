import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 상한·조각 상한·문서의 몫은 병적인 문서를 멈추는 안전판이다 — 걸리면 거기서 그칠 뿐, 남은 행을 더 그리려고 배치를
    /// 바꾸지 않는다.
    final class HwpTableLimitTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        private typealias Page = HwpTablePageEndGroupCutTests

        /// 상한을 걸어 볼 문서 하나
        private struct Case {
            let label: String
            let columns: Int
            let mode: UInt32
            let wrap: Page.Wrap
            let isNoted: Bool
            let paragraphs: [CoreHwp.HwpParagraph]
        }

        /// 표의 모양 — `note`는 다섯 행마다 다는 각주의 줄 수다.
        private struct Shape {
            let name: String
            var note = 0
            var spans: [Page.Span] = []
            var headerRowCount = 0
        }

        private static let shapes = [
            Shape(name: "행만"), Shape(name: "각주", note: 2),
            Shape(name: "각주와 제목", note: 1, headerRowCount: 2),
            Shape(name: "병합 칸", spans: [(1, 3), (7, 9)]),
            Shape(name: "각주와 병합 칸", note: 3, spans: [(2, 6), (12, 4)], headerRowCount: 1),
        ]

        /// 행 높이·병합 칸·제목·칸 각주·앞 글을 바꾼 표들. 어느 것이나 세 쪽 넘게 이어진다.
        private static func cases(wraps: [Page.Wrap] = [.topAndBottom, .inFrontOfText]) throws -> [Case] {
            var cases: [Case] = []
            for wrap in wraps {
                for (mode, columns) in [(1, 1), (1, 2), (2, 1), (2, 2), (2, 3)] as [(UInt32, Int)] {
                    for shape in Self.shapes {
                        for lead in [0, 9] {
                            let rows = (0 ..< 20 * columns).map { row -> Page.Row in
                                (24 + row % 3 * 13, row % 5 == 1 ? shape.note : 0)
                            }
                            cases.append(try Case(
                                label: "\(wrap), 나눔 \(mode), \(columns)단, \(shape.name), 앞 글 \(lead)줄",
                                columns: columns, mode: mode, wrap: wrap, isNoted: shape.note > 0,
                                paragraphs: Support.lines("글", lead) + [Page.host(
                                    rows, spans: shape.spans, mode: mode,
                                    headerRowCount: shape.headerRowCount, wrap: wrap, margin: 283
                                )] + Support.lines("뒤", 3)
                            ))
                        }
                    }
                }
            }
            return cases
        }

        /// 쪽 상한에 걸린 문서는 상한이 없을 때의 앞쪽 쪽들 그대로다.
        func testAPageLimitOnlyDropsTheLaterPages() async throws {
            for item in try Self.cases() {
                let free = try await Page.pages(columns: item.columns, item.paragraphs)
                expect(free.count).to(beGreaterThan(3), description: item.label)
                for limit in 1 ... 3 {
                    let pages = try await Page.pages(
                        columns: item.columns, maximumPages: limit, item.paragraphs
                    )
                    expect(pages == Array(free.prefix(limit)))
                        .to(beTrue(), description: "\(item.label), 상한 \(limit)쪽")
                }
            }
        }

        /// 표를 놓다가 문서의 마지막 쪽을 확정하면 없는 다음 쪽의 조각을 만들지 않고, 거기서 끝났을 표의 각주도 싣지 않는다 (PR
        /// 리뷰).
        func testNothingIsPlacedAfterTheLastPage() async throws {
            for mode in [1, 2] as [UInt32] {
                func paginator() throws -> HwpPaginator {
                    try FloatingTablePrecedesTextSupport.paginator(
                        pageHeight: 30000, bodyParagraphs: [Page.host(
                            (0 ..< 8).map { (30, $0 < 6 ? 0 : 1) }, mode: mode
                        )]
                    )
                }
                let free = try paginator()
                let total = await free.totalPages()
                expect(total).to(equal(2), description: "나눔 \(mode)")
                let paginator = try paginator()
                await paginator.overrideMaximumPages(1)
                let count = await paginator.totalPages()
                expect(count).to(equal(1), description: "나눔 \(mode)")
                let reserved = await paginator.footnoteReservedHeight
                expect(reserved).to(equal(0), description: "나눔 \(mode)")
                let measured = await paginator.footnoteCoordinator.footnoteHeightCache.count
                expect(measured).to(equal(0), description: "나눔 \(mode)")
            }
        }

        /// 조각 상한에 걸린 표도 상한이 없을 때의 앞쪽 조각들 그대로다. 칸 각주가 있는 '나눔' 표는 끝나는 쪽에서 각주 자리를
        /// 비우므로 따로 본다.
        func testASegmentLimitOnlyDropsTheLaterPieces() async throws {
            for item in try Self.cases() where !(item.mode == 2 && item.isNoted) {
                let free = try await Page.pages(columns: item.columns, item.paragraphs)
                    .flatMap { Support.tables(on: $0) }
                for limit in 1 ... 4 {
                    let pieces = try await Page.pages(
                        columns: item.columns, segments: limit, item.paragraphs
                    ).flatMap { Support.tables(on: $0) }
                    let label = "\(item.label), 상한 \(limit)조각"
                    expect(pieces.count).to(equal(limit), description: label)
                    expect(pieces.map(\.frame)).to(equal(free.prefix(limit).map(\.frame)), description: label)
                    expect(pieces.map(\.table) == free.prefix(limit).map(\.table))
                        .to(beTrue(), description: label)
                }
            }
        }

        /// 한도에서 그친 '나눔' 표의 각주는 조각을 덮지 않고, 그린 행의 것이 모두 실리며 안 그린 행의 것은 없다.
        func testNotesOfATableCutOffBelongToItsDrawnRows() async throws {
            for item in try Self.cases(wraps: [.topAndBottom]) where item.mode == 2 && item.isNoted {
                for limit in 1 ... 5 {
                    let pages = try await Page.pages(
                        columns: item.columns, segments: limit, item.paragraphs
                    )
                    let label = "\(item.label), 상한 \(limit)조각"
                    let rows = Page.rows(pages)
                    expect(rows.count).to(equal(limit), description: label)
                    expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: label)
                    let drawn = Set(rows.flatMap { $0 }).filter { $0 % 5 == 1 }
                    expect(Self.noteCount(on: pages)).to(equal(drawn.count), description: label)
                }
            }
        }

        /// 끝까지 다 그리는 표가 뒤 단에서 한도에 닿을 수 있어도 각주가 앞 단의 조각을 덮지 않는다.
        func testNotesDoNotCoverAnEarlierColumnNearTheLimit() async throws {
            for columns in 2 ... 3 {
                for count in [8, 11, 15] {
                    let host = try Page.host(
                        (0 ..< count).map { (30, $0 % 5 == 1 ? 2 : 0) }, mode: 2
                    )
                    for limit in 1 ... 4 {
                        let pages = try await Page.pages(columns: columns, segments: limit, [host])
                        let label = "\(columns)단, \(count)행, 상한 \(limit)조각"
                        expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: label)
                        let drawn = Set(Page.rows(pages).flatMap { $0 }).filter { $0 % 5 == 1 }
                        expect(Self.noteCount(on: pages)).to(equal(drawn.count), description: label)
                    }
                }
            }
        }

        /// 실린 각주의 수 — 각주마다 첫 문단은 `각주 0`이다.
        private static func noteCount(on pages: [HwpPage]) -> Int {
            pages.flatMap(\.blocks).reduce(0) { count, block in
                guard case let .footnote(note)? = block.payload else { return count }
                return count + note.paragraphs.filter {
                    $0.attributedString.string.contains("각주 0")
                }.count
            }
        }
    }
#endif
