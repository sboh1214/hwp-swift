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
            _ paragraphs: [CoreHwp.HwpParagraph], name: String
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
                expect(clicked == (raise == 0 ? nil : text)).to(beTrue(), description: name)
            }
        }

        /// 캡션이 있는 표가 든 칸의 아래 칸.
        func testRaisedGlyphOfTheNextCellOverACaptionIsText() async throws {
            for (name, caption) in try captions(.bottom) {
                let nested = HwpSynthetic.placed(try Support.table(caption: caption), treatAsChar: false)
                let outer = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [2000, 2000],
                    cellParagraphs: [
                        [[Support.host(nested, suffix: "")]], [[try HwpSynthetic.textParagraph(text)]],
                    ]
                ), treatAsChar: false))
                try await expectClicks([outer], name: name)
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
