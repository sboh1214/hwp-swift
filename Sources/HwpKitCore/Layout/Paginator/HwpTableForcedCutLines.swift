import CoreGraphics
import CoreText
import Foundation

/// 제자리로 자를 때(`HwpTableCellForcedCut`) 문단 하나의 줄들 — 절단선마다 몇 줄을 위에 두는가.
///
/// 절단선을 고르는 쪽(`HwpTableSplitter.lineAlignedCut`)과 문단을 나누는 쪽(`HwpTableCellForcedCut.share`)이 함께 쓴다.
/// 갈리면 글이 안 걸친다고 본 자리에서 글이 조각 밖으로 나간다 (PR 리뷰).
final class HwpTableForcedCutLines {
    /// 줄 하나의 자리
    private struct Line {
        let top: CGFloat
        let bottom: CGFloat
        let baseline: CGFloat
        let frame: HwpLineFrame
    }

    private let paragraph: HwpLaidOutParagraph
    /// 줄들을 잰 문단
    private let source: HwpLaidOutParagraph
    /// `cutY`보다 위에서 시작하는 줄들
    private let lines: [Line]
    /// 베이스라인이 제 전진량보다 아래에 있는 줄들 — 줄 간격보다 큰 개체나 글자가 든 줄이다.
    private let overhanging: [Int]
    /// 칸의 맨 위에 선, 개체 없는 한 줄 문단 — 걸쳐도 위에 남는다.
    private let staysAbove: Bool
    /// 잰 줄마다 가장 큰 글자의 위. 글이 없으면 nil이다.
    private var textTops: [Int: CGFloat?] = [:]

    /// `cutY` 위에서 자를 `paragraph`. 줄 정보가 없으면 nil이다.
    init?(_ paragraph: HwpLaidOutParagraph, above cutY: CGFloat, contentTop: CGFloat) {
        guard paragraph.lineCount > 0 else { return nil }
        let measured = paragraph.remainingLines
        guard !measured.frames.isEmpty else { return nil }
        self.paragraph = paragraph
        source = measured.source
        let (start, height) = (paragraph.rect.minY, paragraph.cutBottom - paragraph.rect.minY)
        let isSingle = paragraph.lineCount == 1
        var lines: [Line] = []
        var place: CGFloat = 0
        // 줄별 실제 전진량으로 센다 — 등분(rect.height/개수)은 혼합 높이 라인에서 절단선을 넘는 라인을
        // "맞음"으로 오분류한다 (#5). 절단선 정렬과 같은 셈이라 절단선과 조각 경계가 일치한다 (R53 #2).
        while lines.count < measured.frames.count, start + place < cutY - 0.5 {
            let line = measured.frames[measured.frames.startIndex + lines.count]
            let advance = isSingle ? height : measured.advance(ofLine: lines.count, height: height)
            lines.append(Line(
                top: start + place, bottom: start + place + advance,
                baseline: start + place + line.baseline, frame: line
            ))
            place += advance
        }
        self.lines = lines
        overhanging = lines.indices.filter { lines[$0].baseline > lines[$0].bottom }
        staysAbove = isSingle && start <= contentTop + 0.5
            && measured.frames.first?.inlineAnchors.isEmpty == true
    }

    /// `cutY`에서 자를 때 위에 두는 줄 수와 그 전진량의 합
    func leading(at cutY: CGFloat) -> (count: Int, height: CGFloat) {
        let count = division(at: cutY).count
        return (count, count > 0 ? lines[count - 1].bottom - paragraph.rect.minY : 0)
    }

    /// `cutY`에서 자르면 글자가 제 조각 밖으로 나가는 몫
    func loss(at cutY: CGFloat) -> Loss {
        division(at: cutY).loss
    }

    /// 조각 밖으로 나가는 글자
    struct Loss {
        /// 위에 두지만 글은 절단선 아래에 그려지는 줄이 있는 문단 수
        var hanging = 0
        /// 절단선에 걸친 글자가 나가는 높이
        var crossing: CGFloat = 0

        /// 나가는 글자가 있는가
        var isLosing: Bool {
            hanging > 0 || crossing > 0
        }

