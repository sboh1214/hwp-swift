import CoreGraphics
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 고를 후보는 실제로 칠해진 자리로 추린다 (PR 리뷰) — 글꼴의 높이로 어림하면 그보다 멀리 그려진 것이 후보에서 빠져, 보이는
/// 글을 눌러도 뒤의 글이 골라진다.
final class HwpSelectionReachTests: XCTestCase {
    private typealias Ink = HwpSelectionDecorationInkTests
    private typealias Order = HwpSelectionPaintOrderTests

    /// 그림자의 사본은 글자 크기의 몇 배까지 떨어질 수 있다.
    func testAFarShadowIsPicked() throws {
        for (offset, block) in [(nil, 1), (35, 0), (80, 0)] as [(CGFloat?, Int)] {
            var added: [NSAttributedString.Key: Any] = [:]
            if let offset {
                added = [
                    HwpAttributedStringKey.shadowColor: CGColor(gray: 0.6, alpha: 1),
                    HwpAttributedStringKey.shadowOffsetX: NSNumber(value: Double(offset)),
                    HwpAttributedStringKey.shadowOffsetY: NSNumber(value: Double(offset)),
                ]
            }
            let front = NSAttributedString(string: "W", attributes: Ink.attributes(added))
            let picked = try Ink.picked(front, width: 14) { line in
                CGPoint(
                    x: line.baselineOrigin.x + 5 + (offset ?? 35),
                    y: line.baselineOrigin.y - 4 + (offset ?? 35)
                )
            }
            expect(picked).to(equal(block), description: "그림자 \(String(describing: offset))")
        }
    }

