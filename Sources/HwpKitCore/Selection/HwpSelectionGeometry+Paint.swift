import CoreGraphics
import Foundation

// MARK: - 겹친 글에서 고르기

extension HwpSelectionGeometry {
    /// 점을 포함하는 단위 가운데 그 자리에 **보이는** 것과, 거기에 칠한 줄.
    ///
    /// 단위의 상자는 단 폭 전체라 짧은 글의 상자도 옆에 보이는 다른 글을 덮는다. 상자만 견주면 글 뒤로 표의 보이는 글을
    /// 눌러도 그 위를 지나는 본문 줄의 끝이 골라진다 (PR 리뷰). 그래서 겹친 블록을 위에 그려진 것부터 훑어 이 자리에 글자를
    /// 그렸거나 무엇이든 칠한 첫 블록에서 고른다. 아무도 칠하지 않은 빈자리는 맨 위 블록의 것이고, 글이 없는 블록(줄 안
    /// 그림 등)이 덮은 자리는 그 위아래에서 처음 만나는 상자의 것이다. 글자는 제 상자 밖에도
    /// 그려지므로 (캐시보다 큰 글꼴과 줄 안 개체, 글자 위치) 후보는 상자가 아니라 놓인 줄들의 자리로 추린다 (PR 리뷰).
    ///
    /// 블록 배열은 문서 순서라 누름 판정과 같은 페인트 순서로 견준다 — 뒤에 놓인 본문이 글 앞으로 표에 가려져 있을 수 있다.
    ///
    /// 줄은 칠한 자리를 재어 고른 때만 안다 — 옮겨진 글자·그림자·밑줄은 다른 줄의 자리에 놓일 수 있어 높이로 다시 고르면 그 줄의
    /// 끝이 된다 (PR 리뷰). 모르면 nil이고, 줄 상자로 고른다. 겹치면 나중에 그려진 줄이다.
    func topmostText(
        at point: CGPoint, in units: [HwpTextUnit], pageIndex: Int
    ) -> (ordinal: Int, line: PaintedLine?)? {
        let page = paintedPage(pageIndex, units: units)
        let touching = units.indices.filter { page.reaches[$0].contains(point) }
        guard let first = touching.first else { return nil }
        if touching.count == 1, units[first].rect.contains(point),
           !page.adornedUnits.contains(first)
        {
            // 겹치지 않은 보통 글의 획은 재지 않는다 — 긴 문단을 처음 누를 때마다 모두 재면 느리다 (PR 리뷰). 글자를 옮기거나
            // 덧그린 글은 글이 하나뿐이어도 앞 그림이 그 자리를 덮었을 수 있어 아래에서 고른다 (PR 리뷰).
            return (first, nil)
        }
        let overlapping = Set(touching.map { units[$0].blockIndex })
        var blank: Int?
        var isCovered = false
        for blockIndex in page.blockOrder.reversed()
            where overlapping.contains(blockIndex) || page.paintedBounds[blockIndex].contains(point)
        {
            let found = topmostUnit(
                at: point, inBlock: blockIndex, of: page, isCovered: isCovered
            )
            if found.isPainted, let ordinal = found.ordinal ?? blank {
                return (ordinal, found.line)
            }
            isCovered = isCovered || found.isPainted
            blank = blank ?? found.ordinal
        }
        return blank.map { ($0, nil) }
    }

    /// 한 블록에서 이 자리를 위에서부터 보아 고른 단위와 거기에 칠한 줄, 그리고 무엇이든 칠해져 있는가. 칠에 가려지거나 빈자리면 상자가
    /// 점을 담는 맨 위의 단위다 — 채운 칸이면 그 칸의 글이다. `isCovered`면 위의 블록이 이미 덮은 자리다.
    private func topmostUnit(
        at point: CGPoint, inBlock blockIndex: Int, of page: PaintedPage, isCovered: Bool
    ) -> (ordinal: Int?, line: PaintedLine?, isPainted: Bool) {
        var boxed: Int?
        var isCovered = isCovered
        for item in page.items(ofBlock: blockIndex).reversed() {
            switch item {
            case let .text(ordinal) where page.reaches[ordinal].contains(point):
                if !isCovered, let line = page.line(at: point, ofUnit: ordinal) {
                    return (ordinal, line, true)
                }
                boxed = boxed ?? (page.units[ordinal].rect.contains(point) ? ordinal : nil)
            case let .cover(cover) where !isCovered && cover.contains(point):
                isCovered = true
            case .text, .cover:
                continue
            }
            if isCovered, boxed != nil {
                break
            }
        }
        return (boxed, nil, isCovered)
    }

    private func paintedPage(_ pageIndex: Int, units: [HwpTextUnit]) -> PaintedPage {
        if let page = paintedPages.last(where: { $0.pageIndex == pageIndex }) {
            return page
        }
        let page = PaintedPage(
            pageIndex: pageIndex, blocks: document.pages[pageIndex].blocks, units: units,
            lines: units.indices.map { drawnLines(pageIndex: pageIndex, unitOrdinal: $0) },
            imageStore: document.imageStore
        )
        paintedPages = paintedPages.suffix(Self.paintedPageLimit - 1) + [page]
        return page
    }

