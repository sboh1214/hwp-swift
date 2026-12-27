import CoreGraphics
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 글꼴의 높이가 줄 상자보다 큰 글의 빈자리와, 글자가 옮겨져도 제자리에 남는 탭의 점선.
final class HwpSelectionTightSpacingTests: XCTestCase {
    private typealias Order = HwpSelectionPaintOrderTests
    private typealias Ink = HwpSelectionDecorationInkTests

    /// 줄 간격 100%의 잇닿은 문단에서는 뒤 문단의 글꼴이 제 상자 위로 넘쳐 앞 문단의 글자를 덮는다. 거기에는 칠한 것이
    /// 없으므로 보이는 글자의 문단을 고른다.
    func testLettersOverATallerParagraphArePicked() throws {
        for (first, second) in [(10, 40), (10, 24), (20, 20), (40, 10)] as [(CGFloat, CGFloat)] {
            for name in ["Menlo", "Helvetica", "Apple SD Gothic Neo"] {
                for added in [
                    [:], [HwpAttributedStringKey.strikethroughStyle: NSNumber(value: 1)],
                ] as [[NSAttributedString.Key: Any]] {
                    func text(_ string: String, size: CGFloat) -> NSAttributedString {
                        NSAttributedString(string: string, attributes: [
                            kCTFontAttributeName as NSAttributedString.Key:
                                CTFontCreateWithName(name as CFString, size, nil),
                            HwpAttributedStringKey.baseFontSize: NSNumber(value: Double(size)),
                        ].merging(added) { $1 })
                    }
                    let geometry = Order.geometry([Order.page([
                        AnyHwpBlock(
                            frame: CGRect(x: 50, y: 100, width: 300, height: first), kind: .text,
                            attributedString: text("HHHH", size: first)
                        ),
                        AnyHwpBlock(
                            frame: CGRect(x: 50, y: 100 + first, width: 300, height: second), kind: .text,
                            attributedString: text("HHHH", size: second)
                        ),
                    ])])
                    for block in 0 ..< 2 {
                        let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: block).first)
                        let run = try XCTUnwrap((CTLineGetGlyphRuns(line.line) as? [CTRun])?.first)
                        for glyph in 0 ..< 4 {
                            // H의 세로획 양 끝
                            let ink = CTRunGetImageBounds(run, nil, CFRange(location: glyph, length: 1))
                            for height in [ink.minY + 0.2, ink.maxY - 0.2] {
                                let point = CGPoint(
                                    x: line.baselineOrigin.x + ink.minX + 0.3, y: line.baselineOrigin.y - height
                                )
                                expect(geometry.position(nearest: point, pageIndex: 0)?.blockIndex).to(
                                    equal(block), description: "\(name) \(first)/\(second) \(added.keys) \(point)"
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    /// 탭의 점선은 글자 위치·첨자를 따라가지 않고 줄의 베이스라인에 그려진다.
    func testTheLeaderOfAShiftedTabIsPicked() throws {
        for offset in [0, 3, -3, 12] as [Double] {
            for (leader, block) in [([HwpAttributedStringKey.tabLeader: NSNumber(value: 1)], 0), ([:], 1)] {
                let front = NSMutableAttributedString(string: "글\t\t\t12", attributes: Ink.attributes())
                front.addAttributes(leader, range: NSRange(location: 1, length: 3))
                if offset != 0 {
                    front.addAttribute(
                        HwpAttributedStringKey.glyphBaselineOffset, value: NSNumber(value: offset),
                        range: NSRange(location: 0, length: front.length)
                    )
                }
                let picked = try Ink.picked(front) { line in
                    let ends = [1, 4].map { CTLineGetOffsetForStringIndex(line.line, $0, nil) }
                    expect(ends[1] - ends[0]).to(beGreaterThan(50))
                    return CGPoint(
                        x: line.baselineOrigin.x + (ends[0] + ends[1]) / 2, y: line.baselineOrigin.y - 1
                    )
                }
                expect(picked).to(equal(block), description: "글자 위치 \(offset), 점선 \(!leader.isEmpty)")
            }
        }
    }

    /// 글자가 없는 자리의 음영은 글자 크기만큼(기준선 아래 0.15배까지)이다 — 줄 안 개체의 표식과, 옮겨진 글자가 떠난 자리.
    /// 글꼴의 아래 높이가 그보다 커도 음영 아래로는 뒤의 글이 비친다 (PR 리뷰).
    func testABareShadeIsPickedOnlyWhereItIsPainted() throws {
        for name in ["Menlo", "Helvetica", "Apple SD Gothic Neo", "Times New Roman"] {
            let attributes: [NSAttributedString.Key: Any] = [
                kCTFontAttributeName as NSAttributedString.Key:
                    CTFontCreateWithName(name as CFString, 40, nil),
                HwpAttributedStringKey.baseFontSize: NSNumber(value: 40),
                HwpAttributedStringKey.shadeColor: CGColor(gray: 0.8, alpha: 1),
            ]
            let shifted = attributes.merging([
                HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: 60),
            ]) { $1 }
            for (label, front) in [
                ("개체", LineBoxFixtures.objectMarker(width: 80, height: 60, attributes: attributes)),
                ("옮긴 글자", NSAttributedString(string: "HHH", attributes: shifted)),
            ] {
                // 음영은 40pt다: 기준선 위 34, 아래 6.
                for (rise, block) in [(-7, 1), (-5, 0), (10, 0), (33, 0), (35, 1)] as [(CGFloat, Int)] {
                    let picked = try Ink.picked(front) { line in
                        CGPoint(x: line.baselineOrigin.x + 30, y: line.baselineOrigin.y - rise)
                    }
                    expect(picked).to(equal(block), description: "\(name) \(label) 위로 \(rise)pt")
                }
            }
        }
    }
}
