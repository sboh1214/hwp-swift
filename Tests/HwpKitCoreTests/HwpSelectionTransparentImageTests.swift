import CoreGraphics
import Foundation
@testable import HwpKitCore
import ImageIO
import Nimble
import XCTest

/// 그림이 덮은 자리의 글 — 그림의 비치는 자리로는 뒤의 글이 보인다 (PR 리뷰).
final class HwpSelectionTransparentImageTests: XCTestCase {
    private typealias Order = HwpSelectionPaintOrderTests

    /// 왼쪽 절반과 맨 윗줄 넷째 몫만 `alpha`로 칠하고 나머지는 빈 그림
    private static func image(
        type: String = "public.png", alpha: CGFloat = 1, isOpaque: Bool = false, width: Int = 80
    ) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: (isOpaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: alpha))
        context.fill([
            CGRect(x: 0, y: 0, width: width / 2, height: 40), CGRect(x: 0, y: 30, width: width, height: 10),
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

    func testTheTextBehindATransparentPartIsPicked() throws {
        let left = CGPoint(x: 140, y: 106)
        let right = CGPoint(x: 220, y: 106)
        for type in ["public.png", "com.compuserve.gif"] {
            let clear = try Self.image(type: type)
            expect(Self.picked(left, data: clear)).to(equal(0), description: type)
            expect(Self.picked(right, data: clear)).to(equal(1), description: type)
        }
        // 위아래를 뒤집어 보지 않는다 — 윗줄은 오른쪽도 칠해져 있다.
        expect(Self.picked(CGPoint(x: 220, y: 99), data: try Self.image(width: 800))) == 0
        // 비쳐 보이는 칠은 가리지 않고, 투명도가 없는 그림은 온통 가린다. 못 읽는 그림의 자리에는 빈 상자가 그려진다.
        expect(Self.picked(left, data: try Self.image(alpha: 0.5))) == 1
        expect(Self.picked(right, data: try Self.image(isOpaque: true))) == 0
        expect(Self.picked(right, data: try Self.image(type: "public.jpeg", isOpaque: true))) == 0
        expect(Self.picked(right, data: Data([0]))) == 0
    }

    /// 잘라 낸 그림은 남은 자리가 상자를 채운다.
    func testTheCropMovesTheTransparentPart() throws {
        let clear = try Self.image()
        // 80×40 그림의 오른쪽 아래 — 온통 비친다.
        let right = HwpImageRenderStyle(cropLeft: 40 * 75, cropTop: 12 * 75, cropRight: 80 * 75, cropBottom: 40 * 75)
        // 왼쪽 절반 — 온통 칠해져 있다.
        let left = HwpImageRenderStyle(cropLeft: 0, cropTop: 0, cropRight: 40 * 75, cropBottom: 40 * 75)
        for x in [110, 140, 220, 250] as [CGFloat] {
            let point = CGPoint(x: x, y: 106)
            expect(Self.picked(point, data: clear, style: right)).to(equal(1), description: "\(x)")
            expect(Self.picked(point, data: clear, style: left)).to(equal(0), description: "\(x)")
        }
        // 큰 그림의 가운데 두 화소 — 왼쪽은 칠해져 있고 오른쪽은 비친다.
        let large = try Self.image(width: 4096)
        let thin = HwpImageRenderStyle(
            cropLeft: 2047 * 75, cropTop: 12 * 75, cropRight: 2049 * 75, cropBottom: 40 * 75
        )
        expect(Self.picked(CGPoint(x: 140, y: 106), data: large, style: thin)) == 0
        expect(Self.picked(CGPoint(x: 220, y: 106), data: large, style: thin)) == 1
    }
}
