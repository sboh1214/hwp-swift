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

    /// 마지막 줄을 뺀 줄들 가운데 가장 낮은 상자의 아래 (첫 줄 상단 기준). 한 줄뿐이면 음의 최댓값이다.
    var upperBoxBottom: CGFloat {
        whole.lowestBoxes[first] - whole.tops[first]
    }

    /// 마지막 줄 앞까지의 전진량 합
    var lastLineTop: CGFloat {
        whole.tops[whole.lines.count - 1] - whole.tops[first]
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
    }
}
