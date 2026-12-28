import CoreGraphics
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 줄에서 글자가 칠한 자리 (`HwpDrawnTextLayout.textRegions`) — 글자처럼 놓인 개체의 자리는 빠진다.
    final class HwpDrawnTextRegionTests: XCTestCase {
        private static let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
        private static let origin = CGPoint(x: 5, y: 100)

        private static func text(
            _ string: String, offset: Double? = nil, kern: Double? = nil
        ) -> NSAttributedString {
            var attributes: [NSAttributedString.Key: Any] = [
                kCTFontAttributeName as NSAttributedString.Key: font,
            ]
            attributes[HwpAttributedStringKey.glyphBaselineOffset] = offset.map(NSNumber.init(value:))
            attributes[kCTKernAttributeName as NSAttributedString.Key] = kern.map(NSNumber.init(value:))
            return NSAttributedString(string: string, attributes: attributes)
        }

        /// 줄에 `width`만큼 자리를 비우는 개체의 글자.
        private static func object(width: CGFloat, height: CGFloat = 10) -> NSAttributedString {
            var attributes: [NSAttributedString.Key: Any] = [
                kCTFontAttributeName as NSAttributedString.Key: font,
                HwpAttributedStringKey.inlineObjectHeight: NSNumber(value: Double(height)),
            ]
            HwpInlineObjectReservation.attachMarkerDelegate(
                size: CGSize(width: width, height: height), to: &attributes
            )
            return NSAttributedString(string: "\u{FFFC}", attributes: attributes)
        }

        private static func layOut(
            _ parts: [NSAttributedString]
        ) throws -> (line: HwpDrawnLine, regions: [CGRect]) {
            let string = NSMutableAttributedString()
            parts.forEach(string.append)
            let lines = HwpDrawnTextLayout.lines(
                attributedString: string, origin: origin, lineWidth: 4000
            )
            expect(lines.count) == 1
            return (
                try XCTUnwrap(lines.first), HwpDrawnTextLayout.textRegions(of: lines, in: string)
            )
        }

        private static func width(of string: NSAttributedString) -> CGFloat {
            CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil))
        }

        /// 개체의 자리는 글이 흐르는 방향과 무관하게 그려지는 자리다.
        func testObjectsLeaveTheirDrawnPlace() throws {
            for (before, after) in [("ab", "cde"), ("אב", "גדה")] {
                let isRightToLeft = before == "אב"
                let (line, regions) = try Self.layOut([
                    Self.text(before), Self.object(width: 20), Self.text(after),
                ])
                expect(regions.count).to(equal(2), description: before)
                let left = Self.width(of: Self.text(isRightToLeft ? after : before))
                let right = Self.width(of: Self.text(isRightToLeft ? before : after))
                let box = line.selectionRect
                for (region, x, width) in [
                    (regions.first, box.minX, left), (regions.last, box.minX + left + 20, right),
                ] {
                    let region = try XCTUnwrap(region)
                    expect(region.minX).to(beCloseTo(x, within: 0.01), description: before)
                    expect(region.width).to(beCloseTo(width, within: 0.01), description: before)
                    expect(region.minY) == box.minY
                    expect(region.height) == box.height
                }
            }
        }

        /// 줄 위로 옮겨진 글자가 개체의 자리까지 칠해도 그 글자는 남는다.
        func testShiftedGlyphOverAnObjectRemains() throws {
            // 자간이 좁아 글자의 오른쪽이 개체의 자리로 들어간다.
            let glyph = Self.text("MM", offset: 12, kern: -5)
            let (line, regions) = try Self.layOut([glyph, Self.object(width: 20)])
            let band = try XCTUnwrap(line.paintedRects.dropFirst().first)
            let objectX = line.selectionRect.maxX - 20
            expect(band.maxX).to(beGreaterThan(objectX + 2))
            expect(regions).to(contain(band))
            let inObject = CGPoint(x: objectX + 1, y: line.selectionRect.midY)
            expect(regions.contains { $0.contains(inObject) }) == false
        }

        /// 큰 개체 옆의 글자와 옮겨진 글자는 제 높이만큼만 칠한다. 묻지 않으면 종전대로 줄 상자다.
        func testTextBesideATallObjectHugsItsGlyphs() throws {
            let string = NSMutableAttributedString()
            for part in [Self.text("ab"), Self.object(width: 20, height: 100), Self.text("c", offset: 5)] {
                string.append(part)
            }
            let lines = HwpDrawnTextLayout.lines(attributedString: string, origin: Self.origin, lineWidth: 4000)
            let line = try XCTUnwrap(lines.first)
            let loose = HwpDrawnTextLayout.textRegions(of: lines, in: string)
            let tight = HwpDrawnTextLayout.textRegions(of: lines, in: string, hugsGlyphs: true)
            let ascent = CTFontGetAscent(Self.font)
            let height = ascent + CTFontGetDescent(Self.font)
            expect(loose.map(\.height)).to(allPass { $0 >= 100 })
            expect(tight.map(\.minX)) == loose.map(\.minX)
            expect(tight.map(\.width)) == loose.map(\.width)
            for (region, offset) in zip(tight, [CGFloat(0), 0, 5]) {
                expect(region.minY).to(beCloseTo(line.baselineOrigin.y - ascent - offset, within: 0.01))
                expect(region.height).to(beCloseTo(height, within: 0.01))
            }
            expect(tight.count) == 3
        }

        /// 잇닿은 개체와 줄 끝의 개체 사이에 빈 조각을 만들지 않는다.
        func testAdjacentObjectsLeaveNoSliver() throws {
            let (line, regions) = try Self.layOut([
                Self.object(width: 7), Self.object(width: 9), Self.text("ab"), Self.object(width: 5),
                Self.object(width: 6),
            ])
            expect(regions.count) == 1
            let region = try XCTUnwrap(regions.first)
            expect(region.minX).to(beCloseTo(line.selectionRect.minX + 16, within: 0.01))
            expect(region.width).to(beCloseTo(Self.width(of: Self.text("ab")), within: 0.01))
        }
    }
#endif