    /// 덧그린 것을 누르면 그것이 딸린 줄에서 고른다 (PR 리뷰) — 다음 줄의 빈자리로 내려온 그림자·밑줄이다. 그 자리의 다음 줄
    /// 끝이 아니다. 다음 줄이 글자를 그린 자리는 그 줄이고, 아무것도 안 칠한 자리는 높이로 고른 줄이다.
    func testAdornmentsArePickedOnTheirOwnLine() throws {
        let first = String(repeating: "W", count: 20)
        for behind in [false, true] {
            for (name, added) in [
                ("그림자", [
                    HwpAttributedStringKey.shadowColor: CGColor(gray: 0.6, alpha: 1),
                    HwpAttributedStringKey.shadowOffsetX: NSNumber(value: 0),
                    HwpAttributedStringKey.shadowOffsetY: NSNumber(value: 12),
                ]),
                ("", [:]),
            ] as [(String, [NSAttributedString.Key: Any])] {
                let text = NSMutableAttributedString(string: first, attributes: Ink.attributes(added))
                text.append(NSAttributedString(string: "\nWW", attributes: Ink.attributes()))
                let blocks = [AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 300, height: 60), kind: .text,
                    attributedString: text, paintPlane: .front
                )] + (behind ? [AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 300, height: 60), kind: .text,
                    attributedString: NSAttributedString(string: "W", attributes: Ink.attributes()),
                    paintPlane: .behind
                )] : [])
                let geometry = Order.geometry([Order.page(blocks)])
                let lines = geometry.drawnLines(pageIndex: 0, unitOrdinal: 0)
                expect(lines.count) == 2
                let y = lines[0].baselineOrigin.y - 4 + 12
                expect(y).to(beGreaterThan(lines[1].selectionRect.minY))
                expect(y).to(beLessThan(lines[1].selectionRect.maxY))
                for (x, line) in [
                    (lines[1].selectionRect.maxX + 60, name.isEmpty ? 1 : 0),
                    (lines[1].selectionRect.minX + 3, 1),
                ] {
                    let picked = try XCTUnwrap(
                        geometry.position(nearest: CGPoint(x: x, y: y), pageIndex: 0)
                    )
                    let label = "\(name) 뒤의 글 \(behind) \(x)"
                    expect(picked.blockIndex).to(equal(0), description: label)
                    expect(picked.characterOffset <= first.count ? 0 : 1)
                        .to(equal(line), description: label)
                }
            }
        }
    }

    /// 결합 부호나 오른쪽에서 왼쪽으로 가는 글의 자간이 글자의 폭보다 좁으면 진행 폭이 음수다 — 음영과 밑줄은 거꾸로 간
    /// 자리에 그려진다. 글자는 위로 옮겨 띄우므로, 떠난 자리에서 밑줄은 그은 선만 칠한 자리다.
    func testDecorationsOfANegativeAdvanceArePicked() throws {
        for (key, block) in [
            (HwpAttributedStringKey.shadeColor, 0), (HwpAttributedStringKey.underlineStyle, 0),
            (HwpAttributedStringKey.strikethroughStyle, 0), (nil, 1),
        ] as [(NSAttributedString.Key?, Int)] {
            var added: [NSAttributedString.Key: Any] = [
                kCTKernAttributeName as NSAttributedString.Key: NSNumber(value: -40),
                HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: 60),
            ]
            if let key {
                added[key] = CGColor(gray: 0.8, alpha: 1)
            }
            let front = NSAttributedString(
                string: "e\u{0301}\u{0301}x", attributes: Ink.attributes(added)
            )
            let picked = try Ink.picked(front, width: 100, leading: 100) { line in
                let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
                let width = runs.map {
                    CGFloat(CTRunGetTypographicBounds($0, CFRange(), nil, nil, nil))
                }.min() ?? 0
                expect(width).to(beLessThan(-20))
                let underline = runs.lazy.compactMap { run in
                    HwpRunDecorationLines.underline(
                        .underlineBelow, of: HwpRunDecorationLines.attributes(of: run),
                        reference: HwpDrawnTextLayout.underlineReference(
                            of: line.line, endsParagraph: line.endsParagraph
                        )
                    )?.extent(width: -width)
                }.first
                let above = underline.map { ($0.lowerBound + $0.upperBound) / 2 } ?? 4
                return CGPoint(
                    x: line.baselineOrigin.x + width / 2, y: line.baselineOrigin.y - above
                )
            }
            expect(picked).to(equal(block), description: "\(String(describing: key))")
        }
    }

    /// 쌓인 결합 부호는 글꼴의 높이 위로 솟는다 — 그 글자만 그렇고 옆 글자의 위는 빈자리다.
    func testStackedMarksArePicked() throws {
        let stacked = "e" + String(repeating: "\u{0301}", count: 14)
        let front = NSAttributedString(string: stacked + "   n", attributes: Ink.attributes())
        for (isStacked, part, block) in [
            (true, 0.5, 0), (true, 0.97, 0), (false, 0.5, 1),
        ] as [(Bool, CGFloat, Int)] {
            let picked = try Ink.picked(front) { line in
                let ink = CTLineGetImageBounds(line.line, nil)
                let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
                let font = CTFontGetAscent(HwpRunDecorationLines.runFont(Ink.attributes())!)
                expect(ink.maxY).to(beGreaterThan(font * 3))
                expect(runs.isEmpty) == false
                return CGPoint(
                    x: line.baselineOrigin.x + (isStacked ? 3 : ink.maxX - 2),
                    y: line.baselineOrigin.y - ink.maxY * part
                )
            }
            expect(picked).to(equal(block), description: "부호 \(isStacked), 높이의 \(part)")
        }
    }

    /// 칠한 자리는 모두 후보에 든다 — 덧그리는 것이 늘어도 후보를 따로 셈하지 않으므로 빠지지 않는다.
    func testEverythingPaintedIsWithinReach() throws {
        let gray = CGColor(gray: 0.5, alpha: 1)
        let far = [HwpAttributedStringKey.shadowOffsetX, HwpAttributedStringKey.shadowOffsetY]
        var cases: [(String, [NSAttributedString.Key: Any])] = [
            ("없음", [:]),
            ("그림자", [far[0]: NSNumber(value: -90), far[1]: NSNumber(value: 70)]
                .merging([HwpAttributedStringKey.shadowColor: gray]) { $1 }),
            ("양각", [HwpAttributedStringKey.reliefStyle: NSNumber(value: 1)]),
            ("강조점", [HwpAttributedStringKey.emphasisMark: NSNumber(value: 1)]),
            ("글자 위치", [HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: 40)]),
        ]
        for key in [
            HwpAttributedStringKey.shadeColor, HwpAttributedStringKey.underlineStyle,
            HwpAttributedStringKey.underlineAboveStyle, HwpAttributedStringKey.strikethroughStyle,
            HwpAttributedStringKey.trackInsertUnderline,
        ] {
            cases.append((key.rawValue, [key: gray]))
        }
        let stacked = "e" + String(repeating: "\u{0301}", count: 14)
        for (label, added) in cases {
            for kern in [0, -40] {
                let text = NSAttributedString(
                    string: "글 \(stacked) x" + String(repeating: " ", count: 60),
                    attributes: Ink.attributes(added.merging([
                        kCTKernAttributeName as NSAttributedString.Key: NSNumber(value: kern),
                    ]) { $1 })
                )
                let geometry = Order.geometry([Order.page([AnyHwpBlock(
                    frame: CGRect(x: 100, y: 200, width: 40, height: 16), kind: .text,
                    attributedString: text
                )])])
                _ = geometry.position(nearest: CGPoint(x: 101, y: 201), pageIndex: 0)
                // 상자 하나만 닿으면 쪽을 재지 않고 고를 수 있어 직접 묻는다.
                let page = try XCTUnwrap(geometry.paintedPages.last)
                let rects = page.inks(ofUnit: 0).flatMap(\.rects)
                expect(rects.isEmpty) == false
                let reach = page.reaches[0].insetBy(dx: -0.01, dy: -0.01)
                expect(rects.filter { !reach.contains($0) })
                    .to(beEmpty(), description: "\(label), 자간 \(kern)")
            }
        }
    }
}
