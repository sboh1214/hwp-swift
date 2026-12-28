import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    import CoreText

    /// 앞에 놓인 블록이 제 프레임 밖에 그린 것이 뒤에 놓인 캡션을 가리는지.
    final class HwpCaptionCoverTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private let black = HwpRGBColor(red: 0, green: 0, blue: 0)
        private let captionURL = "https://example.com/caption"
        /// 캡션의 자리와, 앞에 놓인 블록의 프레임. 블록은 캡션 위에서 끝난다.
        private let captionFrame = CGRect(x: 50, y: 150, width: 200, height: 40)
        private let coverFrame = CGRect(x: 50, y: 100, width: 100, height: 50)

        private func shape(_ rect: CGRect, isBehind: Bool = false) -> HwpCellShape {
            HwpCellShape(
                rect: rect, geometry: geometry(CGRect(origin: .zero, size: rect.size)), paintsBehindText: isBehind,
                zOrder: 0, sourceOrder: 0, controlInstanceId: 1
            )
        }

        private func geometry(_ rect: CGRect) -> HwpShapeGeometry {
            HwpShapeGeometry(
                path: CGPath(rect: rect, transform: nil), fillColor: black.cgColor, strokeColor: nil, strokeWidth: 0
            )
        }

        private func textbox(
            _ size: CGSize, isCaption: Bool = false, border: CGFloat = 0,
            paragraphs: [HwpLaidOutParagraph] = [], shapes: [HwpCellShape] = []
        ) -> HwpTextboxFrame {
            var textbox = HwpTextboxFrame(
                outerFrame: CGRect(origin: .zero, size: size), paragraphs: paragraphs,
                borderColor: black, borderWidth: border, fillColor: nil, shapes: shapes
            )
            textbox.hasBackground = !isCaption
            return textbox
        }

        private func table(
            _ size: CGSize, rows: Int = 1, paragraphs: [HwpLaidOutParagraph] = [], shapes: [HwpCellShape] = [],
            nestedTables: [HwpNestedTableFrame] = []
        ) -> HwpTableFrame {
            let height = size.height / CGFloat(rows)
            return HwpTableFrame(
                outerFrame: CGRect(origin: .zero, size: size),
                rows: (0 ..< rows).map { row in
                    let rect = CGRect(x: 0, y: CGFloat(row) * height, width: size.width, height: height)
                    return HwpTableRowFrame(rowFrame: rect, cells: [HwpTableCellFrame(
                        cellFrame: rect, row: row, column: 0, rowSpan: 1, columnSpan: 1, paragraphs: paragraphs,
                        borders: .uniform(width: 0, color: black), fillColor: nil,
                        nestedTables: row == rows - 1 ? nestedTables : [], shapes: row == rows - 1 ? shapes : []
                    )])
                },
                borderColor: black, borderWidth: 0
            )
        }

        private func block(_ frame: CGRect, _ kind: HwpBlockKind, _ payload: HwpBlockPayload) -> AnyHwpBlock {
            AnyHwpBlock(frame: frame, kind: kind, payload: payload)
        }

        /// 빈 자리까지 링크로 감싼 캡션. 본문에 놓인 것과 표의 칸에 든 것과 각주에 든 것이다.
        private func captions() -> [(name: String, block: AnyHwpBlock)] {
            let caption = textbox(captionFrame.size, isCaption: true)
            var captioned = table(CGSize(width: 200, height: 50))
            captioned.caption = HwpTableCaptionFrame(
                direction: .bottom, textbox: caption, rooms: .init(left: 0, right: 0, top: 0, bottom: 40), originX: 0,
                verticalAlignment: .top, lines: [], inlineObjects: [:]
            )
            let nested = HwpNestedTableFrame(
                rect: CGRect(x: 0, y: 0, width: 200, height: 50), table: captioned, controlInstanceId: 2,
                wrapperURL: captionURL
            )
            let outer = CGRect(x: 50, y: 100, width: 200, height: 100)
            return [
                ("body", AnyHwpBlock(
                    frame: captionFrame, kind: .textbox, hyperlinkURL: captionURL, payload: .textbox(caption)
                )),
                ("cell", block(outer, .table, .table(table(outer.size, nestedTables: [nested])))),
                ("note", block(outer, .footnote, .footnote(HwpFootnoteBlock(
                    frame: outer, paragraphs: [], number: 1, separatorLine: .zero, nestedTables: [nested]
                )))),
            ]
        }

        /// 프레임 아래의 캡션까지 그린 블록들.
        private func covers() -> [(name: String, block: AnyHwpBlock, result: HwpHitResult)] {
            let beyond = CGRect(x: 0, y: 0, width: 100, height: 80)
            let size = coverFrame.size
            return [
                ("shape", block(coverFrame, .shape, .shape(geometry(beyond))), .shape(blockIndex: 1)),
                ("image", block(coverFrame, .image, .image(HwpImageBlockInfo(
                    binItemId: 1, borderColor: black, borderWidth: 40
                ))), .image(blockIndex: 1)),
                ("textbox", block(coverFrame, .textbox, .textbox(textbox(size, border: 40))), .shape(blockIndex: 1)),
                (
                    "textbox child", block(coverFrame, .textbox, .textbox(textbox(size, shapes: [shape(beyond)]))),
                    .shape(blockIndex: 1)
                ),
                (
                    "cell child", block(coverFrame, .table, .table(table(size, rows: 2, shapes: [shape(beyond)]))),
                    .table(blockIndex: 1, row: 1, col: 0)
                ),
            ]
        }

        private func hit(
            _ blocks: [AnyHwpBlock], x: CGFloat = 100, y: CGFloat, by tester: HwpHitTester = HwpHitTester()
        ) -> HwpHitResult? {
            tester.hit(page: HwpPage(
                size: CGSize(width: 595, height: 842), margins: HwpPageMargins(top: 0, left: 0, bottom: 0, right: 0),
                blocks: blocks, pageNumber: 1
            ), point: CGPoint(x: x, y: y))
        }

        func testWhatIsDrawnOverACaptionCoversItsLink() {
            for caption in captions() {
                for cover in covers() {
                    let name = "\(caption.name) \(cover.name)"
                    // 덮인 자리와, 같은 캡션의 덮이지 않은 자리.
                    expect(self.hit([caption.block, cover.block], y: 160))
                        .to(equal(cover.result), description: name)
                    expect(self.hit([caption.block, cover.block], x: 200, y: 160))
                        .to(equal(.hyperlink(url: captionURL, blockIndex: 0)), description: name)
                    // 뒤에 놓인 것은 가리지 않는다.
                    expect(self.hit([cover.block, caption.block], y: 160))
                        .to(equal(.hyperlink(url: captionURL, blockIndex: 1)), description: name)
                }
            }
        }

        /// 캡션이 아닌 링크는 종전대로 열린다. 캡션이 그 링크의 뒤에 있어도 그렇다.
        func testOtherLinksStayOpenUnderWhatIsDrawnOutsideItsFrame() {
            let url = "https://example.com/text"
            let text = AnyHwpBlock(
                frame: captionFrame, kind: .text, attributedString: NSAttributedString(string: "링크"),
                hyperlinkURL: url
            )
            for cover in covers() {
                expect(self.hit([text, cover.block], y: 160))
                    .to(equal(.hyperlink(url: url, blockIndex: 0)), description: cover.name)
                let caption = AnyHwpBlock(
                    frame: captionFrame, kind: .textbox, payload: .textbox(textbox(
                        captionFrame.size, isCaption: true, shapes: [shape(CGRect(x: 0, y: 0, width: 200, height: 40))]
                    ))
                )
                guard case let .hyperlink(found, _)? = hit([caption, text, cover.block], y: 160) else {
                    fail(cover.name)
                    continue
                }
                expect(found).to(equal(url), description: cover.name)
            }
        }

        /// 저장된 높이보다 길어 표 밖으로 나간 칸의 글은 몇째 줄이든 뒤에 놓인 캡션의 링크를 가린다. 줄 사이는
        /// 비친다.
        func testEveryLineBelowATableCoversTheCaptionLinkBehindIt() async throws {
            var coveredCount = 0
            for offset in stride(from: Int32(3000), through: 11000, by: 2000) {
                var behind = HwpSynthetic.placed(try Support.table(caption: Support.caption(.bottom, paragraphs: [
                    Support.linked(link: String(repeating: "캡", count: 20), url: captionURL),
                ], gap: 0)), treatAsChar: false, verticalOffset: offset, textWrap: .inFrontOfText)
                behind.commonCtrlProperty.zOrder = 1
                var front = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [500, 500], cellParagraphs: [
                        [[try HwpSynthetic.textParagraph("첫 줄")]],
                        [[try HwpSynthetic.lineSegParagraph(
                            String(repeating: "글", count: 160), segments: [(location: 0, height: 1000)]
                        )]],
                    ]
                ), treatAsChar: false, textWrap: .inFrontOfText)
                front.commonCtrlProperty.zOrder = 2
                let pages = try await Support.pages([
                    Support.host(behind, suffix: ""), Support.host(front, suffix: ""),
                ])
                let page = try XCTUnwrap(pages.first)
                var lines: [CGRect] = []
                for block in page.blocks {
                    HwpBlockContentWalker.walkText(block: block) { attributed, rect, _ in
                        guard attributed.string.contains("글글") else { return }
                        lines = HwpDrawnTextLayout.textLineRegions(
                            attributedString: attributed, origin: rect.origin, lineWidth: rect.width
                        )
                    }
                }
                let rect = try HwpCaptionGlyphHitTests.caption(on: page).rect
                for y in stride(from: rect.minY + 1, to: rect.maxY, by: 2) {
                    let point = CGPoint(x: rect.minX + 40, y: y)
                    let isCovered = lines.contains { $0.contains(point) }
                    coveredCount += isCovered ? 1 : 0
                    let hit = HwpHitTester().hit(page: page, point: point)
                    switch hit {
                    case .table(_, 1, 0)? where isCovered, .hyperlink(captionURL, _)? where !isCovered: break
                    default: fail("\(offset) \(y) \(String(describing: hit))")
                    }
                }
            }
            expect(coveredCount) > 10
        }

        /// 글자 위치를 올려 위 캡션 위에 그려진 칸의 글은 캡션의 링크에 지고, 링크가 아닌 캡션의 글에는 이긴다.
        func testRaisedCellTextYieldsToTheLinkInTheCaptionAbove() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            let index = Shapes.index(shapes: try [Shapes.shape(), Shapes.shape(position: -100)])
            var raised = try HwpSynthetic.textParagraph("올린 칸의 글")
            var shapes = CoreHwp.HwpParaCharShape()
            (shapes.startingIndex, shapes.shapeId) = ([0], [1])
            raised.paraCharShape = shapes
            for isLinked in [true, false] {
                let caption = try isLinked
                    ? Support.linked(link: "캡션의 링크 글이다", url: captionURL)
                    : HwpSynthetic.textParagraph("캡션의 링크 아닌 글")
                let laid = try await EditorFixture.lay(sections: [Support.section([Support.host(
                    HwpSynthetic.placed(try Support.table(
                        caption: Support.caption(.top, paragraphs: [caption], gap: 0), cell: [raised]
                    ), treatAsChar: false), suffix: ""
                )])], index: index)
                let page = try XCTUnwrap(laid.document.pages.first)
                let table = try XCTUnwrap(page.blocks.first { $0.kind == .table })
                let hit = HwpHitTester().hit(
                    page: page, point: CGPoint(x: table.frame.minX + 12, y: table.frame.minY - 4)
                )
                if isLinked {
                    guard case .hyperlink(captionURL, _)? = hit else { return fail(String(describing: hit)) }
                } else {
                    guard case .table(_, 0, 0)? = hit else { return fail(String(describing: hit)) }
                }
            }
        }

        /// 단보다 넓어 옆으로 나간 본문 글자도 뒤에 놓인 캡션의 링크를 가린다. 위로 솟은 자리는 그 링크에 진다.
        func testBodyGlyphWiderThanItsColumnCoversTheCaptionLinkBehindIt() {
            let glyph = AnyHwpBlock(
                frame: CGRect(x: 50, y: 145, width: 15, height: 60), kind: .text,
                attributedString: NSAttributedString(string: "글", attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String):
                        CTFontCreateWithName("Menlo" as CFString, 60, nil),
                ])
            )
            for caption in captions() {
                let blocks = [caption.block, glyph]
                expect(self.hit(blocks, x: 90, y: 170))
                    .to(equal(.text(blockIndex: 1, characterIndex: nil)), description: caption.name)
                expect(self.hit(blocks, x: 160, y: 170))
                    .to(equal(.hyperlink(url: captionURL, blockIndex: 0)), description: caption.name)
            }
        }

        /// 단보다 아주 넓고 위로 솟은 본문 글자의 링크는 뒤에 놓인 캡션 위에서도 열린다.
        func testLinkOfARaisedBodyGlyphWiderThanItsColumnOpensOverACaption() {
            let bodyURL = "https://example.com/body"
            var stretch = CGAffineTransform(scaleX: 2.5, y: 1)
            let text = NSAttributedString(string: "글", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String):
                    CTFontCreateWithName("Menlo" as CFString, 60, &stretch),
                HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: 40),
                HwpAttributedStringKey.hyperlink: bodyURL,
            ])
            let glyph = AnyHwpBlock(
                frame: CGRect(x: 50, y: 190, width: 15, height: 60), kind: .text, attributedString: text
            )
            let links = HwpDrawnTextLayout.hyperlinkRegions(
                attributedString: text, origin: glyph.frame.origin, lineWidth: glyph.frame.width
            )
            // 링크가 없는 캡션과, 링크가 있는 캡션.
            let plain = block(captionFrame, .textbox, .textbox(textbox(
                captionFrame.size, isCaption: true, shapes: [shape(CGRect(origin: .zero, size: captionFrame.size))]
            )))
            for x in [CGFloat(70), 100, 145, 160] {
                expect(links.contains { $0.rect.contains(CGPoint(x: x, y: 180)) })
                    .to(beTrue(), description: "\(x) \(links)")
                for (name, caption) in [("plain", plain)] + captions().map({ ($0.name, $0.block) }) {
                    expect(self.hit([caption, glyph], x: x, y: 180))
                        .to(equal(.hyperlink(url: bodyURL, blockIndex: 1)), description: "\(name) \(x)")
                }
            }
        }

        /// 저장된 높이보다 길어 프레임 아래로 나간 본문의 글도 캡션을 가린다. 캡션까지 닿지 않는 문단은 한 번 재고 나면
        /// 누를 때마다 다시 조판하지 않는다.
        func testBodyTextBelowItsFrameCoversTheCaptionWithoutLayingOutTheRest() {
            func body(_ text: String, x: CGFloat = 50, y: CGFloat, height: CGFloat) -> AnyHwpBlock {
                AnyHwpBlock(
                    frame: CGRect(x: x, y: y, width: 100, height: height), kind: .text,
                    attributedString: NSAttributedString(string: text, attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String):
                            CTFontCreateWithName("Menlo" as CFString, 10, nil),
                    ])
                )
            }
            let long = body(String(repeating: "글", count: 160), y: 130, height: 16)
            let lines = HwpDrawnTextLayout.textLineRegions(
                attributedString: long.attributedString ?? NSAttributedString(), origin: long.frame.origin,
                lineWidth: long.frame.width
            )
            // 캡션 위에서 끝나는 문단과 다른 단의 문단.
            let short = (0 ..< 5).map { body("짧은 글", y: CGFloat($0) * 16, height: 16) }
                + (0 ..< 5).map { body("짧은 글", x: 300, y: CGFloat($0) * 16, height: 16) }
            for caption in captions() {
                let blocks = [caption.block] + short + [long]
                for y in stride(from: captionFrame.minY + 1, to: captionFrame.maxY, by: 2) {
                    let isCovered = lines.contains { $0.contains(CGPoint(x: 100, y: y)) }
                    expect(self.hit(blocks, y: y)).to(equal(
                        isCovered ? .text(blockIndex: blocks.count - 1, characterIndex: nil)
                            : .hyperlink(url: captionURL, blockIndex: 0)
                    ), description: "\(caption.name) \(y)")
                }
                var laidOut: [String] = []
                var tester = HwpHitTester()
                tester.laidOutLines = { text, _ in
                    laidOut.append(text.string)
                    return nil
                }
                expect(self.hit(blocks, x: 200, y: 170, by: tester))
                    .to(equal(.hyperlink(url: captionURL, blockIndex: 0)), description: caption.name)
                expect(laidOut.filter { $0 == "짧은 글" }.count).to(equal(0), description: caption.name)
            }
        }

        /// 테두리 색이 없는 그림은 테두리를 긋지 않으므로 프레임만 가린다.
        func testImageWithoutABorderColorCoversOnlyItsFrame() {
            let image = block(coverFrame, .image, .image(HwpImageBlockInfo(
                binItemId: 1, borderColor: nil, borderWidth: 40
            )))
            for caption in captions() {
                expect(self.hit([caption.block, image], y: 160))
                    .to(equal(.hyperlink(url: captionURL, blockIndex: 0)), description: caption.name)
            }
        }

        /// 위로 솟은 캡션 글자 뒤에 캡션의 도형이 깔려 있으면 그 아래의 링크는 가려진다.
        func testObjectBehindARaisedCaptionHidesTheLinkBeneath() {
            let beneath = AnyHwpBlock(
                frame: CGRect(x: 50, y: 100, width: 200, height: 50), kind: .text,
                attributedString: NSAttributedString(string: "링크"), hyperlinkURL: "https://example.com/beneath"
            )
            for hasShape in [true, false] {
                for url in [captionURL, nil] {
                    var attributes: [NSAttributedString.Key: Any] = [
                        NSAttributedString.Key(kCTFontAttributeName as String):
                            CTFontCreateWithName("Menlo" as CFString, 10, nil),
                        HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: 10),
                    ]
                    attributes[HwpAttributedStringKey.hyperlink] = url
                    let raised = HwpLaidOutParagraph(
                        attributedString: NSAttributedString(string: "솟은 캡션 글", attributes: attributes),
                        frame: HwpParagraphFrame(totalHeight: 16, lines: []),
                        rect: CGRect(x: 0, y: 0, width: 200, height: 16), paragraphId: 1
                    )
                    let caption = AnyHwpBlock(frame: captionFrame, kind: .textbox, payload: .textbox(textbox(
                        captionFrame.size, isCaption: true, paragraphs: [raised],
                        shapes: hasShape ? [shape(CGRect(x: 0, y: -30, width: 200, height: 40), isBehind: true)] : []
                    )))
                    let point = CGPoint(x: 60, y: 144)
                    let expected: HwpHitResult = hasShape
                        ? url.map { .hyperlink(url: $0, blockIndex: 1) } ?? .shape(blockIndex: 1)
                        : .hyperlink(url: "https://example.com/beneath", blockIndex: 0)
                    expect(self.hit([beneath, caption], x: point.x, y: point.y))
                        .to(equal(expected), description: "\(hasShape) \(url ?? "")")
                }
            }
        }

        /// 글자를 위로 올린 글.
        private func raised(_ text: String) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String):
                    CTFontCreateWithName("Menlo" as CFString, 10, nil),
                HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: 10),
            ])
        }

        /// 빈 칸과 그 뒤의 캡션 사이에 위로 솟은 글자가 있어도 캡션의 링크가 열린다. 캡션이 없으면 칸이다.
        func testRaisedGlyphBetweenAClearCellAndACaptionYieldsToTheLink() {
            let glyph = AnyHwpBlock(
                frame: CGRect(x: 50, y: 180, width: 200, height: 16), kind: .text, attributedString: raised("솟은 글")
            )
            let cover = CGRect(x: 50, y: 100, width: 200, height: 100)
            let clear = block(cover, .table, .table(table(cover.size)))
            let point = CGPoint(x: 60, y: 174)
            for caption in captions() {
                expect(self.hit([caption.block, glyph], x: point.x, y: point.y))
                    .to(equal(.hyperlink(url: captionURL, blockIndex: 0)), description: caption.name)
                expect(self.hit([caption.block, glyph, clear], x: point.x, y: point.y))
                    .to(equal(.hyperlink(url: captionURL, blockIndex: 0)), description: caption.name)
            }
            let far = CGRect(x: 50, y: 600, width: 200, height: 40)
            let other = block(far, .textbox, .textbox(textbox(far.size, isCaption: true)))
            expect(self.hit([other, glyph], x: point.x, y: point.y))
                .to(equal(.text(blockIndex: 1, characterIndex: nil)))
            expect(self.hit([other, glyph, clear], x: point.x, y: point.y))
                .to(equal(.table(blockIndex: 2, row: 0, col: 0)))
        }

        /// 빈 칸이나 각주에 든 캡션의 솟은 글자는, 그것을 품은 블록 안에서도 뒤에 놓인 캡션의 링크에 진다. 표에 덮인
        /// 본문의 링크에는 지지 않는다.
        func testRaisedCaptionGlyphInsideItsTableYieldsToTheCaptionLinkBehindIt() {
            let cover = CGRect(x: 50, y: 100, width: 200, height: 100)
            let glyph = HwpLaidOutParagraph(
                attributedString: raised("솟은 글"), frame: HwpParagraphFrame(totalHeight: 16, lines: []),
                rect: CGRect(x: 0, y: 0, width: 200, height: 16), paragraphId: 1
            )
            let rect = CGRect(x: 0, y: 80, width: 200, height: 16)
            let caption = HwpCellTextbox(
                rect: rect, textbox: textbox(rect.size, isCaption: true, paragraphs: [glyph]),
                paintsBehindText: false, zOrder: 0, sourceOrder: 0, controlInstanceId: 1
            )
            let cell = CGRect(origin: .zero, size: cover.size)
            let outer = HwpTableFrame(outerFrame: cell, rows: [HwpTableRowFrame(rowFrame: cell, cells: [
                HwpTableCellFrame(
                    cellFrame: cell, row: 0, column: 0, rowSpan: 1, columnSpan: 1, paragraphs: [],
                    borders: .uniform(width: 0, color: black), fillColor: nil,
                    textboxes: [caption]
                ),
            ])], borderColor: black, borderWidth: 0)
            let front = block(cover, .table, .table(outer))
            let note = block(cover, .footnote, .footnote(HwpFootnoteBlock(
                frame: cover, paragraphs: [], number: 1, separatorLine: .zero, textboxes: [caption]
            )))
            let body = AnyHwpBlock(
                frame: cover, kind: .text, attributedString: NSAttributedString(string: "링크"),
                hyperlinkURL: "https://example.com/beneath"
            )
            for caption in captions() {
                for front in [front, note] {
                    expect(self.hit([caption.block, front], x: 60, y: 174)).to(
                        equal(.hyperlink(url: captionURL, blockIndex: 0)), description: "\(caption.name) \(front.kind)"
                    )
                }
            }
            expect(self.hit([note], x: 60, y: 174)).to(equal(.footnote(blockIndex: 0, number: 1)))
            expect(self.hit([body, front], x: 60, y: 174)).to(equal(.table(blockIndex: 1, row: 0, col: 0)))
            expect(self.hit([front], x: 60, y: 174)).to(equal(.table(blockIndex: 0, row: 0, col: 0)))
        }
    }

    extension HwpCaptionCoverTests {
        /// 도형이 칠하지 않은 자리로 비치는 캡션의 링크는 열린다. 캡션이 아닌 링크는 종전대로 도형에 가린다.
        func testCaptionLinkSeenThroughAShapeOpens() {
            let body = AnyHwpBlock(
                frame: captionFrame, kind: .text, attributedString: NSAttributedString(string: "링크"),
                hyperlinkURL: "https://example.com/body"
            )
            for fill in [nil, black.cgColor] {
                let ellipse = block(CGRect(x: 60, y: 140, width: 100, height: 60), .shape, .shape(HwpShapeGeometry(
                    path: CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 100, height: 60), transform: nil),
                    fillColor: fill, strokeColor: black.cgColor, strokeWidth: 2
                )))
                // 안쪽과 모서리와 선 위.
                for (x, y, isPainted) in [
                    (CGFloat(110), CGFloat(170), fill != nil), (62, 152, false), (60.5, 170, true),
                ] {
                    let name = "\(fill != nil) \(x)"
                    let shown = HwpHitResult.shape(blockIndex: 1)
                    for caption in captions() {
                        expect(self.hit([caption.block, ellipse], x: x, y: y)).to(
                            equal(isPainted ? shown : .hyperlink(url: captionURL, blockIndex: 0)),
                            description: "\(caption.name) \(name)"
                        )
                    }
                    expect(self.hit([body, ellipse], x: x, y: y)).to(equal(shown), description: name)
                }
            }
        }

        /// 솟은 글의 뒤를 칸의 개체가 덮고 있으면, 그 개체에 링크가 있든 없든 캡션의 링크는 열리지 않는다.
        func testObjectBehindRaisedCellTextHidesTheLinkInTheCaptionAbove() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            let index = Shapes.index(shapes: try [Shapes.shape(), Shapes.shape(position: -100)])
            var raised = try HwpSynthetic.textParagraph("올린 칸의 글")
            var shapes = CoreHwp.HwpParaCharShape()
            (shapes.startingIndex, shapes.shapeId) = ([0], [1])
            raised.paraCharShape = shapes
            let laid = try await EditorFixture.lay(sections: [Support.section([Support.host(
                HwpSynthetic.placed(try Support.table(caption: Support.caption(
                    .top, paragraphs: [Support.linked(link: "캡션의 링크 글이다", url: captionURL)], gap: 0
                ), cell: [raised]), treatAsChar: false), suffix: ""
            )])], index: index)
            let page = try XCTUnwrap(laid.document.pages.first)
            let tableIndex = try XCTUnwrap(page.blocks.firstIndex { $0.kind == .table })
            let frame = page.blocks[tableIndex].frame
            guard case let .table(laidOut)? = page.blocks[tableIndex].payload else { return fail("표가 없다") }
            let paragraphs = laidOut.rows[0].cells[0].paragraphs
            let cover = shape(CGRect(x: 0, y: -10, width: 60, height: 20), isBehind: true)
            for (isCovered, url) in [(false, nil), (true, nil), (true, "https://example.com/shape")] {
                var blocks = page.blocks
                blocks[tableIndex] = block(frame, .table, .table(table(
                    frame.size, paragraphs: paragraphs, shapes: isCovered ? [cover.withWrapperURL(url)] : []
                )))
                let hit = hit(blocks, x: frame.minX + 12, y: frame.minY - 4)
                let isLink = if case .hyperlink(captionURL, _)? = hit { true } else { false }
                expect(isLink).to(equal(!isCovered), description: "\(url ?? "") \(String(describing: hit))")
                expect(hit).toNot(beNil())
            }
        }
    }
#endif
