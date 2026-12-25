import CoreGraphics
import CoreText
import Foundation

// MARK: - 하이픈에서 끝난 줄

extension HwpWordJustification {
    /// 하이픈(제어 문자 24)에서 끝난 줄 — 줄 글자 뒤에 "-"를 붙여 다시 조판한다.
    ///
    /// 문자열의 글자가 아닌 "-"가 CTLine 끝에 하나 더 있으므로, 줄 안 자리를 묻는 쪽은 결과를 원본 줄
    /// 범위(`HwpDrawnLine.stringRange`)로 막아야 한다 (`HwpSelectionGeometry.characterOffset`).
    ///
    /// 한글 12.30 실측 (2026-12-25): 앞 글자는 줄 끝 글자처럼 자간을 잃는다. 양쪽·배분·나눔 정렬은 줄
    /// 머리와 "-"를 양 끝에 맞추며 빈칸을 벌리고, 빈칸이 없으면 글자 사이를 고르게 벌리되 마지막 글자와
    /// "-" 사이는 그대로 둔다. 줄 나눔은 앞 글자의 음수 자간을 넣고 재므로 그 자간을 뺀 줄이 가용 폭을
    /// 조금 넘을 수 있고, 그때는 어느 정렬이든 글자 사이를 조여 맞춘다.
    static func hyphenatedLine(
        of range: NSRange,
        hyphen: HwpLineBreaker.LineEndHyphen,
        attributedString: NSAttributedString,
        availableWidth: CGFloat,
        lineOriginX: CGFloat
    ) -> CTLine {
        let text = NSMutableAttributedString(
            attributedString: attributedString.attributedSubstring(from: range)
        )
        if !HwpLetterSpacing.isLineEndWhitespace(
            (text.string as NSString).character(at: text.length - 1)
        ) {
            HwpLetterSpacing.removeLastCharacterSpacing(in: text)
        }
        text.append(hyphen.string)
        let line = typesetLine(text, lineOriginX: lineOriginX)
        let style = paragraphStyle(of: attributedString, at: range.location)
        let target = style.map { targetWidth(style: $0, availableWidth: availableWidth) }
            ?? availableWidth
        let extra = target - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let fills = style.map { alignment(of: $0) == .justified } ?? false
        guard target > 1, extra < -HwpLineBreaker.lineEndTolerance
            || (fills && extra > HwpLineBreaker.lineEndTolerance)
        else { return line }

        let spaces = stretchableSpaceOffsets(
            in: text.string as NSString, range: NSRange(location: 0, length: text.length),
            attributedString: text
        ).offsets
        if extra > 0, !spaces.isEmpty {
            addSpacing(
                extra / CGFloat(spaces.count),
                to: spaces.map { NSRange(location: $0, length: 1) }, in: text
            )
            return typesetLine(text, lineOriginX: lineOriginX)
        }
        let gaps = interCharacterRanges(in: text).filter {
            !HwpLetterSpacing.isZeroWidthControlMarker(
                (text.string as NSString).character(at: $0.location), in: text, at: $0.location
            )
        }.dropLast()
        guard !gaps.isEmpty else { return line }
        addTracking(extra / CGFloat(gaps.count), to: Array(gaps), in: text)
        return typesetLine(text, lineOriginX: lineOriginX)
    }

    /// 글자 사이를 벌리거나 조인다. kern이 0이 아닌 글자끼리는 CoreText가 짝 커닝을 켜므로
    /// (`HwpLetterSpacing`) 원래 자간까지 tracking으로 옮긴다.
    private static func addTracking(
        _ spacing: CGFloat, to ranges: [NSRange], in string: NSMutableAttributedString
    ) {
        let kernKey = kCTKernAttributeName as NSAttributedString.Key
        let trackingKey = kCTTrackingAttributeName as NSAttributedString.Key
        for range in ranges {
            let existing = [trackingKey, kernKey].lazy.compactMap {
                string.attribute($0, at: range.location, effectiveRange: nil) as? NSNumber
            }.first?.doubleValue ?? 0
            string.addAttributes([
                kernKey: NSNumber(value: 0),
                trackingKey: NSNumber(value: existing + Double(spacing)),
            ], range: range)
        }
    }
}
