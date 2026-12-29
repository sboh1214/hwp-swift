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

        /// 칸에 겹쳐 그린 앞 표의 빈 칸으로 비치는 뒤 글은 그 글이고, 그 칸을 칠했거나 글상자가 덮었으면 보이지 않으므로 아니다.
        /// 글상자가 그 칸 밖으로 나가 덮은 자리도 그렇다.
        func testOnlyTheTextSeenThroughAnEmptyCellIsPicked() async throws {
            for cover in ["", "바탕", "글상자", "넘친 글상자"] {
                let isOutside = cover == "넘친 글상자"
                var front = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [isOutside ? 1000 : 4000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("")]]]
                ), treatAsChar: false, textWrap: .inFrontOfText)
                front.commonCtrlProperty.zOrder = 9
                front.caption = Support.caption(.bottom, paragraphs: [try HwpSynthetic.textParagraph("")])
                front.cellArray[0].header.cellProperty?.borderFillId = cover == "바탕" ? 7 : 0
                if cover.hasSuffix("글상자") {
                    front.cellArray[0].paragraphArray = [
                        try Self.box(height: 4000, verticalOffset: isOutside ? 1500 : 0),
                    ]
                }
                let back = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [2000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("뒤 표의 글")]]]
                ), treatAsChar: false)
                let cell = [Support.host(front, suffix: ""), Support.host(back, suffix: "칸의 글")]
                let laid = try await EditorFixture.lay(sections: [Support.section([
                    Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 40000, rowHeights: [9000], cellParagraphs: [[cell]]
                    ), treatAsChar: false), suffix: ""),
                ])], index: HwpCaptionOverflowingGlyphHitTests.filledIndex)
                let units = laid.locator.geometry.units(forPage: 0)
                for text in ["칸의 글", "뒤 표의 글"].dropFirst(isOutside ? 1 : 0) {
                    let rect = try XCTUnwrap(units.first { $0.attributedString.string.hasSuffix(text) }).rect
                    let point = CGPoint(x: rect.minX + 8, y: rect.minY + 8)
                    let clicked = try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid)
                    expect(clicked?.hasSuffix(text) == true)
                        .to(equal(cover.isEmpty), description: "\(cover) \(text) \(clicked ?? "-")")
                }
            }
        }

        /// 글상자가 칸 밖으로 나가 빈 캡션을 덮었으면, 그 뒤에 놓인 표의 글자는 보이지 않는다. 글상자는 앞 표의 것일 수도
        /// 뒤 표의 다음 칸에서 올라온 것일 수도 있다.
        func testBoxOverABlankCaptionHidesTheTableBehind() async throws {
            for name in ["없음", "앞 표", "다음 칸"] {
                var front = HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [1000], cellParagraphs: [[[try HwpSynthetic.textParagraph("")]]]
                )
                front.caption = Support.caption(
                    .bottom, paragraphs: try (0 ..< 4).map { _ in try HwpSynthetic.textParagraph("") }, gap: 0
                )
                if name == "앞 표" {
                    front.cellArray[0].paragraphArray = [try Self.box(height: 4000, verticalOffset: 1500)]
                }
                let back = HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [2000, 2000], cellParagraphs: [
                        [[try HwpSynthetic.textParagraph("뒤 표의 글")]],
                        [[name == "다음 칸" ? try Self.box(height: 3000, verticalOffset: -2500)
                                : try HwpSynthetic.textParagraph("")]],
                    ]
                )
                let laid = try await EditorFixture.lay(sections: [Support.section([
                    Support.host(HwpSynthetic.placed(
                        front, treatAsChar: false, verticalRelativeTo: .page, verticalOffset: 20000,
                        textWrap: .inFrontOfText
                    ), suffix: ""),
                    Support.host(HwpSynthetic.placed(
                        back, treatAsChar: false, verticalRelativeTo: .page, verticalOffset: 22000,
                        textWrap: .behindText
                    ), suffix: ""),
                ])], index: HwpIndex(from: CoreHwp.HwpFile()))
                let rect = try XCTUnwrap(laid.locator.geometry.units(forPage: 0).first {
                    $0.attributedString.string == "뒤 표의 글"
                }).rect
                let point = CGPoint(x: rect.minX + 8, y: rect.minY + 8)
                let caption = try HwpCaptionGlyphHitTests.caption(on: laid.document.pages[0]).rect
                expect(caption.contains(point)).to(beTrue(), description: "\(caption) \(point)")
                let clicked = try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid)
                expect(clicked).to(name == "없음" ? equal("뒤 표의 글") : beNil(), description: name)
            }
        }

        /// 큰 개체 옆의 글자는 제 높이만큼만 칠한다. 줄 상자가 앞 줄 위로 솟아도 거기 보이는 안쪽 표의 빈 칸이 눌린다.
        func testEmptyCellAboveTheTextBesideATallObjectIsPicked() async throws {
            for height in [UInt32(1000), 20000] {
                let inner = HwpSynthetic.placed(try Support.table(
                    rows: 3, caption: Support.caption(.top, paragraphs: [HwpSynthetic.textParagraph("위")]),
                    cell: [HwpSynthetic.textParagraph("")]
                ))
                // 첫 줄은 표, 둘째 줄은 글과 그림이다.
                var host = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "\n가나다 ")
                host.paraText?.charArray.append(.init(type: .extended, value: 11))
                host.ctrlHeaderArray = [
                    .table(inner),
                    .genShapeObject(HwpSynthetic.inlinePictureObject(width: 5000, height: height, binItemId: 1)),
                ]
                let outer = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[[host]]]
                ), treatAsChar: false)
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([Support.host(outer, suffix: "")])],
                    index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .table })
                guard case let .table(frame)? = block.payload else { return fail("no table") }
                let nested = try XCTUnwrap(frame.rows[0].cells[0].nestedTables.first)
                // "가나다"의 위, 안쪽 표의 셋째 행.
                let point = CGPoint(
                    x: block.frame.minX + nested.rect.minX + 10, y: block.frame.minY + nested.rect.maxY - 8
                )
                let caret = try XCTUnwrap(laid.locator.caret(at: point, pageIndex: 0))
                expect(laid.locator.editPosition(for: caret.position)?.path.steps.count)
                    .to(equal(2), description: "\(height)")
            }
        }

        /// 본문도 그렇다. 큰 그림이 든 줄의 상자가 앞의 캡션 위로 솟아도 캡션의 글을 누르면 캐럿이 없고, 끌면 캡션의 글이다.
        func testCaptionAboveTheTextBesideATallObjectIsPicked() async throws {
            let table = try HwpSynthetic.placed(Support.table(
                caption: Support.caption(.bottom, paragraphs: [HwpSynthetic.textParagraph("캡션의 글")])
            ), treatAsChar: false)
            var host = Support.host(table, suffix: "가나다라마바 ")
            host.paraText?.charArray.append(.init(type: .extended, value: 11))
            host.ctrlHeaderArray?.append(.genShapeObject(
                HwpSynthetic.inlinePictureObject(width: 5000, height: 20000, binItemId: 1)
            ))
            let laid = try await EditorFixture.lay(
                sections: [Support.section([host])], index: HwpIndex(from: CoreHwp.HwpFile())
            )
            let geometry = laid.locator.geometry
            let units = geometry.units(forPage: 0)
            let caption = try XCTUnwrap(units.first { $0.attributedString.string == "캡션의 글" }).rect
            let ordinal = try XCTUnwrap(units.indices.first {
                units[$0].attributedString.string.contains("가나다라")
            })
            let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: ordinal).first)
            let point = CGPoint(x: caption.minX + 8, y: caption.midY)
            expect(line.selectionRect.contains(point)).to(beTrue(), description: "\(line.selectionRect) \(point)")
            expect(laid.locator.caret(at: point, pageIndex: 0)).to(beNil())
            let pressed = try XCTUnwrap(geometry.position(nearest: point, pageIndex: 0))
            let pressedUnit = try XCTUnwrap(geometry.unitOrdinal(of: pressed))
            expect(units[pressedUnit].attributedString.string) == "캡션의 글"
        }

        /// 칸마다 든 표가 아래로 길게 겹쳐도, 누른 자리에서 앞에 놓인 것을 표마다 다시 훑지 않는다.
        func testManyOverlappingTablesAreScannedOnce() async throws {
            try XCTSkipUnless(HwpCaptionGlyphHitTests.measuresTime)
            var times: [Duration] = []
            for count in [17, 68] {
                let cells = try (0 ..< count).map { _ in
                    var inner = HwpSynthetic.table(
                        cellWidth: 20000, rowHeights: [78000], cellParagraphs: [[[try HwpSynthetic.textParagraph("")]]]
                    )
                    inner.caption = Support.caption(.bottom, paragraphs: [try HwpSynthetic.textParagraph("")])
                    return [[Support.host(HwpSynthetic.placed(
                        inner, treatAsChar: false, textWrap: .inFrontOfText
                    ), suffix: "")]]
                }
                let laid = try await EditorFixture.lay(sections: [Support.section([
                    Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 40000, rowHeights: Array(repeating: 100, count: count), cellParagraphs: cells
                    ), treatAsChar: false), suffix: ""),
                ])], index: HwpIndex(from: CoreHwp.HwpFile()))
                let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .table })
                guard case let .table(table)? = block.payload else { return fail("표가 없다") }
                expect(table.rows.count) == count
                let point = CGPoint(x: block.frame.minX + 30, y: block.frame.maxY - 1)
                expect(laid.locator.caret(at: point, pageIndex: 0)).toNot(beNil())
                times.append((0 ..< 10).map { _ in
                    ContinuousClock().measure { _ = laid.locator.caret(at: point, pageIndex: 0) }
                }.min() ?? .zero)
            }
            // 네 배로 늘린 표는 훑을 것도 네 배다. 앞의 것을 다시 훑으면 열 배를 넘는다.
            expect(times[1] < times[0] * 8).to(beTrue(), description: "\(times)")
        }

        /// 빈 글상자를 글 앞에 놓은 문단.
        private static func box(height: UInt32, verticalOffset: Int32) throws -> CoreHwp.HwpParagraph {
            var box = HwpSynthetic.floatingShapeObject(
                width: 20000, height: height, verticalOffset: verticalOffset, textWrap: .inFrontOfText
            )
            box.shapeComponentArray[0].textBoxListArray = [CoreHwp.HwpListControlList(
                header: CoreHwp.HwpListHeader(), headerRawPayload: Data(), headerUnknownChildren: [],
                paragraphArray: [try HwpSynthetic.textParagraph("")]
            )]
            var holder = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            holder.ctrlHeaderArray = [.genShapeObject(box)]
            return holder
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

        /// 각주의 자리 밖으로 나온 각주의 글자나 글상자가 캡션 위에 그려져 있으면, 누른 것은 그 밑의 칸이 아니라 각주다.
        func testFootnoteDrawnOverACaptionDoesNotLetTheCaretIn() async throws {
            for name in ["글자", "제자리", "글상자"] {
                var note = try HwpSynthetic.textParagraph("각주의 글")
                var shapes = CoreHwp.HwpParaCharShape()
                (shapes.startingIndex, shapes.shapeId) = ([0], [name == "글자" ? 1 : 0])
                note.paraCharShape = shapes
                if name == "글상자" {
                    var box = HwpSynthetic.floatingShapeObject(
                        width: 10000, height: 2000, verticalOffset: -1500, textWrap: .inFrontOfText
                    )
                    box.shapeComponentArray[0].textBoxListArray = [CoreHwp.HwpListControlList(
                        header: CoreHwp.HwpListHeader(), headerRawPayload: Data(), headerUnknownChildren: [],
                        paragraphArray: [try HwpSynthetic.textParagraph("상자")]
                    )]
                    note = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
                    note.ctrlHeaderArray = [.genShapeObject(box)]
                }
                func placed(
                    _ table: CoreHwp.HwpTable, wrap: CoreHwp.HwpCommonCtrlTextWrap
                ) -> CoreHwp.HwpParagraph {
                    Support.host(HwpSynthetic.placed(
                        table, treatAsChar: false, verticalRelativeTo: .page, verticalOffset: 62000, textWrap: wrap
                    ), suffix: "")
                }
                let grid = HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [14000], cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
                )
                let captioned = try Support.table(rows: 1, caption: Support.caption(
                    .top, paragraphs: Array(repeating: HwpSynthetic.textParagraph(""), count: 9), gap: 0
                ))
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([
                        Support.noted("본문", note: [note]), placed(grid, wrap: .behindText),
                        placed(captioned, wrap: .inFrontOfText),
                    ])],
                    index: HwpCaptionGlyphHitTests.index(shapes: [0, -100].map {
                        try HwpCaptionGlyphHitTests.shape(position: $0)
                    })
                )
                let page = laid.document.pages[0]
                let frame = try XCTUnwrap(page.blocks.first { $0.kind == .footnote }).frame
                let point = CGPoint(x: frame.minX + 24, y: frame.minY - 4)
                expect(try HwpCaptionGlyphHitTests.caption(on: page).rect.contains(point))
                    .to(beTrue(), description: "\(name) \(point)")
                let caret = laid.locator.caret(at: point, pageIndex: 0)
                expect(caret == nil).to(equal(name != "제자리"), description: name)
            }
        }
    }

    extension HwpCaptionClearCellHitTests {
        /// 앞에 놓인 표의 빈 칸으로 비치는 각주의 캡션을 누르면 그 칸에 캐럿을 두지 않는다. 캡션의 글자가 없는 자리는 칸이다.
        func testCaptionOfAFootnoteSeenThroughAnEmptyCellDoesNotLetTheCaretIn() async throws {
            typealias Support = TableCaptionSupport
            let captioned = Support.host(HwpSynthetic.placed(try Support.table(
                rows: 1, caption: Support.caption(.top, paragraphs: [HwpSynthetic.textParagraph("각주의 캡션")])
            )), suffix: "")
            let front = Support.host(HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 30000, rowHeights: [17000], cellParagraphs: [[[try HwpSynthetic.textParagraph("")]]]
                ),
                treatAsChar: false, verticalRelativeTo: .page, verticalOffset: 62000, textWrap: .inFrontOfText
            ), suffix: "")
            let laid = try await EditorFixture.lay(sections: [Support.section([
                Support.noted("본문", note: [captioned]), front,
            ])], index: HwpIndex(from: CoreHwp.HwpFile()))
            let page = laid.document.pages[0]
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .footnote })
            guard case let .footnote(footnote)? = block.payload else { return fail("각주가 없다") }
            let caption = try XCTUnwrap(footnote.nestedTables.first?.caption).rect
                .offsetBy(dx: block.frame.minX, dy: block.frame.minY)
            let table = try XCTUnwrap(page.blocks.first { $0.kind == .table }).frame
            for (offset, isOnGlyph) in [(CGFloat(8), true), (caption.width - 4, false)] {
                let point = CGPoint(x: caption.minX + offset, y: caption.midY)
                expect(table.contains(point) && block.frame.contains(point)).to(beTrue(), description: "\(offset)")
                let caret = laid.locator.caret(at: point, pageIndex: 0)
                expect(caret == nil).to(equal(isOnGlyph), description: "\(offset)")
            }
        }
    }
#endif
