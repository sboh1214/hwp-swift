import CoreGraphics

/// 쪽보다 큰 행을 그 자리에서 자를 때(`HwpTableCellForcedCut`)의 절단선 고르기.
extension HwpTableSplitter {
    /// 미수렴 시 정렬을 포기하는 pass 상한 — 정상 문서는 셀 수 안팎에서 수렴하고,
    /// 엇갈린 라인 그리드로 pass당 0.5pt씩만 내려가는 조작 문서는 O(절단 높이)
    /// pass × 문단 스캔으로 로드를 지연시킨다 (R56 #1).
    private static let maxAlignmentPasses = 32

    /// 절단선을 모든 칸의 줄 사이로 올린다. 그런 자리가 없으면 글자가 가장 적게 걸치는 자리다 (`leastCrossingCut`).
    static func lineAlignedCut(
        for cells: [HwpTableCellForcedCut],
        contentTop: CGFloat,
        proposed cutY: CGFloat
    ) -> CGFloat {
        let overlays = cells.flatMap { $0.overlaySpans(above: cutY) }.sorted { $0.top > $1.top }
        if let aligned = lineBoundaryCut(
            for: cells, overlays: overlays, contentTop: contentTop, proposed: cutY
        ) {
            return leastCrossingCut(
                for: cells, overlays: overlays, contentTop: contentTop, proposed: aligned
            )
        }
        // 줄은 못 맞춰도 겹쳐 그리는 표는 가르지 않는다. 아래 앵커부터 보므로 서로 걸친 표들도 한 번에 올라간다.
        let clear = overlays.reduce(cutY) { $1.crosses($0) ? $1.top : $0 }
        return leastCrossingCut(
            for: cells, overlays: overlays, contentTop: contentTop,
            proposed: clear > contentTop + 1 ? clear : cutY
        )
    }

    /// 절단선을 경계에 걸친 (분할 가능한) 문단들의 라인 경계 이하로 내린다. 모든 칸에 맞는 자리가 없으면 nil이다.
    ///
    /// 칸마다 줄이 어긋나 있으면 한 칸에 맞춘 자리가 옆 칸의 줄에 걸치고, 거기 맞추면 다시 이 칸에 걸친다. 끝까지 따라가면
    /// 칸의 맨 위 가까이에서야 멎어 한 줄도 안 되는 조각이 쪽마다 이어진다 — 걸친 줄을 처음 피한 자리의 반도 못 담으면
    /// 포기한다.
    private static func lineBoundaryCut(
        for cells: [HwpTableCellForcedCut],
        overlays: [HwpTableCellForcedCut.UncutSpan],
        contentTop: CGFloat,
        proposed cutY: CGFloat
    ) -> CGFloat? {
        var aligned = cutY
        var changed = true
        // 절단선은 내려가기만 하므로 처음 절단선 위의 것만 본다. 줄 자리는 pass 불변이라 걸친 문단마다 한 번만 잰다 —
        // pass마다 재구축하면 상한 안에서도 라인 수 × pass 곱으로 비용이 커진다 (R56 #1).
        var candidates = cells.flatMap { $0.splittableParagraphs(above: cutY) }
            .map { (paragraph: $0, bottom: $0.cutBottom, lines: HwpParagraphRemainder?.none) }
        // `candidates[index]`가 `cut`에 걸쳤으면 그 위의 줄 경계
        func boundary(_ index: Int, above cut: CGFloat) -> CGFloat? {
            let (top, bottom) = (candidates[index].paragraph.rect.minY, candidates[index].bottom)
            guard top < cut - 0.5, bottom > cut + 0.5 else { return nil }
            let lines = candidates[index].lines ?? candidates[index].paragraph.remainingLines
            candidates[index].lines = lines
            // 문단을 나눌 때와 같은 셈으로 절단선 이하 마지막 라인 경계를 찾는다 (R53 #2, R54 #1).
            let boundary = top + lines.leading(within: cut - top, height: bottom - top).height
            return boundary < cut - 0.5 ? boundary : nil
        }
        // 겹쳐 그리는 표가 절단선에 걸치거나 그 아래면 앵커 문단 위에서 자른다. 아래 앵커부터 보아, 서로 걸친 표들이
        // 한 번에 올라간다. 한 줄 문단도 같다.
        let spans = (overlays + cells.flatMap { $0.singleLineSpans(above: cutY) })
            .sorted { $0.top > $1.top }
        // 처음 절단선에 걸친 것들만 피한 자리
        let first = (
            spans.filter { $0.crosses(cutY) }.map(\.top)
                + candidates.indices.compactMap { boundary($0, above: cutY) }
        ).min() ?? cutY
        var passes = 0
        // 고정점까지 반복한다 — 도중 값은 앞서 처리한 셀의 라인 경계가 아닐 수
        // 있다 (R55 #3). pass 상한 초과는 정렬을 포기해 도중 값 반환과
        // 조작 문서의 준-무한 반복을 모두 막는다 (R56 #1).
        while changed {
            guard passes < Self.maxAlignmentPasses else { return nil }
            passes += 1
            changed = false
            for span in spans where span.crosses(aligned) {
                aligned = span.top
                changed = true
            }
            for index in candidates.indices {
                if let boundary = boundary(index, above: aligned) {
                    aligned = boundary
                    changed = true
                }
            }
        }
        // 첫 라인조차 안 들어가면 정렬을 포기한다.
        guard aligned > contentTop + 1, aligned - contentTop >= (first - contentTop) / 2 else { return nil }
        // 이어진 조각은 단의 맨 위에서 시작한다 — 한 줄도 안 되는 띠만 남기고 넘기는 것은 걸친 줄이 다음 조각에 온전히 들어갈
        // 때뿐이다. 단보다 큰 줄이나 엇갈린 줄들 때문이면 넘겨도 갈리므로 쪽만 비운다 (PR 리뷰).
        let room = cutY - contentTop
        if cells.contains(where: \.isContinuation), aligned - contentTop <= droppedRowRemainder,
           room > 2 * droppedRowRemainder
        {
            guard aligned == first, spans.allSatisfy({
                !$0.crosses(cutY) || $0.bottom - $0.top <= room
            }) else { return nil }
        }
        return aligned
    }

