import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸 밖으로 옮겨진 글자가 캡션 위에 그려지거나 캡션의 빈 자리로 비치면 그 글자를 누른 것이다.
    final class HwpCaptionOverflowingGlyphHitTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 칸 자리를 꽉 채우는 글.
        private let text = String(repeating: "글", count: 15)

        /// 거의 빈 캡션과 칠한 캡션.
        private func captions(_ direction: Support.Direction) throws -> [(String, CoreHwp.HwpCaption)] {
            var picture = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            picture.ctrlHeaderArray = [.genShapeObject(
                HwpSynthetic.inlinePictureObject(width: 20000, height: 1600, binItemId: 1)
            )]
            return [
                ("blank", Support.caption(direction, paragraphs: [try HwpSynthetic.textParagraph("위")], gap: 0)),
                ("picture", Support.caption(direction, paragraphs: [picture], gap: 0)),
            ]
        }

        private func expectClicks(
            _ paragraphs: [CoreHwp.HwpParagraph], under: String? = nil, name: String
        ) async throws {
            let text = text
            for raise in [Int8(-100), 0] {
                let laid = try await EditorFixture.lay(
                    sections: [Support.section(paragraphs)],
                    index: HwpCaptionGlyphHitTests.index(position: raise)
                )
                let page = try XCTUnwrap(laid.document.pages.first)
                let caption = try HwpCaptionGlyphHitTests.caption(on: page).rect
                let geometry = laid.locator.geometry
                let unit = try XCTUnwrap(geometry.units(forPage: 0).last { $0.attributedString.string == text })
                // 글자는 제 자리의 위 끝에서 10pt 위까지 그려진다.
                let point = CGPoint(x: caption.midX, y: unit.rect.minY - 4)
                let name = "\(name) \(raise)"
                expect(caption.contains(point)).to(beTrue(), description: "\(name) \(caption) \(unit.rect)")
                let clicked = try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid)
                expect(clicked == (raise == 0 ? under : text)).to(beTrue(), description: "\(name) \(clicked ?? "")")
            }
        }

        /// 캡션이 있는 표가 든 칸의 아래 칸.
        func testRaisedGlyphOfTheNextCellOverACaptionIsText() async throws {
            for (name, caption) in try captions(.bottom) {
                let nested = HwpSynthetic.placed(try Support.table(caption: caption), treatAsChar: false)
                let table = HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [2000, 2000],
                    cellParagraphs: [
                        [[Support.host(nested, suffix: "")]], [[try HwpSynthetic.textParagraph(text)]],
                    ]
                )
                let outer = Support.host(HwpSynthetic.placed(table, treatAsChar: false))
                try await expectClicks([outer], name: name)
                // 글 뒤로 보낸 표가 본문 문단의 빈 자리로 비친다.
                try await expectClicks([Support.host(HwpSynthetic.placed(
                    table, treatAsChar: false, textWrap: .behindText
                ), suffix: "")] + (0 ..< 5).map { _ in try HwpSynthetic.textParagraph("줄") }, name: "behind \(name)")
                // 두 겹 안의 칸.
                try await expectClicks([Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 30000, rowHeights: [2000], cellParagraphs: [[[outer]]]
                ), treatAsChar: false))], name: "nested \(name)")
            }
        }

        /// 제 표의 위 캡션에 걸친 첫 칸.
        func testRaisedGlyphOverTheCaptionOfItsOwnTableIsText() async throws {
            for (name, caption) in try captions(.top) {
                let table = HwpSynthetic.placed(
                    try Support.table(caption: caption, cell: [HwpSynthetic.textParagraph(text)]), treatAsChar: false
                )
                try await expectClicks([Support.host(table)], name: name)
                try await expectClicks([Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 30000, rowHeights: [2000], cellParagraphs: [[[Support.host(table)]]]
                ), treatAsChar: false))], name: "nested \(name)")
            }
        }

        /// 떠 있는 캡션의 빈 자리로 비치는 다른 표. 윗칸의 빈 자리에 걸친 아랫칸의 글자다.
        func testRaisedGlyphOfATableUnderACaptionIsText() async throws {
            var captioned = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .top, paragraphs: Array(repeating: HwpSynthetic.textParagraph("위"), count: 5), gap: 0
            )), treatAsChar: false, textWrap: .inFrontOfText)
            captioned.commonCtrlProperty.zOrder = 1
            let table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [2000, 2000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("윗칸")]], [[try HwpSynthetic.textParagraph(text)]]]
            ), treatAsChar: false)
            let paragraphs = [Support.host(captioned, suffix: ""), Support.host(table, suffix: "")]
            try await expectClicks(paragraphs, under: "윗칸", name: "page")
            try await expectClicks([Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 30000, rowHeights: [2000], cellParagraphs: [[paragraphs]]
            ), treatAsChar: false))], under: "윗칸", name: "nested")
        }

        /// 떠 있는 캡션의 빈 자리로 비치는 표의 칸에 표가 또 든 것. 안쪽 칸의 글자가 바깥 칸 문단의 빈 자리에 걸치면,
        /// 안쪽 표가 글 뒤에 있어도 그 글자를 누른 것이다. 아무 글자도 없는 자리면 종전대로 바깥 칸이다.
        func testRaisedGlyphOverABlankParagraphUnderACaptionIsText() async throws {
            var captioned = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .top, paragraphs: Array(repeating: HwpSynthetic.textParagraph("위"), count: 5), gap: 0
            )), treatAsChar: false, textWrap: .inFrontOfText)
            captioned.commonCtrlProperty.zOrder = 1
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.behindText, .inFrontOfText, .topAndBottom] {
                let inner = HwpSynthetic.placed(
                    try Support.table(caption: nil, cell: [HwpSynthetic.textParagraph(text)]),
                    treatAsChar: false, textWrap: wrap
                )
                // 캡션이 있는 표가 든 칸에서만 떠 있는 표가 글과 겹친다.
                let last = HwpSynthetic.placed(try Support.table(caption: Support.caption(.bottom)), treatAsChar: false)
                let outer = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 30000, rowHeights: [4000],
                    cellParagraphs: [[[Support.host(inner, suffix: ""), Support.host(last)]]]
                ), treatAsChar: false), suffix: "")
                let paragraphs = [Support.host(captioned, suffix: ""), outer]
                try await expectClicks(paragraphs, under: "\u{FFFC}", name: "page \(wrap)")
                try await expectClicks([Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[paragraphs]]
                ), treatAsChar: false))], under: "\u{FFFC}", name: "nested \(wrap)")
            }
        }

        /// 좁은 칸의 넓은 글자가 옆 캡션의 빈 자리로 비치면 그 글자를 누른 것이다.
        func testWideGlyphOfANarrowCellBesideACaptionIsText() async throws {
            var table = HwpSynthetic.table(
                cellWidth: 1500, rowHeights: [6000], cellParagraphs: [[[try HwpSynthetic.textParagraph("글")]]]
            )
            table.caption = Support.caption(
                .right, paragraphs: [try HwpSynthetic.textParagraph("")], width: 6000, gap: 0
            )
            let host = Support.host(HwpSynthetic.placed(table, treatAsChar: false))
            let nested = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 30000, rowHeights: [2000], cellParagraphs: [[[host]]]
            ), treatAsChar: false))
            for (name, paragraph) in [("page", host), ("nested", nested)] {
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([paragraph])], index: HwpCaptionGlyphHitTests.index(size: 6000)
                )
                // 15pt 칸의 60pt 글자가 캡션의 35pt 안팎까지 덮는다.
                let caption = try HwpCaptionGlyphHitTests.caption(on: laid.document.pages[0]).rect
                for (x, expected) in [(CGFloat(20), "글"), (30, "글"), (52, nil)] {
                    let clicked = try HwpCaptionGlyphHitTests.clickedText(
                        at: CGPoint(x: caption.minX + x, y: caption.minY + 30), in: laid
                    )
                    expect(clicked == expected).to(beTrue(), description: "\(name) \(x) \(clicked ?? "")")
                }
            }
        }

        /// 저장된 줄보다 여러 줄로 나뉜 문단이 다음 문단의 빈 자리까지 내려와 캡션의 빈 자리로 비치면, 보이는 글자의
        /// 문단에 캐럿이 선다.
        func testLineBelowItsParagraphUnderACaptionIsThatParagraph() async throws {
            let text = text
            let long = try HwpSynthetic.lineSegParagraph(text, segments: [(0, 1000)])
            let blanks = try (0 ..< 3).map { _ in try HwpSynthetic.textParagraph("") }
            let table = HwpSynthetic.table(
                cellWidth: 5000, rowHeights: [8000], cellParagraphs: [[[long] + blanks]]
            )
            let captioned = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .top, paragraphs: Array(repeating: HwpSynthetic.textParagraph(""), count: 8), gap: 0
            )), treatAsChar: false, textWrap: .inFrontOfText)
            let laid = try await EditorFixture.lay(
                sections: [Support.section([
                    Support.host(captioned, suffix: ""), Support.host(HwpSynthetic.placed(table, treatAsChar: false)),
                ])],
                index: HwpIndex(from: CoreHwp.HwpFile())
            )
            let caption = try HwpCaptionGlyphHitTests.caption(on: laid.document.pages[0]).rect
            let units = laid.locator.geometry.units(forPage: 0)
            let ordinal = try XCTUnwrap(units.firstIndex { $0.attributedString.string == text })
            for line in [CGFloat(1), 2] {
                let point = CGPoint(x: units[ordinal].rect.minX + 5, y: units[ordinal].rect.minY + 5 + 16 * line)
                expect(caption.contains(point)).to(beTrue(), description: "\(line) \(caption)")
                let clicked = try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid)
                expect(clicked == text).to(beTrue(), description: "\(line) \(clicked ?? "")")
            }
        }

        /// 저장된 줄보다 여러 줄로 나뉜 본문이 떠 있는 캡션의 빈 자리로 비치면 그 글자를 누른 것이다.
        func testBodyLineBelowItsParagraphUnderACaptionIsText() async throws {
            let captioned = HwpSynthetic.placed(
                try Support.table(caption: Support.caption(
                    .top, paragraphs: (0 ..< 8).map { _ in try HwpSynthetic.textParagraph("위") }, gap: 0
                )),
                treatAsChar: false, textWrap: .inFrontOfText
            )
            // 저장된 높이는 한 줄이지만 다섯 줄로 나뉜다.
            let long = try HwpSynthetic.lineSegParagraph(
                String(repeating: "가", count: 220), segments: [(location: 0, height: 1000)]
            )
            for next in [[], [try HwpSynthetic.textParagraph("뒤")]] {
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([Support.host(captioned, suffix: ""), long] + next)],
                    index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let caption = try HwpCaptionGlyphHitTests.caption(on: laid.document.pages[0]).rect
                let units = laid.locator.geometry.units(forPage: 0)
                let ordinal = try XCTUnwrap(units.firstIndex { $0.attributedString.length == 220 })
                let lines = laid.locator.geometry.drawnLines(pageIndex: 0, unitOrdinal: ordinal)
                expect(lines.count) >= 5
                for line in lines {
                    let point = CGPoint(x: caption.minX + 150, y: line.selectionRect.midY)
                    expect(caption.contains(point)).to(beTrue(), description: "\(line.stringRange)")
                    let caret = laid.locator.caret(at: point, pageIndex: 0)
                    let offset = caret.flatMap { laid.locator.editPosition(for: $0.position)?.offset }
                    expect(offset.map { NSLocationInRange($0, line.stringRange) }).to(
                        equal(true), description: "\(next.count) \(line.stringRange) \(offset ?? -1)"
                    )
                }
            }
        }

        /// 바탕을 칠한 칸에 든 캡션의 빈 자리로는 그 칸이 비친다. 칸이 가린 본문을 누르지 않는다.
        func testBlankCaptionInAFilledCellHidesTheTextUnderIt() async throws {
            let captioned = Support.host(HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .right, paragraphs: [HwpSynthetic.textParagraph("")], width: 6000, gap: 0
            )), treatAsChar: false))
            for (isFilled, depth) in [(false, 1), (true, 1), (false, 2), (true, 2)] {
                var paragraph = captioned
                for level in 1 ... depth {
                    var table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[[paragraph]]]
                    ), treatAsChar: false, textWrap: level == depth ? .inFrontOfText : .topAndBottom)
                    table.cellArray[0].header.cellProperty?.borderFillId = isFilled && level == 1 ? 7 : 0
                    paragraph = Support.host(table, suffix: "")
                }
                let laid = try await EditorFixture.lay(sections: [Support.section([
                    paragraph, HwpSynthetic.textParagraph(String(repeating: "본문", count: 200)),
                ])], index: Self.filledIndex)
                let caption = try HwpCaptionGlyphHitTests.caption(on: laid.document.pages[0]).rect
                // 캡션에 걸친 본문 줄.
                let units = laid.locator.geometry.units(forPage: 0)
                let ordinal = try XCTUnwrap(units.firstIndex { $0.attributedString.string.hasPrefix("본문") })
                let points = laid.locator.geometry.drawnLines(pageIndex: 0, unitOrdinal: ordinal)
                    .map { $0.selectionRect.intersection(caption) }.filter { $0.height > 1 }
                    .map { CGPoint(x: caption.midX, y: $0.midY) }
                expect(points).toNot(beEmpty(), description: "\(depth) \(caption)")
                for point in points {
                    let clicked = try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid)
                    expect(clicked == nil).to(equal(isFilled), description: "\(depth) \(clicked ?? "")")
                }
            }
        }

        /// 폭 1pt인 왼쪽 캡션의 글자는 뒤에 그리는 표의 첫 칸까지 나간다. 칸이 비어 있으면 캡션의 글자가 보이고,
        /// 칸을 칠했거나 칸의 글자가 그 위에 있으면 칸이 보인다.
        func testCaretDoesNotEnterTheCellOverACaptionGlyph() async throws {
            for (isFilled, text, depth) in [
                (false, "", 0), (true, "", 0), (false, "칸칸", 0), (false, "", 1), (true, "", 1), (false, "칸칸", 1),
            ] {
                var table = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                    .left, paragraphs: [HwpSynthetic.textParagraph("가")], width: 0, gap: 0
                ), cell: [HwpSynthetic.textParagraph(text)]), treatAsChar: false)
                table.cellArray[0].header.cellProperty?.borderFillId = isFilled ? 7 : 0
                var paragraph = Support.host(table, suffix: "")
                if depth == 1 {
                    paragraph = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[[paragraph]]]
                    ), treatAsChar: false), suffix: "")
                }
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([paragraph])], index: Self.filledIndex
                )
                let caption = try HwpCaptionGlyphHitTests.caption(on: laid.document.pages[0]).rect
                let point = CGPoint(x: caption.minX + 6, y: caption.minY + 5)
                let caret = laid.locator.caret(at: point, pageIndex: 0)
                expect(caret == nil).to(
                    equal(!isFilled && text.isEmpty), description: "\(isFilled) \(text) \(depth)"
                )
                // 캡션의 글자가 없는 자리는 칸이다.
                expect(laid.locator.caret(at: CGPoint(x: point.x + 20, y: point.y), pageIndex: 0)).toNot(beNil())
            }
        }

        /// 7번 채우기가 단색인 색인.
        private static var filledIndex: HwpIndex {
            // 단색, 배경색, 무늬색, 무늬 없음, 덧붙은 크기.
            HwpIndex(
                charShapes: [:], paraShapes: [:], borderFills: [7: CoreHwp.HwpBorderFill(
                    fillInfo: [1, 0, 0, 0, 0, 255, 0, 0, 0, 0, 0, 0, 255, 255, 255, 255, 0, 0, 0, 0]
                )], tabDefs: [:], styles: [:], bullets: [:], numberings: [:], binData: [:],
                faceNamesKorean: [:], faceNamesEnglish: [:], faceNamesChinese: [:], faceNamesJapanese: [:],
                faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
        }

        /// 문단이 많은 칸을 눌러도 누른 자리 가까이의 문단만 조판한다.
        func testCaretInALongCellLaysOutTheParagraphsNearby() async throws {
            let laid = try await EditorFixture.lay(
                sections: [Support.section([Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 40000, rowHeights: [2000],
                    cellParagraphs: [[(0 ..< 30).map { try HwpSynthetic.textParagraph("문단 \($0)") }]]
                ), treatAsChar: false))])],
                index: HwpIndex(from: CoreHwp.HwpFile())
            )
            let geometry = laid.locator.geometry
            let unit = try XCTUnwrap(geometry.units(forPage: 0).first { $0.attributedString.string == "문단 3" })
            let point = CGPoint(x: unit.rect.minX + 5, y: unit.rect.midY)
            expect(try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid)) == "문단 3"
            expect(geometry.lineCache.count) <= 3
        }

        /// 캡션의 빈 자리로 비치는 본문을 눌러도 그 아래의 문단은 조판하지 않는다.
        func testCaretUnderACaptionDoesNotLayOutTheParagraphsBelow() async throws {
            let table = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .top, paragraphs: Array(repeating: HwpSynthetic.textParagraph("위"), count: 5), gap: 0
            )), treatAsChar: false, textWrap: .inFrontOfText)
            let laid = try await EditorFixture.lay(
                sections: [Support.section([Support.host(table, suffix: "")] + (0 ..< 30).map {
                    try HwpSynthetic.textParagraph("문단 \($0) \(text)")
                })],
                index: HwpIndex(from: CoreHwp.HwpFile())
            )
            let geometry = laid.locator.geometry
            let unit = try XCTUnwrap(geometry.units(forPage: 0).first {
                $0.attributedString.string.hasPrefix("문단 1 ")
            })
            let point = CGPoint(x: unit.rect.minX + 100, y: unit.rect.midY)
            let caption = try HwpCaptionGlyphHitTests.caption(on: XCTUnwrap(laid.document.pages.first)).rect
            expect(caption.contains(point)).to(beTrue(), description: "\(caption) \(point)")
            expect(try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid)?.hasPrefix("문단 1 ")) == true
            expect(geometry.lineCache.count) <= 12
        }

        /// 캡션이 없는 큰 표에서는 칸마다 개체의 순서를 정하지 않는다.
        func testCaretInAPlainTableDoesNotOrderEveryCell() async throws {
            let laid = try await EditorFixture.lay(
                sections: [Support.section([Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 400, rowHeights: Array(repeating: 1200, count: 40),
                    cellParagraphs: Array(
                        repeating: Array(repeating: [HwpSynthetic.textParagraph("칸")], count: 60), count: 40
                    )
                ), treatAsChar: false))])],
                index: HwpIndex(from: CoreHwp.HwpFile())
            )
            let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .table })
            guard case let .table(table)? = block.payload else { return fail("표가 없다") }
            let cells = table.rows.flatMap(\.cells)
            let cell = try XCTUnwrap(cells.last)
            let point = CGPoint(x: block.frame.minX + cell.cellFrame.midX, y: block.frame.minY + cell.cellFrame.midY)
            expect(laid.locator.caret(at: point, pageIndex: 0)).toNot(beNil())
            guard HwpCaptionGlyphHitTests.measuresTime else { return }
            expect(Self.fastest { _ = laid.locator.caret(at: point, pageIndex: 0) }).to(beLessThan(Self.fastest {
                for cell in cells {
                    _ = HwpBlockContentWalker.cellLayersInPaintOrder(cell)
                }
            }))
        }

        /// 글 뒤로 보낸 표 안에서 캡션의 빈 자리로 비치는 칸은, 본문 문단의 빈 자리와 겹쳐도 눌린다. 본문의 글자가
        /// 있으면 그 글자다.
        func testCellUnderANestedCaptionBehindTheBodyIsEditable() async throws {
            func floating(
                _ table: CoreHwp.HwpTable, _ wrap: CoreHwp.HwpCommonCtrlTextWrap
            ) -> CoreHwp.HwpParagraph {
                Support.host(HwpSynthetic.placed(table, treatAsChar: false, textWrap: wrap), suffix: "")
            }
            for depth in 1 ... 2 {
                for (body, isBody) in [("글", false), (String(repeating: "본문 ", count: 200), true)] {
                    let captioned = floating(try Support.table(caption: Support.caption(
                        .top, paragraphs: [HwpSynthetic.textParagraph("위")], gap: 2000
                    )), .topAndBottom)
                    var table = HwpSynthetic.table(
                        cellWidth: 40000, rowHeights: [9000],
                        cellParagraphs: [[[floating(
                            try Support.table(rows: 4, text: "밑", caption: nil), .behindText
                        ), captioned]]]
                    )
                    if depth == 2 {
                        table = HwpSynthetic.table(
                            cellWidth: 42000, rowHeights: [9500], cellParagraphs: [[[floating(table, .behindText)]]]
                        )
                    }
                    let laid = try await EditorFixture.lay(
                        sections: [Support.section(
                            [floating(table, .behindText)]
                                + (0 ..< 5).map { _ in try HwpSynthetic.textParagraph(body) }
                        )],
                        index: HwpIndex(from: CoreHwp.HwpFile())
                    )
                    let rect = try HwpCaptionGlyphHitTests.caption(on: laid.document.pages[0]).rect
                    let depths = stride(from: rect.minY + 4, to: rect.minY + 9, by: 1).map { y in
                        laid.locator.caret(at: CGPoint(x: rect.minX + 100, y: y), pageIndex: 0)
                            .flatMap { laid.locator.editPosition(for: $0.position)?.path.steps.count }
                    }
                    expect(Set(depths)).to(
                        equal(isBody ? [0, depth + 1] : [depth + 1]), description: "\(depth) \(isBody)"
                    )
                }
            }
        }

        /// 끌어서 고르는 동안 캐럿을 거듭 찾아도 문단을 다시 조판하지 않는다. 캡션과 겹친 자리도 같다.
        func testCaretReusesTheLinesItLaidOut() async throws {
            let text = try HwpSynthetic.textParagraph(String(repeating: "긴 글 ", count: 400))
            let captioned = HwpSynthetic.placed(
                try Support.table(caption: Support.caption(
                    .top, paragraphs: [HwpSynthetic.textParagraph("위"), HwpSynthetic.textParagraph("위")], gap: 0
                )),
                treatAsChar: false, textWrap: .inFrontOfText
            )
            let cell = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[[Support.host(captioned), text]]]
            ), treatAsChar: false)
            for (name, paragraphs) in [
                ("text", [text]), ("caption", [Support.host(captioned), text]), ("cell", [Support.host(cell)]),
            ] {
                let laid = try await EditorFixture.lay(
                    sections: [Support.section(paragraphs)], index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let units = laid.locator.geometry.units(forPage: 0)
                let unit = try XCTUnwrap(units.first { $0.attributedString.length > 1000 })
                var point = CGPoint(x: unit.rect.midX, y: unit.rect.midY)
                if name != "text" {
                    let caption = try HwpCaptionGlyphHitTests.caption(on: laid.document.pages[0]).rect
                    // 캡션의 빈 자리로 비치는 첫 줄.
                    point = CGPoint(x: caption.maxX - 20, y: unit.rect.minY + 5)
                    expect(caption.contains(point)).to(beTrue(), description: "\(name) \(unit.rect) \(caption)")
                }
                let clicked = try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid)
                expect(clicked == unit.attributedString.string).to(beTrue(), description: name)
                let count = laid.locator.geometry.lineCache.count
                expect(laid.locator.caret(at: point, pageIndex: 0)).toNot(beNil())
                expect(laid.locator.geometry.lineCache.count).to(equal(count), description: name)
                guard HwpCaptionGlyphHitTests.measuresTime else { continue }
                expect(Self.fastest { _ = laid.locator.caret(at: point, pageIndex: 0) }).to(
                    beLessThan(Self.fastest {
                        _ = HwpDrawnTextLayout.lines(
                            attributedString: unit.attributedString, origin: unit.rect.origin,
                            lineWidth: unit.rect.width
                        )
                    } / 2),
                    description: name
                )
            }
        }

        private static func fastest(_ work: () -> Void) -> Duration {
            (0 ..< 10).map { _ in ContinuousClock().measure(work) }.min() ?? .zero
        }
    }
#endif
