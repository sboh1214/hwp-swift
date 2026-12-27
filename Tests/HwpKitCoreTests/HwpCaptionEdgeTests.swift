import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션이 있는 표의 드문 모양 — 빈 칸, 음수 간격, 서로 겹치는 캡션 문단, 깊은 각주.
    final class HwpCaptionEdgeTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame

        /// 단의 남은 자리가 `room`이 되게 하는 문단들. 한 줄은 16pt다.
        private func filler(leaving room: CGFloat) throws -> [CoreHwp.HwpParagraph] {
            let used = content.height - room
            // 구역의 첫 문단과 높이를 맞추는 표의 문단도 한 줄씩이다.
            let count = Int(used / 16) - 2
            let rest = used - CGFloat(count + 2) * 16
            return try (0 ..< count).map { try HwpSynthetic.textParagraph("앞 \($0)") } + [
                Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 1000, rowHeights: [UInt32((rest * 100).rounded())], cellParagraphs: [[[]]]
                ), treatAsChar: false), suffix: ""),
            ]
        }

        /// 글이 없거나 저장된 줄보다 여러 줄로 나뉜 문단의 줄 간격은 표가 쪽에 들어가는지와 무관하다.
        func testTrailingSpacingOfACellDoesNotMoveTheTable() async throws {
            let long = String(repeating: "글", count: 60)
            var stale = try HwpSynthetic.lineSegParagraph(long, segments: [(location: 0, height: 1000)])
            stale.paraText?.charArray = long.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
            for (name, cell) in [
                ("empty", try HwpSynthetic.textParagraph("")),
                ("saved empty", try HwpSynthetic.lineSegParagraph("", segments: [(location: 0, height: 1000)])),
                ("text", try HwpSynthetic.textParagraph("글")), ("stale", stale),
            ] {
                for property in [UInt32(0), 2] {
                    let table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 20000, rowHeights: [1200], property: property, cellParagraphs: [[[cell]]]
                    ), treatAsChar: false)
                    for (room, page) in [(CGFloat(13), 0), (11, 1)] {
                        var captioned = table
                        captioned.caption = Support.caption(.left)
                        let pages = try await Support.pages(
                            try filler(leaving: room) + [Support.host(captioned, suffix: "")]
                        )
                        let found = pages.firstIndex { $0.blocks.contains { $0.kind == .textbox } }
                        expect(found == page).to(beTrue(), description: "\(name) \(property) \(room) \(found ?? -1)")
                    }
                }
            }
        }

        /// 간격이 음수인 캡션도 따로 놓으면 단 밖으로 나가지 않는다.
        func testDetachedCaptionWithANegativeGapStaysInTheColumn() async throws {
            for direction in [Support.Direction.top, .bottom] {
                var table = HwpSynthetic.placed(try Support.table(property: 0, caption: Support.caption(
                    direction, paragraphs: (0 ..< 2).map { try HwpSynthetic.textParagraph("캡션 \($0)") },
                    gap: -500
                )), treatAsChar: false)
                table.cellArray[0].header.cellProperty?.height = UInt32((content.height - 2) * 100)
                let pages = try await Support.pages([Support.host(table, suffix: ""), HwpSynthetic.textParagraph("끝")])
                let placed = pages.map(Support.placed)
                let captions = placed.flatMap { $0 }.filter { $0.kind == .textbox }
                expect(captions.count).to(equal(1), description: "\(direction)")
                for caption in captions {
                    expect(caption.frame.minY).to(beGreaterThan(content.minY - 0.01), description: "\(direction)")
                    expect(caption.frame.maxY).to(beLessThan(content.maxY + 0.01), description: "\(direction)")
                }
                let caption = try XCTUnwrap(captions.first)
                let page = try XCTUnwrap(pages.first { Support.placed(on: $0).contains { $0.kind == .textbox } })
                for block in page.blocks where block.kind != .textbox {
                    expect(block.frame.intersection(caption.frame).height)
                        .to(beLessThan(0.5), description: "\(direction) \(block.kind)")
                }
            }
        }

        /// 저장된 줄보다 여러 줄로 나뉜 캡션 문단이 다음 문단에 겹치면 뒤에 그린 글이 이긴다.
        func testLaterCaptionParagraphWinsTheClick() async throws {
            let link = String(repeating: "링크", count: 60)
            var first = try HwpSynthetic.lineSegParagraph(link, segments: [(location: 0, height: 1000)])
            let linked = try Support.linked(link: link, url: "https://example.com/first")
            first.paraText?.charArray = linked.paraText?.charArray ?? []
            first.ctrlHeaderArray = linked.ctrlHeaderArray
            for (name, second, url) in [
                ("linked", try Support.linked(link: "둘째 링크 글", url: "https://example.com/second"),
                 "https://example.com/second"),
                ("plain", try HwpSynthetic.textParagraph("둘째 문단의 글"), nil),
            ] as [(String, CoreHwp.HwpParagraph, String?)] {
                for treatAsChar in [false, true] {
                    let table = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                        .bottom, paragraphs: [first, second]
                    )), treatAsChar: treatAsChar)
                    let nested = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 30000, rowHeights: [2000], cellParagraphs: [[[Support.host(table, suffix: "")]]]
                    ), treatAsChar: false)
                    for host in [Support.host(table, suffix: ""), Support.host(nested, suffix: "")] {
                        let pages = try await Support.pages([host])
                        let page = try XCTUnwrap(pages.first)
                        var spot: CGPoint?
                        for block in page.blocks {
                            HwpBlockContentWalker.walkText(block: block) { attributed, rect, _ in
                                guard attributed.string.contains("둘째") else { return }
                                spot = CGPoint(x: rect.minX + 20, y: rect.minY + 6)
                            }
                        }
                        let point = try XCTUnwrap(spot)
                        expect(Support.linkRects(on: page, url: "https://example.com/first")
                            .contains { $0.contains(point) }) == true
                        var opened: String?
                        if case let .hyperlink(found, _)? = HwpHitTester().hit(page: page, point: point) {
                            opened = found
                        }
                        expect(opened == url).to(beTrue(), description: "\(name) \(treatAsChar) \(opened ?? "없음")")
                    }
                }
            }
        }

        /// 거두지 않는 깊이의 각주에 든 표의 캡션은 그려지지 않으므로 탐색 목록에도 없다.
        func testNotesTooDeepToCollectAreNotListed() async throws {
            for depth in 1 ... 5 {
                let captioned = HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.top, paragraphs: [Support.bookmarked("캡션")])),
                    treatAsChar: false
                )
                var paragraph = try Support.noted("칸", note: [Support.host(captioned)])
                for _ in 0 ..< depth {
                    paragraph = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 30000, rowHeights: [2000], cellParagraphs: [[[paragraph]]]
                    ), treatAsChar: false), suffix: "")
                }
                let isDrawn = try await Support.texts(on: Support.pages([paragraph])).contains("캡션")
                expect(isDrawn).to(equal(depth <= 3), description: "\(depth)")
                let listed = try await Support.bookmarks([paragraph])
                expect(listed).to(equal(isDrawn ? ["캡션"] : []), description: "\(depth)")
            }
        }
    }
#endif
