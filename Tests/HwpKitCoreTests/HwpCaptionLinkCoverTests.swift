import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸의 글이 뒤에 놓인 표와 캡션의 링크를 가리는지.
    final class HwpCaptionLinkCoverTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 저장된 줄보다 여러 줄로 나뉘거나 칸보다 넓은 글자가 제 문단 밖에 그려져도, 그 글자를 누르면 뒤에 놓인
        /// 캡션의 링크가 열리지 않는다.
        func testTextBeyondItsParagraphCoversTheLinkBehindIt() async throws {
            let text = String(repeating: "글", count: 60)
            var paragraph = try HwpSynthetic.lineSegParagraph(text, segments: [(location: 0, height: 1000)])
            paragraph.paraText?.charArray = text.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
            let captioned = Support.host(HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .top, paragraphs: (0 ..< 4).map { _ in
                    try Support.linked("", link: String(repeating: "링크", count: 10))
                }
            )), treatAsChar: false, textWrap: .behindText), suffix: "")
            let table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [20000], cellParagraphs: [[[paragraph, captioned]]]
            ), treatAsChar: false)
            let pages = try await Support.pages([Support.host(table, suffix: "")])
            let page = try XCTUnwrap(pages.first)
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
            guard case let .table(frame) = block.payload else { return fail("no table") }
            let drawn = try XCTUnwrap(frame.rows[0].cells[0].paragraphs.first)
            let lines = HwpDrawnTextLayout.lines(
                attributedString: drawn.attributedString,
                origin: CGPoint(x: block.frame.minX + drawn.rect.minX, y: block.frame.minY + drawn.rect.minY),
                lineWidth: drawn.rect.width
            )
            let links = Support.linkRects(on: page)
            let covered = lines.map(\.selectionRect).filter { line in
                line.minY > block.frame.minY + drawn.rect.maxY + 15 && links.contains { $0.intersects(line) }
            }
            expect(covered).toNot(beEmpty())
            for line in covered {
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: line.minX + 30, y: line.midY))
                if case .hyperlink? = hit {
                    fail("\(line)")
                }
            }
        }

        /// 저장된 줄보다 여러 줄로 나뉜 본문이 캡션 위로 내려오면, 문단 전체에 걸린 링크가 글자를 따라 열린다.
        func testLinkOfABodyLineOverACaptionOpens() async throws {
            let url = "https://example.com/body"
            var control = CoreHwp.HwpHyperlink()
            control.url = url
            var long = try HwpSynthetic.lineSegParagraph(
                String(repeating: "가", count: 220), segments: [(location: 0, height: 1000)]
            )
            long.ctrlHeaderArray = [.hyperLink(control)]
            let captioned = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .top, paragraphs: (0 ..< 8).map { _ in
                    try HwpSynthetic.textParagraph(String(repeating: "위", count: 30))
                }, gap: 0
            )), treatAsChar: false, textWrap: .behindText)
            let pages = try await Support.pages([Support.host(captioned, suffix: ""), long])
            let page = try XCTUnwrap(pages.first)
            let captionIndex = try XCTUnwrap(page.blocks.firstIndex { $0.kind == .textbox })
            let caption = page.blocks[captionIndex]
            let block = try XCTUnwrap(page.blocks.first { $0.attributedString?.length == 220 })
            expect(block.hyperlinkURL) == url
            let lines = try HwpDrawnTextLayout.lines(
                attributedString: XCTUnwrap(block.attributedString), origin: block.frame.origin,
                lineWidth: block.frame.width
            ).map(\.selectionRect)
            expect(lines.count) >= 5
            for line in lines {
                let point = CGPoint(x: caption.frame.minX + 50, y: line.midY)
                expect(caption.frame.contains(point)).to(beTrue(), description: "\(line) \(caption.frame)")
                let hit = HwpHitTester().hit(page: page, point: point)
                expect(hit).to(
                    equal(.hyperlink(url: url, blockIndex: page.blocks.firstIndex(of: block) ?? -1)),
                    description: "\(line)"
                )
            }
        }

        /// 바깥 표 밖으로 나간 안쪽 캡션의 링크를 칸의 글자가 가리면, 그 밑에 비치지 않는 본문 링크도 열리지 않는다.
        func testCoveredCaptionLinkOutsideTheTableHidesTheBodyLink() async throws {
            let text = String(repeating: "글", count: 140)
            var paragraph = try HwpSynthetic.lineSegParagraph(text, segments: [(location: 0, height: 1000)])
            paragraph.paraText?.charArray = text.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
            let captioned = Support.host(HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .bottom, paragraphs: (0 ..< 4).map { _ in
                    try Support.linked("", link: String(repeating: "링크", count: 10), url: "https://example.com/caption")
                }
            )), treatAsChar: false, textWrap: .behindText), suffix: "")
            var host = try Support.linked(link: String(repeating: "본문 ", count: 200))
            host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
            host.ctrlHeaderArray?.append(.table(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [2000], cellParagraphs: [[[paragraph, captioned]]]
            ), treatAsChar: false, textWrap: .inFrontOfText)))
            let pages = try await Support.pages([host])
            let page = try XCTUnwrap(pages.first)
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
            guard case let .table(frame) = block.payload else { return fail("no table") }
            let drawn = try XCTUnwrap(frame.rows[0].cells[0].paragraphs.first)
            let lines = HwpDrawnTextLayout.lines(
                attributedString: drawn.attributedString,
                origin: CGPoint(x: block.frame.minX + drawn.rect.minX, y: block.frame.minY + drawn.rect.minY),
                lineWidth: drawn.rect.width
            ).map(\.selectionRect)
            let links = Support.linkRects(on: page, url: "https://example.com/caption")
            let covered = lines.filter { line in
                line.minY > block.frame.maxY + 3 && line.width > 60 && links.contains { $0.intersects(line) }
            }
            expect(covered).toNot(beEmpty())
            for line in covered {
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: line.minX + 30, y: line.midY))
                if case .hyperlink? = hit {
                    fail("\(line)")
                }
            }
        }

        /// 칸이나 각주에 든 표에서도 위로 솟은 칸의 글은 위 캡션의 링크에 진다. 칸에 든 도형이 거기까지 덮으면 지지 않는다.
        func testRaisedTextOfANestedTableYieldsToTheLinkInTheCaptionAbove() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            let index = Shapes.index(shapes: try [Shapes.shape(), Shapes.shape(position: -100)])
            var raised = try HwpSynthetic.textParagraph("올린 칸의 글")
            var shapes = CoreHwp.HwpParaCharShape()
            (shapes.startingIndex, shapes.shapeId) = ([0], [1])
            raised.paraCharShape = shapes
            for (isLinked, isInNote) in [(true, false), (false, false), (true, true), (false, true)] {
                let caption = try isLinked
                    ? Support.linked(link: "캡션의 링크 글이다")
                    : HwpSynthetic.textParagraph("캡션의 링크 아닌 글")
                let host = Support.host(HwpSynthetic.placed(try Support.table(
                    caption: Support.caption(.top, paragraphs: [caption], gap: 0), cell: [raised]
                )), suffix: "")
                let paragraph = try isInNote ? Support.noted("본문", note: [host]) : Support.host(HwpSynthetic.placed(
                    HwpSynthetic.table(cellWidth: 30000, rowHeights: [9000], cellParagraphs: [[[host]]]),
                    treatAsChar: false
                ), suffix: "")
                let pages = try await Support.pages(in: [Support.section([paragraph])], index: index)
                let page = try XCTUnwrap(pages.first)
                let block = try XCTUnwrap(page.blocks.first { $0.kind == (isInNote ? .footnote : .table) })
                let nested: HwpNestedTableFrame? = switch block.payload {
                case let .table(table)?: table.rows.first?.cells.first?.nestedTables.first
                case let .footnote(note)?: note.nestedTables.first
                default: nil
                }
                let rect = try XCTUnwrap(nested).rect.offsetBy(dx: block.frame.minX, dy: block.frame.minY)
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: rect.minX + 12, y: rect.minY - 4))
                let isLink = if case .hyperlink? = hit { true } else { false }
                expect(isLink).to(equal(isLinked), description: "\(isInNote) \(String(describing: hit))")
                expect(hit).toNot(beNil())
            }
        }

        /// 솟은 칸의 글이 앞 칸이나 글 뒤 평면에 있는 다른 표의 캡션 위에 있어도 그 링크가 열린다. 캡션이 아닌 링크는
        /// 종전대로 가린다.
        func testRaisedTextOfANestedTableYieldsToACaptionInAnotherCellOrPlane() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            let index = Shapes.index(shapes: try [Shapes.shape(), Shapes.shape(position: -100, size: 4000)])
            var raised = try HwpSynthetic.textParagraph("올린 칸의 글")
            var shapes = CoreHwp.HwpParaCharShape()
            (shapes.startingIndex, shapes.shapeId) = ([0], [1])
            raised.paraCharShape = shapes
            let link = try Support.linked("", link: "링크 글이다 링크 글이다")
            let above = Support.host(HwpSynthetic.placed(try Support.table(caption: nil, cell: [raised])), suffix: "")
            func captioned(_ caption: CoreHwp.HwpParagraph, isBehind: Bool = false) throws -> CoreHwp.HwpParagraph {
                Support.host(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.bottom, paragraphs: [caption], gap: 0)),
                    treatAsChar: !isBehind, textWrap: isBehind ? .behindText : .topAndBottom
                ), suffix: "")
            }
            let plain = try HwpSynthetic.textParagraph("링크 아닌 글이다")
            let empty = try HwpSynthetic.textParagraph("")
            for (name, opens, rows) in try [
                ("앞 칸의 캡션", true, [[captioned(link)], [above]]),
                ("글 뒤의 캡션", true, [[captioned(link, isBehind: true), empty, empty, above]]),
                ("링크 없는 캡션", false, [[captioned(plain)], [above]]),
                ("캡션 뒤의 글", false, [[captioned(plain), link], [above]]),
            ] {
                let outer = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 30000, rowHeights: rows.map { _ in 1000 }, cellParagraphs: rows.map { [$0] }
                ), treatAsChar: false)
                let section = Support.section([Support.host(outer, suffix: "")])
                let pages = try await Support.pages(in: [section], index: index)
                let page = try XCTUnwrap(pages.first)
                let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
                guard case let .table(frame)? = block.payload else { return fail("표가 없다") }
                let nested = try XCTUnwrap(frame.rows.last?.cells.first?.nestedTables.last).rect
                    .offsetBy(dx: block.frame.minX, dy: block.frame.minY)
                // 40pt 글자는 제 표 위로 서른 남짓 pt 솟는다.
                let line = Support.linkRects(on: page).first?.midY ?? nested.minY - 20
                expect(nested.minY - line).to(beGreaterThan(10), description: name)
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: nested.minX + 12, y: line))
                let isLink = if case .hyperlink? = hit { true } else { false }
                expect(isLink).to(equal(opens), description: "\(name) \(String(describing: hit))")
                expect(hit).toNot(beNil(), description: name)
            }
        }

        /// 겹친 두 표의 칸에서 솟은 글이 같은 캡션의 링크 위에 있어도 그 링크가 열린다.
        func testRaisedTextOfTwoOverlappingTablesYieldsToTheLinkInTheCaptionAbove() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            let index = Shapes.index(shapes: try [Shapes.shape(), Shapes.shape(position: -100)])
            func host(_ caption: CoreHwp.HwpParagraph, order: Int32) throws -> CoreHwp.HwpParagraph {
                var raised = try HwpSynthetic.textParagraph("올린 칸의 글")
                var shapes = CoreHwp.HwpParaCharShape()
                (shapes.startingIndex, shapes.shapeId) = ([0], [1])
                raised.paraCharShape = shapes
                var table = HwpSynthetic.placed(try Support.table(
                    caption: Support.caption(.top, paragraphs: [caption], gap: 0), cell: [raised]
                ), treatAsChar: false, textWrap: .inFrontOfText)
                table.commonCtrlProperty.zOrder = order
                return Support.host(table, suffix: "")
            }
            let note = try Support.joined([
                host(Support.linked(link: "캡션의 링크 글이다"), order: 1),
                host(HwpSynthetic.textParagraph("가"), order: 2),
            ])
            let section = try Support.section([Support.noted("본문", note: [note])])
            let pages = try await Support.pages(in: [section], index: index)
            let page = try XCTUnwrap(pages.first)
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .footnote })
            guard case let .footnote(footnote)? = block.payload else { return fail("각주가 없다") }
            let rect = try XCTUnwrap(footnote.nestedTables.first).rect
                .offsetBy(dx: block.frame.minX, dy: block.frame.minY)
            let hit = HwpHitTester().hit(page: page, point: CGPoint(x: rect.minX + 32, y: rect.minY - 4))
            let isLink = if case .hyperlink? = hit { true } else { false }
            expect(isLink).to(beTrue(), description: "\(String(describing: hit))")
        }
    }

    extension HwpCaptionLinkCoverTests {
        /// 글 뒤에 놓인 캡션의 링크는 그 위에 있는 본문이나 각주나 수식의 글이 없는 자리에서도 열리고, 글자 위에서는 열리지
        /// 않는다.
        func testLinkSeenBesideAShortLineOpens() async throws {
            for name in ["본문", "각주", "수식", "빈 조각"] {
                let isNote = name == "각주"
                let captioned = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                    .top, paragraphs: [try Support.linked("", link: String(repeating: "링크", count: 12))]
                )), treatAsChar: false, verticalRelativeTo: .page, verticalOffset: isNote ? 66000 : 20000,
                textWrap: .behindText)
                let short = try (0 ..< (isNote ? 8 : 40)).map { _ in try HwpSynthetic.textParagraph("짧은") }
                let pages = try await Support.pages(
                    [Support.host(captioned, suffix: "")] + (isNote ? [Support.noted("본문", note: short)] : short)
                )
                var page = try XCTUnwrap(pages.first)
                let link = try XCTUnwrap(Support.linkRects(on: page).first)
                let index = try XCTUnwrap(page.blocks.firstIndex {
                    $0.kind == (isNote ? .footnote : .text) && $0.frame.minY <= link.midY && $0.frame.maxY > link.midY
                })
                let frame = page.blocks[index].frame
                let text = try XCTUnwrap(HwpBlockContentWalker.plainText(of: page.blocks[index]) ?? {
                    guard case let .footnote(note)? = page.blocks[index].payload else { return nil }
                    return note.paragraphs.first?.attributedString
                }())
                let glyph = try XCTUnwrap(HwpDrawnTextLayout.textLineRegions(
                    attributedString: text, origin: frame.origin, lineWidth: frame.width
                ).first).intersection(link)
                expect(glyph.width).to(beGreaterThan(5))
                var own = isNote ? HwpHitResult.footnote(blockIndex: index, number: 1)
                    : .text(blockIndex: index, characterIndex: nil)
                if name == "수식" {
                    // 수식은 글만 있는 글상자 블록이다.
                    page = Self.replacingBlock(
                        at: index, of: page, with: AnyHwpBlock(frame: frame, kind: .textbox, attributedString: text)
                    )
                    own = .shape(blockIndex: index)
                }
                if name == "빈 조각" {
                    // 저장된 쪽 배분보다 줄이 적으면 문단의 조각에 글이 없다.
                    page = Self.replacingBlock(
                        at: index, of: page,
                        with: AnyHwpBlock(frame: frame, kind: .text, attributedString: NSAttributedString())
                    )
                } else {
                    expect(HwpHitTester().hit(page: page, point: CGPoint(x: glyph.midX, y: glyph.midY))) == own
                }
                for (offset, opens) in [(CGFloat(100), true), (link.width + 20, false)] {
                    let hit = HwpHitTester().hit(page: page, point: CGPoint(x: link.minX + offset, y: glyph.midY))
                    if case .hyperlink? = hit {
                        expect(opens).to(beTrue(), description: "\(name) \(offset)")
                    } else {
                        expect(opens).to(beFalse(), description: "\(name) \(offset)")
                        expect(hit) == own
                    }
                }
            }
        }

        private static func replacingBlock(at index: Int, of page: HwpPage, with block: AnyHwpBlock) -> HwpPage {
            var blocks = page.blocks
            blocks[index] = block
            return HwpPage(size: page.size, margins: page.margins, blocks: blocks, pageNumber: 1)
        }

        /// 글이 없는 자리가 겹친 문단이 많아도 그 아래의 캡션은 한 번만 찾는다. 시간은 `HWP_PERF=1`일 때만 견준다.
        func testCaptionUnderManyFramesIsSoughtOnce() async throws {
            let captioned = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .top, paragraphs: [try Support.linked("", link: String(repeating: "링크", count: 12))]
            )), treatAsChar: false, verticalRelativeTo: .page, verticalOffset: 0, textWrap: .behindText)
            let pages = try await Support.pages([Support.host(captioned, suffix: "")])
            let page = try XCTUnwrap(pages.first)
            let link = try XCTUnwrap(Support.linkRects(on: page).first)
            let point = CGPoint(x: link.midX, y: link.midY)
            // 그 점에 닿지 않는 캡션 표들이 맨 뒤에 있다.
            let table = try XCTUnwrap(page.blocks.first { $0.kind == .table })
            let far = AnyHwpBlock(
                frame: table.frame.offsetBy(dx: 0, dy: 400), kind: .table, payload: table.payload, paintPlane: .behind,
                zOrder: -1
            )
            func covered(by count: Int) -> HwpPage {
                let frame = CGRect(origin: .zero, size: page.size)
                let blank = AnyHwpBlock(frame: frame, kind: .text, attributedString: NSAttributedString(string: " "))
                return HwpPage(
                    size: page.size, margins: page.margins, blocks: Array(repeating: far, count: 300) + page.blocks
                        + Array(repeating: blank, count: count),
                    pageNumber: 1
                )
            }
            func time(under count: Int) -> Duration {
                let page = covered(by: count)
                return (0 ..< 10).map { _ in
                    ContinuousClock().measure { _ = HwpHitTester().hit(page: page, point: point) }
                }.min() ?? .zero
            }
            guard case .hyperlink? = HwpHitTester().hit(page: covered(by: 300), point: point) else {
                return fail("링크가 안 열린다")
            }
            guard HwpCaptionGlyphHitTests.measuresTime else { return }
            expect(time(under: 300)).to(beLessThan(time(under: 1) * 30))
        }
    }
#endif
