import CoreGraphics
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 상자를 허용치(6%)까지 넘는 한 줄의 끝 글자가 진행 폭 밖으로 내민 획도 그 글이다 (PR 리뷰) — 넘친 폭과 획의 여유 가운데
/// 큰 것만 주면 후보에서 빠져 뒤의 글이 골라진다.
final class HwpSelectionOverflowInkTests: XCTestCase {
    private typealias Order = HwpSelectionPaintOrderTests

    func testTheOverhangOfASlightlyOverflowingLineIsPicked() throws {
        let frame = CGRect(x: 50, y: 100, width: 300, height: 20)
        let limit = frame.width * HwpRenderTuning.Text.slightOverflowWidthRatio
        for size in [10, 12, 14] as [CGFloat] {
            let key = kCTFontAttributeName as NSAttributedString.Key
            let font = CTFontCreateWithName("Times-Italic" as CFString, size, nil)
            let front = NSMutableAttributedString(string: "nf", attributes: [key: font])
            // 앞 글자의 자간으로 진행 폭을 허용치 바로 아래에 맞춘다.
            let natural = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(front), nil, nil, nil)
            front.addAttribute(
                kCTKernAttributeName as NSAttributedString.Key, value: limit - 0.1 - natural,
                range: NSRange(location: 0, length: 1)
            )
            let geometry = Order.geometry([Order.page([
                AnyHwpBlock(
                    frame: frame, kind: .text, attributedString: front, paintPlane: .front
                ),
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 500, height: 20), kind: .text,
                    attributedString: Order.text(String(repeating: "뒤로 긴 줄 ", count: 12)),
                    paintPlane: .behind
                ),
            ])])
            let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
            let ink = CTLineGetBoundsWithOptions(line.line, .useGlyphPathBounds)
            expect(ink.maxX).to(beGreaterThan(limit + 0.5), description: "\(size)pt")
            // 획의 오른쪽 위 끝
            let point = CGPoint(
                x: line.baselineOrigin.x + ink.maxX - 0.2, y: line.baselineOrigin.y - ink.maxY + 1
            )
            expect(geometry.position(nearest: point, pageIndex: 0)?.blockIndex)
                .to(equal(0), description: "\(size)pt")
        }
    }
}
