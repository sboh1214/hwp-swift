import CoreGraphics
import CoreText
import Foundation

// MARK: - 줄보다 넓은 개체 앞의 구역·단 정의 표식

extension HwpLineBreaker {
    /// 구역·단 정의 표식만 담은 줄을 뒤따르는 글자처럼 취급 개체의 줄에 합친 줄과 origin.
    ///
    /// CoreText는 줄에 글자가 하나라도 있으면 가용 폭을 넘는 개체 앞에서 줄을 나눈다 — 구역·단
    /// 정의처럼 폭 0인 표식(U+FFFC)도 글자로 센다. 그래서 문서 첫 문단이 단보다 넓은 표를 글자처럼
    /// 싣고 있으면 표식만 있는 빈 줄이 한 줄 생기고, 표가 쪽 높이에 가까우면 그 줄만 1쪽에 남고 표는
    /// 2쪽으로 밀린다. 한글은 그 줄을 만들지 않는다 — 한컴오피스 한글 12.30(build 6523) 미리보기
    /// 실측(2026-12-25): 구역 정의만 앞선 문단의 본문 폭 + 1.3pt 표는 본문 첫 줄에 놓이고
    /// (빈 쪽보다 높아도 1쪽), 앞에 글자가 있으면 글자 줄 다음 줄에 놓인다. 공개 문서
    /// `licbyl-18269889.hwpx`(표 폭 486.0pt, 본문 481.9pt)가 그 꼴이다.
    ///
    /// **다른 컨트롤은 폭이 없어도 제 줄을 남긴다** (같은 날 실측): 책갈피·찾아보기 표시·새 번호·쪽 감추기·쪽
    /// 번호 위치·머리말·꼬리말·링크 시작·글 앞으로 표가 하나라도 앞에 있으면, 구역 정의 뒤라도 표는 다음 줄이다.
    /// 표 뒤의 그 컨트롤들도 제 줄에 선다. 그래서 CoreText가 나눈 대로 둔다.
    ///
    /// 표식 줄이 줄 나눔·문단 구분자로 끝나면 저작된 줄이라 합치지 않는다. 합친 줄이 담는 것은 표식과 개체,
    /// 거기 매달리는 공백·줄 나눔까지다 (`joinedObjectLength`) — 개체 줄에 글이 이어지면(첫 줄 들여쓰기 때문에만
    /// 넘친 개체) 여기서 합치지 않고 재조판(`firstLineEndOverflow`)에 넘겨 뒤 글을 다음 줄부터 새로 나눈다.
    ///
    /// 합친 줄의 origin은 앞 줄의 것이 아니다 — 폭 0인 표식 줄은 가운데·오른쪽 정렬에서 줄 한가운데·끝에 선다.
    /// 한글은 줄보다 넓은 개체를 정렬과 무관하게 줄머리(문단의 첫 줄이면 첫 줄 들여쓰기)에 두고 오른쪽으로
    /// 넘긴다 (같은 날 실측 — `overflowStartAligned`와 같은 규칙). 개체가 줄에 들면 정렬을 따른다: CoreText는 개체에
    /// 뒤 글자가 붙어(닫는 문장 부호·끊지 않는 빈칸) 함께 넘칠 때도 표식을 갈라 놓는다 (PR 리뷰). 측정과 렌더가 이
    /// 코어를 함께 쓰므로 줄 수·앵커가 한 자리를 본다.
    static func joiningControlOnlyLines(
        _ lines: [CTLine],
        origins: [CGPoint],
        typesetter: CTTypesetter,
        in attributedString: NSAttributedString,
        containerWidth: CGFloat
    ) -> (lines: [CTLine], origins: [CGPoint]) {
        guard lines.count > 1 else { return (lines, origins) }
        var joinedLines: [CTLine] = []
        var joinedOrigins: [CGPoint] = []
        var index = 0
        while index < lines.count {
            let start = CTLineGetStringRange(lines[index]).location
            joinedLines.append(lines[index])
            joinedOrigins.append(origins[index])
            index += 1
            guard index < lines.count,
                  let length = separatedObjectLength(
                      lines[index - 1], followedBy: lines[index], in: attributedString
                  )
            else { continue }
            // 매달린 공백은 개체 줄 뒤에 제 줄로 나뉘기도 한다 (빈칸 뒤 탭) — 합칠 범위를 함께 덮는 줄까지 본다.
            var last = index
            while lineEnd(lines[last]) < start + length, last + 1 < lines.count {
                last += 1
            }
            // 첫 줄인데 공백이 이 프레임 너머까지 이어지면 다 조판하지 않은 것이다 (`joinedObjectProbeLength`) —
            // 표식과 개체가 갈린 것은 봤으니 합친다. 그 밖의 줄은 다음 청크의 첫 줄이 된다.
            let isProbed = index == 1 && lineEnd(lines[last]) < start + length
            guard isProbed || lineEnd(lines[last]) == start + length else { continue }
            // 탭 자리는 단의 왼쪽 끝에서 센다 — 놓일 자리를 주지 않으면 들여쓴 만큼 밀려 끝난다 (PR 리뷰).
            let indent = lineHeadIndent(at: start, in: attributedString)
            let line = CTTypesetterCreateLineWithOffset(
                typesetter, CFRange(location: start, length: length), Double(indent)
            )
            joinedLines[joinedLines.count - 1] = line
            joinedOrigins[joinedOrigins.count - 1].x = indent + alignmentOffset(
                of: line, at: start, containerWidth: containerWidth, in: attributedString
            )
            index = last + 1
        }
        return (joinedLines, joinedOrigins)
    }

