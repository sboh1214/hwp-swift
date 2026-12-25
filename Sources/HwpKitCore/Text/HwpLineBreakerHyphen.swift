import CoreGraphics
import CoreText
import Foundation

// MARK: - 하이픈 (제어 문자 24)

/// 하이픈(제어 문자 24)의 줄 나눔과 줄 끝 "-".
///
/// 조판 문자열에는 하이픈이 글자로 없다. 빌더가 하이픈 **바로 앞 글자**에
/// `HwpAttributedStringKey.softHyphen`(그릴 "-")을 달고, 이 코어가 그 표식을 읽어 나눌 자리와 줄 끝
/// "-"를 정한다. 그래서 표시·복사·검색 문자열과 편집기의 글자 자리는 하이픈이 없을 때와 같다.
///
/// 규칙은 한글 12.30.0에서 줄 폭을 0.25pt씩 바꿔 가며 쟀다 (2026-12-25, 줄 캐시 없는 HWPX, Menlo 10pt:
/// 글자 6.02pt·빈칸 5pt, h는 "-"의 폭 6.02pt):
/// - 하이픈 자리에서 줄을 나눌 수 있고, 거기서 끝난 줄에 "-"를 그린다. 앞부분 + h가 줄에 들어야 한다.
/// - 하이픈을 지나 놓이는 낱말도 h를 더한 폭이 줄에 들어야 한다. "-"를 그리지 않아도 그렇다
///   (`aabbcc~dd`는 48.2pt가 아니라 54.2pt부터 한 줄이다). 하이픈이 여럿이어도 h는 하나이고, 다음
///   빈칸에서 사라진다. 한글 음절처럼 낱말 안에서 나뉘는 글자도 같다.
/// - 빈칸·줄 끝·문단 끝 앞의 하이픈은 낱말의 폭에만 h를 더한다. 마침표처럼 줄 머리에 올 수 없는 글자
///   앞의 하이픈에서는 "-" 없이 줄이 나뉜다.
/// - 그렇게 해서 자리가 없으면 h 없이 드는 앞자리(하이픈 자리면 "-" 없이)에서 나눈다. "-"를 그리지
///   못한 하이픈은 다음 줄로 넘어가 그 줄 첫 낱말의 폭에 h를 더한다 (`aaaa~bbbb`는 24.5pt에서
///   `aaaa`·`bbb`·`b`다).
/// - 표 셀에서도, 라틴 낱말 나눔 설정(낱말·글자·하이픈)이 달라도 같다.
extension HwpLineBreaker {
    /// 줄 끝에 그릴 "-".
    struct LineEndHyphen {
        /// 하이픈 자신의 글자 모양으로 만든 "-" 한 글자
        let string: NSAttributedString
        /// "-"까지의 줄 폭 — 앞 글자에는 자간이 없고 줄 끝 빈칸(`aa ~bb`의 빈칸)은 든다.
        let lineWidth: CGFloat
    }

    /// 줄 `range`의 끝에 그릴 "-". 하이픈에서 끝나지 않았거나 "-"가 들어가지 않으면 nil.
    ///
    /// 문자열 끝에서 끝난 줄은 문단이 다음 단·쪽으로 이어지는 조각일 때만 그린다.
    static func lineEndHyphen(
        of range: CFRange,
        typesetter: CTTypesetter,
        in attributedString: NSAttributedString,
        containerWidth: CGFloat
    ) -> LineEndHyphen? {
        let end = range.location + range.length
        guard range.length > 0, let hyphen = softHyphen(before: end, in: attributedString),
              hyphen.attribute(
                  HwpAttributedStringKey.hiddenSoftHyphen, at: 0, effectiveRange: nil
              ) == nil
        else { return nil }
        if end >= attributedString.length, attributedString.attribute(
            HwpAttributedStringKey.continuedParagraphFragment, at: end - 1, effectiveRange: nil
        ) == nil {
            return nil
        }
        return fittingHyphen(hyphen, line: range, scale: HyphenScale(
            start: range.location, typesetter: typesetter, attributedString: attributedString,
            containerWidth: containerWidth
        ))
    }

