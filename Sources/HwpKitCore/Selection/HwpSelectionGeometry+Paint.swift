import CoreGraphics
import Foundation

// MARK: - 겹친 글에서 고르기

extension HwpSelectionGeometry {
    /// 점을 포함하는 단위 가운데 그 자리에 **보이는** 것.
    ///
    /// 단위의 상자는 단 폭 전체라 짧은 글의 상자도 옆에 보이는 다른 글을 덮는다. 상자만 견주면 글 뒤로 표의 보이는 글을
    /// 눌러도 그 위를 지나는 본문 줄의 끝이 골라진다 (PR 리뷰). 그래서 겹친 블록을 위에 그려진 것부터 훑어 이 자리에 글자를
    /// 그렸거나 무엇이든 칠한 첫 블록에서 고른다. 아무도 칠하지 않은 빈자리는 맨 위 블록의 것이다. 글자는 제 상자 밖에도
    /// 그려지므로 (캐시보다 큰 글꼴, 글자 위치) 후보는 상자가 아니라 글자가 닿을 수 있는 자리로 추린다 (PR 리뷰).
    ///
    /// 블록 배열은 문서 순서라 누름 판정과 같은 페인트 순서로 견준다 — 뒤에 놓인 본문이 글 앞으로 표에 가려져 있을 수 있다.
    func topmostUnitOrdinal(
        at point: CGPoint, in units: [HwpTextUnit], pageIndex: Int
    ) -> Int? {
        let page = paintedPage(pageIndex, units: units)
        let touching = units.indices.filter { page.reaches[$0].contains(point) }
        guard let first = touching.first else { return nil }
        if touching.count == 1, units[first].rect.contains(point) {
            return first
        }
        let overlapping = Set(touching.map { units[$0].blockIndex })
        var blank: Int?
        for blockIndex in page.blockOrder.reversed() where overlapping.contains(blockIndex) {
            let found = topmostUnit(at: point, inBlock: blockIndex, of: page, pageIndex: pageIndex)
            if found.isPainted, let ordinal = found.ordinal {
                return ordinal
            }
            blank = blank ?? found.ordinal
        }
        return blank
    }

    /// 한 블록에서 이 자리를 위에서부터 보아 고른 단위와, 거기에 무엇이든 칠해져 있는가. 칠에 가려지거나 빈자리면 상자가
    /// 점을 담는 맨 위의 단위다 — 채운 칸이면 그 칸의 글이다.
    private func topmostUnit(
        at point: CGPoint, inBlock blockIndex: Int, of page: PaintedPage, pageIndex: Int
    ) -> (ordinal: Int?, isPainted: Bool) {
        var boxed: Int?
        var isCovered = false
        for item in page.items(ofBlock: blockIndex).reversed() {
            switch item {
            case let .text(ordinal) where page.reaches[ordinal].contains(point):
                if !isCovered, lineInks(of: page, unitOrdinal: ordinal, pageIndex: pageIndex)
                    .contains(where: { $0.contains(point) })
                {
                    return (ordinal, true)
                }
                boxed = boxed ?? (page.units[ordinal].rect.contains(point) ? ordinal : nil)
            case let .fill(command) where command.covers(point):
                isCovered = true
            case .text, .fill:
                continue
            }
            if isCovered, boxed != nil {
                break
            }
        }
        return (boxed, isCovered)
    }

    /// 글자 위치·첨자로 옮겨진 글자가 있는 단위에서 이 자리에 글자를 그린 줄 — 겹치면 나중에 그려진 줄이다. 옮겨진 글자가
    /// 없는 단위거나 빈자리면 nil이고, 줄 상자로 고른다. 옮겨진 글자는 다른 줄의 자리에 놓일 수 있다 (PR 리뷰).
    func shiftedLineIndex(at point: CGPoint, unitOrdinal: Int, pageIndex: Int) -> Int? {
        let page = paintedPage(pageIndex, units: units(forPage: pageIndex))
        let inks = lineInks(of: page, unitOrdinal: unitOrdinal, pageIndex: pageIndex)
        guard inks.contains(where: { !$0.shifted.isEmpty }) else { return nil }
        return inks.lastIndex { $0.contains(point) }
    }

    private func lineInks(
        of page: PaintedPage, unitOrdinal: Int, pageIndex: Int
    ) -> [LineInk] {
        if let inks = page.lineInks[unitOrdinal] {
            return inks
        }
        let lines = drawnLines(pageIndex: pageIndex, unitOrdinal: unitOrdinal)
        let text = page.units[unitOrdinal].attributedString
        let inks = zip(lines, HwpDrawnTextLayout.glyphOffsetBands(ofLines: lines, in: text))
            .map { line, bands in
                LineInk(
                    rows: line.baselineOrigin.y - line.ascent ..< line.baselineOrigin.y + line.descent,
                    spans: line.paintedSpans(in: text, joining: line.ascent + line.descent),
                    shaded: bands.isEmpty ? [] : line.shadedSpans,
                    shifted: Array(line.paintedRects(bands: bands).dropFirst())
                )
            }
        page.lineInks[unitOrdinal] = inks
        return inks
    }

