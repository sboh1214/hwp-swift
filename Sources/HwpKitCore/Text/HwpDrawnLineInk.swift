import CoreGraphics
import CoreText
import Foundation

/// 한 줄에 칠해진 자리 (페이지 좌표). 줄 상자가 아니라 그린 것만 센다 — 줄의 빈자리에는 뒤에 놓인 글이 비쳐 보인다.
///
/// 글자의 자리는 (진행 폭 ∪ 획의 폭) × 제 글꼴의 높이고, 글자 위치·첨자로 옮겨진 글자는 그 상자를 옮긴 자리다. 줄의
/// 높이로 재면 옆의 큰 개체나 큰 글자가 키운 빈자리까지 그 글자의 것이 된다 (PR 리뷰). 글꼴의 높이가 줄 상자보다 크면
/// 줄 상자까지다 — 줄 간격이 100%면 그 바깥의 빈자리는 이웃 문단의 글자 위에 놓인다. 옮겨진 글자와 그림자·양각의 사본은
/// 옮긴 자리에서 줄 상자까지다 (PR 리뷰). 기울인 글자나
/// 자간이 좁은 글자는 진행 폭 밖에 그려지고, 진행 폭이 0 이하일 수도 있다 (PR 리뷰). 쌓인 결합 부호나 상자 밖으로 옮겨진
/// 글자처럼 획이 그 높이를 넘으면 획의 상자를 따로 센다 — 획과 띠 사이의 빈자리는 이웃 글의 것이다 (PR 리뷰). 사이가 글자 높이 이하인 글자들은
/// 잇는다: 낱말 사이의 빈칸은 줄의 일부고, 길게 늘어놓은 빈칸은 빈자리다. 채움 없는 탭과 줄 안 개체의 표식은 좁아도 잇지
/// 않는다 — 개체는 제 그리기 명령이 칠한다 (PR 리뷰).
///
/// 글자가 아닌 칠(밑줄·취소선·음영·점선·강조점·그림자)의 자리는 렌더러와 **같은 함수**에서 받는다
/// (`HwpRunDecorationLines`·`HwpGlyphAdornments`·`HwpTabLeader`) — 여기서 따로 어림하면 큰 개체 옆의 밑줄처럼 멀리 그려진
/// 것을 놓친다 (PR 리뷰).
struct HwpDrawnLineInk {
    /// 칠한 자리와, 그것이 제 글자에서 오른쪽으로 밀린 거리 (그림자·양각의 사본). 위에 그려지는 것이 앞이다: 렌더러
    /// (`HwpPageLayer.drawRun`)는 run마다 사본들과 글자를 차례로 그리므로, 뒤 run의 그림자가 앞 run의 글자를 덮는다 (PR 리뷰).
    /// 음영은 맨 아래고, 선과 강조점은 맨 위다 (`Decorations`).
    private var paints: [(rect: CGRect, shift: CGFloat, order: Int)] = []

    var rects: [CGRect] {
        paints.map(\.rect)
    }

    /// 이 자리에 칠한 것이 제 글자에서 오른쪽으로 밀린 거리. 빈자리면 nil이다.
    func shift(at point: CGPoint) -> CGFloat? {
        paints.first { $0.rect.contains(point) }?.shift
    }

    /// 칠한 자리의 세로 범위 — 베이스라인에서 위·아래로 잰다.
    private struct Band: Equatable {
        var ascent: CGFloat
        var descent: CGFloat
        /// 글자 위치 (양수 = 위)
        var offset: CGFloat = 0
        /// 사본이 오른쪽으로 밀린 거리
        var shift: CGFloat = 0
        /// 그리는 차례 — 클수록 위다. 사본이 없는 run들은 앞 run과 같은 차례다.
        var order = 0

        var height: CGFloat {
            ascent + descent
        }
    }

