import CoreGraphics
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 큰 개체나 큰 글자가 줄을 키워도 옆의 작은 글자가 칠한 자리는 제 글꼴의 높이다 (PR 리뷰) — 그 위의 빈자리에는 뒤의
/// 글이 비쳐 보인다.
final class HwpSelectionTallLineInkTests: XCTestCase {
    private typealias Order = HwpSelectionPaintOrderTests

    /// 앞 글의 상자 — 첫 줄이 높이 100pt 안팎이다.
    private static let frame = CGRect(x: 50, y: 40, width: 300, height: 140)

    /// `front` 뒤로 `y`를 지나는 긴 글을 놓은 쪽
    private static func picked(
        _ front: NSAttributedString, x: (HwpDrawnLine) -> CGFloat, y: (HwpDrawnLine) -> CGFloat
    ) throws -> Int? {
        func geometry(backgroundY: CGFloat) -> HwpSelectionGeometry {
            Order.geometry([Order.page([
                AnyHwpBlock(
                    frame: frame, kind: .text, attributedString: front, paintPlane: .front
                ),
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: backgroundY - 7, width: 300, height: 20), kind: .text,
                    attributedString: Order.text(String(repeating: "옆으로 긴 줄 ", count: 5)),
                    paintPlane: .behind
                ),
            ])])
        }
        let line = try XCTUnwrap(
            geometry(backgroundY: 0).drawnLines(pageIndex: 0, unitOrdinal: 0).first
        )
        let point = CGPoint(x: x(line), y: y(line))
        return geometry(backgroundY: point.y).position(nearest: point, pageIndex: 0)?.blockIndex
    }

    private static func middle(of index: Int) -> (HwpDrawnLine) -> CGFloat {
        { line in
            line.baselineOrigin.x + (CTLineGetOffsetForStringIndex(line.line, index, nil)
                + CTLineGetOffsetForStringIndex(line.line, index + 1, nil)) / 2
        }
    }

    /// 높이가 100pt쯤 되는 첫 글자 옆에 `rest`를 둔 글
    private static func tallLines(_ rest: NSAttributedString) -> [(String, NSAttributedString)] {
        let object = NSMutableAttributedString(attributedString: Order.text("\u{FFFC}"))
        var attributes = object.attributes(at: 0, effectiveRange: nil)
        HwpInlineObjectReservation.attachMarkerDelegate(
            size: CGSize(width: 30, height: 100), to: &attributes
        )
        object.setAttributes(attributes, range: NSRange(location: 0, length: 1))
        let glyph = NSMutableAttributedString(string: "W", attributes: [
            kCTFontAttributeName as NSAttributedString.Key:
                CTFontCreateWithName("Helvetica" as CFString, 100, nil),
        ])
        return [("개체", object), ("큰 글자", glyph)].map { name, text in
            text.append(rest)
            return (name, text)
        }
    }

    func testTheTextAboveASmallGlyphOnATallLineIsPicked() throws {
        for (name, front) in Self.tallLines(Order.text("WW WW")) {
            for index in [1, 2, 3, 4] {
                for (above, block) in [(4, 0), (30, 1), (60, 1)] as [(CGFloat, Int)] {
                    let picked = try Self.picked(
                        front, x: Self.middle(of: index), y: { $0.baselineOrigin.y - above }
                    )
                    expect(picked).to(equal(block), description: "\(name) \(index)번째 글자 위 \(above)")
                }
            }
        }
    }

    /// 옮겨진 글자가 떠난 자리도 줄의 높이가 되찾지 않는다.
    func testThePlaceAShiftedGlyphLeftOnATallLineIsBlank() throws {
        for offset in [-24, 24] as [CGFloat] {
            let rest = NSMutableAttributedString(attributedString: Order.text("W"))
            rest.addAttribute(
                HwpAttributedStringKey.glyphBaselineOffset, value: NSNumber(value: offset),
                range: NSRange(location: 0, length: 1)
            )
            for (name, front) in Self.tallLines(rest) {
                for (shift, block) in [(offset, 0), (0, 1)] as [(CGFloat, Int)] {
                    let picked = try Self.picked(
                        front, x: Self.middle(of: 1), y: { $0.baselineOrigin.y - 4 - shift }
                    )
                    expect(picked).to(equal(block), description: "\(name) \(offset) \(shift)")
                }
            }
        }
    }

    /// 줄을 키운 개체의 높이만큼 벌어진 빈칸은 낱말 사이가 아니다.
    func testALongBlankOnATallLineIsNotBridged() throws {
        let front = Self.tallLines(Order.text("W" + String(repeating: " ", count: 20) + "W"))
        for (name, front) in front {
            let picked = try Self.picked(
                front, x: Self.middle(of: 11), y: { $0.baselineOrigin.y - 4 }
            )
            expect(picked).to(equal(1), description: name)
        }
    }

    /// 낮은 빈칸의 장식도 그려진 자리만이다 — 밑줄은 줄에서 가장 큰 글자의 상자를 따라 멀리(−19…−15pt, 글자 위는
    /// 85…89pt) 그어지고 그 사이는 비어 있다. 음영은 제 글꼴의 높이다.
    func testDecoratedBlanksBesideATallGlyphArePickedWhereTheyArePainted() throws {
        for (key, above, block) in [
            (HwpAttributedStringKey.underlineStyle, -17, 0), (HwpAttributedStringKey.underlineStyle, -10, 1),
            (HwpAttributedStringKey.underlineStyle, 60, 1), (HwpAttributedStringKey.underlineAboveStyle, 87, 0),
            (HwpAttributedStringKey.underlineAboveStyle, 60, 1),
            (HwpAttributedStringKey.shadeColor, 4, 0), (HwpAttributedStringKey.shadeColor, 60, 1),
        ] as [(NSAttributedString.Key, CGFloat, Int)] {
            let blank = NSMutableAttributedString(attributedString: Order.text("W          W"))
            blank.addAttribute(
                key, value: CGColor(gray: 0.5, alpha: 1), range: NSRange(location: 1, length: 10)
            )
            let picked = try Self.picked(
                Self.tallLines(blank)[1].1, x: Self.middle(of: 7), y: { $0.baselineOrigin.y - above }
            )
            expect(picked).to(equal(block), description: "\(key.rawValue) \(above)")
        }
    }
}