    /// 들고 있을 쪽의 수 — 글을 끄는 손가락 아래의 쪽들이면 된다. 쪽마다 글과 그리기 명령을 들고 있으므로 긴 문서를 훑어
    /// 고르는 동안 쌓이지 않게 한다 (PR 리뷰). 보이는 쪽을 아는 뷰는 단위 캐시와 함께 덜어 낸다 (`evictUnits`).
    static let paintedPageLimit = 8

    /// 누른 자리를 칠한 줄
    struct PaintedLine: Equatable {
        /// 단위 안의 몇째 줄인가
        let index: Int
        /// 칠한 것이 제 글자에서 오른쪽으로 밀린 거리 — 옆으로 드리운 그림자를 누르면 그 글자를 고른다 (PR 리뷰).
        let shift: CGFloat
    }

    /// 한 쪽에 그려진 것들 — 글을 끌어 고르는 동안 점마다 묻으므로 한 번 만들어 둔다 (PR 리뷰). 그리기 명령은 글이 겹친
    /// 블록만, 글줄은 점이 닿은 글만 잰다.
    final class PaintedPage {
        let pageIndex: Int
        let units: [HwpTextUnit]
        /// 단위마다 놓인 줄 — 글자가 닿을 수 있는 자리와 칠해진 자리를 함께 잰다. 단위가 많은 쪽은 줄 캐시에 다 안 든다.
        private let lines: [[HwpDrawnLine]]
        /// 단위마다 글자가 닿을 수 있는 자리 — 상자와 **놓인 줄들**에, 줄 상자 밖으로 나가는 획의 몫을 더한 것이다. 상자의
        /// 크기와 글꼴만 보고 어림하면 줄이 그보다 멀리 놓일 때마다 보이는 글을 놓친다 (PR 리뷰): 상자보다 넓은 글자,
        /// 글꼴보다 높은 줄 안 개체, 저장된 높이가 줄마다 조금씩 짧은 문단이 모두 그렇다. 글자의 획도, 획에 덧그린 것도
        /// 글꼴의 크기로 어림하지 않는다 (PR 리뷰): 보통 글은 줄째로 획의 자리를 얻고, 장식·그림자처럼 덧그리는 것이 있는
        /// 글은 칠한 자리(`inks(ofUnit:)`)를 모두 재어 합친다 — 따로 셈하면 칠이 하나 늘 때마다 후보에서 빠진다.
        let reaches: [CGRect]
        /// 글자를 옮기거나 덧그리는 단위들 (`HwpDrawnLine.isAdorned`) — 끄는 점마다 긴 문단의 글자 모양을 모두 훑지 않게 적어
        /// 둔다 (PR 리뷰). 칠한 자리는 이미 재어 두었다.
        let adornedUnits: Set<Int>
        /// 블록이 그려지는 차례
        private(set) lazy var blockOrder = AnyHwpBlock.paintOrdered(blocks).map(\.0)
        /// 각주 구분선을 긋는 블록과 그 선 — 나눠 쓰는 선은 한 블록만 긋는다 (PR 리뷰).
        private lazy var separators = HwpPaintListBuilder.drawnSeparators(
            in: blockOrder.map { (index: $0, block: blocks[$0]) }
        )
        /// 블록마다 무엇이든 칠해질 수 있는 자리 — 표·글상자의 개체와 테두리, 각주 구분선은 상자 밖에도 그려진다 (PR 리뷰)
        private(set) lazy var paintedBounds = blocks.indices.map { index in
            let bounds = HwpHitTester.paintedBounds(of: blocks[index])
            return separators[index].map(bounds.union) ?? bounds
        }

        /// 잰 단위만 담는다 (`inks(ofUnit:)`)
        private(set) var lineInks: [Int: [HwpDrawnLineInk]]
        private let blocks: [AnyHwpBlock]
        private let imageStore: HwpImageStore
        /// 블록마다 그 글의 단위들
        private let ordinals: [Int: [Int]]
        private var items: [Int: [Item]] = [:]
        /// 뒤가 비칠 수 있는 그림인가 — 그림마다 머리 정보를 한 번만 읽는다.
        private var seeThroughImages: [UInt32: Bool] = [:]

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
            pageIndex: Int, blocks: [AnyHwpBlock], units: [HwpTextUnit],
            lines: [[HwpDrawnLine]], imageStore: HwpImageStore
        ) {
            self.pageIndex = pageIndex
            self.blocks = blocks
            self.imageStore = imageStore
            self.units = units
            self.lines = lines
            var measured: [Int: [HwpDrawnLineInk]] = [:]
            reaches = units.indices.map { ordinal in
                let text = units[ordinal].attributedString
                let reach = HwpHitTester.textBounds(
                    lines[ordinal].reduce(units[ordinal].rect) { $0.union($1.selectionRect) },
                    of: text, includingOverhang: true
                )
                guard HwpDrawnLine.isAdorned(text) else {
                    return lines[ordinal].reduce(reach) { $0.union($1.glyphBounds) }
                }
                let inks = lines[ordinal].map { HwpDrawnLineInk(line: $0, in: text) }
                measured[ordinal] = inks
                return inks.flatMap(\.rects).reduce(reach) { $0.union($1) }
            }
            lineInks = measured
            adornedUnits = Set(measured.keys)
            ordinals = Dictionary(grouping: units.indices) { units[$0].blockIndex }
        }

