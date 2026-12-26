import CoreGraphics
import Foundation

// MARK: - 겹친 글에서 고르기

extension HwpSelectionGeometry {
    /// 점을 포함하는 단위 가운데 그 자리에 **보이는** 것.
    ///
    /// 단위의 상자는 단 폭 전체라 짧은 글의 상자도 옆에 보이는 다른 글을 덮는다. 상자만 견주면 글 뒤로 표의 보이는 글을
    /// 눌러도 그 위를 지나는 본문 줄의 끝이 골라진다 (PR 리뷰). 그래서 겹친 블록을 위에 그려진 것부터 훑어 이 자리에 글자를
    /// 그렸거나 무엇이든 칠한 첫 블록에서 고른다. 아무도 칠하지 않은 빈자리는 맨 위 블록의 것이고, 글이 없는 블록(줄 안
    /// 그림 등)이 덮은 자리는 그 위아래에서 처음 만나는 상자의 것이다. 글자는 제 상자 밖에도
    /// 그려지므로 (캐시보다 큰 글꼴, 글자 위치) 후보는 상자가 아니라 글자가 닿을 수 있는 자리로 추린다 (PR 리뷰).
    ///
    /// 블록 배열은 문서 순서라 누름 판정과 같은 페인트 순서로 견준다 — 뒤에 놓인 본문이 글 앞으로 표에 가려져 있을 수 있다.
    func topmostUnitOrdinal(
        at point: CGPoint, in units: [HwpTextUnit], pageIndex: Int
    ) -> Int? {
        let page = paintedPage(pageIndex, units: units)
        measureReaches(of: page, beside: point)
        let touching = units.indices.filter { page.reaches[$0].contains(point) }
        guard let first = touching.first else { return nil }
        if touching.count == 1, units[first].rect.contains(point) {
            return first
        }
        let overlapping = Set(touching.map { units[$0].blockIndex })
        var blank: Int?
        var isCovered = false
        for blockIndex in page.blockOrder.reversed()
            where overlapping.contains(blockIndex) || page.paintedBounds[blockIndex].contains(point)
        {
            let found = topmostUnit(
                at: point, inBlock: blockIndex, of: page, pageIndex: pageIndex, isCovered: isCovered
            )
            if found.isPainted, let ordinal = found.ordinal ?? blank {
                return ordinal
            }
            isCovered = isCovered || found.isPainted
            blank = blank ?? found.ordinal
        }
        return blank
    }

    /// `point`와 같은 높이에 있으면서 거기까지 닿지 않는다고 본 단위의 자리를, 실제로 놓인 줄까지 넓힌다. 상자보다 넓은 글자
    /// 하나는 나눌 수 없어 그대로 밖으로 나가는데, 장평으로 늘인 큰 글자는 글꼴의 줄 높이보다도 멀리 나간다 (PR 리뷰).
    private func measureReaches(of page: PaintedPage, beside point: CGPoint) {
        for ordinal in page.units.indices where !page.measured.contains(ordinal) {
            let reach = page.reaches[ordinal]
            guard !reach.contains(point), reach.minY <= point.y, point.y < reach.maxY else { continue }
            page.measured.insert(ordinal)
            let margin = page.units[ordinal].rect.minX - reach.minX
            for line in drawnLines(pageIndex: page.pageIndex, unitOrdinal: ordinal) {
                let drawn = line.selectionRect
                page.reaches[ordinal] = page.reaches[ordinal].union(CGRect(
                    x: drawn.minX - margin, y: reach.minY, width: drawn.width + 2 * margin,
                    height: reach.height
                ))
            }
        }
    }

    /// 한 블록에서 이 자리를 위에서부터 보아 고른 단위와, 거기에 무엇이든 칠해져 있는가. 칠에 가려지거나 빈자리면 상자가
    /// 점을 담는 맨 위의 단위다 — 채운 칸이면 그 칸의 글이다. `isCovered`면 위의 블록이 이미 덮은 자리다.
    private func topmostUnit(
        at point: CGPoint, inBlock blockIndex: Int, of page: PaintedPage, pageIndex: Int,
        isCovered: Bool
    ) -> (ordinal: Int?, isPainted: Bool) {
        var boxed: Int?
        var isCovered = isCovered
        for item in page.items(ofBlock: blockIndex).reversed() {
            switch item {
            case let .text(ordinal) where page.reaches[ordinal].contains(point):
                if !isCovered, lineInks(of: page, unitOrdinal: ordinal, pageIndex: pageIndex)
                    .contains(where: { $0.contains(point) })
                {
                    return (ordinal, true)
                }
                boxed = boxed ?? (page.units[ordinal].rect.contains(point) ? ordinal : nil)
            case let .cover(cover) where cover.contains(point):
                isCovered = true
            case .text, .cover:
                continue
            }
            if isCovered, boxed != nil {
                break
            }
        }
        return (boxed, isCovered)
    }

    /// 글자 위치·첨자로 옮겨진 글자가 있는 단위에서 이 자리에 글자를 그린 줄 — 겹치면 나중에 그려진 줄이다. 옮겨진 글자가
    /// 없는 단위거나 빈자리면 nil이고, 줄 상자로 고른다. 옮겨진 글자는 다른 줄의 자리에 놓일 수 있다 (PR 리뷰). 글자의 획은
    /// 옮겨진 글자가 있을 때만 잰다 — 긴 보통 문단을 처음 누를 때마다 모두 재면 느리다 (PR 리뷰).
    func shiftedLineIndex(at point: CGPoint, unitOrdinal: Int, pageIndex: Int) -> Int? {
        let page = paintedPage(pageIndex, units: units(forPage: pageIndex))
        guard HwpDrawnTextLayout.carriesGlyphOffset(page.units[unitOrdinal].attributedString)
        else { return nil }
        let inks = lineInks(of: page, unitOrdinal: unitOrdinal, pageIndex: pageIndex)
        return inks.lastIndex { $0.contains(point) }
    }

