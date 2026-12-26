import CoreGraphics
import CoreText
import Foundation

/// 한 줄에 칠해진 자리 (페이지 좌표). 줄 상자가 아니라 그린 것만 센다 — 줄의 빈자리에는 뒤에 놓인 글이 비쳐 보인다.
///
/// 글자의 자리는 (진행 폭 ∪ 획의 폭) × 줄 상자 높이고, 글자 위치·첨자로 옮겨진 글자는 그 상자를 옮긴 자리다. 기울인 글자나
/// 자간이 좁은 글자는 진행 폭 밖에 그려지고, 진행 폭이 0 이하일 수도 있다 (PR 리뷰). 사이가 줄 높이 이하인 글자들은
/// 잇는다: 낱말 사이의 빈칸은 줄의 일부고, 길게 늘어놓은 빈칸은 빈자리다. 채움 없는 탭과 줄 안 개체의 표식은 좁아도 잇지
/// 않는다 — 개체는 제 그리기 명령이 칠한다 (PR 리뷰).
struct HwpDrawnLineInk {
    private(set) var rects: [CGRect] = []
    /// 글자 위치·첨자로 옮겨진 글자가 있는가
    private(set) var isShifted = false

    func contains(_ point: CGPoint) -> Bool {
        rects.contains { $0.contains(point) }
    }

    /// 줄의 한 자리 — 칠한 글자이거나, 글자들을 잇지 않는 빈틈(`extent`가 nil)이다.
    private struct Mark {
        /// 진행 폭의 시작
        let start: CGFloat
        let extent: ClosedRange<CGFloat>?
        /// 글자 위치 (양수 = 위)
        var offset: CGFloat = 0
    }

    init(line: HwpDrawnLine, in attributedString: NSAttributedString) {
        let text = attributedString.string as NSString
        // 재조판된 줄은 문자열이 0부터인 부분 복사본이다.
        let shift = line.stringRange.location - CTLineGetStringRange(line.line).location
        var marks: [Mark] = []
        for run in CTLineGetGlyphRuns(line.line) as? [CTRun] ?? [] {
            let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
            guard let extent = line.advance(of: run) else { continue }
            guard HwpDrawnTextLayout.drawsGlyphs(run) else {
                if extent.lowerBound < extent.upperBound {
                    marks.append(Mark(start: extent.lowerBound, extent: nil))
                }
                continue
            }
            // 글자가 옮겨져도 음영과 줄은 제자리에, 빈칸에도 칠해진다.
            if HwpDrawnLine.paintsBlanks(run) {
                append(extent, offset: 0, line: line)
            }
            let offset = (attributes[HwpAttributedStringKey.glyphBaselineOffset] as? NSNumber)
                .map { CGFloat($0.doubleValue) } ?? 0
            marks += Self.marks(of: run, offset: offset, line: line) { index in
                let location = index + shift
                guard location >= 0, location < text.length else { return nil }
                return text.character(at: location)
            }
        }
        isShifted = marks.contains { $0.offset != 0 }
        join(marks.sorted { $0.start < $1.start }, line: line)
    }

    /// run의 글리프들 — 빈칸은 뺀다.
    private static func marks(
        of run: CTRun, offset: CGFloat, line: HwpDrawnLine,
        character: (CFIndex) -> unichar?
    ) -> [Mark] {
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
        return (0 ..< count).compactMap { glyph in
            let start = line.baselineOrigin.x + positions[glyph].applying(matrix).x
            let end = start + advances[glyph].width
            let character = character(indices[glyph])
            if character == 9 {
                return Mark(start: min(start, end), extent: nil)
            }
            guard !(character.flatMap(Unicode.Scalar.init)?.properties.isWhitespace ?? false) else {
                return nil
            }
            var extent = min(start, end) ... max(start, end)
            let ink = CTRunGetImageBounds(run, nil, CFRange(location: glyph, length: 1))
            if !ink.isNull, ink.width > 0 {
                extent = min(extent.lowerBound, line.baselineOrigin.x + ink.minX)
                    ... max(extent.upperBound, line.baselineOrigin.x + ink.maxX)
            }
            return Mark(start: min(start, end), extent: extent, offset: offset)
        }
    }

    /// 왼쪽부터 늘어놓은 자리들을 이어 담는다. 옮겨진 글자가 떠난 자리는 옆 글자들이 메우지 않는다.
    private mutating func join(_ marks: [Mark], line: HwpDrawnLine) {
        let gap = line.ascent + line.descent
        var open: (extent: ClosedRange<CGFloat>, offset: CGFloat)?
        for mark in marks {
            if let extent = mark.extent, let current = open, current.offset == mark.offset,
               extent.lowerBound <= current.extent.upperBound + gap
            {
                open?.extent = min(current.extent.lowerBound, extent.lowerBound)
                    ... max(current.extent.upperBound, extent.upperBound)
                continue
            }
            if let current = open {
                append(current.extent, offset: current.offset, line: line)
            }
            open = mark.extent.map { ($0, mark.offset) }
        }
        if let current = open {
            append(current.extent, offset: current.offset, line: line)
        }
    }

    private mutating func append(
        _ extent: ClosedRange<CGFloat>, offset: CGFloat, line: HwpDrawnLine
    ) {
        rects.append(CGRect(
            x: extent.lowerBound, y: line.baselineOrigin.y - line.ascent - offset,
            width: extent.upperBound - extent.lowerBound, height: line.ascent + line.descent
        ))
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
    fileprivate static func paintsBlanks(_ run: CTRun) -> Bool {
        let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
        if HwpTabLeader.span(of: run, attributes: attributes) != nil {
            return true
        }
        return blankDecorations.contains { attributes[$0] != nil }
            && CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil) > 0
    }

    /// run의 진행 폭 (페이지 좌표). 글리프가 없으면 nil.
    fileprivate func advance(of run: CTRun) -> ClosedRange<CGFloat>? {
        guard CTRunGetGlyphCount(run) > 0 else { return nil }
        let width = CGFloat(
            CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil)
        )
        var position = CGPoint.zero
        CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
        let start = baselineOrigin.x + position.applying(CTRunGetTextMatrix(run)).x
        return start ... start + max(0, width)
    }
}
