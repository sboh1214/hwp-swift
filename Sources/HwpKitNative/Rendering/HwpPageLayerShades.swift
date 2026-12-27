import CoreGraphics
import CoreText
import Foundation
import HwpKitCore

// MARK: - 음영 배경·메모 앵커 괄호·줄 단위 채움 (#260)

extension HwpPageLayer {
    /// 음영 배경 (글리프보다 먼저) — run의 음영 상자를 줄의 색별 경로에 모은다 (`SolidFillBatch`).
    func collectShade(
        _ run: CTRun, attributes: [NSAttributedString.Key: Any], lineOrigin: CGPoint,
        into shades: inout SolidFillBatch
    ) {
        guard let shade = attributes[HwpAttributedStringKey.shadeColor] else { return }
        shades.add(HwpRunDecorationLines.shadeBounds(
            of: run, attributes: attributes, lineOrigin: lineOrigin
        ), color: shade)
    }

    /// 메모 앵커의 둥근 녹색 괄호 쌍 (한글.app 실물 — memo 픽스처 앵커 괄호). 괄호는 앵커 범위의
    /// **양 끝**에만 선다 (`HwpRunDecorationLines.memoAnchors`).
    func drawMemoAnchorBrackets(
        of runs: [CTRun], attributes: [[NSAttributedString.Key: Any]],
        lineOrigin: CGPoint, lineEnd: HwpLineEndEdge?, in ctx: CGContext
    ) {
        for anchor in HwpRunDecorationLines.memoAnchors(
            of: runs, attributes: attributes, lineOrigin: lineOrigin, lineEnd: lineEnd
        ) {
            drawMemoAnchorBracket(anchor.bounds, stroke: anchor.stroke, in: ctx)
        }
    }

    /// 범위 양 끝의 둥근 괄호 쌍 — 여는 쪽은 옅고 닫는 쪽이 진하다 (라운드 10 실측).
    private func drawMemoAnchorBracket(_ bounds: CGRect, stroke: Any, in ctx: CGContext) {
        typealias Anchor = HwpRunDecorationLines.MemoAnchor
        let radius = Anchor.bracketRadius
        func bracket(atX x: CGFloat, cornerX: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: cornerX, y: bounds.minY))
            path.addArc(
                tangent1End: CGPoint(x: x, y: bounds.minY),
                tangent2End: CGPoint(x: x, y: bounds.minY + radius),
                radius: radius
            )
            path.addLine(to: CGPoint(x: x, y: bounds.maxY - radius))
            path.addArc(
                tangent1End: CGPoint(x: x, y: bounds.maxY),
                tangent2End: CGPoint(x: cornerX, y: bounds.maxY),
                radius: radius
            )
            return path
        }
        let strokeColor = stroke as! CGColor // swiftlint:disable:this force_cast
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setStrokeColor(strokeColor)
        ctx.addPath(bracket(atX: bounds.maxX, cornerX: bounds.maxX - radius))
        ctx.setLineWidth(Anchor.closingWidth)
        ctx.strokePath()
        ctx.addPath(bracket(atX: bounds.minX, cornerX: bounds.minX + radius))
        ctx.setLineWidth(Anchor.openingWidth)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

/// 줄 하나의 음영·실선 장식을 색별 **한 경로**로 모아 칠한다 — run마다 따로 칠하면 소수 좌표에서
/// 맞닿은 사각형의 경계 픽셀이 두 번 반씩 덮여 옅은 이음매가 남는다(같은 색 사각형 [2, 10.5]·
/// [10.5, 19.8]의 경계 열이 0.75 커버리지 — 실측). 한 경로로 채우면 커버리지를 합집합 위에서 재므로
/// 이음매가 없다. 색은 처음 나온 순서대로 칠한다.
struct SolidFillBatch {
    private var groups: [(color: CGColor, path: CGMutablePath)] = []
    /// 줄 끝 글자의 장식 끝 (`HwpRunDecorationLines.lineEndEdge`).
    let lineEnd: HwpLineEndEdge?

    init(lineEnd: HwpLineEndEdge? = nil) {
        self.lineEnd = lineEnd
    }

    /// `color`(nil이면 검정)의 경로에 사각형을 더한다.
    mutating func add(_ rect: CGRect, color: Any?) {
        var rect = rect
        lineEnd?.adjust(&rect)
        guard rect.width > 0 else { return }
        let resolved: CGColor = if let color, CFGetTypeID(color as CFTypeRef) == CGColor.typeID {
            unsafeBitCast(color as CFTypeRef, to: CGColor.self)
        } else {
            CGColor(gray: 0, alpha: 1)
        }
        if let index = groups.firstIndex(where: { $0.color == resolved }) {
            groups[index].path.addRect(rect)
        } else {
            let path = CGMutablePath()
            path.addRect(rect)
            groups.append((resolved, path))
        }
    }

    func fill(in ctx: CGContext) {
        for group in groups {
            ctx.setFillColor(group.color)
            ctx.addPath(group.path)
            ctx.fillPath()
        }
    }
}