        /// 단위에서 이 자리를 칠한 줄 — 겹치면 나중에 그려진 줄이고, 빈자리면 nil이다.
        func line(at point: CGPoint, ofUnit ordinal: Int) -> PaintedLine? {
            let inks = inks(ofUnit: ordinal)
            return inks.indices.reversed().lazy.compactMap { index in
                inks[index].shift(at: point).map { PaintedLine(index: index, shift: $0) }
            }.first
        }

        /// 단위의 줄마다 글자가 칠해진 자리
        func inks(ofUnit ordinal: Int) -> [HwpDrawnLineInk] {
            if let cached = lineInks[ordinal] {
                return cached
            }
            let measured = lines[ordinal].map {
                HwpDrawnLineInk(line: $0, in: units[ordinal].attributedString)
            }
            lineInks[ordinal] = measured
            return measured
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
            let painted = HwpPaintListBuilder(imageStore: imageStore)
                .paintCommands(
                    for: blocks[blockIndex], drawsSeparator: separators[blockIndex] != nil
                )
                .compactMap { command -> Item? in
                    guard case let .drawText(attributed, origin, _) = command else {
                        return HwpPaintCover(command, isSeeThrough: isSeeThrough).map { .cover($0) }
                    }
                    return drawn[DrawKey(attributed, at: origin)].map { .text($0) }
                }
            items[blockIndex] = painted
            return painted
        }

        private func isSeeThrough(_ binItemId: UInt32) -> Bool {
            if let known = seeThroughImages[binItemId] {
                return known
            }
            let result = imageStore.data(forBinItemId: binItemId)
                .map(HwpImageAdapter().mayBeTransparent) ?? false
            seeThroughImages[binItemId] = result
            return result
        }
    }
}

/// 그리기 명령 하나가 아래에 그려진 것을 가리는 자리. 비쳐 보이는 칠과 선은 가리지 않고, 선만 두른 도형은 속이 비친다.
/// 투명도가 있는 그림도 통째로 가리지 않는다 — 어느 화소가 비치는지 보려면 글을 끄는 동안 그림을 풀어야 한다 (PR 리뷰).
struct HwpPaintCover {
    private var rect: CGRect?
    /// 칠한 경로들 — 글을 끄는 동안 블록의 테두리마다 묻으므로 상자로 먼저 거른다.
    private var paths: [(path: CGPath, bounds: CGRect)] = []

    init?(_ command: HwpPaintCommand, isSeeThrough: (_ binItemId: UInt32) -> Bool) {
        switch command {
        case let .fillRect(filled, color):
            guard color.alpha >= 1 else { return nil }
            rect = filled
        case let .strokeRect(outline, color, width):
            guard color.alpha >= 1 else { return nil }
            add(Self.stroked(CGPath(rect: outline, transform: nil), width: width))
        case let .drawPath(path, fill, stroke, strokeWidth):
            if let fill, fill.alpha >= 1 {
                add(path)
            }
            if let stroke, stroke.alpha >= 1 {
                add(Self.stroked(path, width: strokeWidth))
            }
            guard !paths.isEmpty else { return nil }
        case let .drawImage(_, drawn), let .drawPlaceholder(drawn, _):
            rect = drawn
        case let .drawImageReference(binItemId, drawn, _, clipRect):
            guard !isSeeThrough(binItemId) else { return nil }
            rect = clipRect.map(drawn.intersection) ?? drawn
        case .drawText, .hyperlink:
            return nil
        }
    }

    private mutating func add(_ path: CGPath) {
        paths.append((path, path.boundingBox))
    }

    /// 선이 가리는 자리는 제 굵기만큼이다 — 누름을 받으려고 가는 선을 넓힌 자리(`HwpShapeGeometry.strokedPath`)로 재면 선
    /// 옆에 보이는 글이 가려진 것이 된다 (PR 리뷰). 굵기 0은 렌더러가 가장 가는 선으로 그리므로 넓힌 것을 쓴다.
    private static func stroked(_ path: CGPath, width: CGFloat) -> CGPath {
        HwpShapeGeometry.strokedPath(of: path, width: width, minimumWidth: width > 0 ? 0 : 1)
    }

    func contains(_ point: CGPoint) -> Bool {
        rect?.contains(point) ?? false
            || paths.contains { $0.bounds.contains(point) && $0.path.contains(point) }
    }
}