    /// 줄머리에서 잰 정렬 자리 — 오른쪽·가운데 정렬에서 남는 폭과 그 절반이고, 줄보다 넓으면 0이다.
    private static func alignmentOffset(
        of line: CTLine, at location: Int, containerWidth: CGFloat,
        in attributedString: NSAttributedString
    ) -> CGFloat {
        let slack = max(0, lineAvailableWidth(
            at: location, containerWidth: containerWidth, in: attributedString
        ) - contentWidth(of: line))
        switch textAlignment(of: paragraphStyle(in: attributedString, at: location)) {
        case .right: return slack
        case .center: return slack / 2
        default: return 0
        }
    }

    /// 글자를 `end`에서 끊은 청크의 줄 가운데, 뒤 개체에 매달린 공백이 잘려 `joiningControlOnlyLines`가 합치지
    /// 못한 표식 줄의 인덱스 — 거기서 다음 청크를 시작해 온전히 합친다. 청크 첫 줄은 처음부터 다 보고 끊는다.
    static func unjoinedObjectLineIndex(
        in lines: [CTLine], endingAt end: Int, of attributedString: NSAttributedString
    ) -> Int? {
        // 합칠 줄은 표식·개체와 매달린 공백 줄뿐이라, 끊긴 자리에서 공백만의 줄을 거슬러 그 앞 두 줄만 본다.
        let text = attributedString.string as NSString
        var object = lines.count - 1
        while object > 1, (0 ..< CTLineGetStringRange(lines[object]).length).allSatisfy({
            isHangingSpace(text.character(at: CTLineGetStringRange(lines[object]).location + $0))
        }) {
            object -= 1
        }
        guard object > 1, let length = separatedObjectLength(
            lines[object - 1], followedBy: lines[object], in: attributedString
        ), CTLineGetStringRange(lines[object - 1]).location + length > end
        else { return nil }
        return object - 1
    }

    private static func lineEnd(_ line: CTLine) -> Int {
        let range = CTLineGetStringRange(line)
        return range.location + range.length
    }

    /// `line`이 구역·단 정의 표식뿐이고 다음 줄이 글자처럼 취급 개체로 시작하면, 둘을 합친 줄이 담을 길이.
    static func separatedObjectLength(
        _ line: CTLine, followedBy next: CTLine, in attributedString: NSAttributedString
    ) -> Int? {
        let range = CTLineGetStringRange(line)
        guard let length = joinedObjectLength(from: range.location, in: attributedString),
              markerCount(from: range.location, in: attributedString) == range.length,
              CTLineGetStringRange(next).location == range.location + range.length
        else { return nil }
        return length
    }

    /// `range`가 `joiningControlOnlyLines`가 합친 줄인가 — 표식·개체와 매달린 공백뿐이다. 줄 끝 자간
    /// 재조판(`firstLineEndOverflow`)이 이 줄을 표식 앞에서 다시 나누지 않게 한다. 개체 뒤에 글이 이어진 줄은
    /// 보통 줄이라 그 규칙(#260)을 받는다.
    static func isJoinedObjectLine(
        _ range: CFRange, in attributedString: NSAttributedString
    ) -> Bool {
        joinedObjectLength(from: range.location, in: attributedString) == range.length
    }

    /// 매달린 공백을 이만큼까지는 조판해 보고, 더 길면 표식과 개체가 갈리는지만 본다 — 빈칸과 탭이 번갈아 오면
    /// 두 글자마다 한 줄이라, 공백을 끝까지 조판하면 줄 예산이 아무 뜻이 없다.
    private static let probedSpaceCount = 1024

    /// 청크 첫 줄이 표식과 개체로 시작하면, 합친 줄인지 가리려고 줄 예산과 무관하게 조판해 볼 길이 (아니면 0).
    static func joinedObjectProbeLength(
        from start: Int, in attributedString: NSAttributedString
    ) -> Int {
        guard let length = joinedObjectLength(from: start, in: attributedString) else { return 0 }
        let markers = markerCount(from: start, in: attributedString)
        return min(length, markers + 1 + probedSpaceCount)
    }

    /// `start`부터 표식(하나 이상)·글자처럼 취급 개체 하나·매달리는 공백·줄 나눔 하나가 이어지면 그 길이.
    static func joinedObjectLength(
        from start: Int, in attributedString: NSAttributedString
    ) -> Int? {
        let text = attributedString.string as NSString
        let object = start + markerCount(from: start, in: attributedString)
        guard object > start, object < text.length,
              attributedString.attribute(
                  HwpAttributedStringKey.inlineObjectHeight, at: object, effectiveRange: nil
              ) != nil
        else { return nil }
        var end = object + 1
        while end < text.length, isHangingSpace(text.character(at: end)) {
            end += 1
        }
        if end < text.length, isLineTerminator(text.character(at: end)) {
            end = NSMaxRange(text.rangeOfComposedCharacterSequence(at: end))
        }
        return end - start
    }

    /// `start`부터 이어지는 구역·단 정의 표식의 수.
    private static func markerCount(
        from start: Int, in attributedString: NSAttributedString
    ) -> Int {
        var end = start
        while end < attributedString.length, attributedString.attribute(
            HwpAttributedStringKey.definitionMarker, at: end, effectiveRange: nil
        ) != nil {
            end += 1
        }
        return end - start
    }

    /// 줄 끝에 매달려 다음 줄로 넘어가지 않는 공백 (빈칸·탭·전각 빈칸).
    private static func isHangingSpace(_ unit: UniChar) -> Bool {
        [0x20, 0x09, 0x3000].contains(unit)
    }

    /// 줄을 끝내는 글자 — 문단 구분자와 한 줄 끝(U+2028).
    private static func isLineTerminator(_ unit: UniChar) -> Bool {
        HwpLineAdvance.isParagraphSeparator(unit) || unit == 0x2028
    }
}
