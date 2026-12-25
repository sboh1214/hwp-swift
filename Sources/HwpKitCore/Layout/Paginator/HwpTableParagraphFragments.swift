import CoreGraphics
import CoreHwp
import Foundation

// 칸 문단을 줄 경계에서 나누기 — 셀 단위 강제 절단(`HwpTableSplitter.slicedParagraph`)과 쪽 끝 자르기
// (`HwpTableCellPieces`)가 함께 쓴다.

extension HwpTableSplitter {
    /// 문단을 위 `topLineCount`줄과 나머지로 나눈다 — `cutY`는 그 줄 경계다. 줄 수를 고르는 쪽
    /// (`slicedParagraph`·쪽 끝 자르기 `fillToPageEnd`)이 0줄·전부인 경우를 걸러 부른다. `lines`는 이미 잰
    /// `paragraph`의 줄들이다.
    ///
    /// 아래 조각은 다시 갈릴 수 있어 원래 문단에서 몇째 줄부터인지만 적는다 (`HwpParagraphRemainder`).
    static func fragments(
        of paragraph: HwpLaidOutParagraph, lines: HwpParagraphRemainder? = nil,
        topLineCount: Int, cutY: CGFloat
    ) -> (top: HwpLaidOutParagraph, bottom: HwpLaidOutParagraph) {
        let lines = lines ?? paragraph.remainingLines
        let rect = paragraph.rect
        let topHeight = cutY - rect.minY
        // 남은 줄들은 처음 나눌 때 이미 가렸다.
        let hyperlinkURL = paragraph.remainder == nil
            ? fragmentHyperlinkURL(of: paragraph) : paragraph.hyperlinkURL
        // 위 조각의 높이는 측정 줄 전진량 합이고, 아래 조각은 잔여를 흡수한 마지막 줄을
        // 담으므로 문단 높이의 출처(`heightIsMeasured`)를 물려받는다 (#166).
        let top = paragraphFragment(
            of: lines.source,
            lines: lines.frames.prefix(topLineCount),
            rect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: topHeight),
            heightIsMeasured: true, hyperlinkURL: hyperlinkURL
        )
        let bottom = HwpLaidOutParagraph(
            remainder: lines.dropping(topLineCount),
            rect: CGRect(
                x: rect.minX,
                y: rect.minY + topHeight,
                width: rect.width,
                height: rect.height - topHeight
            ),
            hyperlinkURL: hyperlinkURL, heightIsMeasured: paragraph.heightIsMeasured
        )
        return (top, bottom)
    }

    /// 지정한 라인들만 담은 하위 문단을 만든다. 라인 range는 하위 문자열 기준으로
    /// 재기준화해 (다중 페이지 row에서) 이후 분할에서도 라인 정보를 쓸 수 있게 한다.
    /// `heightIsMeasured`는 `rect.height`가 측정 줄 전진량에서 왔는지 — 그럴 때만 측정
    /// 줄 조각 표식을 달고(#166), 하위 문단에도 그 출처를 실어 다시 나뉠 때 같은 판정을 한다.
    static func paragraphFragment(
        of paragraph: HwpLaidOutParagraph,
        lines: ArraySlice<HwpLineFrame>,
        rect: CGRect,
        heightIsMeasured: Bool,
        hyperlinkURL: String?
    ) -> HwpLaidOutParagraph {
        let range = lines.dropFirst().reduce(lines[lines.startIndex].attributedRange) {
            NSUnionRange($0, $1.attributedRange)
        }
        let rebased = lines.map { line in
            HwpLineFrame(
                origin: line.origin,
                width: line.width,
                baseline: line.baseline,
                attributedRange: NSRange(
                    location: max(0, line.attributedRange.location - range.location),
                    length: line.attributedRange.length
                ),
                inlineAnchors: line.inlineAnchors,
                boxHeight: line.boxHeight,
                objectBaselineRatio: line.objectBaselineRatio
            )
        }
        // 문단 첫머리가 아닌 조각은 이어지는 조각 — 첫 줄 들여쓰기를 둘째 줄에 맞춘다.
        // 조각 높이가 측정한 줄 전진량(`lineAdvances`)이면 렌더러가 그 줄 수 그대로
        // 그려야 한다 — 측정 줄 조각 표식 (#166). 저장본 줄 캐시 높이의 잔여를 담은
        // 조각은 캐시 줄 수가 오라클이라 종전대로 둔다. 셀 폭은 쪽이 바뀌어도 같다.
        let sub = HwpParagraphLayout.measuredLineFragment(
            HwpParagraphLayout.continuationFragment(of: paragraph.attributedString, range: range),
            heightIsMeasured: heightIsMeasured,
            measuredLineCount: lines.count,
            measuredWidth: rect.width,
            columnWidth: rect.width
        )
        let continued = range.location + range.length < paragraph.attributedString.length
        var frame = HwpParagraphFrame(totalHeight: rect.height, lines: rebased)
        // 캐시 높이의 잔여를 담은 조각이 문단의 끝이다 — 마지막 줄 상자 아래 몫도 물려받는다.
        frame.trailingGap = heightIsMeasured ? nil : paragraph.trailingGap
        return HwpLaidOutParagraph(
            attributedString: continued ? markedAsContinuedFragment(sub) : sub,
            frame: frame,
            rect: rect,
            paragraphId: paragraph.paragraphId,
            hyperlinkURL: hyperlinkURL,
            heightIsMeasured: heightIsMeasured
        )
    }

    /// 조각이 물려받을 문단 링크. 링크 스팬이 있던 문단은 조각마다 제 스팬만 링크다 — 문단 링크를 물려주면 스팬이
    /// 없는 조각이 통째로 링크가 된다 (스팬이 있으면 문단 링크를 쓰지 않는 규칙 —
    /// `HwpHitTester.spanAwareHyperlinkURL`).
    private static func fragmentHyperlinkURL(of paragraph: HwpLaidOutParagraph) -> String? {
        paragraph.hyperlinkURL.flatMap { url in
            HwpDrawnTextLayout.hyperlinkRegions(
                attributedString: paragraph.attributedString, origin: .zero,
                lineWidth: paragraph.rect.width
            ).isEmpty ? url : nil
        }
    }

    /// 문단의 라인별 실제 전진량(origin.y 델타). 마지막 라인은 잔여(간격 포함)를
    /// 흡수한다. origin이 비단조(캐시 열화)면 등분으로 폴백한다. 문단 높이가 0이어도(음수 문단 간격) 줄마다
    /// 하나씩 낸다. 절단선 정렬
    /// (lineAlignedCut)과 조각 슬라이스(slicedParagraph)가 공유해 절단선과 실제
    /// 조각 경계가 정의상 일치한다 (R53 #2).
    static func lineAdvances(of paragraph: HwpLaidOutParagraph) -> [CGFloat] {
        let lines = paragraph.remainder?.frames ?? paragraph.frame.lines[...]
        let height = paragraph.rect.height
        guard lines.count > 1, let base = lines.first?.origin.y else {
            return lines.isEmpty ? [] : [max(1, height)]
        }
        let strictlyIncreasing = zip(lines, lines.dropFirst())
            .allSatisfy { $0.origin.y < $1.origin.y }
        guard strictlyIncreasing else {
            return Array(repeating: max(1, height / CGFloat(lines.count)), count: lines.count)
        }
        return lines.indices.map { index in
            if index + 1 < lines.endIndex {
                return max(1, lines[index + 1].origin.y - lines[index].origin.y)
            }
            return max(1, height - (lines[index].origin.y - base))
        }
    }
}