        static func + (left: Loss, right: Loss) -> Loss {
            Loss(
                hanging: left.hanging + right.hanging, crossing: max(left.crossing, right.crossing)
            )
        }

        /// `other`보다 적게 나가는가
        func isLess(than other: Loss) -> Bool {
            hanging == other.hanging
                ? crossing < other.crossing - 0.5 : hanging < other.hanging
        }
    }

    /// `cutY`에 걸친 글자들의 가장 높은 위. 걸친 글자가 없으면 nil이다.
    func crossedTextTop(at cutY: CGFloat) -> CGFloat? {
        lines.indices.compactMap { index in
            lines[index].top < cutY - 0.5 && max(lines[index].bottom, lines[index].baseline) > cutY
                ? textTop(ofLine: index) : nil
        }.min()
    }

    /// `top`부터 `cutY` 사이에서 글자를 덜 걸치게 할 만한 자리들 — 줄과 글자의 위, 베이스라인 바로 아래다.
    func places(from top: CGFloat, to cutY: CGFloat) -> [CGFloat] {
        lines.indices.flatMap { index -> [CGFloat] in
            let line = lines[index]
            guard max(line.bottom, line.baseline + 0.1) >= top, let textTop = textTop(ofLine: index)
            else { return [] }
            return [line.top, textTop, line.baseline + 0.1].filter { $0 >= top && $0 < cutY }
        }
    }

    /// 전진량이 `cutY` 위에서 끝나는 줄은 위다. 거기 걸친 줄은 글이 놓인 조각에 둔다 — 고정 줄 간격이 단보다 크면 글은
    /// 줄 자리의 맨 위에 있어, 제자리 그대로 아래로 보내면 조각 위로 나가 사라진다. 큰 개체가 든 줄은 글이 맨 아래에 있어
    /// 거꾸로다 (PR 리뷰).
    ///
    /// 줄 간격이 개체보다 좁으면 전진량이 끝난 줄의 글도 절단선 아래에 그려진다 — 그 줄도 아래로 보낸다 (PR 리뷰). 줄은
    /// 차례대로만 나눌 수 있으므로, 뒤 줄의 글이 절단선 위에 놓였으면 그 글까지 잃지 않게 위에 둔다.
    private func division(at cutY: CGFloat) -> (count: Int, loss: Loss) {
        var count = fittingCount(at: cutY)
        var loss = Loss()
        if count < lines.count, lines[count].top < cutY - 0.5 {
            if lines[count].baseline <= cutY {
                count += 1
            } else if staysAbove {
                loss.crossing = textTop(ofLine: 0) == nil ? 0 : lines[0].baseline - cutY
                return (1, loss)
            } else {
                loss.crossing = rise(ofLine: count, over: cutY)
            }
        }
        guard !staysAbove else { return (count, loss) }
        let hanging = overhanging.filter { $0 < count && hangs(line: $0, below: cutY) }
        guard let first = hanging.first else { return (count, loss) }
        let highestRise = (first ..< count).map { rise(ofLine: $0, over: cutY) }.max() ?? 0
        let hang = hanging.map { lines[$0].baseline - cutY }.max() ?? 0
        let hidesText = hanging.contains { isHidden(line: $0, below: cutY) }
        if highestRise <= 0.5 || !hidesText && highestRise < hang {
            loss.crossing = max(loss.crossing, highestRise)
            return (first, loss)
        }
        loss.hanging = hidesText ? 1 : 0
        loss.crossing = max(loss.crossing, hidesText ? 0 : hang)
        return (count, loss)
    }

