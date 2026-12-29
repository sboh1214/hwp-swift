import CoreGraphics
import Foundation

/// 조각에서 갈려 나온 문단의 남은 줄들.
///
/// 쪽 끝에서 가른 칸의 아래 조각은 쪽마다 다시 갈린다. 그때마다 남은 글자열과 줄 배열을 새로 만들고 줄 자리를 다시
/// 재면 아주 긴 문단 하나가 쪽 수 × 줄 수만큼 든다 (PR 리뷰). 원래 문단과 한 번 잰 줄 자리를 함께 쓰고 몇째 줄부터
/// 남았는지만 적는다 — 글자열과 줄 배열은 쪽에 실리는 조각에서만 만든다 (`HwpLaidOutParagraph.settled`).
struct HwpParagraphRemainder: @unchecked Sendable {
    private let whole: MeasuredLines
    private let first: Int

    init(_ paragraph: HwpLaidOutParagraph) {
        whole = MeasuredLines(paragraph)
        first = 0
    }

    private init(whole: MeasuredLines, first: Int) {
        self.whole = whole
        self.first = first
    }

    /// 나누기 전 문단
    var source: HwpLaidOutParagraph {
        whole.paragraph
    }

    /// 남은 줄들 — `source`의 자리 그대로다.
    var frames: ArraySlice<HwpLineFrame> {
        whole.lines[first...]
    }

    /// 앞의 `count`줄을 뺀 나머지.
    func dropping(_ count: Int) -> HwpParagraphRemainder {
        HwpParagraphRemainder(whole: whole, first: first + count)
    }

    /// 앞에서부터 줄 상자 아래가 `limit`(첫 줄 상단 기준)을 넘지 않는 줄 수와 그 전진량 합 — 마지막 줄은 세지
    /// 않는다. 안 들어가도 앞의 `minimum`줄은 센다.
    func fitting(limit: CGFloat, minimum: Int = 0) -> (count: Int, height: CGFloat) {
        var count = 0
        var height: CGFloat = 0
        while first + count + 1 < whole.lines.count,
              count < minimum || height + whole.lines[first + count].boxHeight <= limit
        {
            height += whole.advances[first + count]
            count += 1
        }
        return (count, height)
    }

    /// 앞에서부터 전진량의 합이 `limit`을 넘지 않는 줄 수와 그 합 — 마지막 줄까지 센다. `height`는 남은 줄들의
    /// 문단 높이로, 전진량을 남은 줄만으로 잰 것(`HwpTableSplitter.lineAdvances(of:)`)과 같게 한다. `limit`이 이
    /// 문단의 줄 경계 자체일 수 있어 좌표의 반올림 오차만큼 넉넉히 본다 — 안 그러면 한 줄이 절단선 위에 있으면서
    /// 아래 조각에 실린다.
    func leading(within limit: CGFloat, height: CGFloat) -> (count: Int, height: CGFloat) {
        var count = 0
        var total: CGFloat = 0
        while count < frames.count {
            let advance = advance(ofLine: count, height: height)
            guard total + advance <= limit + 0.001 else { break }
            total += advance
            count += 1
        }
        return (count, total)
    }

    /// 남은 줄 가운데 `index`번째의 전진량. `height`는 남은 줄들의 문단 높이다.
    func advance(ofLine index: Int, height: CGFloat) -> CGFloat {
        HwpTableSplitter.advance(
            ofLine: first + index, in: frames, height: height,
            isIncreasing: first >= whole.increasingStart
        )
    }

    /// 앞 줄들의 전진량 합 `advance`를 문단 높이 `height`에 맞춘 것 — 줄들이 문단보다 길면 그 비율로 줄인다. 줄이 남아
    /// 있으면 언제나 `height`보다 작다.
    func compressed(_ advance: CGFloat, into height: CGFloat) -> CGFloat {
        let total = lastLineTop + max(1, height - lastLineTop)
        return total > height ? advance * height / total : advance
    }

    /// `index`번째부터 마지막 앞 줄까지 가운데 가장 낮은 상자의 아래 (첫 줄 상단 기준). 그런 줄이 없으면 음의 최댓값이다.
    func upperBoxBottom(from index: Int) -> CGFloat {
        whole.lowestBoxes[min(first + index, whole.lines.count - 1)] - whole.tops[first]
    }

    /// 마지막 줄 앞까지의 전진량 합
    var lastLineTop: CGFloat {
        whole.tops[whole.lines.count - 1] - whole.tops[first]
    }
}

/// 여러 번 갈라 볼 문단에서 미리 잰 줄 자리와 조각이 물려받을 링크 (`HwpLaidOutParagraph.measuredForCuts`).
final class HwpParagraphCutMeasure: Sendable {
    let lines: HwpParagraphRemainder
    let hyperlinkURL: String?

    init(_ paragraph: HwpLaidOutParagraph) {
        lines = HwpParagraphRemainder(paragraph)
        hyperlinkURL = HwpTableSplitter.fragmentHyperlinkURL(of: paragraph)
    }
}

/// 문단 하나에서 한 번 잰 줄 자리.
private final class MeasuredLines {
    let paragraph: HwpLaidOutParagraph
    let lines: [HwpLineFrame]
    /// 줄마다의 전진량 (`HwpTableSplitter.lineAdvances(of:)`)
    let advances: [CGFloat]
    /// 그 줄 앞까지의 전진량 합
    let tops: [CGFloat]
    /// 그 줄부터 마지막 앞 줄까지 가운데 가장 낮은 줄 상자의 아래
    let lowestBoxes: [CGFloat]
    /// 이 줄부터는 끝까지 줄마다 앞 줄보다 아래에 있다.
    let increasingStart: Int

    init(_ paragraph: HwpLaidOutParagraph) {
        self.paragraph = paragraph
        let lines = paragraph.frame.lines
        let advances = HwpTableSplitter.lineAdvances(of: paragraph)
        var tops: [CGFloat] = []
        tops.reserveCapacity(lines.count)
        var top: CGFloat = 0
        for advance in advances {
            tops.append(top)
            top += advance
        }
        var lowestBoxes = Array(repeating: -CGFloat.greatestFiniteMagnitude, count: lines.count)
        for index in lines.indices.dropLast().reversed() {
            lowestBoxes[index] = max(lowestBoxes[index + 1], tops[index] + lines[index].boxHeight)
        }
        self.lines = lines
        self.advances = advances
        self.tops = tops
        self.lowestBoxes = lowestBoxes
        increasingStart = lines.indices.dropFirst().last {
            lines[$0 - 1].origin.y >= lines[$0].origin.y
        } ?? 0
    }
}
