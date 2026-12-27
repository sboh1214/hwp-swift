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

    /// 뒤 문단의 글자가 위로 옮겨졌거나 그림자가 위로 졌어도, 그 글꼴의 빈 윗부분은 앞 문단의 글자를 덮지 않는다 (PR 리뷰).
    func testLettersUnderALiftedParagraphArePicked() throws {
        func lifted(by lift: Double) -> [(String, CGFloat, [NSAttributedString.Key: Any])] {
            [
                ("첨자", 0.64, [HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: 4.4)]),
                ("글자 위치", 1, [HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: lift)]),
                ("그림자", 1, [
                    HwpAttributedStringKey.shadowColor: CGColor(gray: 0.6, alpha: 1),
                    HwpAttributedStringKey.shadowOffsetX: NSNumber(value: 0),
                    HwpAttributedStringKey.shadowOffsetY: NSNumber(value: -lift),
                ]),
            ]
        }
        for name in ["Menlo", "Helvetica", "Apple SD Gothic Neo"] {
            for lift in [1, 2, 3] as [Double] {
                for (label, scale, added) in lifted(by: lift) {
                    func text(
                        _ string: String, scale: CGFloat = 1, _ added: [NSAttributedString.Key: Any] = [:]
                    ) -> NSAttributedString {
                        NSAttributedString(string: string, attributes: [
                            kCTFontAttributeName as NSAttributedString.Key:
                                CTFontCreateWithName(name as CFString, 10 * scale, nil),
                            HwpAttributedStringKey.baseFontSize: NSNumber(value: 10),
                        ].merging(added) { $1 })
                    }
                    let texts = [text("pqgy"), text("xnxnxn", scale: scale, added)]
                    let geometry = Order.geometry([Order.page(texts.enumerated().map { index, text in
                        AnyHwpBlock(
                            frame: CGRect(x: 50, y: 100 + CGFloat(index) * 10, width: 300, height: 10),
                            kind: .text, attributedString: text
                        )
                    })])
                    let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
                    let run = try XCTUnwrap((CTLineGetGlyphRuns(line.line) as? [CTRun])?.first)
                    let below = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 1).first)
                    let shift = (added[HwpAttributedStringKey.glyphBaselineOffset] as? NSNumber)?.doubleValue
                    // 뒤 문단의 획(그림자 포함)이 시작하는 자리 — 그 위는 앞 문단만 칠한다.
                    let top = below.baselineOrigin.y - CTLineGetImageBounds(below.line, nil).maxY
                        - (shift ?? lift)
                    for glyph in 0 ..< 4 {
                        // 기준선 아래로 내려간 획
                        let ink = CTRunGetImageBounds(run, nil, CFRange(location: glyph, length: 1))
                        let bottom = min(line.baselineOrigin.y - ink.minY, 110, top) - 0.2
                        guard bottom > line.baselineOrigin.y - ink.maxY else { continue }
                        let point = CGPoint(x: line.baselineOrigin.x + ink.midX, y: bottom)
                        expect(geometry.position(nearest: point, pageIndex: 0)?.blockIndex)
                            .to(equal(0), description: "\(name) \(label) \(lift) \(point)")
                    }
                }
            }
        }
    }

    /// 줄 상자 밖으로 다 옮겨진 글자(글자 위치)나 그림자는 획의 자리만 차지한다 — 획의 위아래로 비치는 앞 문단의 글자를 고른다
    /// (PR 리뷰).
    func testTextMovedOutOfItsBoxDoesNotCoverTheLinesAround() throws {
        for (name, lift) in [
            ("Helvetica", 20), ("Menlo", 20), ("Helvetica", -20), ("Menlo", -20),
        ] as [(String, Double)] {
            for (label, added) in [
                ("글자 위치", [HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: lift)]),
                ("그림자", [
                    HwpAttributedStringKey.shadowColor: CGColor(gray: 0.6, alpha: 1),
                    HwpAttributedStringKey.shadowOffsetX: NSNumber(value: 0),
                    HwpAttributedStringKey.shadowOffsetY: NSNumber(value: -lift),
                ]),
            ] as [(String, [NSAttributedString.Key: Any])] {
                func text(_ string: String, _ added: [NSAttributedString.Key: Any]) -> NSAttributedString {
                    NSAttributedString(string: string, attributes: [
                        kCTFontAttributeName as NSAttributedString.Key:
                            CTFontCreateWithName(name as CFString, 20, nil),
                        HwpAttributedStringKey.baseFontSize: NSNumber(value: 20),
                    ].merging(added) { $1 })
                }
                // 옮긴 글자가 놓이는 줄 — 위로 옮기면 앞 줄, 아래로 옮기면 뒤 줄이다. 'x'의 아래로는 'p'의 다리가, 위로는 'H'의
                // 끝이 비친다.
                let geometry = Order.geometry([Order.page([
                    AnyHwpBlock(
                        frame: CGRect(x: 50, y: lift > 0 ? 100 : 140, width: 300, height: 20), kind: .text,
                        attributedString: text(lift > 0 ? "pppp" : "HHHH", [:])
                    ),
                    AnyHwpBlock(
                        frame: CGRect(x: 50, y: 120, width: 300, height: 20), kind: .text,
                        attributedString: text("xxxxxx", added)
                    ),
                ])])
                let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
                let run = try XCTUnwrap((CTLineGetGlyphRuns(line.line) as? [CTRun])?.first)
                let moved = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 1).first)
                let bounds = CTLineGetImageBounds(moved.line, nil)
                for glyph in 0 ..< 4 {
                    let ink = CTRunGetImageBounds(run, nil, CFRange(location: glyph, length: 1))
                    let point = CGPoint(
                        x: line.baselineOrigin.x + ink.minX + 0.5,
                        // 그 글자의 줄 상자 안이다.
                        y: lift > 0
                            ? min(line.baselineOrigin.y - ink.minY, line.boxTop + line.boxHeight) - 0.5
                            : max(line.baselineOrigin.y - ink.maxY, line.boxTop) + 0.5
                    )
                    // 옮긴 획에서 1pt 넘게 떨어진 자리다.
                    let rise = moved.baselineOrigin.y - lift - point.y
                    expect(rise < bounds.minY - 1 || rise > bounds.maxY + 1)
                        .to(beTrue(), description: "\(name) \(label) \(rise)")
                    expect(geometry.position(nearest: point, pageIndex: 0)?.blockIndex)
                        .to(equal(0), description: "\(name) \(label) \(lift) \(point)")
                }
            }
        }
    }

    /// 그림자의 사본도 그림자가 없는 자리(줄 안 개체, 그림자 없는 글)를 건너 이어지지 않는다 — 거기에는 뒤의 글이 비친다.
    func testShadowsAreNotJoinedOverUnshadowedParts() throws {
        for offset in [0, 6] as [Double] {
            let shadowed = Ink.attributes([
                HwpAttributedStringKey.shadowColor: CGColor(gray: 0.6, alpha: 1),
                HwpAttributedStringKey.shadowOffsetX: NSNumber(value: offset),
                HwpAttributedStringKey.shadowOffsetY: NSNumber(value: 40),
            ])
            for (label, middle) in [
                ("개체", LineBoxFixtures.objectMarker(width: 8, height: 5, attributes: shadowed)),
                ("그림자 없는 개체", LineBoxFixtures.objectMarker(width: 8, height: 5, attributes: Ink.attributes())),
                ("그림자 없는 글", NSAttributedString(string: "H", attributes: Ink.attributes())),
            ] {
                let front = NSMutableAttributedString(string: "HH", attributes: shadowed)
                front.append(middle)
                front.append(NSAttributedString(string: "HH", attributes: shadowed))
                for (index, block) in [(1, 0), (2, 1), (3, 0)] {
                    let picked = try Ink.picked(front) { line in
                        let ends = [index, index + 1].map { CTLineGetOffsetForStringIndex(line.line, $0, nil) }
                        return CGPoint(
                            x: line.baselineOrigin.x + (ends[0] + ends[1]) / 2 + offset,
                            y: line.baselineOrigin.y + 40 - 3
                        )
                    }
                    expect(picked).to(equal(block), description: "\(label) \(index)번째, 옮김 \(offset)")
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