    /// 하이픈 줄의 오른쪽·가운데 정렬 — 한글은 "-"까지를 줄의 폭으로 맞춘다.
    static func lineEndHyphenAligned(
        _ origins: [CGPoint],
        lines: [CTLine],
        typesetter: CTTypesetter,
        in attributedString: NSAttributedString,
        containerWidth: CGFloat
    ) -> [CGPoint] {
        var adjusted = origins
        for index in origins.indices where index < lines.count {
            let range = CTLineGetStringRange(lines[index])
            guard let hyphen = lineEndHyphen(
                      of: range, typesetter: typesetter, in: attributedString,
                      containerWidth: containerWidth
                  ),
                  let alignment = textAlignment(
                      of: paragraphStyle(in: attributedString, at: range.location)
                  ),
                  alignment == .center || alignment == .right
            else { continue }
            let available = lineAvailableWidth(
                at: range.location, containerWidth: containerWidth, in: attributedString
            )
            let rest = max(0, available - hyphen.lineWidth)
            adjusted[index].x = lineHeadIndent(at: range.location, in: attributedString)
                + (alignment == .right ? rest : rest / 2)
        }
        return adjusted
    }

    /// `range`에 하이픈 표식이 있는지 — 없는 문단(거의 전부)은 아래 규칙을 건너뛴다.
    static func containsSoftHyphen(
        in attributedString: NSAttributedString, range: NSRange
    ) -> Bool {
        guard range.length > 0 else { return false }
        var found = false
        attributedString.enumerateAttribute(
            HwpAttributedStringKey.softHyphen, in: range,
            options: .longestEffectiveRangeNotRequired
        ) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// CoreText가 나눈 줄 `range`를 하이픈 규칙으로 다시 나눈 길이. 그대로 두면 nil.
    ///
    /// `previous`는 바로 앞 줄이다. 그 줄이 "-" 없이 하이픈에서 끝났으면 이 줄 첫 낱말에 h가 더해진다.
    /// 앞 줄을 모르면(쪽·단을 넘어온 조각의 첫 줄) 더하지 않는다.
    ///
    /// CoreText는 하이픈을 모르므로 두 방향으로 틀린다. 다음 낱말을 하이픈까지 더 담을 수 있는 줄을 일찍
    /// 끝내고(늘린다), h를 더하면 넘치는 낱말을 담는다(줄인다).
    static func softHyphenBreak(
        of range: CFRange, after previous: CTLine?, context: RefitContext
    ) -> Int? {
        let scale = HyphenScale(
            start: range.location, typesetter: context.typesetter,
            attributedString: context.attributedString, containerWidth: context.lineWidth
        )
        let naturalEnd = range.location + range.length
        // 줄이 닿을 수 있는 가장 먼 자리. 그 안에 하이픈이 없으면 CoreText의 줄이 맞다.
        let reach = min(
            max(naturalEnd, range.location + CTTypesetterSuggestClusterBreakWithOffset(
                context.typesetter, range.location, Double(scale.available), Double(scale.offset)
            )),
            context.attributedString.length
        )
        var marks = scale.softHyphens(upTo: reach)[...]
        if let previous, softHyphen(before: range.location, in: context.attributedString) != nil,
           lineEndHyphen(
               of: CTLineGetStringRange(previous), typesetter: context.typesetter,
               in: context.attributedString, containerWidth: context.lineWidth
           ) == nil
        {
            marks = [range.location] + marks
        }
        while let first = marks.first {
            let word = scale.word(around: first, reach: reach)
            let inWord = marks.prefix { $0 <= word.upperBound }
            marks = marks.dropFirst(inWord.count)
            if word.isEmpty || word.upperBound <= naturalEnd
                && scale.fits(word.upperBound, hyphens: inWord, countingLast: true)
            {
                continue
            }
            let end = scale.lineEnd(in: word, hyphens: inWord, reach: reach)
            return end == naturalEnd ? nil : end - range.location
        }
        return nil
    }

    /// `end` 바로 앞 글자의 하이픈 표식.
    private static func softHyphen(
        before end: Int, in attributedString: NSAttributedString
    ) -> NSAttributedString? {
        guard end > 0, end <= attributedString.length else { return nil }
        return attributedString.attribute(
            HwpAttributedStringKey.softHyphen, at: end - 1, effectiveRange: nil
        ) as? NSAttributedString
    }

    /// 줄 `line` 뒤에 "-"가 들어가면 그 값.
    ///
    /// 들어가는지는 앞 글자의 자간까지 넣은 폭으로 정하고, 그릴 때는 그 자간을 뺀다 (한글 실측: 자간
    /// +20% `aa~`는 20.47pt = 14.45 + 6.02부터, −20%는 15.65pt부터).
    private static func fittingHyphen(
        _ hyphen: NSAttributedString, line: CFRange, scale: HyphenScale
    ) -> LineEndHyphen? {
        let text = CGFloat(CTLineGetTypographicBounds(
            CTTypesetterCreateLineWithOffset(scale.typesetter, line, Double(scale.offset)),
            nil, nil, nil
        ))
        let advance = scale.advance(of: hyphen)
        guard text + advance <= scale.available + lineEndTolerance else { return nil }
        let string = scale.attributedString.string as NSString
        let last = line.location + line.length - 1
        let isSpaced = scale.attributedString.length <= HwpLetterSpacing.coreTextSpacingLengthLimit
            && !HwpLetterSpacing.isLineEndWhitespace(string.character(at: last))
        let spacing = isSpaced ? HwpLetterSpacing.lineEndSpacing(
            in: scale.attributedString, range: NSRange(location: line.location, length: line.length)
        ) : 0
        return LineEndHyphen(string: hyphen, lineWidth: text - spacing + advance)
    }

    /// 줄 하나를 하이픈 규칙으로 잴 때의 잣대. 자리는 모두 문자열 위치다.
    private struct HyphenScale {
        let start: Int
        let typesetter: CTTypesetter
        let attributedString: NSAttributedString
        let available: CGFloat
        /// 줄 머리 들여쓰기 — 탭 자리의 기준이라 줄을 이 자리에서 잰다 (`lineEndSpacingBreak`).
        let offset: CGFloat
        private let string: NSString

        init(
            start: Int, typesetter: CTTypesetter, attributedString: NSAttributedString,
            containerWidth: CGFloat
        ) {
            self.start = start
            self.typesetter = typesetter
            self.attributedString = attributedString
            string = attributedString.string as NSString
            available = lineAvailableWidth(
                at: start, containerWidth: containerWidth, in: attributedString
            )
            offset = lineHeadIndent(at: start, in: attributedString)
        }

        func advance(of hyphen: NSAttributedString) -> CGFloat {
            CGFloat(CTLineGetTypographicBounds(
                CTLineCreateWithAttributedString(hyphen), nil, nil, nil
            ))
        }

        /// 줄 시작부터 `end`까지의 하이픈 자리 (표식이 붙은 글자의 끝), 앞에서부터. 표식 값이 같은 이웃
        /// 글자(`a~b~c`)는 한 범위로 합쳐져 나오므로 글자 묶음마다 센다.
        func softHyphens(upTo end: Int) -> [Int] {
            var ends: [Int] = []
            guard end > start else { return ends }
            attributedString.enumerateAttribute(
                HwpAttributedStringKey.softHyphen,
                in: NSRange(location: start, length: end - start)
            ) { value, range, _ in
                guard value != nil else { return }
                var location = range.location
                while location < NSMaxRange(range) {
                    location = NSMaxRange(string.rangeOfComposedCharacterSequence(at: location))
                    if location <= end {
                        ends.append(location)
                    }
                }
            }
            return ends
        }

        /// 하이픈 `location`이 든 낱말 — 줄 안에서 빈칸·탭·줄 나눔 사이. `reach` 바로 뒤까지만 찾는다
        /// (빈칸 없는 긴 문단에서 줄마다 문단 끝까지 훑지 않는다).
        func word(around location: Int, reach: Int) -> Range<Int> {
            var lower = location
            while lower > start, !endsWord(string.character(at: lower - 1)) {
                lower -= 1
            }
            var upper = location
            while upper < min(string.length, reach + 1), !endsWord(string.character(at: upper)) {
                upper += 1
            }
            return lower ..< upper
        }

        private func endsWord(_ unit: UniChar) -> Bool {
            unit == 0x20 || unit == 0x09 || HwpLineAdvance.isParagraphSeparator(unit)
        }

        /// `end`에서 "-" 없이 끝낸 줄이 드는지 — 낱말의 하이픈을 이미 지났으면 h를 더해 잰다.
        /// `countingLast`이면 `end` 자리의 하이픈도 지난 것으로 본다.
        func fits(_ end: Int, hyphens: ArraySlice<Int>, countingLast: Bool = false) -> Bool {
            let passed = hyphens.last { $0 < end || countingLast && $0 == end }
                .flatMap { softHyphen(before: $0, in: attributedString) }
            let line = CTTypesetterCreateLineWithOffset(
                typesetter, CFRange(location: start, length: end - start), Double(offset)
            )
            let excess = min(0, HwpLetterSpacing.lineEndExcess(
                in: attributedString, range: NSRange(location: start, length: end - start)
            ))
            return contentWidth(of: line) - excess + (passed.map(advance(of:)) ?? 0)
                <= available + lineEndTolerance
        }

        /// 다 담을 수 없는 낱말에서 줄을 끝낼 자리 — "-"가 드는 하이픈 자리와 h까지 드는 보통 나눔
        /// 자리(낱말 앞 포함) 가운데 먼 쪽. 어느 쪽도 없으면 드는 글자까지 담고, 첫 글자는 넘쳐도 둔다.
        func lineEnd(in word: Range<Int>, hyphens: ArraySlice<Int>, reach: Int) -> Int {
            let hyphenated = hyphens.last { end in
                guard end > start, end < word.upperBound, fits(end, hyphens: hyphens),
                      let hyphen = softHyphen(before: end, in: attributedString)
                else { return false }
                let line = CFRange(location: start, length: end - start)
                return fittingHyphen(hyphen, line: line, scale: self) != nil
            }
            let floor = max(hyphenated ?? start, word.lowerBound)
            var opportunities = breakOpportunities(in: word, reach: reach)
                .filter { $0 < word.upperBound }
            // 음절마다 나뉘는 낱말이면 낱말 끝 하이픈의 앞도 나눌 자리다.
            if hyphens.last == word.upperBound, opportunities.last == string
                .rangeOfComposedCharacterSequence(at: word.upperBound - 1).location
            {
                opportunities.append(word.upperBound)
            }
            let plain = opportunities.last { $0 > floor && fits($0, hyphens: hyphens) }
            let end = plain ?? floor
            return end > start ? end : forcedEnd(in: word, hyphens: hyphens, reach: reach)
        }

        /// 낱말 안에서 줄을 나눌 수 있는 자리 (한글 음절 사이 등). CoreText와 같은 유니코드 규칙이다.
        /// 뒤 글자도 자리를 정하므로 줄이 닿는 곳보다 조금 뒤까지 보고 `reach`까지만 준다.
        private func breakOpportunities(in word: Range<Int>, reach: Int) -> [Int] {
            let upper = min(string.length, reach + 32)
            guard upper > word.lowerBound else { return [] }
            let text = string.substring(
                with: NSRange(location: word.lowerBound, length: upper - word.lowerBound)
            ) as NSString
            let tokenizer = CFStringTokenizerCreate(
                nil, text, CFRange(location: 0, length: text.length),
                kCFStringTokenizerUnitLineBreak, nil
            )
            var ends: [Int] = []
            while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
                let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                let end = word.lowerBound + token.location + token.length
                guard end <= reach else { break }
                ends.append(end)
            }
            return ends
        }

        private func forcedEnd(in word: Range<Int>, hyphens: ArraySlice<Int>, reach: Int) -> Int {
            var end = min(reach, word.upperBound)
            while end > start {
                if end < word.upperBound || hyphens.last == end, fits(end, hyphens: hyphens) {
                    return end
                }
                let cluster = string.rangeOfComposedCharacterSequence(at: end - 1)
                guard cluster.location > start else { return max(end, NSMaxRange(cluster)) }
                end = cluster.location
            }
            return end
        }
    }
}
