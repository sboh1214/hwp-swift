import CoreGraphics
@testable import CoreHwp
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

    /// 옆으로 밀린 그림자를 누르면 그것을 드리운 글자를 고른다 (PR 리뷰) — 눌린 자리의 글자나 줄 끝이 아니다. 그림자가 글자에
    /// 겹친 자리는 위에 그려진 그 글자다.
    func testAShiftedShadowPicksTheGlyphThatCastsIt() throws {
        func shadow(_ dx: Double, _ dy: Double) -> [NSAttributedString.Key: Any] {
            Ink.attributes([
                HwpAttributedStringKey.shadowColor: CGColor(gray: 0.6, alpha: 1),
                HwpAttributedStringKey.shadowOffsetX: NSNumber(value: dx),
                HwpAttributedStringKey.shadowOffsetY: NSNumber(value: dy),
            ])
        }
        for (dx, dy) in [(30, 14), (-20, 14), (30, -14), (60, 0)] as [(CGFloat, CGFloat)] {
            for (lead, tail) in [("", ""), ("앞줄\n", "\n ")] {
                let text = NSMutableAttributedString(string: lead, attributes: Ink.attributes())
                // 잇닿은 두 그림자의 거리가 달라도 저마다 제 글자다.
                text.append(NSAttributedString(string: "WWWWW", attributes: shadow(dx, dy)))
                text.append(NSAttributedString(string: "WWWWW", attributes: shadow(dx + 40, dy)))
                text.append(NSAttributedString(string: tail, attributes: Ink.attributes()))
                let geometry = Order.geometry([Order.page([AnyHwpBlock(
                    frame: CGRect(x: 100, y: 100, width: 300, height: 60), kind: .text,
                    attributedString: text
                )])])
                let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0)
                    .first { $0.stringRange.location == (lead as NSString).length })
                func start(_ index: Int) -> CGFloat {
                    line.baselineOrigin.x
                        + CTLineGetOffsetForStringIndex(line.line, line.stringRange.location + index, nil)
                }
                let end = start(10)
                for index in 0 ..< 10 {
                    let width = start(index + 1) - start(index)
                    let x = start(index) + width / 4 + (index < 5 ? dx : dx + 40)
                    // 글자들 위에 떨어진 그림자는 글자에 가려진다.
                    let isHidden = dy == 0 && x < end
                    let picked = geometry.position(
                        nearest: CGPoint(x: x, y: line.baselineOrigin.y - 4 + dy), pageIndex: 0
                    )?.characterOffset
                    let expected = isHidden
                        ? Int((x - start(0)) / width + 0.5) : index
                    expect(picked).to(
                        equal(line.stringRange.location + expected),
                        description: "(\(dx), \(dy)) 앞줄 \(!lead.isEmpty) \(index)번째"
                    )
                }
            }
        }
    }

    /// 음영은 그림자보다 아래에 칠해진다 — 음영을 씌운 빈칸 위의 그림자도 제 글자를 고른다.
    func testAShadowOverAShadePicksTheGlyphThatCastsIt() throws {
        for (dx, offset) in [(30, 0), (0, 5)] as [(CGFloat, Int)] {
            let text = NSMutableAttributedString(string: "W", attributes: Ink.attributes([
                HwpAttributedStringKey.shadowColor: CGColor(gray: 0.6, alpha: 1),
                HwpAttributedStringKey.shadowOffsetX: NSNumber(value: Double(dx)),
                HwpAttributedStringKey.shadowOffsetY: NSNumber(value: 1),
            ]))
            text.append(NSAttributedString(
                string: String(repeating: " ", count: 20) + "W", attributes: Ink.attributes([
                    HwpAttributedStringKey.shadeColor: CGColor(gray: 0.9, alpha: 1),
                ])
            ))
            let geometry = Order.geometry([Order.page([AnyHwpBlock(
                frame: CGRect(x: 100, y: 100, width: 300, height: 20), kind: .text,
                attributedString: text
            )])])
            let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
            let point = CGPoint(x: line.baselineOrigin.x + 32, y: line.baselineOrigin.y - 4)
            let picked = try XCTUnwrap(geometry.position(nearest: point, pageIndex: 0)?.characterOffset)
            expect(min(picked, 5)).to(equal(offset), description: "그림자 \(dx)")
        }
    }

    /// 밑줄·취소선·탭의 점선은 글자와 그림자 위에 그려진다 — 그림자에 겹친 선을 누르면 그림자를 드리운 글자가 아니라 선을 그은
    /// 자리의 글자다 (PR 리뷰). 선을 벗어난 자리는 그림자다.
    func testAStrokeOverAShadowPicksTheTextItIsDrawnOn() throws {
        // 줄 상자의 가장자리에 긋는 밑줄에는 그림자를 그쪽으로 2pt 옮겨 겹친다.
        for (key, dy) in [
            (HwpAttributedStringKey.strikethroughStyle, 0), (HwpAttributedStringKey.underlineStyle, 2),
            (HwpAttributedStringKey.underlineAboveStyle, -2),
            (HwpAttributedStringKey.trackInsertUnderline, 2), (HwpAttributedStringKey.tabLeader, 0),
        ] as [(NSAttributedString.Key, Double)] {
            let isLeader = key == HwpAttributedStringKey.tabLeader
            let value: Any = key == HwpAttributedStringKey.trackInsertUnderline
                ? CGColor(gray: 0, alpha: 1) : NSNumber(value: 1)
            for shape in [HwpBorderType.line, .dotLine] {
                let text = NSMutableAttributedString(string: "WWWWW", attributes: Ink.attributes([
                    HwpAttributedStringKey.shadowColor: CGColor(gray: 0.6, alpha: 1),
                    HwpAttributedStringKey.shadowOffsetX: NSNumber(value: 40),
                    HwpAttributedStringKey.shadowOffsetY: NSNumber(value: dy),
                ]))
                text.append(NSAttributedString(
                    string: isLeader ? "\t\t\t\t" : String(repeating: " ", count: 40),
                    attributes: Ink.attributes([
                        key: value,
                        HwpAttributedStringKey.underlineShape: NSNumber(value: shape.rawValue),
                        HwpAttributedStringKey.strikethroughShape: NSNumber(value: shape.rawValue),
                    ])
                ))
                text.append(NSAttributedString(string: "W", attributes: Ink.attributes()))
                let geometry = Order.geometry([Order.page([AnyHwpBlock(
                    frame: CGRect(x: 100, y: 100, width: 400, height: 20), kind: .text,
                    attributedString: text
                )])])
                let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
                func start(_ index: Int) -> CGFloat {
                    line.baselineOrigin.x + CTLineGetOffsetForStringIndex(line.line, index, nil)
                }
                // 선의 가운데 (베이스라인 위가 양수)
                let stroke = HwpRunDecorationLines.strokes(
                    of: text.attributes(at: 5, effectiveRange: nil),
                    reference: HwpDrawnTextLayout.underlineReference(
                        of: line.line, endsParagraph: line.endsParagraph
                    ),
                    msWordFont: nil
                ).first?.line.center ?? 12 * 0.16
                let width = start(1) - start(0)
                for x in stride(from: start(5) + 1, to: start(5) + 39, by: 3) {
                    // 자리마다 가장 가까운 글자 경계
                    let onStroke = try XCTUnwrap((5 ... text.length).min {
                        abs(start($0) - x) < abs(start($1) - x)
                    })
                    let caster = Int(((x - 40 - start(0)) / width).rounded())
                    for (up, expected) in [(stroke, onStroke), (stroke > 2 ? 1.5 : 5, caster)] {
                        let picked = geometry.position(
                            nearest: CGPoint(x: x, y: line.baselineOrigin.y - up), pageIndex: 0
                        )?.characterOffset
                        expect(picked).to(
                            equal(expected),
                            description: "\(key.rawValue) \(shape) x \(x - start(5)) 위로 \(up)"
                        )
                    }
                }
            }
        }
    }

    /// 그림자는 제 글자보다 먼저, 앞선 글자들보다는 나중에 그려진다 — 앞 글자를 덮은 그림자를 누르면 그것을 드리운 뒤 글자고, 뒤 글자에
    /// 덮인 그림자를 누르면 그 뒤 글자다 (PR 리뷰).
    func testAShadowCoversOnlyTheTextDrawnBeforeIt() throws {
        for isContinuous in [false, true] {
            for dx in [-30, 30] as [CGFloat] {
                var shadow: [NSAttributedString.Key: Any] = [
                    HwpAttributedStringKey.shadowColor: CGColor(gray: 0.6, alpha: 1),
                    HwpAttributedStringKey.shadowOffsetX: NSNumber(value: Double(dx)),
                    HwpAttributedStringKey.shadowOffsetY: NSNumber(value: 0),
                ]
                if isContinuous {
                    shadow[HwpAttributedStringKey.shadowContinuous] = true
                }
                // 왼쪽으로 드리운 그림자는 앞 글자 위에, 오른쪽으로 드리운 그림자는 뒤 글자 아래에 있다.
                let runs = dx < 0 ? [Ink.attributes(), Ink.attributes(shadow)]
                    : [Ink.attributes(shadow), Ink.attributes()]
                let text = NSMutableAttributedString()
                for attributes in runs {
                    text.append(NSAttributedString(string: "WWWWW", attributes: attributes))
                }
                let geometry = Order.geometry([Order.page([AnyHwpBlock(
                    frame: CGRect(x: 100, y: 100, width: 300, height: 20), kind: .text,
                    attributedString: text
                )])])
                let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
                func start(_ index: Int) -> CGFloat {
                    line.baselineOrigin.x + CTLineGetOffsetForStringIndex(line.line, index, nil)
                }
                let width = start(1) - start(0)
                let boundary = start(5)
                // 앞 다섯 글자의 끝 30pt와, 그 뒤 30pt
                for x in stride(from: boundary - 29, to: boundary + 29, by: 2) {
                    let picked = geometry.position(
                        nearest: CGPoint(x: x, y: line.baselineOrigin.y - 4), pageIndex: 0
                    )?.characterOffset
                    // 연속 그림자는 가장 멀리 간 사본이 맨 위다.
                    let castsLeft = dx < 0 && x < boundary
                    let source = castsLeft ? x - dx : x
                    expect(picked).to(
                        equal(Int(((source - start(0)) / width).rounded())),
                        description: "그림자 \(dx), 연속 \(isContinuous), x \(x - boundary)"
                    )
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