    /// 전진량이 `cutY` 위에서 끝나는 앞줄 수. `cutY`가 이 문단의 줄 경계 자체일 수 있어 좌표의 반올림 오차만큼 넉넉히
    /// 본다 (`HwpParagraphRemainder.leading`). 문단의 바닥은 절단선과 견줄 때의 여유까지 본다.
    private func fittingCount(at cutY: CGFloat) -> Int {
        var (low, high) = (0, lines.count)
        while low < high {
            let middle = (low + high) / 2
            let slack = middle + 1 == paragraph.lineCount ? 0.5 : 0.001
            if lines[middle].bottom <= cutY + slack {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    /// 글자가 반 넘게 제 전진량 아래에 그려지는 줄의 글이 `cutY` 아래로 나가는가. 줄 간격이 글꼴보다 조금 좁은 글은 줄마다
    /// 조금씩 나가므로 보지 않는다 — 그런 글은 줄 경계에서 가른다.
    private func hangs(line index: Int, below cutY: CGFloat) -> Bool {
        let line = lines[index]
        return line.baseline > cutY + 0.5
            && textTop(ofLine: index).map { ($0 + line.baseline) / 2 > line.bottom } ?? false
    }

    /// 줄의 글이 온통 `cutY` 아래에 있는가
    private func isHidden(line index: Int, below cutY: CGFloat) -> Bool {
        textTop(ofLine: index).map { $0 >= cutY - 0.5 } ?? false
    }

    /// 아래로 보낸 줄의 글자가 `cutY` 위로 나가는 높이
    private func rise(ofLine index: Int, over cutY: CGFloat) -> CGFloat {
        textTop(ofLine: index).map { max(0, cutY - $0) } ?? 0
    }

    private func textTop(ofLine index: Int) -> CGFloat? {
        if let known = textTops[index] {
            return known
        }
        let top = Self.visibleTextSize(of: lines[index].frame, in: source).map {
            lines[index].baseline - $0 * HwpRenderTuning.Text.baselineAnchorRatio
        }
        textTops[index] = .some(top)
        return top
    }

    /// `paragraph`의 줄 `line`에서 빈칸과 개체 표식이 아닌 글자 가운데 가장 큰 글꼴 크기. 그런 글자가 없어도 탭의 점선이나
    /// 빈칸에 씌운 장식이 그려지면 줄에서 가장 큰 글꼴 크기고 (PR 리뷰), 아무것도 안 그려지면 nil이다.
    static func visibleTextSize(
        of line: HwpLineFrame, in paragraph: HwpLaidOutParagraph
    ) -> CGFloat? {
        let visible = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "\u{FFFC}")).inverted
        let text = paragraph.attributedString
        return largestTextSize(in: line.attributedRange, of: text) {
            $0.rangeOfCharacter(from: visible) != nil
        } ?? (drawsDecorations(line, in: paragraph)
            ? largestTextSize(in: line.attributedRange, of: text) { !$0.isEmpty } : nil)
    }

    /// 글자가 없는 줄에 그려지는 것이 있는가 — 렌더러가 그릴 줄을 그대로 놓아 본다.
    private static func drawsDecorations(
        _ line: HwpLineFrame, in paragraph: HwpLaidOutParagraph
    ) -> Bool {
        guard HwpDrawnLine.mayDrawDecorations(paragraph.attributedString, in: line.attributedRange)
        else { return false }
        let fragment = HwpTableSplitter.paragraphFragment(
            of: paragraph, lines: [line][...], rect: paragraph.rect, heightIsMeasured: true,
            hyperlinkURL: nil
        )
        return HwpDrawnTextLayout.lines(
            attributedString: fragment.attributedString, origin: .zero,
            lineWidth: max(paragraph.rect.width, 1)
        ).contains(where: \.drawsDecorations)
    }

    /// `includes`에 드는 글꼴 범위 가운데 가장 큰 글꼴 크기
    private static func largestTextSize(
        in range: NSRange, of text: NSAttributedString, where includes: (String) -> Bool
    ) -> CGFloat? {
        var size: CGFloat?
        text.enumerateAttribute(
            kCTFontAttributeName as NSAttributedString.Key, in: range
        ) { value, range, _ in
            guard includes((text.string as NSString).substring(with: range)) else { return }
            let ref = value as CFTypeRef?
            let isFont = ref.map { CFGetTypeID($0) == CTFontGetTypeID() } ?? false
            size = max(
                size ?? 0, isFont ? CTFontGetSize(unsafeBitCast(ref, to: CTFont.self)) : 0
            )
        }
        return size
    }
}
