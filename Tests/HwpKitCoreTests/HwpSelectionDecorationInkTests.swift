import CoreGraphics
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 글자 장식이 칠한 자리로 고르기 — 자리는 렌더러와 같은 셈이어야 한다 (PR 리뷰). 칠한 화소와 견주는 가드는
/// `HwpSelectionInkRenderTests`(HwpKitNative)다.
final class HwpSelectionDecorationInkTests: XCTestCase {
    private typealias Order = HwpSelectionPaintOrderTests

    /// `point`(앞 글의 첫 줄에서 잰 자리)에서 고른 블록 — 뒤로 그 높이를 지나는 긴 글을 둔다. 0이 앞의 글이다.
    /// 앞 글은 뒤 글보다 `leading`만큼 오른쪽에 있다.
    static func picked(
        _ front: NSAttributedString, width: CGFloat = 300, leading: CGFloat = 0,
        at point: (HwpDrawnLine) throws -> CGPoint
    ) throws -> Int? {
        func geometry(backgroundY: CGFloat) -> HwpSelectionGeometry {
            Order.geometry([Order.page([
                AnyHwpBlock(
                    frame: CGRect(x: 50 + leading, y: 200, width: width, height: 160), kind: .text,
                    attributedString: front, paintPlane: .front
                ),
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: backgroundY - 8, width: 500, height: 20), kind: .text,
                    attributedString: Order.text(String(repeating: "H", count: 57)),
                    paintPlane: .behind
                ),
            ])])
        }
        let line = try XCTUnwrap(
            geometry(backgroundY: 0).drawnLines(pageIndex: 0, unitOrdinal: 0).first
        )
        let point = try point(line)
        return geometry(backgroundY: point.y).position(nearest: point, pageIndex: 0)?.blockIndex
    }

    static func attributes(
        _ added: [NSAttributedString.Key: Any] = [:]
    ) -> [NSAttributedString.Key: Any] {
        Order.text("글").attributes(at: 0, effectiveRange: nil).merging(added) { $1 }
    }

    /// 밑줄은 그 줄의 상자(줄 안 개체·문단 끝 글자까지 든다)의 가장자리에 그어진다 — 글자가 작아도 멀리 내려간다.
    func testTheUnderlineOfATallLineIsPicked() throws {
        let object = LineBoxFixtures.objectMarker(height: 100, attributes: Self.attributes())
        let paragraphEnd = [
            HwpAttributedStringKey.paragraphEndBaseFontSize: NSNumber(value: 60),
        ]
        for (name, lead, common) in [
            ("개체", object, [:]), ("문단 끝 글자", NSAttributedString(), paragraphEnd),
        ] as [(String, NSAttributedString, [NSAttributedString.Key: Any])] {
            for (key, isAbove) in [
                (HwpAttributedStringKey.underlineStyle, false),
                (HwpAttributedStringKey.trackInsertUnderline, false),
                (HwpAttributedStringKey.underlineAboveStyle, true),
            ] {
                let front = NSMutableAttributedString(attributedString: lead)
                front.append(NSAttributedString(
                    string: String(repeating: " ", count: 20),
                    attributes: Self.attributes([key: CGColor(gray: 0, alpha: 1)])
                ))
                front.append(NSAttributedString(string: "W", attributes: Self.attributes()))
                front.addAttributes(common, range: NSRange(location: 0, length: front.length))
                for (outward, block) in [(0, 0), (3, 1)] as [(CGFloat, Int)] {
                    let picked = try Self.picked(front) { line in
                        let reference = HwpDrawnTextLayout.underlineReference(
                            of: line.line, endsParagraph: line.endsParagraph
                        )
                        let (box, size) = (reference.lineBoxHeight, reference.textFontSize)
                        let center = isAbove
                            ? HwpDecorationLineGeometry.underlineAbove(lineBoxHeight: box, thicknessFontSize: size)
                            .center + outward
                            : HwpDecorationLineGeometry.underlineBelow(lineBoxHeight: box, thicknessFontSize: size)
                            .center - outward
                        expect(abs(center)).to(beGreaterThan(8))
                        let x = CTLineGetOffsetForStringIndex(line.line, lead.length + 10, nil)
                        return CGPoint(x: line.baselineOrigin.x + x, y: line.baselineOrigin.y - center)
                    }
                    expect(picked).to(equal(block), description: "\(name) \(key.rawValue) 밖으로 \(outward)pt")
                }
            }
        }
    }

    /// 줄 끝에 남은 긴 빈칸은 상자 밖까지 늘어선다 — 하이라이트에서는 빠지지만 거기 씌운 음영·밑줄·점선은 그려진다.
    func testDecoratedTrailingBlanksAreTheirs() throws {
        for (gap, added, block) in [
            (" ", [HwpAttributedStringKey.shadeColor: CGColor(gray: 0.8, alpha: 1)], 0),
            (" ", [HwpAttributedStringKey.underlineStyle: NSNumber(value: 1)], 0),
            (" ", [HwpAttributedStringKey.strikethroughStyle: NSNumber(value: 1)], 0),
            (" ", [:], 1),
        ] as [(String, [NSAttributedString.Key: Any], Int)] {
            let front = NSMutableAttributedString(attributedString: Order.text("W"))
            front.append(NSAttributedString(
                string: String(repeating: gap, count: 60), attributes: Self.attributes(added)
            ))
            for part in [0.6, 0.95] as [CGFloat] {
                let picked = try Self.picked(front, width: 30) { line in
                    let width = CGFloat(CTLineGetTypographicBounds(line.line, nil, nil, nil))
                    expect(width).to(beGreaterThan(150))
                    return CGPoint(
                        x: line.baselineOrigin.x + width * part, y: line.baselineOrigin.y - 4
                    )
                }
                expect(picked).to(equal(block), description: "\(added.keys) 폭의 \(part)")
            }
        }
    }

    /// 가는 선은 제 굵기만큼만 가린다 — 누름을 받아 주려고 넓힌 1pt가 아니다. 굵기 0은 가는 실선으로 그려진다.
    func testAThinStrokeCoversOnlyItsOwnWidth() {
        let frame = Order.frame
        let black = CGColor(gray: 0, alpha: 1)
        for (width, away, block) in [
            (0.3, 0.1, 0), (0.3, 0.4, 1), (0.8, 0.35, 0), (0.8, 0.45, 1), (0, 0.4, 0), (2, 0.9, 0),
        ] as [(CGFloat, CGFloat, Int)] {
            let line = HwpShapeGeometry.linePath(
                from: CGPoint(x: 0, y: 8), to: CGPoint(x: frame.width, y: 8)
            )
            let geometry = Order.geometry([Order.page([
                AnyHwpBlock(
                    frame: frame, kind: .text, attributedString: Order.text("앞"), paintPlane: .front
                ),
                Order.block(Order.text(String(repeating: "H", count: 30))),
                AnyHwpBlock(
                    frame: frame, kind: .shape,
                    payload: .shape(HwpShapeGeometry(
                        path: line, fillColor: nil, strokeColor: black, strokeWidth: width
                    )),
                    paintPlane: .normal
                ),
            ])])
            // H의 세로획 위
            let point = CGPoint(x: frame.minX + 8.66 * 12 + 1.5, y: frame.minY + 8 - away)
            expect(geometry.position(nearest: point, pageIndex: 0)?.blockIndex)
                .to(equal(block), description: "굵기 \(width), \(away)pt 떨어진 곳")
        }
    }
}
