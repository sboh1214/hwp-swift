import CoreGraphics
@testable import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 멀리 그어진 장식선과 글자 사이의 빈자리는 칠한 자리가 아니다 (PR 리뷰) — 뒤에 보이는 글을 고른다.
final class HwpSelectionDecorationGapTests: XCTestCase {
    private typealias Ink = HwpSelectionDecorationInkTests

    /// 줄의 상자를 키우는 것들 — 줄 안 개체, 문단 끝 글자
    private static let tallLines: [(name: String, lead: NSAttributedString, common: [NSAttributedString.Key: Any])] = [
        ("개체", LineBoxFixtures.objectMarker(height: 100, attributes: Ink.attributes()), [:]),
        ("문단 끝 글자", NSAttributedString(), [
            HwpAttributedStringKey.paragraphEndBaseFontSize: NSNumber(value: 60),
        ]),
    ]

    func testTheGapBetweenAGlyphAndAFarStrokeIsBlank() throws {
        for shape in [HwpBorderType.line, .doubleLine, .wave] {
            for (name, lead, common) in Self.tallLines {
                for (key, placement) in [
                    (HwpAttributedStringKey.underlineStyle, HwpLineShapeGeometry.Placement.underlineBelow),
                    (HwpAttributedStringKey.underlineAboveStyle, .underlineAbove),
                ] {
                    for text in ["WWW", "   W"] {
                        let front = NSMutableAttributedString(attributedString: lead)
                        front.append(NSAttributedString(string: text, attributes: Ink.attributes([
                            key: CGColor(gray: 0, alpha: 1),
                            HwpAttributedStringKey.underlineShape: NSNumber(value: shape.rawValue),
                        ])))
                        front.addAttributes(common, range: NSRange(location: 0, length: front.length))
                        for (part, block) in [(0, 0), (0.5, 1), (1, 0)] as [(CGFloat, Int)] {
                            let picked = try Ink.picked(front) { line in
                                try Self.point(line, placement, index: lead.length + 1, part: part)
                            }
                            expect(picked).to(
                                equal(block), description: "\(name) \(key.rawValue) \(shape) \"\(text)\" \(part)"
                            )
                        }
                    }
                }
            }
        }
    }

    /// 줄 `index`번째 글자에서 글자의 가장자리(0)와 장식선의 가운데(1) 사이 `part`인 점
    private static func point(
        _ line: HwpDrawnLine, _ placement: HwpLineShapeGeometry.Placement, index: Int, part: CGFloat
    ) throws -> CGPoint {
        let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
        let run = try XCTUnwrap(runs.last { HwpDrawnTextLayout.drawsGlyphs($0) })
        let stroke = try XCTUnwrap(HwpRunDecorationLines.underline(
            placement, of: HwpRunDecorationLines.attributes(of: run),
            reference: HwpDrawnTextLayout.underlineReference(
                of: line.line, endsParagraph: line.endsParagraph
            )
        )?.extent(width: 20))
        let isAbove = placement == .underlineAbove
        let edge: CGFloat = isAbove ? 6 : -1
        let center = (stroke.lowerBound + stroke.upperBound) / 2
        expect(abs(center - edge)).to(beGreaterThan(8))
        let x = (CTLineGetOffsetForStringIndex(line.line, index, nil)
            + CTLineGetOffsetForStringIndex(line.line, index + 1, nil)) / 2
        return CGPoint(
            x: line.baselineOrigin.x + x,
            y: line.baselineOrigin.y - (edge + (center - edge) * part)
        )
    }
}
