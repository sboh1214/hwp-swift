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

    /// 상자보다 넓은 글자 하나는 나눌 수 없어 줄 시작부터 그대로 밖으로 나간다 (PR 리뷰) — 장평으로 늘인 큰 글자는 글꼴의
    /// 줄 높이보다도 멀리 나간다.
    func testAGlyphWiderThanItsBoxIsPicked() throws {
        let key = kCTFontAttributeName as NSAttributedString.Key
        for scale in [1, 2, 3] as [CGFloat] {
            var matrix = CGAffineTransform(scaleX: scale, y: 1)
            let font = CTFontCreateWithName("Helvetica" as CFString, 60, &matrix)
            let geometry = Order.geometry([Order.page([
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 12, height: 70), kind: .text,
                    attributedString: NSAttributedString(string: "W", attributes: [key: font]),
                    paintPlane: .front
                ),
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 500, height: 70), kind: .text,
                    attributedString: NSAttributedString(string: "HHHHHHHHHH", attributes: [
                        key: CTFontCreateWithName("Helvetica" as CFString, 60, nil),
                    ]),
                    paintPlane: .behind
                ),
            ])])
            let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
            let ink = CTLineGetBoundsWithOptions(line.line, .useGlyphPathBounds)
            expect(ink.width).to(beGreaterThan(50 * scale), description: "\(scale)배")
            for part in [0.1, 0.5, 0.9, 0.99] as [CGFloat] {
                let point = CGPoint(
                    x: line.baselineOrigin.x + ink.minX + ink.width * part,
                    y: line.baselineOrigin.y - ink.midY
                )
                expect(geometry.position(nearest: point, pageIndex: 0)?.blockIndex)
                    .to(equal(0), description: "\(scale)배, 폭의 \(part)")
            }
            // 글자의 오른쪽 밖은 뒤의 글이다.
            let outside = CGPoint(
                x: line.baselineOrigin.x + CTLineGetTypographicBounds(line.line, nil, nil, nil) + 8,
                y: line.baselineOrigin.y - ink.midY
            )
            expect(geometry.position(nearest: outside, pageIndex: 0)?.blockIndex)
                .to(equal(1), description: "\(scale)배")
        }
    }

    /// 겹치지 않은 보통 글을 고를 때는 글자마다 획을 재지 않는다 (PR 리뷰) — 옮겨진 글자가 있는 여러 줄에서만 필요하다.
    func testOrdinaryTextIsPickedWithoutMeasuringItsInk() {
        let long = String(repeating: "보통 문단의 긴 글 ", count: 60)
        func geometry(_ text: NSAttributedString) -> HwpSelectionGeometry {
            Order.geometry([Order.page([AnyHwpBlock(
                frame: CGRect(x: 50, y: 100, width: 300, height: 200), kind: .text,
                attributedString: text
            )])])
        }
        let shifted = NSMutableAttributedString(attributedString: Order.text(long))
        shifted.addAttribute(
            HwpAttributedStringKey.glyphBaselineOffset, value: NSNumber(value: 5),
            range: NSRange(location: 3, length: 2)
        )
        for (text, measures) in [
            (Order.text(long), false), (Order.text("한 줄"), false), (shifted, true),
        ] {
            let geometry = geometry(text)
            _ = geometry.position(nearest: CGPoint(x: 80, y: 108), pageIndex: 0)
            expect(geometry.paintedPages.last?.lineInks.isEmpty)
                .to(equal(!measures), description: "\(text.length)자")
        }
    }

    /// 줄은 상자의 바닥보다 얼마든지 아래에 놓인다 (PR 리뷰) — 칸 문단의 높이는 저장된 값인데 대체 글꼴의 줄이나 줄 안
    /// 개체가 그보다 크다. 거기 보이는 글을 고른다.
    func testLinesFarBelowTheirBoxArePicked() throws {
        let attributes = Order.text("글").attributes(at: 0, effectiveRange: nil)
        let picture = NSMutableAttributedString(string: "앞 ", attributes: attributes)
        picture.append(LineBoxFixtures.objectMarker(height: 90, attributes: attributes))
        picture.append(NSAttributedString(string: " HHHH", attributes: attributes))
        for (label, text) in [
            ("줄 안 개체", picture),
            ("여러 줄", Order.text(Array(repeating: "HHHHHHHH", count: 8).joined(separator: "\n"))),
        ] {
            let geometry = Order.geometry([Order.page([
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 300, height: 12), kind: .text,
                    attributedString: text, paintPlane: .front
                ),
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 300, height: 200), kind: .text,
                    attributedString: Order.text("뒤"), paintPlane: .behind
                ),
            ])])
            let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).last)
            expect(line.baselineOrigin.y).to(beGreaterThan(150), description: label)
            let point = CGPoint(
                x: line.baselineOrigin.x + CTLineGetTypographicBounds(line.line, nil, nil, nil) - 4,
                y: line.baselineOrigin.y - 4
            )
            expect(geometry.position(nearest: point, pageIndex: 0)?.blockIndex)
                .to(equal(0), description: label)
        }
    }

    /// 줄 안 개체의 자리에 칠한 음영도 앞의 글이다 (PR 리뷰) — 렌더러는 표식의 폭을 다른 글자처럼 칠한다. 음영은 글자
    /// 크기만큼이라 개체가 더 높으면 그 위로는 뒤의 글이 비친다.
    func testTheShadeUnderAnInlineObjectIsPicked() throws {
        let attributes = Order.text("앞").attributes(at: 0, effectiveRange: nil)
        for isShaded in [true, false] {
            var marker = attributes
            if isShaded {
                marker[HwpAttributedStringKey.shadeColor] = CGColor(gray: 0.8, alpha: 1)
            }
            let front = NSMutableAttributedString(string: "앞", attributes: attributes)
            front.append(LineBoxFixtures.objectMarker(width: 80, height: 60, attributes: marker))
            front.append(NSAttributedString(string: "글", attributes: attributes))
            let geometry = Order.geometry([Order.page([
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 300, height: 70), kind: .text,
                    attributedString: front, paintPlane: .front
                ),
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 300, height: 70), kind: .text,
                    attributedString: Order.text(String(repeating: "H", count: 150)), paintPlane: .behind
                ),
            ])])
            let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
            let start = line.baselineOrigin.x + CTLineGetOffsetForStringIndex(line.line, 1, nil)
            for part in [0.05, 0.5, 0.95] as [CGFloat] {
                for (rise, isPainted) in [(4, isShaded), (9, isShaded), (30, false)]
                    as [(CGFloat, Bool)]
                {
                    let point = CGPoint(x: start + 80 * part, y: line.baselineOrigin.y - rise)
                    expect(geometry.position(nearest: point, pageIndex: 0)?.blockIndex).to(
                        equal(isPainted ? 0 : 1),
                        description: "음영 \(isShaded), 폭의 \(part), 위로 \(rise)pt"
                    )
                }
            }
        }
    }
}
