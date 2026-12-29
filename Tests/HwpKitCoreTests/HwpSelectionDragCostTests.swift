import CoreGraphics
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 글을 끌어 고르는 동안 점마다 되풀이하지 않는 일 (PR 리뷰).
final class HwpSelectionDragCostTests: XCTestCase {
    private typealias Order = HwpSelectionPaintOrderTests

    /// 옮겨진 글자가 있는지는 글마다 한 번만 본다 — 끌 때마다 긴 문단의 글자 모양을 모두 훑었다.
    func testDraggingDoesNotRescanTheAttributes() {
        for shifts in [false, true] {
            let styled = NSMutableAttributedString(
                attributedString: Order.text(String(repeating: "보통 문단의 긴 글 ", count: 60))
            )
            for location in stride(from: 0, to: styled.length - 1, by: 2) {
                styled.addAttribute(
                    NSAttributedString.Key("시험"), value: location,
                    range: NSRange(location: location, length: 1)
                )
            }
            if shifts {
                styled.addAttribute(
                    HwpAttributedStringKey.glyphBaselineOffset, value: NSNumber(value: 5),
                    range: NSRange(location: styled.length - 3, length: 2)
                )
            }
            let text = CountingText(counting: styled)
            let geometry = Order.geometry([Order.page([AnyHwpBlock(
                frame: CGRect(x: 50, y: 100, width: 300, height: 200), kind: .text,
                attributedString: styled
            )])])
            // 블록은 글을 베끼므로 단위에 바로 넣는다.
            geometry.unitCache[0] = geometry.units(forPage: 0).map {
                HwpTextUnit(
                    blockIndex: $0.blockIndex, unitIndex: $0.unitIndex, attributedString: text,
                    rect: $0.rect
                )
            }
            let first = geometry.position(nearest: CGPoint(x: 80, y: 108), pageIndex: 0)
            expect(first).notTo(beNil())
            let readCount = text.readCount
            expect(readCount) > 0
            for step in 1 ... 20 {
                _ = geometry.position(
                    nearest: CGPoint(x: 80 + CGFloat(step), y: 108 + CGFloat(step)), pageIndex: 0
                )
            }
            expect(text.readCount).to(equal(readCount), description: "옮겨진 글자 \(shifts)")
        }
    }

    /// 속성을 읽은 횟수를 세는 글
    private final class CountingText: NSAttributedString, @unchecked Sendable {
        private var base = NSAttributedString()
        private(set) var readCount = 0

        convenience init(counting base: NSAttributedString) {
            self.init()
            self.base = base
        }

        override var string: String {
            base.string
        }

        override func attributes(
            at location: Int, effectiveRange range: NSRangePointer?
        ) -> [NSAttributedString.Key: Any] {
            readCount += 1
            return base.attributes(at: location, effectiveRange: range)
        }

        override func copy(with _: NSZone? = nil) -> Any {
            self
        }
    }
}
