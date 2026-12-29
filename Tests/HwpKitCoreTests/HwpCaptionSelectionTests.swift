import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 둘레의 글을 뷰어에서 끌어서 고를 때.
    final class HwpCaptionSelectionTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private func geometry(_ page: HwpPage) -> HwpSelectionGeometry {
            HwpSelectionGeometry(document: HwpDocument(
                pages: [page], metadata: HwpDocumentMetadata(pageCount: 1), unsupportedElements: []
            ))
        }

        /// 표 하나를 칸에 담은 본문 문단.
        private func outer(
            _ cell: [CoreHwp.HwpParagraph], textWrap: CoreHwp.HwpCommonCtrlTextWrap = .topAndBottom
        ) -> CoreHwp.HwpParagraph {
            Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 40000, rowHeights: [9000], cellParagraphs: [[cell]]
            ), treatAsChar: false, textWrap: textWrap), suffix: "")
        }

        /// 첫 줄에서 내린 글자가 둘째 줄의 글자와 겹치면, 누른 것은 나중에 그린 둘째 줄의 글자다. 칸에 든 캡션 표의 칸도
        /// 그렇다.
        func testClickWhereALoweredGlyphMeetsTheNextLinePicksTheNextLine() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            var paragraph = try HwpSynthetic.textParagraph("가나다라\n마")
            var shapes = CoreHwp.HwpParaCharShape()
            (shapes.startingIndex, shapes.shapeId) = ([0, 5], [1, 0])
            paragraph.paraCharShape = shapes
            for isInCell in [false, true] {
                let table = try isInCell
                    ? Support.table(caption: Support.caption(.top), cell: [paragraph])
                    : Support.table(caption: Support.caption(.top, paragraphs: [paragraph]))
                let host = Support.host(HwpSynthetic.placed(table, treatAsChar: false), suffix: "")
                let pages = try await Support.pages(
                    in: [Support.section([isInCell ? outer([host]) : host])],
                    index: Shapes.index(shapes: [0, 100].map { try Shapes.shape(position: $0) })
                )
                let geometry = geometry(try XCTUnwrap(pages.first))
                let text = try XCTUnwrap(geometry.units(forPage: 0).first {
                    $0.attributedString.string.hasPrefix("가나다라")
                }).rect
                // 둘째 줄에는 글자가 하나뿐이라, 그 오른쪽에 보이는 것은 첫 줄에서 내려온 글자다.
                for (x, isOnSecondLine) in [(CGFloat(2), true), (24, false)] {
                    let position = try XCTUnwrap(geometry.position(
                        nearest: CGPoint(x: text.minX + x, y: text.minY + 18), pageIndex: 0
                    ))
                    expect(position.characterOffset >= 5)
                        .to(equal(isOnSecondLine), description: "\(isInCell) \(x) \(position)")
                }
            }
        }

        /// 칸에 든 캡션 표의 좁은 칸에서 나간 글자는 그 아래에 다른 글이 없어도 가까운 옆 칸이 아니라 그 글자다.
        func testClickOnAGlyphLeavingItsNarrowCellPicksItOverTheNearerCell() async throws {
            var table = HwpSynthetic.placed(try HwpSynthetic.table(
                cellWidth: 500, rowHeights: [3000], cellSpacing: 300,
                cellParagraphs: [["앞", "옆"].map { [try HwpSynthetic.textParagraph($0)] }]
            ), treatAsChar: false)
            table.caption = Support.caption(.bottom)
            let pages = try await Support.pages([outer([Support.host(table, suffix: "")])])
            let page = try XCTUnwrap(pages.first)
            let next = try XCTUnwrap(HwpSelectableText.units(in: page).first { $0.attributedString.string == "옆" })
            let point = CGPoint(x: next.rect.minX - 1, y: next.rect.minY + 8)
            expect(try self.picked(at: point, on: page)) == "앞"
        }

        /// 캡션의 글자와 본문의 빈 자리를 그림이 함께 덮었으면 보이는 글자가 없으므로 캡션이 아니라 본문이다.
        func testClickOnAFillOverACaptionDoesNotPickTheHiddenCaption() async throws {
            let table = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .top, paragraphs: [HwpSynthetic.textParagraph("가려진 캡션")], gap: 0
            )), treatAsChar: false, verticalOffset: 1600, textWrap: .inFrontOfText)
            let pages = try await Support.pages(
                [Support.host(table, suffix: "")] + ["가", "나", "다", "라"].map(HwpSynthetic.textParagraph)
            )
            let page = try XCTUnwrap(pages.first)
            let caption = try HwpCaptionGlyphHitTests.caption(on: page).rect
            let point = CGPoint(x: caption.minX + 24, y: caption.minY + 5)
            expect(try self.picked(at: point, on: page)) == "가려진 캡션"
            let line = CGMutablePath()
            line.move(to: CGPoint(x: caption.minX, y: point.y))
            line.addLine(to: CGPoint(x: caption.maxX, y: point.y))
            let edge = CGRect(x: point.x, y: caption.minY - 20, width: 200, height: 80)
            for (index, (command, isCovering)) in [
                (HwpPaintCommand.fillRect(rect: caption, color: .hwpWhite), true),
                (.drawPath(path: line, fill: nil, stroke: .hwpWhite, strokeWidth: 8), true),
                (.strokeRect(rect: edge, color: .hwpWhite, width: 8), true),
                // 테두리의 안쪽은 비친다.
                (.strokeRect(rect: edge.offsetBy(dx: -40, dy: 0), color: .hwpWhite, width: 8), false),
            ].enumerated() {
                let covered = HwpPage(
                    size: page.size, margins: page.margins, blocks: page.blocks, pageNumber: page.pageNumber,
                    paintList: HwpPaintList(commands: page.paintList.commands + [command])
                )
                let text = try picked(at: point, on: covered)
                expect(text != "가려진 캡션").to(equal(isCovering), description: "\(index) \(text)")
            }
        }

        /// 점에서 누른 단위의 글.
        private func picked(at point: CGPoint, on page: HwpPage) throws -> String {
            let geometry = geometry(page)
            let position = try XCTUnwrap(geometry.position(nearest: point, pageIndex: 0))
            return try XCTUnwrap(geometry.units(forPage: 0).first {
                $0.blockIndex == position.blockIndex && $0.unitIndex == position.unitIndex
            }).attributedString.string
        }

        /// 캡션 때문에 겹침 순서대로 쌓는 칸의 표에서 좁은 칸의 글자가 뒤 표나 칸의 글 위로 나가면, 누른 것은 보이는 그
        /// 글자다. 앞 표의 칸이 넓어 뒤의 글이 그 빈 자리로 비쳐도, 각주에 든 표도 그렇다.
        func testClickOnAGlyphLeavingItsNarrowCellPicksItOverTheTableBehind() async throws {
            func host(_ texts: [String], width: UInt32, isFront: Bool) throws -> CoreHwp.HwpParagraph {
                let cell = try texts.map { try HwpSynthetic.textParagraph($0) }
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: width, rowHeights: [3000], cellParagraphs: [[cell]]
                ), treatAsChar: false, textWrap: isFront ? .inFrontOfText : .topAndBottom)
                table.commonCtrlProperty.zOrder = isFront ? 2 : 1
                table.caption = isFront ? Support.caption(.bottom) : nil
                return Support.host(table, suffix: isFront ? "" : "칸의 글")
            }
            let index = try HwpCaptionGlyphHitTests.index()
            for (isInNote, width) in [(false, UInt32(500)), (false, 20000), (true, 500)] {
                let cell = try [
                    host(["위", "앞"], width: width, isFront: true), host(["뒤 표의 글"], width: 20000, isFront: false),
                ]
                let section = try Support.section([
                    isInNote ? Support.noted("본문", note: [outer(cell)]) : outer(cell),
                ])
                let laid = try await EditorFixture.lay(sections: [section], index: index)
                let pages = try await Support.pages(in: [section], index: index)
                let page = try XCTUnwrap(pages.first)
                for (line, x, text) in [
                    ("앞", CGFloat(7), "앞"), ("앞", 30, "뒤 표의 글"), ("위", 7, "위"), ("위", 30, "칸의 글"),
                ] {
                    let front = try XCTUnwrap(
                        HwpSelectableText.units(in: page).first { $0.attributedString.string == line }
                    ).rect
                    let point = CGPoint(x: front.minX + x, y: front.minY + 8)
                    let name = "\(isInNote) \(width) \(line) \(x)"
                    expect(front.contains(point)).to(equal(width > 500), description: "\(front)")
                    expect(try self.picked(at: point, on: page)).to(endWith(text), description: name)
                    // 각주의 글은 편집하지 않는다.
                    let clicked = try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid)
                    expect(clicked?.hasSuffix(text) ?? isInNote)
                        .to(beTrue(), description: "편집기 \(name) \(clicked ?? "-")")
                }
            }
        }

        /// 칸에 든 캡션 표의 글자나 본문의 글자가 앞에 놓인 다른 표의 빈 칸으로 비치면, 편집기에서 누른 것은 그 글자다.
        func testClickThroughTheEmptyCellOfATableInFrontPicksTheVisibleText() async throws {
            let nested = Support.host(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.bottom), cell: [HwpSynthetic.textParagraph("안쪽 칸의 글")]),
                treatAsChar: false
            ), suffix: "")
            var front = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 40000, rowHeights: [9000], cellParagraphs: [[[try HwpSynthetic.textParagraph("앞")]]]
            ), treatAsChar: false, textWrap: .inFrontOfText)
            front.commonCtrlProperty.zOrder = 9
            let hosts = [Support.host(front, suffix: ""), outer([nested], textWrap: .behindText)]
            let laid = try await EditorFixture.lay(
                sections: [Support.section(hosts + [HwpSynthetic.textParagraph("본문의 글")])],
                index: HwpCaptionGlyphHitTests.index()
            )
            let units = laid.locator.geometry.units(forPage: 0)
            func rect(_ text: String) throws -> CGRect {
                try XCTUnwrap(units.first { $0.attributedString.string == text }).rect
            }
            let (cell, body) = try (rect("안쪽 칸의 글"), rect("본문의 글"))
            expect(cell.minY) < body.minY - 4
            for (point, text) in [
                (CGPoint(x: cell.minX + 8, y: cell.minY + 4), "안쪽 칸의 글"),
                (CGPoint(x: body.minX + 8, y: body.minY + 8), "본문의 글"),
                (CGPoint(x: cell.maxX - 4, y: cell.minY + 8), "앞"),
            ] {
                expect(try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid)) == text
            }
        }

        /// 캡션이 있는 쪽이라도 누른 점에 글자가 닿을 수 없는 단위는 조판하지 않는다.
        func testClickLaysOutOnlyTheTextThatCanReachIt() async throws {
            let captioned = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .top, paragraphs: [HwpSynthetic.textParagraph("캡션")]
            )), treatAsChar: false)
            let grid = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 4000, rowHeights: Array(repeating: 1000, count: 30),
                cellParagraphs: try (0 ..< 30).map { row in
                    try (0 ..< 8).map { [try HwpSynthetic.textParagraph("\(row) \($0)")] }
                }
            ), treatAsChar: false)
            let pages = try await Support.pages([Support.host(captioned, suffix: ""), Support.host(grid, suffix: "")])
            let page = try XCTUnwrap(pages.first)
            let geometry = geometry(page)
            let units = geometry.units(forPage: 0)
            expect(units.count) > 200
            let (caption, cell) = try (
                XCTUnwrap(units.first { $0.isInCaption }).rect, XCTUnwrap(units.last { $0.rect.width < 100 }).rect
            )
            for rect in [cell, caption] {
                _ = geometry.position(nearest: CGPoint(x: rect.minX + 2, y: rect.midY), pageIndex: 0)
                expect(geometry.lineCache.count) < 12
            }
        }
    }
#endif
