import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 폭이 없는 왼쪽 캡션의 글자가 바탕을 칠하지 않은 칸 뒤로 비치는 자리를 눌렀을 때.
    final class HwpCaptionClearCellHitTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 왼쪽 캡션의 글자가 첫 칸까지 나간 표. `depth`가 1이면 `front`와 함께 다른 표의 칸에 든다.
        private func host(
            _ glyph: CoreHwp.HwpParagraph, text: String, isFilled: Bool, depth: Int,
            front: CoreHwp.HwpTable? = nil
        ) throws -> CoreHwp.HwpParagraph {
            var table = HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.left, paragraphs: [glyph], width: 0, gap: 0),
                cell: [HwpSynthetic.textParagraph(text), HwpSynthetic.textParagraph(text)]
            ), treatAsChar: false)
            table.cellArray[0].header.cellProperty?.borderFillId = isFilled ? 7 : 0
            guard depth == 1 else { return Support.host(table, suffix: "") }
            let inner = Support.joined(([table] + [front].compactMap { $0 }).map { Support.host($0, suffix: "") })
            return Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[[inner]]]
            ), treatAsChar: false), suffix: "")
        }

        /// 뷰어에서도 캡션의 글자가 보이면 캡션의 링크가 열리고, 칸이 가렸으면 칸이다.
        func testLinkSeenThroughAnUnfilledCellOpens() async throws {
            for depth in 0 ... 1 {
                for (isFilled, text) in [(false, ""), (true, ""), (false, "칸칸")] {
                    let pages = try await Support.pages(in: [Support.section([host(
                        Support.linked(link: "가"), text: text, isFilled: isFilled, depth: depth
                    )])], index: HwpCaptionOverflowingGlyphHitTests.filledIndex)
                    // 폭이 1pt라 링크의 시작 표시 다음 줄에 글자가 온다.
                    let link = try XCTUnwrap(Support.linkRects(on: pages[0]).first)
                    let name = "\(depth) \(isFilled) \(text)"
                    for (offset, opens) in [(CGFloat(0), !isFilled && text.isEmpty), (30, false)] {
                        let hit = HwpHitTester().hit(
                            page: pages[0], point: CGPoint(x: link.midX + offset, y: link.midY)
                        )
                        if case .hyperlink = hit {
                            expect(opens).to(beTrue(), description: "\(name) \(offset)")
                        } else if case .table = hit {
                            expect(opens).to(beFalse(), description: "\(name) \(offset)")
                        } else {
                            fail("\(name) \(offset) \(String(describing: hit))")
                        }
                    }
                }
            }
        }

        /// 칸 뒤로 비치는 것이 캡션이 아니면 종전대로 칸이다. 문서의 다른 자리에 캡션이 있어도 그렇다.
        func testLinkOfTheBodyUnderAnUnfilledTableStaysClosed() async throws {
            for hasCaption in [false, true] {
                let front = HwpSynthetic.placed(
                    try Support.table(caption: nil, cell: [HwpSynthetic.textParagraph("")]), treatAsChar: false,
                    verticalRelativeTo: .page, verticalOffset: 3200, textWrap: .inFrontOfText
                )
                let captioned = HwpSynthetic.placed(
                    try Support.table(caption: hasCaption ? Support.caption(.top) : nil), treatAsChar: false,
                    verticalRelativeTo: .page, verticalOffset: 20000, textWrap: .inFrontOfText
                )
                let pages = try await Support.pages([
                    Support.host(captioned, suffix: ""), Support.linked(link: "링크"), Support.host(front, suffix: ""),
                ])
                let link = try XCTUnwrap(Support.linkRects(on: pages[0]).first)
                guard case .table = HwpHitTester().hit(
                    page: pages[0], point: CGPoint(x: link.midX, y: link.midY)
                ) else {
                    fail("\(hasCaption)")
                    continue
                }
            }
        }

        /// 그 위에 다른 표의 빈 캡션이 놓여도 편집기에서 누르는 자리는 달라지지 않는다.
        func testBlankCaptionOnTopDoesNotLetTheCaretIn() async throws {
            let captioned = try Support.table(caption: Support.caption(
                .left, paragraphs: [HwpSynthetic.textParagraph("")], width: 10000, gap: 0
            ))
            for (depth, isTogether) in [(0, false), (1, false), (1, true)] {
                for (isFilled, text) in [(false, ""), (true, ""), (false, "칸칸")] {
                    let blank = HwpSynthetic.placed(
                        captioned, treatAsChar: false, verticalRelativeTo: isTogether ? .paragraph : .page,
                        verticalOffset: isTogether ? 0 : 1600, textWrap: .inFrontOfText
                    )
                    let laid = try await EditorFixture.lay(sections: [Support.section([host(
                        HwpSynthetic.textParagraph("가"), text: text, isFilled: isFilled, depth: depth,
                        front: isTogether ? blank : nil
                    )] + (isTogether ? [] : [Support.host(blank, suffix: "")]))],
                    index: HwpCaptionOverflowingGlyphHitTests.filledIndex)
                    let name = "\(depth) \(isTogether) \(isFilled) \(text)"
                    let caption = try HwpCaptionGlyphHitTests.caption(on: laid.document.pages[0]).rect
                    let caret = laid.locator.caret(
                        at: CGPoint(x: caption.minX + 6, y: caption.minY + 5), pageIndex: 0
                    )
                    expect(caret == nil).to(equal(!isFilled && text.isEmpty), description: name)
                }
            }
        }

        /// 글상자의 글자가 그 틀 밖의 캡션 위에 그려져 있으면, 누른 것은 그 밑의 글이 아니라 글상자다.
        func testGlyphOfATextboxDrawnOverACaptionDoesNotLetTheCaretIn() async throws {
            let lines = try (0 ..< 6).map { _ in try HwpSynthetic.textParagraph("본문의 글이 이어진다") }
            for isNested in [false, true] {
                for (text, wrap) in [
                    ("상자의 글", CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText), ("", .inFrontOfText),
                    ("상자의 글", .behindText),
                ] {
                    var captioned = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                        .top, paragraphs: Array(repeating: HwpSynthetic.textParagraph(""), count: 5), gap: 0
                    )), treatAsChar: false, textWrap: .inFrontOfText)
                    captioned.commonCtrlProperty.zOrder = 1
                    var box = HwpSynthetic.floatingShapeObject(
                        width: 10000, height: 2000, verticalOffset: 4000, textWrap: wrap
                    )
                    box.commonCtrlProperty.zOrder = 2
                    // 본문에서는 종이의 왼쪽 끝부터 센다.
                    box.commonCtrlProperty.horizontalOffset = isNested ? 0 : 8504
                    var raised = try HwpSynthetic.textParagraph(text)
                    var shapes = CoreHwp.HwpParaCharShape()
                    (shapes.startingIndex, shapes.shapeId) = ([0], [1])
                    raised.paraCharShape = shapes
                    box.shapeComponentArray[0].textBoxListArray = [CoreHwp.HwpListControlList(
                        header: CoreHwp.HwpListHeader(), headerRawPayload: Data(), headerUnknownChildren: [],
                        paragraphArray: [raised]
                    )]
                    var holder = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
                    holder.ctrlHeaderArray = [.genShapeObject(box)]
                    let paragraphs = [Support.joined([Support.host(captioned, suffix: ""), holder])] + lines
                    let laid = try await EditorFixture.lay(
                        sections: [Support.section(isNested ? [Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                            cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[paragraphs]]
                        ), treatAsChar: false), suffix: "")] : paragraphs)],
                        index: HwpCaptionGlyphHitTests.index(shapes: [0, -100].map {
                            try HwpCaptionGlyphHitTests.shape(position: $0)
                        })
                    )
                    let page = laid.document.pages[0]
                    let caption = try HwpCaptionGlyphHitTests.caption(on: page).rect
                    let unit = try XCTUnwrap(HwpSelectableText.units(in: page).first { $0.rect.width == 100 })
                    // 글자는 상자의 위 끝 위로 10pt까지 그려진다.
                    let point = CGPoint(x: unit.rect.minX + 12, y: unit.rect.minY - 4)
                    expect(caption.contains(point)).to(beTrue(), description: "\(caption) \(point)")
                    let caret = laid.locator.caret(at: point, pageIndex: 0)
                    let isCovered = !text.isEmpty && wrap == .inFrontOfText
                    expect(caret == nil).to(equal(isCovered), description: "\(isNested) \(text) \(wrap)")
                }
            }
        }
    }
#endif
