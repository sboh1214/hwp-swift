import CoreGraphics
import CoreText
import Foundation

/// 탭의 채움(점선 리더)을 그릴 자리 — 렌더러(`HwpPageLayer`)와 조판이 함께 묻는다.
///
/// 채움은 탭 정의가 아니라 **탭 자리마다** 다르다(표 37). 탭이 어느 자리에 닿는지는 줄을 놓아 봐야 알 수 있어, 탭
/// 정의만 보고 점선이 있다고 하면 화면의 빈 줄을 글이 있는 줄로 오인한다 (PR 리뷰).
public enum HwpTabLeader {
    /// 탭 run에 점선을 그릴 가로 범위 — 줄 시작에서의 거리 (pt). 그리지 않는 run이면 nil.
    ///
    /// 탭이 겨냥한 자리(탭 끝 이후 첫 자리)의 채움을 위치로 판정한다 — 채움 없는 자리를 겨냥한 탭에는 리더가 없다
    /// (#4). 자리를 못 찾거나 목록이 없으면 그린다 (legacy 렌더 보존).
    public static func span(
        of run: CTRun, attributes: [NSAttributedString.Key: Any]
    ) -> (start: CGFloat, width: CGFloat)? {
        guard attributes[HwpAttributedStringKey.tabLeader] != nil else { return nil }
        let width = CGFloat(
            CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil)
        )
        guard width > 4 else { return nil }
        var position = CGPoint.zero
        if CTRunGetGlyphCount(run) > 0 {
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
        }
        // run 위치는 글꼴 매트릭스(장평) 적용 전 좌표다 — 렌더러의 run 상자와 같은 매트릭스를 씌운다.
        let start = position.applying(CTRunGetTextMatrix(run)).x
        guard let stops = attributes[HwpAttributedStringKey.tabLeaderStops] as? [NSNumber] else {
            return (start, width)
        }
        for index in stride(from: 0, to: stops.count - 1, by: 2)
            where CGFloat(truncating: stops[index]) >= start + width - 2
        {
            return stops[index + 1].intValue == 0 ? nil : (start, width)
        }
        return (start, width)
    }
}

extension HwpDrawnLine {
    /// 빈칸에도 그려지는 글자 장식 — 렌더러(`HwpPageLayer`)는 이것들을 글리프가 아니라 run의 폭으로 칠한다.
    private static let blankDecorations = [
        HwpAttributedStringKey.shadeColor, HwpAttributedStringKey.underlineStyle,
        HwpAttributedStringKey.underlineAboveStyle, HwpAttributedStringKey.strikethroughStyle,
        HwpAttributedStringKey.trackInsertUnderline,
    ]

    /// 글자가 없어도 이 줄에 그려지는 것이 있는가 — 탭의 점선, 빈칸에 씌운 음영·밑줄·취소선·삽입 표시.
    var drawsDecorations: Bool {
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).contains { run in
            let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
            if HwpTabLeader.span(of: run, attributes: attributes) != nil {
                return true
            }
            return Self.blankDecorations.contains { attributes[$0] != nil }
                && CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil) > 0
        }
    }
}
