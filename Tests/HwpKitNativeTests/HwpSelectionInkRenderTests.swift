import CoreGraphics
import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
@testable import HwpKitNative
import Nimble
import XCTest

/// 글 선택이 "칠했다"고 보는 자리(`HwpDrawnLineInk`)는 렌더러가 칠한 화소를 모두 덮는다 (PR 리뷰) — 두 쪽이 자리를 따로
/// 셈하면 보이는 밑줄을 눌러도 뒤의 글이 골라진다.
final class HwpSelectionInkRenderTests: XCTestCase {
    private typealias Attributes = [NSAttributedString.Key: Any]

    private static let size = CGSize(width: 210, height: 160)
    private static let scale: CGFloat = 2
    private static let origin = CGPoint(x: 40, y: 50)

    /// 칠해진 화소의 가운데 (쪽 좌표)
    private static func paintedPoints(_ text: NSAttributedString) throws -> [CGPoint] {
        let layer = HwpPageLayer()
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.pageHeight = size.height
        layer.paintList = HwpPaintList(commands: [
            .drawText(attributedString: text, origin: origin, lineWidth: 160),
        ])
        let (width, height) = (Int(size.width * scale), Int(size.height * scale))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.scaleBy(x: scale, y: scale)
        layer.draw(in: context)
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = context.bytesPerRow
        var points: [CGPoint] = []
        for row in 0 ..< height {
            for column in 0 ..< width where pixels[row * bytesPerRow + column * 4 + 3] > 64 {
                points.append(CGPoint(
                    x: (CGFloat(column) + 0.5) / scale, y: (CGFloat(row) + 0.5) / scale
                ))
            }
        }
        return points
    }

    /// 칠해졌는데 글의 자리가 아닌 화소의 범위 — 없으면 nil
    private static func missed(_ text: NSAttributedString) throws -> CGRect? {
        let rects = HwpDrawnTextLayout.lines(attributedString: text, origin: origin, lineWidth: 160)
            .flatMap { HwpDrawnLineInk(line: $0, in: text).rects }
            // 화소 가장자리의 번짐
            .map { $0.insetBy(dx: -0.5, dy: -0.5) }
        let points = try paintedPoints(text)
        expect(points.count).to(beGreaterThan(30))
        let missed = points.filter { point in !rects.contains { $0.contains(point) } }
        return missed.isEmpty ? nil : missed.reduce(CGRect.null) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }

    private static func base(_ added: Attributes = [:]) -> Attributes {
        [
            kCTFontAttributeName as NSAttributedString.Key:
                CTFontCreateWithName("Menlo" as CFString, 12, nil),
            HwpAttributedStringKey.baseFontSize: NSNumber(value: 12),
        ].merging(added) { $1 }
    }

    /// 높이 90pt 개체와 40pt 문단 끝 글자가 키운 줄에 빈칸과 글자를 장식한 글
    private static func text(_ added: Attributes, tall: Bool) -> NSAttributedString {
        let text = NSMutableAttributedString()
        if tall {
            var marker = base()
            HwpInlineObjectReservation.attachMarkerDelegate(
                size: CGSize(width: 20, height: 90), to: &marker
            )
            text.append(NSAttributedString(string: "\u{FFFC}", attributes: marker))
        }
        text.append(NSAttributedString(string: "AH          xg", attributes: base(added)))
        text.append(NSAttributedString(string: "B", attributes: base()))
        return text
    }

    func testEveryPaintedLineIsInTheInk() throws {
        let shapes: [HwpBorderType] = [
            .line, .longDotLine, .circle, .doubleLine, .thinThickThinTripleLine, .wave, .doubleWave,
        ]
        for shape in shapes {
            try expectLinesInTheInk(
                HwpAttributedStringKey.underlineStyle, HwpAttributedStringKey.underlineShape,
                shape: shape, scripts: [0, 14]
            )
            try expectLinesInTheInk(
                HwpAttributedStringKey.underlineAboveStyle, HwpAttributedStringKey.underlineShape,
                shape: shape, scripts: [0, 14]
            )
            try expectLinesInTheInk(
                HwpAttributedStringKey.strikethroughStyle, HwpAttributedStringKey.strikethroughShape,
                shape: shape, scripts: [0, 14, -9]
            )
        }
        try expectLinesInTheInk(
            HwpAttributedStringKey.trackInsertUnderline, HwpAttributedStringKey.underlineShape,
            shape: .wave, scripts: [0, 14]
        )
    }

    /// 세 문서 갈래의 보통 줄과 높은 줄에서, 글자를 `scripts`만큼 옮긴 글의 선이 모두 글의 자리 안에 있다.
    private func expectLinesInTheInk(
        _ style: NSAttributedString.Key, _ shapeKey: NSAttributedString.Key, shape: HwpBorderType,
        scripts: [Double]
    ) throws {
        let targets: [HwpCompatibleDocumentTarget?] = [nil, .hwp200X, .msWord]
        for target in targets {
            for script in scripts {
                var added: Attributes = [
                    style: style == HwpAttributedStringKey.trackInsertUnderline
                        ? CGColor(gray: 0, alpha: 1) : NSNumber(value: 1),
                    shapeKey: NSNumber(value: shape.rawValue),
                ]
                added[HwpAttributedStringKey.compatibleDocumentTarget] = target.map {
                    NSNumber(value: $0.rawValue)
                }
                if script != 0 {
                    added[kCTFontAttributeName as NSAttributedString.Key] =
                        CTFontCreateWithName("Menlo" as CFString, 12 * 0.64, nil)
                    added[HwpAttributedStringKey.spaceTargetSize] = NSNumber(value: 12)
                    added[HwpAttributedStringKey.glyphBaselineOffset] = NSNumber(value: script)
                    added[HwpAttributedStringKey.scriptBaselineOffset] = NSNumber(value: script)
                }
                for tall in [false, true] {
                    expect(try Self.missed(Self.text(added, tall: tall))).to(
                        beNil(),
                        description: "\(style.rawValue) \(shape) \(String(describing: target)) "
                            + "높은 줄 \(tall) 첨자 \(script)"
                    )
                }
            }
        }
    }

