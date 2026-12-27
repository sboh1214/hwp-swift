import CoreGraphics
import Foundation

/// 그림이 아래에 그려진 것을 가리는 자리 — 그림의 비치는 자리로는 뒤의 글이 보인다 (PR 리뷰).
///
/// 화소의 불투명도만 줄여서 든다: 누른 자리 하나를 보려고 그림을 통째로 풀어 들지 않는다.
struct HwpImageOpacity {
    static let maximumPixelsPerAxis = 1024

    /// 이보다 옅으면 비쳐 보인다 (255가 불투명 — 줄이며 생기는 반올림만큼 뺀다)
    private static let opaque: UInt8 = 250

    private let width: Int
    private let height: Int
    private let originalWidth: Int
    private let originalHeight: Int
    /// 윗줄부터의 불투명도
    private let alphas: [UInt8]

    /// 온통 불투명하면 nil이다.
    init?(_ image: CGImage, originalWidth: Int, originalHeight: Int) {
        let hasAlpha = switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
        guard hasAlpha else { return nil }
        let (width, height) = (image.width, image.height)
        var alphas = [UInt8](repeating: 0, count: width * height)
        let isDrawn = alphas.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn, alphas.contains(where: { $0 < Self.opaque }) else { return nil }
        self.width = width
        self.height = height
        self.originalWidth = originalWidth
        self.originalHeight = originalHeight
        self.alphas = alphas
    }

    /// `style`대로 잘라 `rect`에 그린 그림이 `point`를 가리는가 — `rect` 안의 점만 묻는다.
    func covers(_ point: CGPoint, in rect: CGRect, style: HwpImageRenderStyle?) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        let crop = style?.pixelCropRect(
            imageWidth: width, imageHeight: height, originalWidth: originalWidth,
            originalHeight: originalHeight
        ) ?? CGRect(x: 0, y: 0, width: width, height: height)
        let x = crop.minX + crop.width * (point.x - rect.minX) / rect.width
        let y = crop.minY + crop.height * (point.y - rect.minY) / rect.height
        let column = min(max(0, Int(x)), width - 1)
        let row = min(max(0, Int(y)), height - 1)
        return alphas[row * width + column] >= Self.opaque
    }
}