    /// 줄의 한 자리 — 칠한 글자이거나, 글자들을 잇지 않는 빈틈(`extent`가 nil)이다.
    private struct Mark {
        /// 진행 폭의 시작
        let start: CGFloat
        let extent: ClosedRange<CGFloat>?
        let band: Band
        /// 획이 띠의 높이를 넘는 글자의 획의 상자
        var overhang: (extent: ClosedRange<CGFloat>, band: Band)?
    }

    init(line: HwpDrawnLine, in attributedString: NSAttributedString) {
        let text = attributedString.string as NSString
        // 재조판된 줄은 문자열이 0부터인 부분 복사본이다.
        let shift = line.stringRange.location - CTLineGetStringRange(line.line).location
        let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
        // 글자들과, 그림자·양각이 옮겨 그리는 사본들. 사본이 없는 run은 그 층에서 빈틈이다.
        var layers: [(marks: [Mark], shift: CGFloat)] = [([], 0)]
        var order = 0
        for run in runs {
            let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
            guard let extent = line.advance(of: run) else { continue }
            let drawsGlyphs = HwpDrawnTextLayout.drawsGlyphs(run)
            let copies = drawsGlyphs ? [.zero] + HwpGlyphAdornments.copyOffsets(of: attributes) : []
            for layer in layers.indices.dropFirst(copies.count)
                where extent.lowerBound < extent.upperBound
            {
                layers[layer].marks.append(Mark(
                    start: extent.lowerBound + layers[layer].shift, extent: nil,
                    band: Band(ascent: 0, descent: 0)
                ))
            }
            guard drawsGlyphs else { continue }
            paints += HwpGlyphAdornments.emphasisDots(
                of: run, attributes: attributes, lineOrigin: CGPoint(x: line.baselineOrigin.x, y: 0)
            ).map { ($0.offsetBy(dx: 0, dy: line.baselineOrigin.y - $0.minY - $0.maxY), 0, .max) }
            let raised = (attributes[HwpAttributedStringKey.glyphBaselineOffset] as? NSNumber)
                .map { CGFloat($0.doubleValue) } ?? 0
            // 사본들을 차례로 그린 뒤 글자를 그린다.
            let copyOrder = order
            order += copies.count > 1 ? copies.count : 0
            for (layer, copy) in copies.enumerated() {
                if layer == layers.count {
                    layers.append(([], 0))
                }
                layers[layer].shift = copy.dx
                var band = Self.band(of: run, in: line, offset: raised - copy.dy)
                band.shift = copy.dx
                band.order = layer == 0 ? order : copyOrder + layer
                let originX = line.baselineOrigin.x + copy.dx
                layers[layer].marks += Self.marks(of: run, band: band, originX: originX) { index in
                    let location = index + shift
                    guard location >= 0, location < text.length else { return nil }
                    return text.character(at: location)
                }
            }
        }
        for (marks, _) in layers {
            for overhang in marks.compactMap(\.overhang) {
                append(overhang.extent, band: overhang.band, line: line)
            }
            join(marks.sorted { $0.start < $1.start }, line: line)
        }
        let decorations = Self.decorations(of: line)
        paints += decorations.strokes.map { ($0, 0, .max) }
        paints.sort { $0.order > $1.order }
        paints += decorations.shades.map { ($0, 0, .min) }
    }

