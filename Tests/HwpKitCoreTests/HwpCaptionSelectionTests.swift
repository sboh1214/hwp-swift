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
            func picked(on page: HwpPage) throws -> String {
                let geometry = geometry(page)
                let position = try XCTUnwrap(geometry.position(nearest: point, pageIndex: 0))
                return try XCTUnwrap(geometry.units(forPage: 0).first {
                    $0.blockIndex == position.blockIndex && $0.unitIndex == position.unitIndex
                }).attributedString.string
            }
            expect(try picked(on: page)) == "가려진 캡션"
            let covered = HwpPage(
                size: page.size, margins: page.margins, blocks: page.blocks, pageNumber: page.pageNumber,
                paintList: HwpPaintList(commands: page.paintList.commands + [
                    .fillRect(rect: caption.insetBy(dx: -4, dy: -4), color: .hwpWhite),
                ])
            )
            expect(try picked(on: covered)) != "가려진 캡션"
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
