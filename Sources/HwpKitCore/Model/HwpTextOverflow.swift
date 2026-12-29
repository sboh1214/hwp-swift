import CoreGraphics
import Foundation

/// 글을 그린 줄이 제 자리 옆과 아래로 나가는 만큼을 한 번만 재어 둔다.
///
/// 저장된 높이로 놓인 문단은 대체 글꼴로 줄이 늘면 아래로, 단보다 넓은 글자를 담으면 옆으로 나간다. 한글이 저장한 줄로
/// 놓는 문단은 조판하지 않고 놓으므로 (`HwpAbsoluteCachePlacer.canSkipMeasurement`) 그만큼을 쪽을 만들 때는 모른다.
/// 누르기가 그 글이 점에 닿는지 볼 때 (`HwpHitTester.overflowHit`) 처음 재고, 다음부터는 닿지 않는 문단을 조판 없이
/// 거른다.
final class HwpTextOverflow: @unchecked Sendable {
    private let lock = NSLock()
    private var size: CGSize?

    func measured(_ text: NSAttributedString, in rect: CGRect) -> CGSize {
        lock.lock()
        defer { lock.unlock() }
        if let size {
            return size
        }
        let bounds = HwpDrawnTextLayout.textLineRegions(
            attributedString: text, origin: rect.origin, lineWidth: rect.width
        ).reduce(rect) { $0.union($1) }
        let measured = CGSize(
            width: max(bounds.maxX - rect.maxX, rect.minX - bounds.minX), height: bounds.maxY - rect.maxY
        )
        size = measured
        return measured
    }
}
