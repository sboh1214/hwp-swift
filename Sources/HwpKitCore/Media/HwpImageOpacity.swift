import CoreGraphics
import Foundation

/// 그림이 아래에 그려진 것을 가리는 자리 — 그림의 비치는 자리로는 뒤의 글이 보인다 (PR 리뷰).
///
/// 화소마다 가리는지만 한 비트로 든다: 누른 자리 하나를 보려고 그림을 통째로 들고 있지 않는다.
struct HwpImageOpacity {
    /// 줄여서 드는 화소의 상한 — 축마다다.
    static let maximumPixelsPerAxis = 1024

    /// 이보다 옅으면 비쳐 보인다 (255가 불투명 — 줄이며 생기는 반올림만큼 뺀다)
    private static let opaque: UInt8 = 250

    private let width: Int
    private let height: Int
    /// 윗줄부터 64화소씩, 가리는 화소마다 1
    private let covered: [UInt64]

    /// 차지하는 메모리의 크기
    var byteCount: Int {
        covered.count * MemoryLayout<UInt64>.size
    }

    /// `style`대로 자른 그림의 자리 — 렌더러(`HwpImageStyleRenderer`)와 같이 **자른 뒤에** 줄인다: 먼저 줄이면 큰 그림에서 몇
    /// 화소만 잘라 낸 그림의 비치는 자리가 뭉개진다 (PR 리뷰). 온통 불투명하면 nil이다.
    init?(_ decoded: HwpDecodedImage, style: HwpImageRenderStyle?) {
        guard Self.hasAlpha(decoded) else { return nil }
        let image = style?.cropped(decoded.image, originalSize: decoded.originalPixelSize)
            ?? decoded.image
        let width = min(image.width, Self.maximumPixelsPerAxis)
        let height = min(image.height, Self.maximumPixelsPerAxis)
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
        var covered = [UInt64](repeating: 0, count: (alphas.count + 63) / 64)
        for (index, alpha) in alphas.enumerated() where alpha >= Self.opaque {
            covered[index / 64] |= 1 << UInt64(index % 64)
        }
        self.covered = covered
    }

    /// 비치는 화소가 있을 수 있는 그림인가
    static func hasAlpha(_ decoded: HwpDecodedImage) -> Bool {
        switch decoded.image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    /// `rect`에 그린 그림이 `point`를 가리는가 — `rect` 안의 점만 묻는다.
    func covers(_ point: CGPoint, in rect: CGRect) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        let x = CGFloat(width) * (point.x - rect.minX) / rect.width
        let y = CGFloat(height) * (point.y - rect.minY) / rect.height
        let column = min(max(0, Int(x)), width - 1)
        let row = min(max(0, Int(y)), height - 1)
        let index = row * width + column
        return covered[index / 64] & 1 << UInt64(index % 64) != 0
    }
}

/// 눌러 본 그림들의 비치는 자리 — 쪽마다 두면 비치는 그림이 많은 쪽에서 끝없이 는다. 오래 안 쓴 것부터 버린다 (PR 리뷰).
struct HwpImageOpacityCache {
    /// 그림과 거기서 잘라 낸 화소. 색만 바꾼 사본들은 비치는 자리가 같다 — 따로 들면 겹친 사본마다 그림을 다시 푼다 (PR 리뷰).
    private struct Key: Hashable {
        let binItemId: UInt32
        let crop: HwpImageRenderStyle?
    }

    /// 들고 있을 양의 상한 — 상한까지 줄인 그림 256개의 몫
    var byteLimit = 32 << 20
    static let countLimit = 4096

    private var entries: [Key: (opacity: HwpImageOpacity?, lastUse: Int)] = [:]
    /// 한 번 풀어 본 그림의 원래 크기 — 비치는 화소가 있을 수 없는 그림(못 읽은 것까지)은 nil이다.
    private var sizes: [UInt32: CGSize?] = [:]
    private var useCount = 0
    private(set) var byteCount = 0

    var count: Int {
        entries.count
    }

    /// `style`대로 자른 그림의 비치는 자리 — 처음 보는 자리면 `decode`로 풀어 잰다. 온통 가리면 nil이다.
    mutating func opacity(
        of binItemId: UInt32, style: HwpImageRenderStyle?, decode: () -> HwpDecodedImage?
    ) -> HwpImageOpacity? {
        useCount += 1
        if let known = sizes[binItemId] {
            guard let size = known else { return nil }
            let key = Key(binItemId: binItemId, crop: style?.croppingOnly(originalSize: size))
            if let entry = entries[key] {
                entries[key]?.lastUse = useCount
                return entry.opacity
            }
        }
        guard let decoded = decode(), HwpImageOpacity.hasAlpha(decoded) else {
            sizes[binItemId] = .some(nil)
            return nil
        }
        let size = decoded.originalPixelSize
        sizes[binItemId] = size
        let opacity = HwpImageOpacity(decoded, style: style)
        entries[Key(binItemId: binItemId, crop: style?.croppingOnly(originalSize: size))] = (
            opacity, useCount
        )
        byteCount += opacity?.byteCount ?? 0
        if byteCount > byteLimit || entries.count > Self.countLimit {
            evict()
        }
        return opacity
    }

    /// 상한의 절반까지 오래 안 쓴 것부터 버린다 — 하나씩 버리면 상한에 닿은 뒤로 담을 때마다 모두 훑는다.
    private mutating func evict() {
        for (key, entry) in entries.sorted(by: { $0.value.lastUse < $1.value.lastUse })
            where byteCount > byteLimit / 2 || entries.count > Self.countLimit / 2
        {
            byteCount -= entry.opacity?.byteCount ?? 0
            entries[key] = nil
        }
    }
}

private extension HwpImageRenderStyle {
    /// 크기가 `originalSize`인 그림에서 실제로 잘라 내는 화소만 남긴 것 — 잘라 내는 것이 없으면 nil이다.
    func croppingOnly(originalSize: CGSize) -> HwpImageRenderStyle? {
        pixelCropRect(
            imageWidth: Int(originalSize.width.rounded()),
            imageHeight: Int(originalSize.height.rounded())
        ).map { rect in
            func units(_ pixels: CGFloat) -> Int32 {
                Int32(clamping: Int(pixels * Self.hwpUnitsPerPixel))
            }
            return HwpImageRenderStyle(
                cropLeft: units(rect.minX), cropTop: units(rect.minY),
                cropRight: units(rect.maxX), cropBottom: units(rect.maxY)
            )
        }
    }
}