    // MARK: 걸치는 줄

    /// `proposed`에 걸친 줄의 글자가 두 조각에 걸치지 않게 조금 올린 자리.
    ///
    /// 조각보다 큰 줄이나 칸마다 어긋난 줄은 줄 사이에서 자를 수 없다. 그래도 줄은 베이스라인이 있는 조각에 통째로
    /// 실리므로(`HwpTableForcedCutLines`) 글자의 위나 베이스라인에서 자르면 글이 조각 밖으로 거의 나가지 않는다
    /// (PR 리뷰). 가까운 자리부터 보고, 다 걸치면 가장 적게 나가는 자리를 고른다.
    private static func leastCrossingCut(
        for cells: [HwpTableCellForcedCut], overlays: [HwpTableCellForcedCut.UncutSpan],
        contentTop: CGFloat, proposed cutY: CGFloat
    ) -> CGFloat {
        let crossing = cells.flatMap { $0.textLines(from: cutY, to: cutY) }
        guard crossing.contains(where: { $0.loss(at: cutY).isLosing }) else { return cutY }
        let textTop = crossing.compactMap { $0.crossedTextTop(at: cutY) }.min() ?? cutY
        // 걸친 글자의 위까지, 적어도 네 줄 남짓을 본다. 그보다 위의 줄은 모으지 않았으므로 자리로도 삼지 않는다.
        let highest = max(contentTop + 1, min(cutY - 64, textTop))
        let lines = cells.flatMap { $0.textLines(from: highest, to: cutY) }
        let places = Set(lines.flatMap { $0.places(from: highest, to: cutY) })
            .sorted(by: >).prefix(maxCrossingPlaces)
            .filter { place in !overlays.contains { $0.crosses(place) } }
        func loss(at cut: CGFloat) -> HwpTableForcedCutLines.Loss {
            lines.reduce(.init()) { $0 + $1.loss(at: cut) }
        }
        var best = (cut: cutY, loss: loss(at: cutY))
        for cut in places where best.loss.hanging > 0 || best.loss.crossing > 0.5 {
            let loss = loss(at: cut)
            if loss.isLess(than: best.loss) {
                best = (cut, loss)
            }
        }
        return best.cut
    }

    /// 절단선에서 가까운 차례로 견줄 자리 수 — 겹쳐 놓인 글이 수천 줄이어도 줄 수의 제곱이 들지 않는다.
    private static let maxCrossingPlaces = 64
}
