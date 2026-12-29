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

        /// 옆 캡션의 폭보다 큰 음수 간격은 캡션을 표의 가장자리까지만 끌어당긴다 — 자리를 비우지 않은 곳에 놓지 않는다.
        func testSideCaptionWithALargeNegativeGapStaysInTheTableBox() async throws {
            for direction in [Support.Direction.left, .right] {
                for gap in [CoreHwp.HWPUNIT16(-4000), -1000, -400, 800] {
                    let (table, caption) = try await Support.single([Support.host(HwpSynthetic.placed(
                        try Support.table(caption: Support.caption(
                            direction, paragraphs: [try HwpSynthetic.textParagraph("옆")], width: 1000, gap: gap
                        )), treatAsChar: false
                    ))])
                    // 폭 10pt인 캡션.
                    let outside = max(0, 10 + CGFloat(gap) / 100)
                    let edge = direction == .left ? table.frame.minX - outside : table.frame.maxX + outside - 10
                    expect(caption.frame.minX).to(beCloseTo(edge, within: 0.01), description: "\(direction) \(gap)")
                }
            }
        }

        /// 음수 간격이 표보다 크면 캡션은 표를 지나 앞뒤 글에 겹친다. 자리는 글 높이와 간격을 더한 만큼만 비운다.
        /// 한글 12.30이 그렇다 — 글 40pt, 간격 -30pt, 표 20pt이면 캡션은 표 위로 10pt 나가고 뒤 글은 표 10pt 아래다.
        func testCaptionWithAGapLargerThanTheTableOverlapsLikeHancom() async throws {
            let lines = try (0 ..< 4).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            for direction in [Support.Direction.top, .bottom] {
                for treatAsChar in [false, true] {
                    let table = HwpSynthetic.placed(
                        try Support.table(caption: Support.caption(direction, paragraphs: lines, gap: -4000)),
                        treatAsChar: treatAsChar
                    )
                    let pages = try await Support.pages([
                        HwpSynthetic.textParagraph("앞"), Support.host(table, suffix: ""),
                        HwpSynthetic.textParagraph("뒤"),
                    ])
                    let blocks = try XCTUnwrap(pages.first).blocks
                    let caption = try XCTUnwrap(blocks.first { $0.kind == .textbox }).frame
                    let placed = try XCTUnwrap(blocks.first { $0.kind == .table }).frame
                    let name = "\(direction) \(treatAsChar)"
                    expect(placed.height).to(beLessThan(40), description: name)
                    if direction == .top {
                        expect(caption.maxY).to(beCloseTo(placed.minY + 40, within: 0.01), description: name)
                    } else {
                        expect(caption.minY).to(beCloseTo(placed.maxY - 40, within: 0.01), description: name)
                    }
                }
            }
        }

        /// 저장된 줄이 캡션의 줄에 놓인 도형보다 낮으면 저장한 뒤에 도형이 커진 것이다. 한글 12.30은 그 줄을 다시 잰다 —
        /// 10pt 줄에 50pt 그림이 있으면 표를 그림 아래에 그린다. 글만 있는 캡션은 저장된 줄을 그대로 쓴다.
        func testSavedLineLowerThanAnInlineShapeIsMeasuredAgain() async throws {
            func caption(saved: Int32, shapeHeight: UInt32?) throws -> CoreHwp.HwpParagraph {
                var paragraph = shapeHeight == nil
                    ? try HwpSynthetic.textParagraph(String(repeating: "캡션", count: 40))
                    : HwpSynthetic.paragraphWithInlineControl(prefix: "그림", suffix: "")
                if let shapeHeight {
                    paragraph.ctrlHeaderArray = [
                        .genShapeObject(HwpSynthetic.inlineShapeObject(width: 3000, height: shapeHeight)),
                    ]
                }
                paragraph.paraLineSeg = try HwpSynthetic.lineSegParagraph(
                    "", segments: [(location: 0, height: saved)]
                ).paraLineSeg
                return paragraph
            }
            for direction in [Support.Direction.top, .bottom] {
                for treatAsChar in [false, true] {
                    for (saved, shapeHeight, expected) in [
                        (Int32(1000), UInt32(5000), CGFloat(50)), (5000, 5000, 50), (1000, 1000, 10), (1000, nil, 10),
                    ] as [(Int32, UInt32?, CGFloat)] {
                        let table = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                            direction, paragraphs: [caption(saved: saved, shapeHeight: shapeHeight)]
                        )), treatAsChar: treatAsChar)
                        let pages = try await Support.pages([Support.host(table, suffix: "")])
                        let placed = Support.placed(on: try XCTUnwrap(pages.first))
                        let block = try XCTUnwrap(placed.first { $0.kind == .textbox })
                        let name = "\(direction) \(treatAsChar) \(saved) \(shapeHeight ?? 0)"
                        expect(block.frame.height).to(beCloseTo(expected, within: 0.01), description: name)
                        let frames = placed.map(\.frame)
                        expect(frames[0].maxY + 8).to(beCloseTo(frames[1].minY, within: 0.01), description: name)
                    }
                }
            }
        }

        /// 저장된 줄과 견주는 것은 줄에 놓은 개체뿐이다. 글꼴이 저장된 줄보다 조금 높은 번호의 글자는 견주지 않는다.
        func testNumberTallerThanItsSavedLineKeepsTheSavedLine() async throws {
            for saved in [Int32(500), 1000] {
                var caption = Support.numbered("표 ")
                caption.ctrlHeaderArray = [HwpSynthetic.autoNumberControl(kind: 4, number: 1)]
                caption.paraLineSeg = try HwpSynthetic.lineSegParagraph(
                    "", segments: [(location: 0, height: saved)]
                ).paraLineSeg
                let table = HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.bottom, paragraphs: [caption])), treatAsChar: false
                )
                let pages = try await Support.pages([Support.host(table, suffix: "")])
                let block = try XCTUnwrap(Support.placed(on: try XCTUnwrap(pages.first)).last)
                expect(block.text) == "표 1"
                expect(block.frame.height).to(beCloseTo(CGFloat(saved) / 100, within: 0.01), description: "\(saved)")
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

        /// 글은 한 단에 들어가는데 간격까지는 안 들어가는 캡션도 따로 놓으면 단 밖으로 나가지 않는다.
        func testDetachedCaptionWhoseGapDoesNotFitStaysInTheColumn() async throws {
            let lines = try (0 ..< Int(content.height / 16)).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            for direction in [Support.Direction.top, .bottom] {
                for leading in [0, 3] {
                    let table = HwpSynthetic.placed(try Support.table(
                        rows: 2, caption: Support.caption(direction, paragraphs: lines, gap: 5000)
                    ), treatAsChar: false)
                    let pages = try await Support.pages(
                        (0 ..< leading).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                            + [Support.host(table, suffix: ""), HwpSynthetic.textParagraph("끝")]
                    )
                    let captions = pages.flatMap(Support.placed).filter { $0.kind == .textbox }
                    expect(captions.count).to(equal(1), description: "\(direction)")
                    let caption = try XCTUnwrap(captions.first).frame
                    expect(caption.height).to(beLessThan(content.height), description: "\(direction)")
                    expect(caption.height + 50).to(beGreaterThan(content.height), description: "\(direction)")
                    expect(caption.minY).to(beGreaterThan(content.minY - 0.01), description: "\(direction)")
                    expect(caption.maxY).to(beLessThan(content.maxY + 0.01), description: "\(direction)")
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

        /// 글자 위치를 올려 앞 문단의 글 위에 그려진 캡션의 링크도 눌린다. 앞 문단의 링크에는 진다.
        func testRaisedLinkOverThePreviousParagraphOpens() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            let index = Shapes.index(shapes: try [Shapes.shape(), Shapes.shape(position: -100)])
            var raised = try Support.linked(link: "올린 링크 글", url: "https://example.com/raised")
            var shapes = CoreHwp.HwpParaCharShape()
            (shapes.startingIndex, shapes.shapeId) = ([0], [1])
            raised.paraCharShape = shapes
            for (name, first, url) in [
                ("plain", try HwpSynthetic.textParagraph("앞 문단의 글이다"), "https://example.com/raised"),
                ("linked", try Support.linked(link: "앞 문단의 링크다", url: "https://example.com/first"),
                 "https://example.com/first"),
            ] {
                let table = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                    .bottom, paragraphs: [first, raised]
                )), treatAsChar: false)
                let nested = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 30000, rowHeights: [2000], cellParagraphs: [[[Support.host(table, suffix: "")]]]
                ), treatAsChar: false)
                for host in [Support.host(table, suffix: ""), Support.host(nested, suffix: "")] {
                    let laid = try await EditorFixture.lay(sections: [Support.section([host])], index: index)
                    let page = try XCTUnwrap(laid.document.pages.first)
                    var spot: CGPoint?
                    for block in page.blocks {
                        HwpBlockContentWalker.walkText(block: block) { attributed, rect, _ in
                            guard attributed.string.contains("올린") else { return }
                            spot = CGPoint(x: rect.minX + 14, y: rect.minY - 8)
                        }
                    }
                    let point = try XCTUnwrap(spot)
                    expect(Support.linkRects(on: page, url: "https://example.com/raised")
                        .contains { $0.contains(point) }) == true
                    var opened: String?
                    if case let .hyperlink(found, _)? = HwpHitTester().hit(page: page, point: point) {
                        opened = found
                    }
                    expect(opened).to(equal(url), description: name)
                }
            }
        }

        /// 고정 줄 간격 줄에 놓인 표가 그 줄보다 높아도 칸은 마지막 문단까지만 자란다 (한글 12.30 실측: 26pt).
        func testInlineTableOnAFixedLineDoesNotGrowTheCell() async throws {
            let index = HwpSynthetic.outlineIndex(paraShapes: [0: CoreHwp.HwpParaShape(
                hwpxProperty1: 0, marginLeft: 0, marginRight: 0, indent: 0, paragraphSpacingTop: 0,
                paragraphSpacingBottom: 0, lineSpacing: 3200, tabDefId: 0, numberingOrBulletId: 0,
                borderFillId: 0, borderSpacingLeft: 0, borderSpacingRight: 0, borderSpacingTop: 0,
                borderSpacingBottom: 0, property3: 1, lineSpacing2: 3200
            )])
            for direction in [Support.Direction.top, .bottom] {
                var heights: [CGFloat] = []
                for others in 0 ... 1 {
                    // 표는 40pt, 캡션의 자리는 18pt다.
                    let inner = HwpSynthetic.placed(
                        try Support.table(rows: 2, caption: Support.caption(direction)), treatAsChar: true
                    )
                    let rest = try (0 ..< others).map { _ in try HwpSynthetic.textParagraph("뒤") }
                    let outer = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 30000, rowHeights: [282, 1000],
                        cellParagraphs: [[[Support.host(inner, suffix: "")] + rest], [[]]]
                    ), treatAsChar: false)
                    let laid = try await EditorFixture.lay(
                        sections: [Support.section([Support.host(outer, suffix: "")])], index: index
                    )
                    let table = laid.document.pages[0].blocks.lazy.compactMap { block -> HwpTableFrame? in
                        guard case let .table(table) = block.payload else { return nil }
                        return table
                    }.first
                    heights.append(try XCTUnwrap(table).rows[0].rowFrame.height)
                }
                expect(heights[0]).to(beCloseTo(58, within: 0.5), description: "\(direction)")
                expect(heights[1]).to(beCloseTo(26, within: 0.5), description: "\(direction)")
            }
        }

        /// 저장된 줄보다 우리 줄이 많은 칸의 뒤 조각도 마지막 줄의 줄 간격을 빼고 쪽에 들어가면 더 나누지 않는다.
        func testRestOfACellThatFitsWithoutItsLineSpacingIsNotSplit() async throws {
            let count = 92
            for (last, pieces) in [(Int32(1800), 2), (2200, 2), (2400, 3)] {
                // 저장된 줄은 네 글자, 폭이 25pt인 칸의 우리 줄은 두 글자다.
                let paragraph = try HwpSynthetic.columnCacheParagraph(
                    String(repeating: "가", count: count * 4), segments: (0 ..< count).map {
                        .init(
                            textIndex: UInt32($0 * 4), location: Int32($0 * 1600),
                            height: $0 == count - 1 ? last : 1000, width: 4000
                        )
                    }
                )
                for caption in [Support.caption(.right), nil] {
                    var table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 2500, rowHeights: [1000], cellParagraphs: [[[paragraph]]]
                    ), treatAsChar: false)
                    table.caption = caption
                    let heights = try await Support.pages([Support.host(table, suffix: "")])
                        .flatMap(\.blocks).filter { $0.kind == .table }.map(\.frame.height)
                    // 첫 조각은 46줄 736pt다. 둘째 조각은 줄 간격을 빼고 738pt, 742pt, 744pt가 남고 한 쪽은 742.68pt다.
                    expect(heights.count).to(equal(pieces), description: "\(last) \(caption == nil) \(heights)")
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

        /// 안쪽 표의 칸에 든 표의 캡션이 쪽 끝을 넘으면 안쪽 표를 통째로 다음 쪽으로 보낸다.
        func testCaptionTwoTablesDeepIsNotLeftBelowThePage() async throws {
            for lines in 40 ... 46 {
                var paragraph = Support.host(
                    HwpSynthetic.placed(try Support.table(caption: Support.caption(.bottom)), treatAsChar: false),
                    suffix: ""
                )
                for lines in [0, lines] {
                    let above = try (0 ..< lines).map { try HwpSynthetic.textParagraph("줄\($0)") }
                    paragraph = try Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 30000, rowHeights: [1000],
                        cellParagraphs: [[above + [paragraph, HwpSynthetic.textParagraph("끝")]]]
                    ), treatAsChar: false), suffix: "")
                }
                var bottoms: [CGFloat] = []
                for page in try await Support.pages([paragraph]) {
                    for block in page.blocks {
                        guard case let .table(table) = block.payload else { continue }
                        bottoms += table.rows.flatMap(\.cells).flatMap(\.nestedTables)
                            .map { block.frame.minY + $0.boxRect.maxY - 56.68 - 742.68 }
                    }
                }
                expect(bottoms.count).to(equal(1), description: "\(lines)")
                expect(bottoms.max()).to(beLessThanOrEqualTo(0.5), description: "\(lines)")
            }
        }

        private func link(at point: CGPoint, on page: HwpPage) -> String? {
            guard case let .hyperlink(url, _)? = HwpHitTester().hit(page: page, point: point) else { return nil }
            return url
        }

        /// 글자 위치를 올려 표의 마지막 줄 위에 그려진 캡션의 글은 그 줄의 링크에 진다. 링크가 아닌 글에는 이긴다.
        func testRaisedCaptionYieldsToTheLinkInTheLastRow() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            let index = Shapes.index(shapes: try [Shapes.shape(), Shapes.shape(position: -100)])
            let (cellURL, captionURL) = ("https://example.com/cell", "https://example.com/caption")
            for (isCellLinked, isCaptionLinked) in [(true, true), (true, false), (false, true), (false, false)] {
                var raised = try isCaptionLinked
                    ? Support.linked(link: "올린 캡션 글", url: captionURL) : HwpSynthetic.textParagraph("올린 캡션 글")
                var shapes = CoreHwp.HwpParaCharShape()
                (shapes.startingIndex, shapes.shapeId) = ([0], [1])
                raised.paraCharShape = shapes
                let last = try isCellLinked
                    ? Support.linked(link: "칸의 링크 글이다", url: cellURL) : HwpSynthetic.textParagraph("칸의 링크 아닌 글")
                let url = isCellLinked ? cellURL : isCaptionLinked ? captionURL : nil
                let host = Support.host(HwpSynthetic.placed(try Support.table(
                    caption: Support.caption(.bottom, paragraphs: [raised], gap: 0),
                    cell: [HwpSynthetic.textParagraph("앞"), last]
                ), treatAsChar: false), suffix: "")
                let nested = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 30000, rowHeights: [2000], cellParagraphs: [[[host]]]
                ), treatAsChar: false), suffix: "")
                let note = try Support.noted("본문", note: [host])
                for (name, host) in [("body", host), ("cell", nested), ("note", note)] {
                    let laid = try await EditorFixture.lay(sections: [Support.section([host])], index: index)
                    let page = try XCTUnwrap(laid.document.pages.first)
                    var spot: CGPoint?
                    for block in page.blocks {
                        HwpBlockContentWalker.walkText(block: block) { attributed, rect, _ in
                            guard attributed.string.contains("올린") else { return }
                            spot = CGPoint(x: rect.minX + 12, y: rect.minY - 5)
                        }
                    }
                    let point = try XCTUnwrap(spot)
                    let label = "\(name) \(isCellLinked) \(isCaptionLinked)"
                    expect(self.link(at: point, on: page) == url).to(beTrue(), description: label)
                    expect(HwpHitTester().hit(page: page, point: point)).toNot(beNil(), description: label)
                }
            }
        }
    }
#endif
