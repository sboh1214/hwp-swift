import CoreGraphics
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 겹친 글에서 고를 때 앞의 줄이 칠한 자리로 치는 곳 (`HwpSelectionGeometry.LineInk`) — 줄의 빈자리에는 뒤의 글이 비쳐
/// 보인다. 고르는 차례는 `HwpSelectionPaintOrderTests`다.
final class HwpSelectionInkTests: XCTestCase {
    private typealias Order = HwpSelectionPaintOrderTests

    private static let background = Order.text(String(repeating: "옆으로 긴 줄 ", count: 5))

    /// 뒤의 긴 글 위에 `front`를 놓은 쪽 — 앞의 글이 0번이다.
    private static func geometry(
        front: NSAttributedString, above: [AnyHwpBlock] = [], below: [AnyHwpBlock] = [],
        frame: CGRect = Order.frame
    ) -> HwpSelectionGeometry {
        Order.geometry([Order.page([
            AnyHwpBlock(frame: frame, kind: .text, attributedString: front, paintPlane: .front),
            AnyHwpBlock(
                frame: Order.frame, kind: .text, attributedString: background, paintPlane: .behind
            ),
        ] + above + below)])
    }

    /// 앞의 글에서 `index`번째 글자가 시작하는 x
    private static func offset(_ index: Int, in geometry: HwpSelectionGeometry) -> CGFloat {
        guard let line = geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first else { return 0 }
        return line.baselineOrigin.x + CTLineGetOffsetForStringIndex(line.line, index, nil)
    }

    private static func picked(_ x: CGFloat, y: CGFloat = 106, in geometry: HwpSelectionGeometry) -> Int? {
        geometry.position(nearest: CGPoint(x: x, y: y), pageIndex: 0)?.blockIndex
    }

    /// 채움 없는 탭은 좁아도 빈자리다 (PR 리뷰) — 같은 폭의 낱말 사이 빈칸은 그 줄의 것이다.
    func testTheTextBehindANarrowTabIsPicked() {
        for (gap, isBlank) in [("\t", true), (" ", false)] {
            let geometry = Self.geometry(front: Order.text("WW" + gap + "뒤"))
            let start = Self.offset(2, in: geometry)
            let end = Self.offset(3, in: geometry)
            expect(end - start).to(beGreaterThan(2), description: gap)
            expect(end - start).to(beLessThan(10), description: gap)
            expect(Self.picked((start + end) / 2, in: geometry))
                .to(equal(isBlank ? 1 : 0), description: gap)
            expect(Self.picked(start - 2, in: geometry)) == 0
            expect(Self.picked(end + 2, in: geometry)) == 0
        }
    }

    /// 줄 안 개체의 자리는 표식이 아니라 개체가 칠한다 (PR 리뷰) — 아무것도 안 그리는 개체 뒤로 비치는 글은 보이는 글이고,
    /// 그림이 덮었으면 그림이 놓인 줄의 글이다. 개체 아래의 그림은 앞의 글도 뒤의 글도 아니면 가리기만 한다.
    func testTheTextBehindAnInlineObjectIsPickedUnlessTheObjectCoversIt() {
        for width in [80, 8] as [CGFloat] {
            let front = NSMutableAttributedString(attributedString: Order.text("앞\u{FFFC}글"))
            var attributes = front.attributes(at: 1, effectiveRange: nil)
            HwpInlineObjectReservation.attachMarkerDelegate(
                size: CGSize(width: width, height: 10), to: &attributes
            )
            front.setAttributes(attributes, range: NSRange(location: 1, length: 1))
            let bare = Self.geometry(front: front)
            let start = Self.offset(1, in: bare)
            expect(Self.offset(2, in: bare) - start).to(beCloseTo(width, within: 0.1))
            let middle = start + width / 2
            func image(_ plane: HwpBlockPaintPlane, zOrder: Int32 = 0) -> AnyHwpBlock {
                AnyHwpBlock(
                    frame: CGRect(x: start, y: 98, width: width, height: 20), kind: .image,
                    payload: .image(HwpImageBlockInfo(binItemId: 1)), paintPlane: plane,
                    zOrder: zOrder
                )
            }
            // 투명한 도형은 덮지 않는다.
            expect(Self.picked(middle, in: bare)).to(equal(1), description: "\(width)")
            for (above, block) in [
                ([image(.front, zOrder: 1)], 0), ([image(.normal)], 0), ([image(.behind, zOrder: -1)], 1),
            ] {
                let geometry = Self.geometry(front: front, above: above)
                expect(Self.picked(middle, in: geometry))
                    .to(equal(block), description: "\(width) \(above[0].paintPlane)")
                expect(Self.picked(start - 2, in: geometry)) == 0
                expect(Self.picked(start + width + 2, in: geometry)) == 0
            }
        }
    }

    /// 글자 위치로 옮겨진 기울인 글자는 진행 폭 밖으로 삐친 획까지 그 글자다 (PR 리뷰).
    func testTheOverhangOfAShiftedGlyphIsPicked() throws {
        let font = CTFontCreateWithName("Times-Italic" as CFString, 40, nil)
        let shifted = NSMutableAttributedString(attributedString: Order.text("ff"))
        let range = NSRange(location: 0, length: 2)
        shifted.addAttributes([
            kCTFontAttributeName as NSAttributedString.Key: font,
            HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: -4),
        ], range: range)
        let geometry = Self.geometry(
            front: shifted, frame: CGRect(x: 50, y: 90, width: 300, height: 40)
        )
        let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
        let run = try XCTUnwrap((CTLineGetGlyphRuns(line.line) as? [CTRun])?.first)
        let ink = CTRunGetImageBounds(run, nil, CFRange(location: 0, length: 0))
        let advanceEnd = Self.offset(2, in: geometry)
        let overhang = line.baselineOrigin.x + ink.maxX - advanceEnd
        expect(overhang) > 3
        expect(Self.picked(advanceEnd + overhang / 2, in: geometry)) == 0
        expect(Self.picked(advanceEnd + overhang + 3, in: geometry)) == 1
    }

    /// 줄 안에서 한 글자만 옮겨지면 그 글자가 떠난 자리는 빈자리고, 옆 글자들은 제자리의 것이다.
    func testThePlaceAShiftedGlyphLeftIsBlank() {
        let text = NSMutableAttributedString(attributedString: Order.text("WWWWW"))
        text.addAttribute(
            HwpAttributedStringKey.glyphBaselineOffset, value: NSNumber(value: -26),
            range: NSRange(location: 2, length: 1)
        )
        let geometry = Self.geometry(
            front: text, frame: CGRect(x: 50, y: 100, width: 300, height: 60)
        )
        for index in 0 ..< 5 {
            let x = (Self.offset(index, in: geometry) + Self.offset(index + 1, in: geometry)) / 2
            expect(Self.picked(x, in: geometry)).to(equal(index == 2 ? 1 : 0), description: "\(index)")
            expect(geometry.shiftedLineIndex(
                at: CGPoint(x: x, y: 132), unitOrdinal: 0, pageIndex: 0
            )).to(index == 2 ? equal(0) : beNil(), description: "\(index)")
        }
    }
}
