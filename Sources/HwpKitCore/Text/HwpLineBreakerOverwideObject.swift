import CoreGraphics
import CoreText
import Foundation

// MARK: - 줄보다 넓은 개체 앞의 컨트롤 표식

extension HwpLineBreaker {
    /// 폭 0 컨트롤 표식만 담은 줄을 뒤따르는 글자처럼 취급 개체의 줄에 합친 줄과 origin.
    ///
    /// CoreText는 줄에 글자가 하나라도 있으면 가용 폭을 넘는 개체 앞에서 줄을 나눈다 — 구역·단
    /// 정의처럼 폭 0인 표식(U+FFFC)도 글자로 센다. 그래서 문서 첫 문단이 단보다 넓은 표를 글자처럼
    /// 싣고 있으면 표식만 있는 빈 줄이 한 줄 생기고, 표가 쪽 높이에 가까우면 그 줄만 1쪽에 남고 표는
    /// 2쪽으로 밀린다. 한글은 **보이는 글자가 없으면** 줄을 나누지 않는다 — 한컴오피스 한글 12.30(build
    /// 6523) 미리보기 실측(2026-12-25): 구역 정의만 앞선 문단의 본문 폭 + 1.3pt 표는 본문 첫 줄에 놓이고
    /// (빈 쪽보다 높아도 1쪽), 앞에 글자가 있으면 글자 줄 다음 줄에 놓인다. 공개 문서
    /// `licbyl-18269889.hwpx`(표 폭 486.0pt, 본문 481.9pt)가 그 꼴이다.
    ///
    /// 표식 줄이 줄 나눔·문단 구분자로 끝나면 저작된 줄이라 합치지 않는다. 합친 줄의 origin은 앞 줄의
    /// 것이다 — 그 줄이 문단의 첫 줄이면 첫 줄 들여쓰기를 받는다. 측정과 렌더가 이 코어를 함께 쓰므로
    /// 줄 수·앵커가 한 자리를 본다.
    static func joiningControlOnlyLines(
        _ lines: [CTLine],
        origins: [CGPoint],
        typesetter: CTTypesetter,
        in attributedString: NSAttributedString
    ) -> (lines: [CTLine], origins: [CGPoint]) {
        guard lines.count > 1 else { return (lines, origins) }
        var joinedLines: [CTLine] = []
        var joinedOrigins: [CGPoint] = []
        var index = 0
        while index < lines.count {
            let range = CTLineGetStringRange(lines[index])
            if index + 1 < lines.count,
               holdsOnlyControlMarkers(range, in: attributedString),
               startsWithInlineObject(lines[index + 1], in: attributedString)
            {
                let next = CTLineGetStringRange(lines[index + 1])
                joinedLines.append(CTTypesetterCreateLine(
                    typesetter,
                    CFRange(location: range.location, length: range.length + next.length)
                ))
                joinedOrigins.append(origins[index])
                index += 2
            } else {
                joinedLines.append(lines[index])
                joinedOrigins.append(origins[index])
                index += 1
            }
        }
        return (joinedLines, joinedOrigins)
    }

    /// `range`가 폭 0 컨트롤 표식 뒤에 글자처럼 취급 개체를 이은 줄인가 — `joiningControlOnlyLines`가
    /// 합친 줄이다. 줄 끝 자간 재조판(`firstLineEndOverflow`)이 이 줄을 표식 앞에서 다시 나누지 않게 한다.
    static func isJoinedObjectLine(
        _ range: CFRange, in attributedString: NSAttributedString
    ) -> Bool {
        let text = attributedString.string as NSString
        let end = min(range.location + range.length, text.length)
        var index = range.location
        while index < end, HwpLetterSpacing.isZeroWidthControlMarker(
            text.character(at: index), in: attributedString, at: index
        ) {
            index += 1
        }
        return index > range.location && index < end
            && isInlineObject(at: index, in: attributedString)
    }

    private static func holdsOnlyControlMarkers(
        _ range: CFRange, in attributedString: NSAttributedString
    ) -> Bool {
        let text = attributedString.string as NSString
        guard range.length > 0, range.location + range.length <= text.length else { return false }
        return (range.location ..< range.location + range.length).allSatisfy {
            HwpLetterSpacing.isZeroWidthControlMarker(
                text.character(at: $0), in: attributedString, at: $0
            )
        }
    }

    private static func startsWithInlineObject(
        _ line: CTLine, in attributedString: NSAttributedString
    ) -> Bool {
        let range = CTLineGetStringRange(line)
        guard range.length > 0, range.location < attributedString.length else { return false }
        return isInlineObject(at: range.location, in: attributedString)
    }

    private static func isInlineObject(
        at index: Int, in attributedString: NSAttributedString
    ) -> Bool {
        attributedString.attribute(
            HwpAttributedStringKey.inlineObjectHeight, at: index, effectiveRange: nil
        ) != nil
    }
}