    /// 음영·점선·강조점과 그림자·양각의 사본도 렌더러가 칠한 것이다.
    func testEveryPaintedMarkIsInTheInk() throws {
        let gray = CGColor(gray: 0.6, alpha: 1)
        let shadow: Attributes = [
            HwpAttributedStringKey.shadowColor: gray,
            HwpAttributedStringKey.shadowOffsetX: NSNumber(value: -11),
            HwpAttributedStringKey.shadowOffsetY: NSNumber(value: 11),
        ]
        let cases: [(String, Attributes)] = [
            ("음영", [HwpAttributedStringKey.shadeColor: gray]),
            ("메모 앵커", [
                HwpAttributedStringKey.shadeColor: gray, HwpAttributedStringKey.memoAnchorStroke: gray,
            ]),
            ("강조점", [HwpAttributedStringKey.emphasisMark: NSNumber(value: 1)]),
            ("그림자", shadow),
            ("연속 그림자", shadow.merging([HwpAttributedStringKey.shadowContinuous: NSNumber(value: 1)]) { $1 }),
            ("양각", [HwpAttributedStringKey.reliefStyle: NSNumber(value: 1)]),
            ("음각", [HwpAttributedStringKey.reliefStyle: NSNumber(value: 2)]),
        ]
        for (label, added) in cases {
            for offset in [0, 13] as [Double] {
                for name in ["Menlo", "Helvetica", "Apple SD Gothic Neo"] {
                    var added = added
                    added[kCTFontAttributeName as NSAttributedString.Key] =
                        CTFontCreateWithName(name as CFString, 12, nil)
                    if offset != 0 {
                        added[HwpAttributedStringKey.glyphBaselineOffset] = NSNumber(value: offset)
                    }
                    if added[HwpAttributedStringKey.shadowColor] != nil
                        || added[HwpAttributedStringKey.reliefStyle] != nil
                    {
                        added[kCTForegroundColorFromContextAttributeName as NSAttributedString.Key] = true
                    }
                    expect(try Self.missed(Self.text(added, tall: false)))
                        .to(beNil(), description: "\(label) \(name) 글자 위치 \(offset)")
                }
            }
        }
    }

    /// 메모 앵커의 괄호는 잇닿은 run들을 묶은 높이다 — 작은 글자 쪽 괄호는 그 글자의 음영보다 훨씬 높다 (PR 리뷰).
    func testMemoBracketsAroundMixedFontSizesAreInTheInk() throws {
        let gray = CGColor(gray: 0.6, alpha: 1)
        for sizes in [[10, 36], [36, 10], [10, 36, 10], [8, 12, 40, 6]] as [[CGFloat]] {
            let text = NSMutableAttributedString()
            for size in sizes {
                text.append(NSAttributedString(string: "xg", attributes: Self.base([
                    kCTFontAttributeName as NSAttributedString.Key:
                        CTFontCreateWithName("Menlo" as CFString, size, nil),
                    HwpAttributedStringKey.shadeColor: gray,
                    HwpAttributedStringKey.memoAnchorStroke: gray,
                ])))
            }
            expect(try Self.missed(text)).to(beNil(), description: "\(sizes)")
        }
    }

    /// 글꼴의 높이보다 멀리 그려지는 것 — 거꾸로 가는 자간에 씌운 장식, 멀리 떨어진 그림자, 쌓인 결합 부호 (PR 리뷰).
    func testEveryPaintedPixelOfFarReachingTextIsInTheInk() throws {
        let gray = CGColor(gray: 0.6, alpha: 1)
        let kern = kCTKernAttributeName as NSAttributedString.Key
        var cases: [(String, String, Attributes)] = [
            ("그림자", "W", [
                HwpAttributedStringKey.shadowColor: gray,
                HwpAttributedStringKey.shadowOffsetX: NSNumber(value: 40),
                HwpAttributedStringKey.shadowOffsetY: NSNumber(value: 40),
                kCTForegroundColorFromContextAttributeName as NSAttributedString.Key: true,
            ]),
            ("결합 부호", "e" + String(repeating: "\u{0301}", count: 8) + "n", [:]),
            ("옮긴 결합 부호", "e" + String(repeating: "\u{0301}", count: 8) + "n", [
                HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: -20),
            ]),
        ]
        for (key, shapeKey) in [
            (HwpAttributedStringKey.shadeColor, HwpAttributedStringKey.underlineShape),
            (HwpAttributedStringKey.underlineStyle, HwpAttributedStringKey.underlineShape),
            (HwpAttributedStringKey.strikethroughStyle, HwpAttributedStringKey.strikethroughShape),
        ] {
            for shape in [HwpBorderType.line, .circle, .wave] {
                cases.append(("\(key.rawValue) \(shape)", "e\u{0301}\u{0301}x", [
                    key: gray, shapeKey: NSNumber(value: shape.rawValue),
                    kern: NSNumber(value: -10),
                    HwpAttributedStringKey.glyphBaselineOffset: NSNumber(value: 30),
                ]))
            }
        }
        for (label, string, added) in cases {
            let text = NSAttributedString(string: string, attributes: Self.base(added))
            expect(try Self.missed(text)).to(beNil(), description: label)
        }
    }
}
