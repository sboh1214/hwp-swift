import CoreGraphics
import Foundation
@testable import HwpKitCore
import ImageIO
import Nimble
import XCTest

/// 그림이 덮은 자리의 글 — 투명도가 있는 그림은 뒤의 글이 비칠 수 있으므로 가리지 않는다 (PR 리뷰).
final class HwpSelectionTransparentImageTests: XCTestCase {
    private typealias Order = HwpSelectionPaintOrderTests

    /// 왼쪽 절반과 맨 윗줄 넷째 몫만 `alpha`로 칠하고 나머지는 빈 그림
    private static func image(
        type: String = "public.png", alpha: CGFloat = 1, isOpaque: Bool = false
    ) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: (isOpaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: alpha))
        context.fill([
            CGRect(x: 0, y: 0, width: 40, height: 40), CGRect(x: 0, y: 30, width: 80, height: 10),
        ])
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        try CGImageDestinationAddImage(destination, XCTUnwrap(context.makeImage()), nil)
        expect(CGImageDestinationFinalize(destination)) == true
        return data as Data
    }

    /// 그림이 짧은 앞 문단의 빈자리와 뒤의 긴 글을 함께 덮은 쪽에서 `point`를 눌러 고른 블록 — 앞 문단은 0, 뒤의 글은 1이다.
    private static func picked(
        _ point: CGPoint, data: Data, style: HwpImageRenderStyle? = nil
    ) -> Int? {
        let geometry = HwpSelectionGeometry(document: HwpDocument(
            pages: [Order.page([
                AnyHwpBlock(
                    frame: Order.frame, kind: .text, attributedString: Order.text("앞"), paintPlane: .front
                ),
                AnyHwpBlock(
                    frame: Order.frame, kind: .text,
                    attributedString: Order.text(String(repeating: "H", count: 40)), paintPlane: .behind
                ),
                AnyHwpBlock(
                    frame: CGRect(x: 100, y: 90, width: 160, height: 40), kind: .image,
                    payload: .image(HwpImageBlockInfo(binItemId: 1, style: style)), paintPlane: .normal
                ),
            ])],
            metadata: HwpDocumentMetadata(pageCount: 1), unsupportedElements: [],
            imageStore: HwpImageStore(dataByBinItemId: [1: data])
        ))
        return geometry.position(nearest: point, pageIndex: 0)?.blockIndex
    }

    /// 어느 화소가 비치는지는 보지 않는다 — 그러려면 글을 끄는 동안 그림을 풀어야 한다.
    func testAnImageWithAlphaDoesNotHideTheTextBehind() throws {
        let points = [CGPoint(x: 140, y: 106), CGPoint(x: 220, y: 106)]
        let crop = HwpImageRenderStyle(cropRight: 40 * 75, cropBottom: 40 * 75)
        for type in ["public.png", "com.compuserve.gif", "com.microsoft.bmp"] {
            let clear = try Self.image(type: type)
            for (index, point) in points.enumerated() {
                expect(Self.picked(point, data: clear)).to(equal(1), description: "\(type) \(index)")
                expect(Self.picked(point, data: clear, style: crop))
                    .to(equal(1), description: "\(type) \(index)")
            }
        }
        expect(Self.picked(points[0], data: try Self.image(alpha: 0.5))) == 1
    }

    /// 투명도가 없는 그림은 온통 가린다. 못 읽는 그림의 자리에는 빈 상자가 그려진다.
    func testAnImageWithoutAlphaHidesTheTextBehind() throws {
        let images = try [
            Self.image(isOpaque: true), Self.image(type: "public.jpeg", isOpaque: true),
            Self.image(type: "com.compuserve.gif", isOpaque: true),
            // 그리지 못하는 형식과 깨진 그림
            Self.image(type: "public.tiff"), Data([0]), Data([0x89, 0x50, 0x4E, 0x47]),
        ]
        for (index, data) in images.enumerated() {
            for x in [140, 220] as [CGFloat] {
                expect(Self.picked(CGPoint(x: x, y: 106), data: data))
                    .to(equal(0), description: "\(index), \(x)")
            }
        }
    }
}