    private func paintedPage(_ pageIndex: Int, units: [HwpTextUnit]) -> PaintedPage {
        if let page = paintedPages[pageIndex] {
            return page
        }
        let page = PaintedPage(blocks: document.pages[pageIndex].blocks, units: units)
        paintedPages[pageIndex] = page
        return page
    }

    /// 한 줄의 글자가 칠해진 자리
    struct LineInk {
        /// 줄 상자의 상단부터 바닥까지
        let rows: Range<CGFloat>
        /// 글자나 장식이 있는 가로 범위들 — 채움 없는 탭과 길게 늘어놓은 빈칸은 빠진다 (PR 리뷰).
        let spans: [ClosedRange<CGFloat>]
        /// 옮겨진 글자가 있는 줄에서, 제자리에 남는 음영의 가로 범위들
        let shaded: [ClosedRange<CGFloat>]
        /// 글자 위치·첨자로 옮겨진 글자들이 그려진 자리
        let shifted: [CGRect]

        /// 옮겨진 글자가 떠난 자리는 음영이 없으면 비어 있다.
        func contains(_ point: CGPoint) -> Bool {
            guard spans.contains(where: { $0.contains(point.x) }) else { return false }
            if shifted.contains(where: { $0.contains(point) }) {
                return true
            }
            return rows.contains(point.y)
                && (shaded.contains { $0.contains(point.x) }
                    || !shifted.contains { $0.minX <= point.x && point.x < $0.maxX })
        }
    }

    /// 한 쪽에 그려진 것들 — 글을 끌어 고르는 동안 점마다 묻으므로 한 번 만들어 둔다 (PR 리뷰). 그리기 명령은 글이 겹친
    /// 블록만, 글줄은 점이 닿은 글만 잰다.
    final class PaintedPage {
        let units: [HwpTextUnit]
        /// 단위마다 글자가 닿을 수 있는 자리
        let reaches: [CGRect]
        /// 블록이 그려지는 차례
        private(set) lazy var blockOrder = AnyHwpBlock.paintOrdered(blocks).map(\.0)
        /// 단위마다 줄의 글자가 칠해진 자리
        var lineInks: [Int: [LineInk]] = [:]
        private let blocks: [AnyHwpBlock]
        /// 블록마다 그 글의 단위들
        private let ordinals: [Int: [Int]]
        private var items: [Int: [Item]] = [:]

        enum Item {
            /// 단위의 순번
            case text(Int)
            /// 글이 아닌 칠
            case fill(HwpPaintCommand)
        }

        /// `.drawText`가 그리는 단위의 열쇠
        private struct DrawKey: Hashable {
            let text: ObjectIdentifier
            let x: CGFloat
            let y: CGFloat

            init(_ text: NSAttributedString, at origin: CGPoint) {
                self.text = ObjectIdentifier(text)
                x = origin.x
                y = origin.y
            }
        }

        init(blocks: [AnyHwpBlock], units: [HwpTextUnit]) {
            self.blocks = blocks
            self.units = units
            reaches = units.map { HwpHitTester.textBounds($0.rect, of: $0.attributedString) }
            ordinals = Dictionary(grouping: units.indices) { units[$0].blockIndex }
        }

        /// `blockIndex`의 글과 칠 — 그려지는 차례
        func items(ofBlock blockIndex: Int) -> [Item] {
            if let cached = items[blockIndex] {
                return cached
            }
            var drawn: [DrawKey: Int] = [:]
            for ordinal in ordinals[blockIndex] ?? [] {
                drawn[DrawKey(units[ordinal].attributedString, at: units[ordinal].rect.origin)] = ordinal
            }
            // 글이 있는 블록의 명령은 글꼴 해석기도 그림 저장소도 쓰지 않는다.
            let painted = HwpPaintListBuilder().paintCommands(for: blocks[blockIndex])
                .compactMap { command -> Item? in
                    guard case let .drawText(attributed, origin, _) = command else {
                        return command.isFill ? .fill(command) : nil
                    }
                    return drawn[DrawKey(attributed, at: origin)].map { .text($0) }
                }
            items[blockIndex] = painted
            return painted
        }
    }
}

private extension HwpPaintCommand {
    /// 아래에 그려진 것을 가리는 칠인가
    var isFill: Bool {
        switch self {
        case let .fillRect(_, color):
            color.alpha > 0
        case let .drawPath(_, fill, _, _):
            (fill?.alpha ?? 0) > 0
        case .drawImage, .drawPlaceholder, .drawImageReference:
            true
        case .strokeRect, .drawText, .hyperlink:
            false
        }
    }

    /// 가리는 칠(`isFill`)이 이 점을 덮는가
    func covers(_ point: CGPoint) -> Bool {
        switch self {
        case let .fillRect(rect, _), let .drawImage(_, rect), let .drawPlaceholder(rect, _):
            rect.contains(point)
        case let .drawPath(path, _, _, _):
            path.contains(point)
        case let .drawImageReference(_, rect, _, clipRect):
            rect.contains(point) && clipRect?.contains(point) ?? true
        case .strokeRect, .drawText, .hyperlink:
            false
        }
    }
}
