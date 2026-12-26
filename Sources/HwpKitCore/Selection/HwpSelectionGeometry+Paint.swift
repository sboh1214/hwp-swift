import CoreGraphics
import Foundation

// MARK: - 겹친 글에서 고르기

extension HwpSelectionGeometry {
    /// 점을 포함하는 단위 가운데 그 자리에 **보이는** 것.
    ///
    /// 단위의 상자는 단 폭 전체라 짧은 글의 상자도 옆에 보이는 다른 글을 덮는다. 상자만 견주면 글 뒤로 표의 보이는 글을
    /// 눌러도 그 위를 지나는 본문 줄의 끝이 골라진다 (PR 리뷰). 그래서 겹친 블록을 위에 그려진 것부터 훑어 이 자리에 글자를
    /// 그렸거나 무엇이든 칠한 첫 블록에서 고른다. 아무도 칠하지 않은 빈자리는 맨 위 블록의 것이다.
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
            let found = topmostUnit(
                at: point, in: page.items(ofBlock: blockIndex), pageIndex: pageIndex
            )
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
        at point: CGPoint, in items: [PaintedPage.Item], pageIndex: Int
    ) -> (ordinal: Int?, isPainted: Bool) {
        var boxed: Int?
        var isCovered = false
        for item in items.reversed() {
            switch item {
            case let .text(text) where text.reach.contains(point):
                if !isCovered, glyphRects(of: text, pageIndex: pageIndex)
                    .contains(where: { $0.contains(point) })
                {
                    return (text.ordinal, true)
                }
                boxed = boxed ?? (text.rect.contains(point) ? text.ordinal : nil)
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

    /// 글자가 칠해진 자리 — 하이라이트(`selectionRect`)와 달리 글자 위치·첨자로 옮겨진 글자도 그려진 곳에 있다.
    private func glyphRects(of text: PaintedPage.Text, pageIndex: Int) -> [CGRect] {
        if let rects = text.glyphRects {
            return rects
        }
        let lines = drawnLines(pageIndex: pageIndex, unitOrdinal: text.ordinal)
        let bands = HwpDrawnTextLayout.glyphOffsetBands(ofLines: lines, in: text.attributedString)
        let rects = zip(lines, bands).flatMap { $0.paintedRects(bands: $1) }
        text.glyphRects = rects
        return rects
    }

    private func paintedPage(_ pageIndex: Int, units: [HwpTextUnit]) -> PaintedPage {
        if let page = paintedPages[pageIndex] {
            return page
        }
        let page = PaintedPage(blocks: document.pages[pageIndex].blocks, units: units)
        paintedPages[pageIndex] = page
        return page
    }

    /// 한 쪽에 그려진 것들 — 글을 끌어 고르는 동안 점마다 묻으므로 한 번 만들어 둔다 (PR 리뷰). 그리기 명령은 글이 겹친
    /// 블록만, 글줄은 점이 닿은 글만 잰다.
    final class PaintedPage {
        /// 단위마다 글자가 닿을 수 있는 자리 — 글자가 옮겨진 글만 상자보다 넓다.
        let reaches: [CGRect]
        /// 블록이 그려지는 차례
        private(set) lazy var blockOrder = AnyHwpBlock.paintOrdered(blocks).map(\.0)
        private let blocks: [AnyHwpBlock]
        private let units: [HwpTextUnit]
        private var items: [Int: [Item]] = [:]

        enum Item {
            case text(Text)
            /// 글이 아닌 칠
            case fill(HwpPaintCommand)
        }

        final class Text {
            let ordinal: Int
            let attributedString: NSAttributedString
            let rect: CGRect
            let reach: CGRect
            var glyphRects: [CGRect]?

            init(ordinal: Int, unit: HwpTextUnit, reach: CGRect) {
                self.ordinal = ordinal
                attributedString = unit.attributedString
                rect = unit.rect
                self.reach = reach
            }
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
            reaches = units.map { unit in
                HwpDrawnTextLayout.maxGlyphOffsetMagnitude(in: unit.attributedString) > 0
                    ? HwpHitTester.textBounds(unit.rect, of: unit.attributedString) : unit.rect
            }
        }

        /// `blockIndex`의 글과 칠 — 그려지는 차례
        func items(ofBlock blockIndex: Int) -> [Item] {
            if let cached = items[blockIndex] {
                return cached
            }
            var ordinals: [DrawKey: Int] = [:]
            for (ordinal, unit) in units.enumerated() where unit.blockIndex == blockIndex {
                ordinals[DrawKey(unit.attributedString, at: unit.rect.origin)] = ordinal
            }
            // 글이 있는 블록의 명령은 글꼴 해석기도 그림 저장소도 쓰지 않는다.
            let painted = HwpPaintListBuilder().paintCommands(for: blocks[blockIndex])
                .compactMap { command -> Item? in
                    guard case let .drawText(attributed, origin, _) = command else {
                        return command.isFill ? .fill(command) : nil
                    }
                    return ordinals[DrawKey(attributed, at: origin)].map {
                        .text(Text(ordinal: $0, unit: units[$0], reach: reaches[$0]))
                    }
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
