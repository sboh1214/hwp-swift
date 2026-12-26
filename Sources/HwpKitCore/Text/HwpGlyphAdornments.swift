import CoreGraphics
import CoreText
import Foundation

/// 글자 곁에 덧그리는 것들의 자리 — 강조점, 그림자와 양각·음각의 사본. 렌더러(`HwpPageLayerDecorations`)가 여기에 그리고,
/// 글 선택(`HwpDrawnLineInk`)이 여기를 칠해진 자리로 센다 (PR 리뷰).
public enum HwpGlyphAdornments {
    /// 강조점의 상자들 (텍스트 공간 — y가 위로 커진다). 글리프 위 가운데의 작은 점이고, 잉크 없는 글리프는 건너뛴다.
    public static func emphasisDots(
        of run: CTRun, attributes: [NSAttributedString.Key: Any], lineOrigin: CGPoint
    ) -> [CGRect] {
        guard attributes[HwpAttributedStringKey.emphasisMark] != nil else { return [] }
        let glyphCount = CTRunGetGlyphCount(run)
        guard glyphCount > 0 else { return [] }
        let everything = CFRange(location: 0, length: 0)
        var positions = [CGPoint](repeating: .zero, count: glyphCount)
        var advances = [CGSize](repeating: .zero, count: glyphCount)
        CTRunGetPositions(run, everything, &positions)
        CTRunGetAdvances(run, everything, &advances)
        let textMatrix = CTRunGetTextMatrix(run)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        _ = CTRunGetTypographicBounds(run, everything, &ascent, &descent, nil)
        let radius: CGFloat = max(0.6, ascent * 0.07)
        return (0 ..< glyphCount).compactMap { index in
            let advance = advances[index].width
            // 공백류 (잉크 없는 넓은 advance 단독 글리프)는 근사적으로 건너뛴다:
            // CT 공백 글리프는 폭만 있고, 한글.app도 공백엔 강조점을 찍지 않는다.
            guard advance > 0.1 else { return nil }
            let bounds = CTRunGetImageBounds(run, nil, CFRange(location: index, length: 1))
            guard !bounds.isNull, bounds.width > 0.1 else { return nil }
            // 위치는 매트릭스(장평) 적용 전 좌표다 (`HwpRunDecorationLines.runBounds`와 같은 이유).
            let centerX = lineOrigin.x + positions[index].applying(textMatrix).x + advance / 2
            // 실물: 점 중심이 글리프 잉크 상단에서 ~0.26em (라운드 11 실측
            // — CT ascent 기준 배치는 0.2em 더 높았다)
            let dotY = lineOrigin.y + bounds.maxY + (ascent + descent) * 0.13
            return CGRect(
                x: centerX - radius, y: dotY - radius, width: radius * 2, height: radius * 2
            )
        }
    }

    /// 본체보다 먼저 그리는 사본이 옮겨진 양 (오른쪽·아래가 양수). 양각·음각이 그림자보다 먼저고, 둘 다 없으면 비어 있다.
    public static func copyOffsets(of attributes: [NSAttributedString.Key: Any]) -> [CGVector] {
        if let style = attributes[HwpAttributedStringKey.reliefStyle] as? NSNumber {
            // 실물 (CharShapeProperty 라운드 2 재실측): 회색 고스트가 양각(1)은 왼쪽 위, 음각은 오른쪽 아래에 붙는다.
            let offset: CGFloat = style.intValue == 1 ? -0.7 : 0.7
            return [CGVector(dx: offset, dy: offset)]
        }
        guard attributes[HwpAttributedStringKey.shadowColor] != nil else { return [] }
        let offset = [HwpAttributedStringKey.shadowOffsetX, HwpAttributedStringKey.shadowOffsetY].map {
            (attributes[$0] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
        }
        // 연속 그림자는 본문~사본 사이를 스텝으로 채운 면 덩어리
        // (실물: 획에 밀착된 연속 회색), 비연속은 분리 사본 하나.
        let isContinuous = attributes[HwpAttributedStringKey.shadowContinuous] != nil
        let steps: [CGFloat] = isContinuous ? [0.25, 0.5, 0.75, 1.0] : [1.0]
        return steps.map { CGVector(dx: offset[0] * $0, dy: offset[1] * $0) }
    }
}
