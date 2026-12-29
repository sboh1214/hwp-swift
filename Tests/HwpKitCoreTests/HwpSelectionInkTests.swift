import CoreGraphics
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 겹친 글에서 고를 때 앞의 줄이 칠한 자리로 치는 곳 (`HwpDrawnLineInk`) — 줄의 빈자리에는 뒤의 글이 비쳐
/// 보인다. 고르는 차례는 `HwpSelectionPaintOrderTests`다.
final class HwpSelectionInkTests: XCTestCase {
    private typealias Order = HwpSelectionPaintOrderTests

    private static let background = Order.text(String(repeating: "옆으로 긴 줄 ", count: 5))

    /// 뒤의 긴 글 위에 `front`를 놓은 쪽 — 앞의 글이 0번이다.
    private static func geometry(
        front: NSAttributedString, above: [AnyHwpBlock] = [], below: [AnyHwpBlock] = [],
        frame: CGRect = Order.frame, backgroundFrame: CGRect = Order.frame
    ) -> HwpSelectionGeometry {
        Order.geometry([Order.page([
            AnyHwpBlock(frame: frame, kind: .text, attributedString: front, paintPlane: .front),
            AnyHwpBlock(
                frame: backgroundFrame, kind: .text, attributedString: background,
                paintPlane: .behind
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

    /// 옮겨지지 않은 글자도 좁은 상자 밖으로 삐친 획까지 그 글자다 (PR 리뷰).
    func testTheOverhangBeyondANarrowBoxIsPicked() throws {
        let font = CTFontCreateWithName("Times-Italic" as CFString, 40, nil)
        let front = NSAttributedString(string: "f", attributes: [
            kCTFontAttributeName as NSAttributedString.Key: font,
        ])
        let width = CGFloat(CTLineGetTypographicBounds(
            CTLineCreateWithAttributedString(front), nil, nil, nil
        ))
        let frame = CGRect(x: 120, y: 90, width: width.rounded(.up), height: 40)
        // 뒤의 글 상자가 획을 모두 덮는다.
        let geometry = Self.geometry(
            front: front, frame: frame,
            backgroundFrame: CGRect(x: 50, y: 60, width: 300, height: 100)
        )
        let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
        let run = try XCTUnwrap((CTLineGetGlyphRuns(line.line) as? [CTRun])?.first)
        let ink = CTRunGetImageBounds(run, nil, CFRange(location: 0, length: 0))
        for (edge, side) in [(ink.minX, CGFloat(-1)), (ink.maxX, 1)] {
            let end = line.baselineOrigin.x + edge
            // 상자 폭에 비례하는 여유보다 멀리 나간 획이다.
            let overhang = side < 0 ? frame.minX - end : end - frame.maxX
            expect(overhang).to(beGreaterThan(frame.width * 0.06 + 1), description: "\(side)")
            let blockIndices = stride(from: CGFloat(80), through: 140, by: 1).map {
                Self.picked(end - side * 0.7, y: $0, in: geometry)
            }
            expect(blockIndices).to(contain(0), description: "\(side)")
            expect(Self.picked(end + side * 3, in: geometry)).to(equal(1), description: "\(side)")
        }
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
            // 옮겨 간 자리에는 옆 글자들의 칠이 없다.
            expect(geometry.topmostText(
                at: CGPoint(x: x, y: 132), in: geometry.units(forPage: 0), pageIndex: 0
            )?.line?.index).to(index == 2 ? equal(0) : beNil(), description: "\(index)")
        }
    }

    /// 표·글상자는 제 상자 밖에도 개체를 그린다 (PR 리뷰) — 거기 놓인 그림도 뒤의 글을 가린다.
    func testAnObjectDrawnOutsideItsBlockCoversTheTextBehind() throws {
        let front = Order.text("앞\t글")
        let middle = (Self.offset(1, in: Self.geometry(front: front))
            + Self.offset(2, in: Self.geometry(front: front))) / 2
        for (plane, zOrder, block) in [
            (HwpBlockPaintPlane.front, Int32(1), 0), (.normal, 0, 0), (.behind, -1, 1),
        ] {
            // 표의 상자는 글 아래에 있고, 칸 안의 그림만 글 위로 올라온다.
            let table = try Order.table([], plane: plane, images: [HwpCellImage(
                rect: CGRect(x: 0, y: -205, width: 300, height: 25), binItemId: 1, style: nil,
                controlInstanceId: 0
            )])
            let geometry = Self.geometry(front: front, above: [AnyHwpBlock(
                frame: Order.frame.offsetBy(dx: 0, dy: 200), kind: .table, payload: table.payload,
                paintPlane: plane, zOrder: zOrder
            )])
            expect(Self.picked(middle, in: geometry)).to(equal(block), description: "\(plane)")
        }
    }

    /// 비쳐 보이는 칠은 아래의 글을 가리지 않는다.
    func testTheTextUnderATranslucentFillIsPicked() {
        for (alpha, block) in [(1, 0), (0.5, 1), (0, 1)] as [(CGFloat, Int)] {
            let front = Order.text("앞")
            let shade = AnyHwpBlock(
                frame: Order.frame, kind: .shape,
                payload: .shape(HwpShapeGeometry(
                    path: CGPath(rect: CGRect(origin: .zero, size: Order.frame.size), transform: nil),
                    fillColor: CGColor(srgbRed: 1, green: 1, blue: 0, alpha: alpha),
                    strokeColor: nil, strokeWidth: 0
                )),
                paintPlane: .normal
            )
            let geometry = Self.geometry(front: front, above: [shade])
            expect(Self.picked(Order.frame.maxX - 20, in: geometry))
                .to(equal(block), description: "\(alpha)")
        }
    }

    /// 불투명한 선도 아래의 글을 가린다 (PR 리뷰) — 선만 두른 도형의 속과 비쳐 보이는 선은 가리지 않는다.
    func testAnOpaqueStrokeCoversTheTextBehind() {
        let size = Order.frame.size
        let line = CGMutablePath()
        line.move(to: CGPoint(x: 0, y: size.height / 2))
        line.addLine(to: CGPoint(x: size.width, y: size.height / 2))
        let box = CGPath(
            rect: CGRect(origin: .zero, size: size).insetBy(dx: 0, dy: -20), transform: nil
        )
        func picked(behind path: CGPath, width: CGFloat, alpha: CGFloat = 1) -> Int? {
            let shape = AnyHwpBlock(
                frame: Order.frame, kind: .shape,
                payload: .shape(HwpShapeGeometry(
                    path: path, fillColor: nil,
                    strokeColor: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: alpha),
                    strokeWidth: width
                )),
                paintPlane: .normal
            )
            return Self.picked(200, in: Self.geometry(front: Order.text("앞"), above: [shape]))
        }
        expect(picked(behind: line, width: 12)) == 0
        expect(picked(behind: line, width: 12, alpha: 0.5)) == 1
        expect(picked(behind: line, width: 1)) == 1
        expect(picked(behind: box, width: 12)) == 1
        expect(picked(behind: box, width: 60)) == 0
    }

    /// 테두리는 상자 밖으로 폭의 절반이 나간다 — 거기 덮인 글도 보이지 않는다.
    func testABorderCoversTheTextBehindOutsideItsBox() {
        for (borderWidth, block) in [(16, 0), (2, 1), (0, 1)] as [(CGFloat, Int)] {
            let frame = Order.frame.offsetBy(dx: 0, dy: 10)
            let textbox = AnyHwpBlock(
                frame: frame, kind: .textbox,
                payload: .textbox(HwpTextboxFrame(
                    outerFrame: CGRect(origin: .zero, size: frame.size), paragraphs: [],
                    borderColor: HwpRGBColor(red: 0, green: 0, blue: 0), borderWidth: borderWidth,
                    fillColor: nil
                )),
                paintPlane: .normal
            )
            let geometry = Self.geometry(front: Order.text("앞"), above: [textbox])
            expect(Self.picked(200, in: geometry)).to(equal(block), description: "\(borderWidth)")
        }
    }

    /// 그림의 테두리도 그림 밖으로 폭의 절반이 나간다 — 테두리는 그림이 저장소에 있어야 그려진다.
    func testAnImageBorderCoversTheTextBehindOutsideTheImage() {
        let image = AnyHwpBlock(
            frame: Order.frame.offsetBy(dx: 0, dy: 10), kind: .image,
            payload: .image(HwpImageBlockInfo(
                binItemId: 1, borderColor: HwpRGBColor(red: 0, green: 0, blue: 0), borderWidth: 16
            )),
            paintPlane: .normal
        )
        for (data, block) in [([1: Data([0])], 0), ([:], 1)] as [([UInt32: Data], Int)] {
            let page = Order.page([
                AnyHwpBlock(
                    frame: Order.frame, kind: .text, attributedString: Order.text("앞"),
                    paintPlane: .front
                ),
                AnyHwpBlock(
                    frame: Order.frame, kind: .text, attributedString: Self.background,
                    paintPlane: .behind
                ),
                image,
            ])
            let geometry = HwpSelectionGeometry(document: HwpDocument(
                pages: [page], metadata: HwpDocumentMetadata(pageCount: 1),
                unsupportedElements: [], imageStore: HwpImageStore(dataByBinItemId: data)
            ))
            expect(Self.picked(200, in: geometry)).to(equal(block), description: "\(data.count)")
        }
    }

    /// 자간이 좁으면 글자가 진행 폭 밖에 그려지고, 진행 폭이 0 이하인 글자는 온통 밖에 있다 (PR 리뷰) — 보이는 글자는 그
    /// 글의 것이다.
    func testTheInkBeyondATightAdvanceIsPicked() throws {
        let font = CTFontCreateWithName("Helvetica" as CFString, 40, nil)
        for (text, isCollapsed) in [("i\u{0301}", true), ("i", true), ("WW", false)] {
            let geometry = Self.geometry(front: NSAttributedString(string: text, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: font,
                kCTKernAttributeName as NSAttributedString.Key: NSNumber(value: -12),
            ]), frame: CGRect(x: 50, y: 90, width: 300, height: 40))
            let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 0).first)
            let run = try XCTUnwrap((CTLineGetGlyphRuns(line.line) as? [CTRun])?.first)
            let everything = CFRange(location: 0, length: 0)
            let advance = CGFloat(CTRunGetTypographicBounds(run, everything, nil, nil, nil))
            expect(advance <= 0.01).to(equal(isCollapsed), description: text)
            let ink = CTRunGetImageBounds(run, nil, everything)
            let hidden = max(advance, ink.minX)
            expect(ink.maxX - hidden).to(beGreaterThan(2), description: text)
            expect(Self.picked(line.baselineOrigin.x + (hidden + ink.maxX) / 2, in: geometry))
                .to(equal(0), description: text)
            expect(Self.picked(line.baselineOrigin.x + ink.maxX + 3, in: geometry))
                .to(equal(1), description: text)
        }
    }

    /// 쪽마다 만들어 둔 그리기 목록은 단위와 함께 덜어 내고, 덜어 내지 않는 뷰에서도 쌓이지 않는다 (PR 리뷰).
    func testPaintedPagesAreEvicted() {
        let count = 30
        let geometry = Order.geometry((0 ..< count).map { _ in Order.page([
            Order.block(Order.text("앞")), Order.block(Order.text("뒤")),
        ]) })
        func pick(_ page: Int) {
            expect(geometry.position(nearest: CGPoint(x: 340, y: 106), pageIndex: page)?.blockIndex)
                .to(equal(1), description: "\(page)")
        }
        (0 ..< count).forEach(pick)
        expect(geometry.paintedPages.count) == HwpSelectionGeometry.paintedPageLimit
        expect(geometry.paintedPages.last?.pageIndex) == count - 1
        geometry.evictUnits(keeping: 25 ..< 27)
        expect(geometry.paintedPages.map(\.pageIndex)) == [25, 26]
        pick(3)
        expect(geometry.paintedPages.map(\.pageIndex)) == [25, 26, 3]
    }
}
