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

        /// 첫 줄에서 내린 글자가 둘째 줄의 글자와 겹치면, 누른 것은 나중에 그린 둘째 줄의 글자다.
        func testClickWhereALoweredGlyphMeetsTheNextLinePicksTheNextLine() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            var paragraph = try HwpSynthetic.textParagraph("가나다라\n마")
            var shapes = CoreHwp.HwpParaCharShape()
            (shapes.startingIndex, shapes.shapeId) = ([0, 5], [1, 0])
            paragraph.paraCharShape = shapes
            let table = HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top, paragraphs: [paragraph])), treatAsChar: false
            )
            let pages = try await Support.pages(
                in: [Support.section([Support.host(table, suffix: "")])],
                index: Shapes.index(shapes: [0, 100].map { try Shapes.shape(position: $0) })
            )
            let geometry = geometry(try XCTUnwrap(pages.first))
            let caption = try XCTUnwrap(geometry.units(forPage: 0).first { $0.isInCaption }).rect
            // 둘째 줄에는 글자가 하나뿐이라, 그 오른쪽에 보이는 것은 첫 줄에서 내려온 글자다.
            for (x, isOnSecondLine) in [(CGFloat(2), true), (24, false)] {
                let position = try XCTUnwrap(geometry.position(
                    nearest: CGPoint(x: caption.minX + x, y: caption.minY + 18), pageIndex: 0
                ))
                expect(position.characterOffset >= 5).to(equal(isOnSecondLine), description: "\(x) \(position)")
            }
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
        /// 글자다.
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
            let cell = try [
                host(["위", "앞"], width: 500, isFront: true), host(["뒤 표의 글"], width: 20000, isFront: false),
            ]
            let section = Support.section([Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 40000, rowHeights: [9000], cellParagraphs: [[cell]]
            ), treatAsChar: false), suffix: "")])
            let index = try HwpCaptionGlyphHitTests.index()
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
                expect(front.contains(point)).to(beFalse(), description: "\(front)")
                expect(try self.picked(at: point, on: page)).to(endWith(text), description: "\(line) \(x)")
                expect(try HwpCaptionGlyphHitTests.clickedText(at: point, in: laid))
                    .to(endWith(text), description: "편집기 \(line) \(x)")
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