    private func lineInks(
        of page: PaintedPage, unitOrdinal: Int, pageIndex: Int
    ) -> [HwpDrawnLineInk] {
        if let inks = page.lineInks[unitOrdinal] {
            return inks
        }
        let text = page.units[unitOrdinal].attributedString
        let inks = drawnLines(pageIndex: pageIndex, unitOrdinal: unitOrdinal)
            .map { HwpDrawnLineInk(line: $0, in: text) }
        page.lineInks[unitOrdinal] = inks
        return inks
    }

    private func paintedPage(_ pageIndex: Int, units: [HwpTextUnit]) -> PaintedPage {
        if let page = paintedPages.last(where: { $0.pageIndex == pageIndex }) {
            return page
        }
        let page = PaintedPage(
            pageIndex: pageIndex, blocks: document.pages[pageIndex].blocks, units: units,
            imageStore: document.imageStore
        )
        paintedPages = paintedPages.suffix(Self.paintedPageLimit - 1) + [page]
        return page
    }

    /// 들고 있을 쪽의 수 — 글을 끄는 손가락 아래의 쪽들이면 된다. 쪽마다 글과 그리기 명령을 들고 있으므로 긴 문서를 훑어
    /// 고르는 동안 쌓이지 않게 한다 (PR 리뷰). 보이는 쪽을 아는 뷰는 단위 캐시와 함께 덜어 낸다 (`evictUnits`).
    static let paintedPageLimit = 8

    /// 한 쪽에 그려진 것들 — 글을 끌어 고르는 동안 점마다 묻으므로 한 번 만들어 둔다 (PR 리뷰). 그리기 명령은 글이 겹친
    /// 블록만, 글줄은 점이 닿은 글만 잰다.
    final class PaintedPage {
        let pageIndex: Int
        let units: [HwpTextUnit]
        /// 단위마다 글자가 닿을 수 있는 자리 — 속성만 보고 어림한 것이고, `measured`는 놓인 줄까지 넓힌 단위다.
        fileprivate(set) var reaches: [CGRect]
        fileprivate(set) var measured: Set<Int> = []
        /// 블록이 그려지는 차례
        private(set) lazy var blockOrder = AnyHwpBlock.paintOrdered(blocks).map(\.0)
        /// 블록마다 무엇이든 칠해질 수 있는 자리 — 표·글상자의 개체와 테두리는 상자 밖에도 그려진다 (PR 리뷰)
        private(set) lazy var paintedBounds = blocks.map(HwpHitTester.paintedBounds)
        /// 단위마다 줄의 글자가 칠해진 자리
        var lineInks: [Int: [HwpDrawnLineInk]] = [:]
        private let blocks: [AnyHwpBlock]
        private let imageStore: HwpImageStore
        /// 블록마다 그 글의 단위들
        private let ordinals: [Int: [Int]]
        private var items: [Int: [Item]] = [:]

        enum Item {
            /// 단위의 순번
            case text(Int)
            /// 글이 아닌 것이 가리는 자리
            case cover(HwpPaintCover)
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

        init(
            pageIndex: Int, blocks: [AnyHwpBlock], units: [HwpTextUnit], imageStore: HwpImageStore
        ) {
            self.pageIndex = pageIndex
            self.blocks = blocks
            self.imageStore = imageStore
            self.units = units
            reaches = units.map {
                HwpHitTester.textBounds($0.rect, of: $0.attributedString, includingOverhang: true)
            }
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
            // 가리는 자리만 보므로 글꼴 해석기는 주지 않는다. 그림은 저장소에 있어야 테두리까지 나온다.
            let painted = HwpPaintListBuilder(imageStore: imageStore).paintCommands(for: blocks[blockIndex])
                .compactMap { command -> Item? in
                    guard case let .drawText(attributed, origin, _) = command else {
                        return HwpPaintCover(command).map { .cover($0) }
                    }
                    return drawn[DrawKey(attributed, at: origin)].map { .text($0) }
                }
            items[blockIndex] = painted
            return painted
        }
    }
}

/// 그리기 명령 하나가 아래에 그려진 것을 가리는 자리. 비쳐 보이는 칠과 선은 가리지 않고, 선만 두른 도형은 속이 비친다.
struct HwpPaintCover {
    private var rect: CGRect?
    private var paths: [CGPath] = []

    init?(_ command: HwpPaintCommand) {
        switch command {
        case let .fillRect(filled, color):
            guard color.alpha >= 1 else { return nil }
            rect = filled
        case let .strokeRect(outline, color, width):
            guard color.alpha >= 1 else { return nil }
            paths = [HwpShapeGeometry.strokedPath(
                of: CGPath(rect: outline, transform: nil), width: width
            )]
        case let .drawPath(path, fill, stroke, strokeWidth):
            if let fill, fill.alpha >= 1 {
                paths.append(path)
            }
            if let stroke, stroke.alpha >= 1 {
                paths.append(HwpShapeGeometry.strokedPath(of: path, width: strokeWidth))
            }
            guard !paths.isEmpty else { return nil }
        case let .drawImage(_, drawn), let .drawPlaceholder(drawn, _):
            rect = drawn
        case let .drawImageReference(_, drawn, _, clipRect):
            rect = clipRect.map(drawn.intersection) ?? drawn
        case .drawText, .hyperlink:
            return nil
        }
    }

    func contains(_ point: CGPoint) -> Bool {
        rect?.contains(point) ?? false || paths.contains { $0.contains(point) }
    }
}
