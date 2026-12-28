import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 옆 캡션에 밀려 늘어난 줄이 저장된 마지막 줄의 줄 간격 안에 들어도 쪽 끝이나 각주로 내려가지 않는지.
    final class HwpCaptionPushedTextPageTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 표 뒤의 글 22자가 옆 캡션에 밀려 다음 줄로 넘어가는 문단. 20pt 한 줄과 40pt 줄 간격으로 저장했다. 우리 줄은
        /// 표의 줄 26pt와 글 10pt다.
        private func host(_ caption: CoreHwp.HwpCaption?, at location: Int32 = 0) throws -> CoreHwp.HwpParagraph {
            var host = try HwpSynthetic.columnCacheParagraph("", segments: [
                .init(textIndex: 0, location: location, height: 2000, width: 42520, spacing: 4000),
            ])
            host.paraText = CoreHwp.HwpParaText()
            host.paraText?.charArray = [.init(type: .char, value: 0xAC00), .init(type: .extended, value: 11)]
                + Array(repeating: .init(type: .char, value: 0xAC00), count: 22)
            host.ctrlHeaderArray = [.table(HwpSynthetic.placed(try Support.table(caption: caption)))]
            return host
        }

        /// 본문 글의 마지막 줄 상자의 아래 끝.
        private func textBottom(on page: HwpPage) -> CGFloat {
            page.blocks.filter { $0.role == .body && $0.payload == nil }.compactMap { block in
                block.attributedString.flatMap { text in
                    HwpDrawnTextLayout.lines(
                        attributedString: text, origin: block.frame.origin, lineWidth: block.frame.width
                    ).map { $0.boxTop + $0.boxHeight }.max()
                }
            }.max() ?? 0
        }

        private func saved(_ paragraph: CoreHwp.HwpParagraph, at location: Int32) throws -> CoreHwp.HwpParagraph {
            var paragraph = paragraph
            paragraph.paraLineSeg = try HwpSynthetic
                .lineSegParagraph("", segments: [(location: location, height: 1000)]).paraLineSeg
            return paragraph
        }

        func testPushedTextDoesNotGoBelowThePage() async throws {
            for caption in [Support.caption(.right), Support.caption(.left)] {
                for count in 40 ... 46 {
                    let filler = Array(repeating: try HwpSynthetic.textParagraph("앞"), count: count)
                    for page in try await Support.pages(filler + [host(caption)]) {
                        expect(self.textBottom(on: page)).to(beLessThanOrEqualTo(799.37), description: "flow \(count)")
                    }
                }
                for location in stride(from: Int32(69000), through: 72200, by: 400) {
                    let first = try saved(HwpSynthetic.textParagraph("앞"), at: 1600)
                    for page in try await Support.pages([first, host(caption, at: location)]) {
                        expect(self.textBottom(on: page))
                            .to(beLessThanOrEqualTo(799.37), description: "saved \(location)")
                    }
                }
            }
            // 캡션이 없으면 한 줄이라 저장된 쪽에 그대로 있다.
            let first = try saved(HwpSynthetic.textParagraph("앞"), at: 1600)
            let pages = try await Support.pages([first, host(nil, at: 72200)])
            expect(pages.count) == 1
        }

        func testPushedTextIsNotCoveredByNotes() async throws {
            let note = Array(repeating: try HwpSynthetic.textParagraph("각주"), count: 14)
            let first = try saved(Support.noted("앞", note: note), at: 1600)
            for location in stride(from: Int32(48000), through: 50400, by: 200) {
                for page in try await Support.pages([first, host(Support.caption(.right), at: location)]) {
                    let top = page.blocks.filter { $0.kind == .footnote }.map(\.frame.minY).min() ?? .infinity
                    expect(self.textBottom(on: page)).to(beLessThanOrEqualTo(top), description: "\(location)")
                }
            }
        }

        /// 고정 줄 간격이 줄 상자보다 좁으면 마지막 줄의 상자는 문단 높이 아래로 나간다. 그 상자도 쪽과 각주를 넘지 않는다.
        func testPushedTextOfAFixedPitchParagraphStaysOnThePage() async throws {
            // 20pt 글자의 고정 5pt 줄. 저장된 줄은 20pt 하나이고 우리 줄은 둘이라 상자는 25pt까지 내려간다.
            var pitch = CoreHwp.HwpParaShape(
                property1: 1, marginLeft: 0, lineSpacing: 1000, tabDefId: 0, lineSpacing2: 1000
            )
            pitch.property3 = 1
            let index = HwpIndex(
                charShapes: [1: try HwpCaptionGlyphHitTests.shape(size: 2000)], paraShapes: [0: pitch],
                borderFills: [:], tabDefs: [:], styles: [:], bullets: [:], numberings: [:], binData: [:],
                faceNamesKorean: [:], faceNamesEnglish: [:], faceNamesChinese: [:], faceNamesJapanese: [:],
                faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
            var shapes = CoreHwp.HwpParaCharShape()
            (shapes.startingIndex, shapes.shapeId) = ([0], [1])
            func pushed(at location: Int32) throws -> CoreHwp.HwpParagraph {
                var host = try host(Support.caption(.right), at: location)
                host.paraCharShape = shapes
                host.paraLineSeg = try HwpSynthetic.columnCacheParagraph("", segments: [
                    .init(textIndex: 0, location: location, height: 2000, width: 42520, spacing: 0),
                ]).paraLineSeg
                return host
            }
            let note = Array(repeating: try HwpSynthetic.textParagraph("각주"), count: 14)
            for (first, range) in [
                (try saved(HwpSynthetic.textParagraph("앞"), at: 1600), Int32(70000) ... 72200),
                (try saved(Support.noted("앞", note: note), at: 1600), 62000 ... 66000),
            ] {
                for location in stride(from: range.lowerBound, through: range.upperBound, by: 100) {
                    let pages = try await Support.pages(
                        in: [Support.section([first, pushed(at: location)])], index: index
                    )
                    for page in pages {
                        // 각주 구분선의 위와 아래는 8.5pt와 5.67pt를 비운다.
                        let area = page.blocks.filter { $0.kind == .footnote }.map { $0.frame.minY - 14.17 }.min()
                        expect(self.textBottom(on: page))
                            .to(beLessThanOrEqualTo((area ?? 799.36) + 0.01), description: "\(location)")
                    }
                }
            }
        }
    }
#endif
