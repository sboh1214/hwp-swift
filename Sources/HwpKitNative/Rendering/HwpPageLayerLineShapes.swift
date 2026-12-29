import CoreGraphics
import CoreHwp
import CoreText
import Foundation
import HwpKitCore
import QuartzCore

// MARK: - 글자선의 선 모양 (#191) — 점선·파선·원형 점선·여러 줄·물결

extension HwpPageLayer {
    /// 실선이 아닌 장식선 — 글자 모양 run의 폭 `span`(묶음의 첫 run만 받는다,
    /// `lineShapeSpans`; 나머지 run은 아무것도 그리지 않는다)에 `HwpLineShapeGeometry`의
    /// 경로를 편다. 패턴·띠·물결의 축척은 `stroke.scale`(선마다 정한 축척 —
    /// `HwpRunDecorationLines.Stroke`)이고, 로컬 y(양수 = 아래)를 텍스트 공간(y-위)으로 뒤집어 단선
    /// 중심(`lineOrigin.y + line.center`)에 놓는다.
    func fillShapedLine(
        _ stroke: HwpRunDecorationLines.Stroke, lineOrigin: CGPoint, span: CGRect?,
        in ctx: CGContext
    ) {
        guard let span,
              let path = HwpLineShapeGeometry.path(for: stroke.shapedLine(width: span.width))
        else { return }
        // 로컬 (x, y) → 텍스트 공간 (span.minX + x, 선 중심 − y)
        var transform = CGAffineTransform(
            a: 1, b: 0, c: 0, d: -1, tx: span.minX, ty: lineOrigin.y + stroke.line.center
        )
        guard let placed = path.copy(using: &transform) else { return }
        ctx.addPath(placed)
        ctx.fillPath()
    }
}