    /// 글꼴의 높이 — 위로 `offset`만큼 옮긴 자리에서 줄 상자를 넘는 몫은 뺀다. 온통 상자 밖이면 높이가 0 이하다.
    private static func band(
        of run: CTRun, in line: HwpDrawnLine, offset: CGFloat = 0
    ) -> Band {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        _ = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil)
        let anchor = line.baselineOrigin.y - line.boxTop - offset
        return Band(
            ascent: min(ascent, anchor), descent: min(descent, line.boxHeight - anchor),
            offset: offset
        )
    }

    /// 글자 장식이 칠하는 자리. 렌더러(`HwpPageLayer.drawDecoratedLine`)가 글자들(그림자의 사본 포함)보다 먼저 칠하는 것과
    /// 나중에 긋는 것을 가른다 — 그림자 위에 그은 선을 누르면 그림자를 드리운 글자가 아니라 선을 그은 자리의 글자다 (PR 리뷰).
    struct Decorations {
        /// 음영·메모 괄호와, 장식한 글자의 띠 (`decorationBand`)
        var shades: [CGRect] = []
        /// 밑줄·취소선·삽입 표시·탭의 점선
        var strokes: [CGRect] = []

        var isEmpty: Bool {
            shades.isEmpty && strokes.isEmpty
        }
    }

    /// 글자가 옮겨져도 음영과 줄은 제자리에, 빈칸과 줄 안 개체의 자리에도 칠해진다 (PR 리뷰).
    /// 줄 끝에 남은 빈칸도 그렇다: 하이라이트(`selectionRect`)에서는 빠지지만 장식은 거기까지 그려진다.
    static func decorations(of line: HwpDrawnLine) -> Decorations {
        let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
        guard runs.contains(where: HwpDrawnLine.isDecorated) else { return Decorations() }
        let attributes = runs.map(HwpRunDecorationLines.attributes)
        let origin = CGPoint(x: line.baselineOrigin.x, y: 0)
        let lineEnd = HwpRunDecorationLines.lineEndEdge(
            of: line.line, runs: runs, attributes: attributes, lineOrigin: origin
        )
        let reference = HwpDrawnTextLayout.underlineReference(
            of: line.line, endsParagraph: line.endsParagraph
        )
        let fonts = HwpRunDecorationLines.msWordStrikethroughFonts(of: runs, attributes: attributes)
        let spans = HwpRunDecorationLines.lineShapeSpans(
            of: runs, attributes: attributes, lineOrigin: origin, lineEnd: lineEnd
        )
        // 메모 앵커의 괄호는 잇닿은 run들 가운데 가장 큰 음영만큼 높다.
        let brackets = HwpRunDecorationLines.memoAnchors(
            of: runs, attributes: attributes, lineOrigin: origin, lineEnd: lineEnd
        ).flatMap(\.brackets).map {
            $0.offsetBy(dx: 0, dy: line.baselineOrigin.y - $0.minY - $0.maxY)
        }
        var decorations = Decorations(shades: brackets)
        for index in runs.indices where HwpDrawnLine.isDecorated(runs[index]) {
            var bounds = HwpRunDecorationLines.runBounds(of: runs[index], lineOrigin: origin)
            lineEnd?.adjust(&bounds)
            let strokes = HwpRunDecorationLines.strokes(
                of: attributes[index], reference: reference, msWordFont: fonts[index]
            )
            // 점선·물결은 잇닿은 run들에 걸쳐 한 번에 그려지고, 끝의 원·물결은 그 폭을 조금 넘는다.
            if let span = spans[index], span.width > minimumWidth {
                decorations.strokes += strokes.compactMap {
                    $0.bounds(over: span, baseline: line.baselineOrigin.y)
                }
            }
            guard bounds.width > minimumWidth else { continue }
            // 줄을 키운 개체 옆의 밑줄은 글자에서 멀리 그어진다 — 그 사이는 빈자리라 띠를 선까지 늘리지 않는다 (PR 리뷰).
            func rect(_ band: Band) -> CGRect {
                Self.rect(bounds.minX ... bounds.maxX, band: band, line: line)
            }
            var extents = strokes.compactMap { $0.extent(width: bounds.width) }
            if let leader = HwpTabLeader.span(of: runs[index], attributes: attributes[index]) {
                extents.append(leader.extent)
            }
            decorations.strokes += extents.map {
                rect(Band(ascent: $0.upperBound, descent: -$0.lowerBound))
            }
            if let band = decorationBand(of: runs[index], attributes[index], in: line) {
                decorations.shades.append(rect(band))
            }
        }
        return decorations
    }

    /// 이보다 좁은 장식은 칠한 것이 아니다 — 폭 0인 컨트롤 표식이다. 폭은 렌더러가 칠하는 자리로 잰다: 진행 폭이 음수면
    /// 거꾸로 간 자리에 칠해진다 (PR 리뷰).
    private static let minimumWidth: CGFloat = 0.001

    /// 장식한 run의 띠 — 글꼴의 높이와 음영이다. 선들은 따로 센다. 줄 안 개체의 표식과 옮겨진 글자가 떠난 자리에는 글자가
    /// 없으므로 음영만이고 (글꼴의 높이가 아니라 글자 크기만큼 칠해진다 — `HwpRunDecorationLines.shadeBounds`, PR 리뷰), 음영도 없으면
    /// 선 말고 칠한 것이 없다. 탭의 점선은 글자가 옮겨져도 제자리에 그려진다.
    private static func decorationBand(
        of run: CTRun, _ attributes: [NSAttributedString.Key: Any], in line: HwpDrawnLine
    ) -> Band? {
        let offset = attributes[HwpAttributedStringKey.glyphBaselineOffset] as? NSNumber
        let paints = HwpDrawnTextLayout.drawsGlyphs(run) && offset?.doubleValue ?? 0 == 0
            || HwpTabLeader.span(of: run, attributes: attributes) != nil
        let glyphs = band(of: run, in: line)
        guard attributes[HwpAttributedStringKey.shadeColor] != nil else {
            return paints ? glyphs : nil
        }
        let bounds = HwpRunDecorationLines.shadeBounds(
            of: run, attributes: attributes, lineOrigin: .zero
        )
        let shade = Band(ascent: bounds.maxY, descent: -bounds.minY)
        return paints ? Band(
            ascent: max(glyphs.ascent, shade.ascent), descent: max(glyphs.descent, shade.descent)
        ) : shade
    }

    /// run의 글리프들 — 빈칸은 뺀다.
    private static func marks(
        of run: CTRun, band: Band, originX: CGFloat,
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
            let start = originX + positions[glyph].applying(matrix).x
            let end = start + advances[glyph].width
            let character = character(indices[glyph])
            if character == 9 {
                return Mark(start: min(start, end), extent: nil, band: band)
            }
            guard !(character.flatMap(Unicode.Scalar.init)?.properties.isWhitespace ?? false) else {
                return nil
            }
            let extent = min(start, end) ... max(start, end)
            let ink = CTRunGetImageBounds(run, nil, CFRange(location: glyph, length: 1))
            guard !ink.isNull, ink.width > 0 else {
                return Mark(start: extent.lowerBound, extent: extent, band: band)
            }
            let stroke = originX + ink.minX ... originX + ink.maxX
            let isTall = ink.maxY > band.ascent || -ink.minY > band.descent
            return Mark(
                start: extent.lowerBound,
                extent: min(extent.lowerBound, stroke.lowerBound)
                    ... max(extent.upperBound, stroke.upperBound),
                band: band, overhang: isTall ? (stroke, Band(
                    ascent: ink.maxY, descent: -ink.minY, offset: band.offset, shift: band.shift,
                    order: band.order
                )) : nil
            )
        }
    }

    /// 왼쪽부터 늘어놓은 자리들을 이어 담는다. 옮겨진 글자가 떠난 자리는 옆 글자들이 메우지 않고, 높이가 다른 글자들
    /// 사이는 낮은 쪽만큼만 메운다.
    private mutating func join(_ marks: [Mark], line: HwpDrawnLine) {
        var open: (extent: ClosedRange<CGFloat>, band: Band)?
        for mark in marks {
            if let extent = mark.extent, let current = open,
               current.band.offset == mark.band.offset, current.band.shift == mark.band.shift,
               extent.lowerBound <= current.extent.upperBound
               + max(current.band.height, mark.band.height)
            {
                if current.band == mark.band {
                    open?.extent = min(current.extent.lowerBound, extent.lowerBound)
                        ... max(current.extent.upperBound, extent.upperBound)
                    continue
                }
                if current.extent.upperBound < extent.lowerBound {
                    var between = current.band
                    between.ascent = min(between.ascent, mark.band.ascent)
                    between.descent = min(between.descent, mark.band.descent)
                    between.order = min(between.order, mark.band.order)
                    append(current.extent.upperBound ... extent.lowerBound, band: between, line: line)
                }
            }
            if let current = open {
                append(current.extent, band: current.band, line: line)
            }
            open = mark.extent.map { ($0, mark.band) }
        }
        if let current = open {
            append(current.extent, band: current.band, line: line)
        }
    }

    private mutating func append(
        _ extent: ClosedRange<CGFloat>, band: Band, line: HwpDrawnLine
    ) {
        guard band.height > 0 else { return }
        paints.append((Self.rect(extent, band: band, line: line), band.shift, band.order))
    }

    private static func rect(
        _ extent: ClosedRange<CGFloat>, band: Band, line: HwpDrawnLine
    ) -> CGRect {
        CGRect(
            x: extent.lowerBound, y: line.baselineOrigin.y - band.ascent - band.offset,
            width: extent.upperBound - extent.lowerBound, height: band.height
        )
    }
}

