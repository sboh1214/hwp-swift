import CoreGraphics
import CoreText
import Foundation

/// 편집 캐럿 하나 — 자리와, 접힌 줄 경계에서 어느 줄에 그릴지.
package struct HwpEditorCaret: Hashable, Sendable {
    package var position: HwpTextPosition
    package var affinity: HwpCaretAffinity

    package init(position: HwpTextPosition, affinity: HwpCaretAffinity = .downstream) {
        self.position = position
        self.affinity = affinity
    }
}

/// 편집 캐럿의 줄·좌표 해석.
///
/// 선택 끝점 캐럿(`caretRect(at:affinity:)`)과 셋이 다르다. 그쪽은 하이라이트 끝에 맞추려고
/// 뒤 공백을 뺀 폭으로 x를 묶어 빈칸을 쳐도 캐럿이 움직이지 않고, 한 줄 끝(10) 뒤 자리를
/// `.upstream`에서 앞 줄에 두며, 줄에 큰 개체가 있으면 캐럿이 그 높이가 된다. 핸들의 자리는
/// 그대로 두어야 하므로 따로 둔다.
extension HwpSelectionGeometry {
    /// 편집 캐럿 rect (페이지 로컬 top-down, 폭 0). 높이는 캐럿 앞 글자의 글꼴을 따른다.
    /// 텍스트 단위를 못 찾거나 줄이 없으면 nil.
    package func editorCaretRect(
        at position: HwpTextPosition, affinity: HwpCaretAffinity
    ) -> CGRect? {
        guard let ordinal = unitOrdinal(of: position) else { return nil }
        let unit = units(forPage: position.pageIndex)[ordinal]
        let lines = drawnLines(pageIndex: position.pageIndex, unitOrdinal: ordinal)
        guard !lines.isEmpty else { return nil }
        let text = unit.attributedString
        let line = lines[Self.editorLineIndex(
            in: lines, text: text, offset: position.characterOffset, affinity: affinity
        )]
        let start = line.stringRange.location
        let offset = min(max(position.characterOffset, start), Self.editorEnd(of: line, in: text))
        let localX = CTLineGetOffsetForStringIndex(
            line.line, offset - start + CTLineGetStringRange(line.line).location, nil
        )
        // 줄 끝에 매달린 빈칸은 단(셀)의 오른쪽 끝까지만 따라간다 — 넘기면 캐럿이 옆 셀에 선다.
        let limit = max(unit.rect.maxX, line.selectionRect.maxX)
        let extent = Self.caretExtent(in: line, text: text, offset: offset)
        return CGRect(
            x: min(line.baselineOrigin.x + localX, limit),
            y: line.baselineOrigin.y - extent.ascent,
            width: 0,
            height: extent.ascent + extent.descent
        )
    }

    /// 위치가 가리키는 단위의 서수.
    func unitOrdinal(of position: HwpTextPosition) -> Int? {
        units(forPage: position.pageIndex).firstIndex {
            $0.blockIndex == position.blockIndex && $0.unitIndex == position.unitIndex
        }
    }

    /// `offset`의 캐럿이 설 줄. 접힌 줄의 경계만 affinity가 가르고, 한 줄 끝(10)·문단 구분자
    /// 뒤는 언제나 다음 줄이다.
    static func editorLineIndex(
        in lines: [HwpDrawnLine],
        text: NSAttributedString,
        offset: Int,
        affinity: HwpCaretAffinity
    ) -> Int {
        let index = lines.lastIndex { $0.stringRange.location <= offset } ?? 0
        guard affinity == .upstream, index > 0, lines[index].stringRange.location == offset,
              !endsWithForcedBreak(lines[index - 1], in: text)
        else { return index }
        return index - 1
    }

    /// 세로 자리 `y`의 줄 — 줄 사이 간격은 위 줄의 몫이다.
    static func editorLineIndex(in lines: [HwpDrawnLine], atY y: CGFloat) -> Int {
        lines.lastIndex { $0.boxTop <= y } ?? 0
    }

    /// 줄 안 가로 자리 `x`의 캐럿 — 오프셋과 affinity. 접힌 줄의 끝은 `.upstream`이라야 누른
    /// 줄에 남는다.
    func editorCaretOffset(
        inLine index: Int, of lines: [HwpDrawnLine], text: NSAttributedString, atX x: CGFloat
    ) -> (offset: Int, affinity: HwpCaretAffinity) {
        let line = lines[index]
        let offset = min(characterOffset(in: line, atX: x), Self.editorEnd(of: line, in: text))
        return (offset, Self.editorAffinity(at: offset, inLine: index, of: lines, text: text))
    }

    /// 줄 `index`에 선 캐럿 `offset`이 그 줄에 남으려면 가져야 할 affinity.
    static func editorAffinity(
        at offset: Int, inLine index: Int, of lines: [HwpDrawnLine], text: NSAttributedString
    ) -> HwpCaretAffinity {
        let range = lines[index].stringRange
        guard offset == range.location + range.length, offset > range.location else {
            return .downstream
        }
        let continues = index < lines.count - 1 || text.attribute(
            HwpAttributedStringKey.continuedParagraphFragment, at: offset - 1, effectiveRange: nil
        ) != nil
        return continues ? .upstream : .downstream
    }

    /// 줄에서 캐럿이 갈 수 있는 마지막 자리 — 줄을 끝낸 한 줄 끝(10)과 조판이 넣은 빈 줄
    /// 앵커는 그 앞이다.
    static func editorEnd(of line: HwpDrawnLine, in text: NSAttributedString) -> Int {
        let start = line.stringRange.location
        let end = min(start + line.stringRange.length, text.length)
        guard end > start else { return start }
        let isAnchor = text.attribute(
            HwpAttributedStringKey.emptyLineAnchor, at: end - 1, effectiveRange: nil
        ) != nil
        return isAnchor || endsWithForcedBreak(line, in: text) ? end - 1 : end
    }

    static func endsWithForcedBreak(_ line: HwpDrawnLine, in text: NSAttributedString) -> Bool {
        let end = line.stringRange.location + line.stringRange.length
        guard line.stringRange.length > 0, end <= text.length else { return false }
        return HwpLineAdvance.isParagraphSeparator((text.string as NSString).character(at: end - 1))
    }

    /// 캐럿의 글자 높이 — 앞 글자(줄 머리면 뒤 글자)의 글꼴. 글자처럼 취급 표가 있는 줄에서
    /// 줄 높이를 쓰면 캐럿이 표만큼 커진다.
    private static func caretExtent(
        in line: HwpDrawnLine, text: NSAttributedString, offset: Int
    ) -> (ascent: CGFloat, descent: CGFloat) {
        let index = offset > line.stringRange.location ? offset - 1 : offset
        guard index < text.length,
              let value = text.attribute(
                  kCTFontAttributeName as NSAttributedString.Key, at: index, effectiveRange: nil
              ), CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID()
        else { return (line.ascent, line.descent) }
        let font = value as! CTFont // swiftlint:disable:this force_cast
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        // 떠 있는 개체의 자리 표시만 있는 줄은 높이가 0이다 — 줄로 묶으면 캐럿이 안 보인다.
        guard line.ascent + line.descent > 0 else { return (ascent, descent) }
        return (min(ascent, line.ascent), min(descent, line.descent))
    }
}
