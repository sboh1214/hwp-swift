import CoreGraphics
import Foundation
@testable import HwpKitCore
import ImageIO
import Nimble
import XCTest

/// 그림의 비치는 자리 — 자른 그림은 자른 뒤에 줄여서 재고, 들고 있는 양은 그림 수와 상관없이 묶는다 (PR 리뷰).
final class HwpImageOpacityTests: XCTestCase {
    /// `clear` 열들만 빈 그림
    private static func image(width: Int, height: Int = 4, clear: Range<Int>) throws -> HwpDecodedImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill([
            CGRect(x: 0, y: 0, width: clear.lowerBound, height: height),
            CGRect(x: clear.upperBound, y: 0, width: width - clear.upperBound, height: height),
        ])
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
        )
        try CGImageDestinationAddImage(destination, XCTUnwrap(context.makeImage()), nil)
        expect(CGImageDestinationFinalize(destination)) == true
        return try HwpImageAdapter().decodeData(data as Data).get()
    }

    /// 큰 그림에서 두 화소만 남긴 그림도 화소마다 가린다.
    func testAThinCropOfALargeImageKeepsItsPixels() throws {
        let image = try Self.image(width: 4096, clear: 2049 ..< 2050)
        let style = HwpImageRenderStyle(
            cropLeft: 2048 * 75, cropTop: 0, cropRight: 2050 * 75, cropBottom: 4 * 75
        )
        let opacity = try XCTUnwrap(HwpImageOpacity(image, style: style))
        let rect = CGRect(x: 10, y: 20, width: 100, height: 40)
        expect(opacity.covers(CGPoint(x: 30, y: 40), in: rect)) == true
        expect(opacity.covers(CGPoint(x: 90, y: 40), in: rect)) == false
        // 자른 자리가 온통 불투명하면 들고 있을 것이 없다.
        expect(HwpImageOpacity(image, style: HwpImageRenderStyle(
            cropLeft: 0, cropTop: 0, cropRight: 1024 * 75, cropBottom: 4 * 75
        ))).to(beNil())
        // 비치는 화소와 맞닿은 자리까지 잘라도 섞이지 않는다.
        expect(HwpImageOpacity(image, style: HwpImageRenderStyle(
            cropLeft: 2009 * 75, cropTop: 0, cropRight: 2049 * 75, cropBottom: 4 * 75
        ))).to(beNil())
    }

    /// 상한보다 큰 그림은 줄여서 들고, 화소마다 한 비트다.
    func testALargeImageIsKeptSmall() throws {
        let opacity = try XCTUnwrap(HwpImageOpacity(
            Self.image(width: 3000, height: 1500, clear: 1500 ..< 3000), style: nil
        ))
        expect(opacity.byteCount) <= 1024 * 1024 / 8
        let rect = CGRect(x: 0, y: 0, width: 300, height: 150)
        expect(opacity.covers(CGPoint(x: 149, y: 75), in: rect)) == true
        expect(opacity.covers(CGPoint(x: 151, y: 75), in: rect)) == false
    }

    /// 그림이 많아도 든 양은 상한을 넘지 않고, 방금 쓴 것은 다시 재지 않는다.
    func testTheCacheDropsTheLeastRecentlyUsedImages() throws {
        let opacity = try XCTUnwrap(HwpImageOpacity(
            Self.image(width: 1024, height: 1024, clear: 0 ..< 1), style: nil
        ))
        var cache = HwpImageOpacityCache()
        var measured: [UInt32] = []
        func use(_ id: UInt32) {
            _ = cache.opacity(for: .init(binItemId: id, style: nil)) {
                measured.append(id)
                return opacity
            }
        }
        let limit = UInt32(HwpImageOpacityCache.byteLimit / opacity.byteCount)
        for id in 1 ... limit * 3 {
            use(id)
            use(1)
            expect(cache.byteCount) <= HwpImageOpacityCache.byteLimit
        }
        expect(measured) == Array(1 ... limit * 3)
        use(2)
        expect(measured.last) == 2
        expect(measured.count) == Int(limit) * 3 + 1
    }

    /// 온통 불투명한 그림은 자리를 안 쓰지만 수는 묶는다. 자른 자리가 다르면 따로 잰다.
    func testOpaqueImagesAreRememberedToo() {
        var cache = HwpImageOpacityCache()
        var count = 0
        let styles = [nil, HwpImageRenderStyle(cropRight: 75, cropBottom: 75)]
        for _ in 0 ..< 3 {
            for style in styles {
                expect(cache.opacity(for: .init(binItemId: 1, style: style)) {
                    count += 1
                    return nil
                }).to(beNil())
            }
        }
        expect(count) == 2
        for id in 0 ..< UInt32(HwpImageOpacityCache.countLimit * 2) {
            _ = cache.opacity(for: .init(binItemId: id, style: nil)) { nil }
        }
        expect(cache.count) <= HwpImageOpacityCache.countLimit
        expect(cache.byteCount) == 0
    }
}
