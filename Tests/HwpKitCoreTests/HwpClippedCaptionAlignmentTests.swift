import CoreGraphics
@testable import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 옆 캡션의 줄 가운데가 잘려도 글자처럼 놓인 개체가 제 글자를 따라가고, 높이가 다른 줄도 저마다의 아래에서
    /// 잘리는지.
    final class HwpClippedCaptionAlignmentTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private static func index(alignment: UInt32) -> HwpIndex {
            HwpSynthetic.outlineIndex(paraShapes: [
                0: CoreHwp.HwpParaShape(
                    property1: alignment << 2, marginLeft: 0, tabDefId: 0, lineSpacing2: 160
                ),
            ])
        }

        /// 그려지는 줄에서 개체의 글자가 시작하는 자리 (캡션 좌표).
        private static func markerPositions(in box: HwpTextboxFrame) -> [CGFloat] {
            box.paragraphs.flatMap { paragraph in
                HwpDrawnTextLayout.lines(
                    attributedString: paragraph.attributedString, origin: paragraph.rect.origin,
                    lineWidth: paragraph.rect.width
                ).flatMap { line in
                    HwpParagraphLayout().inlineAnchors(in: line.line).filter { $0.ascent > 0 }
                        .map { line.baselineOrigin.x + $0.xOffset }
                }
            }
        }

        func testInlineObjectFollowsItsTextWhenTheLineIsCut() async throws {
            let digits = String(repeating: "0123456789", count: 3)
            // 한글이 네 줄로 나눈 글이 우리 글꼴에서는 한두 줄에 다 들어간다. 표는 두 줄 높이다.
            var paragraph = try HwpSynthetic.columnCacheParagraph(digits, segments: [
                .init(textIndex: 0, location: 0, height: 900, width: 3000),
                .init(textIndex: 18, location: 900, height: 900, width: 3000),
                .init(textIndex: 28, location: 1800, height: 900, width: 3000),
            ])
            paragraph.paraText?.charArray.insert(.init(type: .extended, value: 11), at: 5)
            paragraph.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 500, height: 500)),
            ]
            for alignment in [UInt32(0), 1, 2, 3] {
                for width in [UInt32(20000), 40000] {
                    let caption = Support.caption(.left, paragraphs: [paragraph], width: width)
                    let host = Support.host(HwpSynthetic.placed(
                        try Support.table(caption: caption), treatAsChar: false
                    ))
                    let pages = try await Support.pages(
                        in: [Support.section([host], sectionDef: HwpSynthetic.sectionDef())],
                        index: Self.index(alignment: alignment)
                    )
                    let name = "\(alignment) \(width)"
                    let box = try XCTUnwrap(pages.flatMap(\.blocks).lazy
                        .compactMap { block -> HwpTextboxFrame? in
                            guard case let .textbox(textbox) = block.payload else { return nil }
                            return textbox
                        }.first)
                    expect(box.paragraphs.map(Support.text)).to(
                        equal([String(digits.prefix(20))]), description: name
                    )
                    let markers = Self.markerPositions(in: box)
                    expect(markers.count).to(equal(1), description: name)
                    expect(box.shapes.count).to(equal(1), description: name)
                    let marker = try XCTUnwrap(markers.first)
                    let shape = try XCTUnwrap(box.shapes.first)
                    expect(shape.rect.minX).to(beCloseTo(marker, within: 0.1), description: name)
                }
            }
        }

        /// 고정 줄 간격에서 큰 개체가 든 줄은 마지막 줄보다 아래로 내려간다. 표 밖으로 나가면 가린다.
        func testTallLineIsCutAtItsOwnBottom() async throws {
            var paragraph = try HwpSynthetic.textParagraph("첫줄\n\n끝줄")
            paragraph.paraText?.charArray.insert(.init(type: .extended, value: 11), at: 3)
            paragraph.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 500, height: 5000)),
            ]
            var paraShape = CoreHwp.HwpParaShape(
                property1: 1, marginLeft: 0, lineSpacing: 3200, tabDefId: 0, lineSpacing2: 3200
            )
            paraShape.property3 = 1
            // 줄은 16pt마다 있고 가운데 줄은 66pt까지 내려간다.
            for (height, text) in [(UInt32(4500), "첫줄"), (7000, "첫줄\n\n끝줄")] {
                var table = try Support.table(
                    caption: Support.caption(.left, paragraphs: [paragraph], width: 20000)
                )
                table.cellArray[0].header.cellProperty?.height = height
                let pages = try await Support.pages(
                    in: [Support.section([
                        Support.host(HwpSynthetic.placed(table, treatAsChar: false)),
                    ])],
                    index: HwpSynthetic.outlineIndex(paraShapes: [0: paraShape])
                )
                let caption = try XCTUnwrap(
                    pages.flatMap(Support.placed).first { $0.kind == .textbox }
                )
                expect(caption.text.trimmingCharacters(in: .newlines))
                    .to(equal(text), description: "\(height)")
            }
        }
    }
#endif
