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
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).contains(where: Self.paintsBlanks)
    }

    /// 빈칸에도 무언가 그려지는 run인가
    private static func paintsBlanks(_ run: CTRun) -> Bool {
        let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
        if HwpTabLeader.span(of: run, attributes: attributes) != nil {
            return true
        }
        return blankDecorations.contains { attributes[$0] != nil }
            && CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil) > 0
    }

    /// 음영이 칠해진 가로 범위들 (페이지 좌표) — 글자 위치·첨자로 글자가 옮겨져도 음영은 제자리다.
    var shadedSpans: [ClosedRange<CGFloat>] {
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
            let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any]
            let everything = CFRange(location: 0, length: 0)
            let width = CGFloat(CTRunGetTypographicBounds(run, everything, nil, nil, nil))
            guard attributes?[HwpAttributedStringKey.shadeColor] != nil, width > 0,
                  CTRunGetGlyphCount(run) > 0
            else { return nil }
            var position = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
            let start = baselineOrigin.x + position.applying(CTRunGetTextMatrix(run)).x
            return start ... start + width
        }
    }

    /// 이 줄에서 글자나 장식이 칠해진 가로 범위들 (페이지 좌표, 왼쪽부터). 사이가 `gap` 이하인 것은 잇는다 — 낱말 사이의
    /// 빈칸은 줄의 일부고, 채움 없는 탭과 길게 늘어놓은 빈칸은 빈자리다.
    func paintedSpans(
        in attributedString: NSAttributedString, joining gap: CGFloat
    ) -> [ClosedRange<CGFloat>] {
        let text = attributedString.string as NSString
        // 재조판된 줄은 문자열이 0부터인 부분 복사본이다.
        let shift = stringRange.location - CTLineGetStringRange(line).location
        func isBlank(_ index: CFIndex) -> Bool {
            let location = index + shift
            guard location >= 0, location < text.length else { return false }
            return Unicode.Scalar(text.character(at: location))?.properties.isWhitespace ?? false
        }
        var spans: [ClosedRange<CGFloat>] = []
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            let everything = CFRange(location: 0, length: 0)
            var indices = [CFIndex](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            CTRunGetStringIndices(run, everything, &indices)
            CTRunGetPositions(run, everything, &positions)
            CTRunGetAdvances(run, everything, &advances)
            // 글리프 위치는 글꼴 매트릭스(장평) 적용 전 좌표고 진행 폭은 적용 후다.
            let matrix = CTRunGetTextMatrix(run)
            let paintsBlanks = indices.contains(where: isBlank) && Self.paintsBlanks(run)
            for glyph in 0 ..< count where paintsBlanks || !isBlank(indices[glyph]) {
                let start = baselineOrigin.x + positions[glyph].applying(matrix).x
                let end = start + advances[glyph].width
                spans.append(min(start, end) ... max(start, end))
            }
        }
        return spans.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { joined, span in
            guard let last = joined.last, span.lowerBound <= last.upperBound + gap else {
                return joined.append(span)
            }
            joined[joined.count - 1] = last.lowerBound ... max(last.upperBound, span.upperBound)
        }
    }
}
