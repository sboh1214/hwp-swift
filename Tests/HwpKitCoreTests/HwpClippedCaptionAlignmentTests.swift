import CoreGraphics
@testable import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 옆 캡션의 줄 가운데가 잘려도 글자처럼 놓인 개체가 제 글자를 따라가는지.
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
    }
#endif