extension HwpDrawnLine {
    /// 빈칸에도 그려지는 글자 장식 — 렌더러(`HwpPageLayer`)는 이것들을 글리프가 아니라 run의 폭으로 칠한다.
    private static let blankDecorations = [
        HwpAttributedStringKey.shadeColor, HwpAttributedStringKey.underlineStyle,
        HwpAttributedStringKey.underlineAboveStyle, HwpAttributedStringKey.strikethroughStyle,
        HwpAttributedStringKey.trackInsertUnderline,
    ]

    /// 글리프 밖에 무언가를 덧그리는 것들
    private static let adornments = blankDecorations + [
        HwpAttributedStringKey.tabLeader, HwpAttributedStringKey.emphasisMark,
        HwpAttributedStringKey.shadowColor, HwpAttributedStringKey.reliefStyle,
        HwpAttributedStringKey.glyphBaselineOffset,
    ]

    /// `range`에 빈칸에도 그려질 수 있는 장식이 있는가 — 조판하지 않고 속성만 본다 (`drawsDecorations`).
    static func mayDrawDecorations(_ text: NSAttributedString, in range: NSRange) -> Bool {
        holds(blankDecorations + [HwpAttributedStringKey.tabLeader], text, in: range)
    }

    /// 글자가 없어도 이 줄에 그려지는 것이 있는가 — 탭의 점선, 빈칸에 씌운 음영·밑줄·취소선·삽입 표시.
    var drawsDecorations: Bool {
        !HwpDrawnLineInk.decorations(of: self).isEmpty
    }

    /// 글자의 획이 그려지는 자리 (페이지 좌표) — 글리프만 센다 (`isAdorned`).
    var glyphBounds: CGRect {
        let ink = CTLineGetImageBounds(line, nil)
        guard !ink.isNull else { return .null }
        return CGRect(
            x: baselineOrigin.x + ink.minX, y: baselineOrigin.y - ink.maxY,
            width: ink.width, height: ink.height
        )
    }

    /// 글리프를 옮겨 그리거나 그 밖에 무언가를 덧그리는 글인가 — 조판하지 않고 속성만 본다.
    static func isAdorned(_ attributedString: NSAttributedString) -> Bool {
        holds(
            adornments, attributedString, in: NSRange(location: 0, length: attributedString.length)
        )
    }

    /// `range`에 `keys` 가운데 하나라도 달려 있는가
    private static func holds(
        _ keys: [NSAttributedString.Key], _ text: NSAttributedString, in range: NSRange
    ) -> Bool {
        keys.contains { key in
            var found = false
            text.enumerateAttribute(
                key, in: range, options: .longestEffectiveRangeNotRequired
            ) { value, _, stop in
                found = value != nil
                stop.pointee = ObjCBool(found)
            }
            return found
        }
    }

    /// 빈칸에도 그려지는 장식이 있는 run인가
    fileprivate static func isDecorated(_ run: CTRun) -> Bool {
        let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
        return blankDecorations.contains { attributes[$0] != nil }
            || HwpTabLeader.span(of: run, attributes: attributes) != nil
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
