import CoreGraphics
import CoreText
import Foundation

/// 쪽보다 큰 물리 행을 그 자리에서 자를 때(`HwpTableSplitter.fillSegment`)의 칸 하나.
///
/// 쪽 끝 자르기(`HwpTableCellPieces`)와 달리 내용을 다시 놓지 않고 상자와 함께 절단선에서 나누기만 한다. 아래 조각은
/// 쪽마다 다시 잘리므로 절단선 가까이만 하나씩 보고 나머지는 통째로 넘긴다 — 남은 줄·문단·개체를 쪽마다 다시 훑으면
/// 큰 칸 하나가 쪽 수 × 남은 내용만큼 든다 (PR 리뷰).
struct HwpTableCellForcedCut {
    private let cell: HwpTableCellFrame
    private let objects: HwpTableCellObjects
    private var reader: HwpTableCellObjectReader

    init(_ cell: HwpTableCellFrame) {
        let resolved = cell.resolvedForCut()
        var reader = HwpTableCellObjectReader(resolved)
        objects = resolved.objects.indexed(by: &reader)
        self.cell = resolved
        self.reader = reader
    }

    // MARK: 절단선

    /// `cutY`보다 위에서 시작하는, 줄 사이에서 나눌 수 있는 문단들
    func splittableParagraphs(above cutY: CGFloat) -> [HwpLaidOutParagraph] {
        paragraphs(above: cutY).filter { $0.lineCount > 1 && $0.cutBottom > $0.rect.minY }
    }

    /// `cutY`보다 위에서 시작하는 문단들
    private func paragraphs(above cutY: CGFloat) -> [HwpLaidOutParagraph] {
        isInOrder
            ? Array(cell.paragraphList.prefix { $0.rect.minY < cutY - 0.5 })
            : cell.paragraphList.filter { $0.rect.minY < cutY - 0.5 }
    }

    /// 칸 내용이 시작하는 자리 — 이 위에는 칸 여백뿐이다.
    var contentTop: CGFloat {
        cell.cellFrame.minY + cell.contentPlacement.leadingMargin
    }

    /// 칸의 맨 위 문단의 상단. 거기 앵커가 걸린 겹쳐 그리는 표는 위에 남길 글이 없어 앵커와 갈라질 수 있다.
    private var firstTop: CGFloat {
        let first = isInOrder
            ? cell.paragraphList.first?.rect.minY : cell.paragraphList.map(\.rect.minY).min()
        return first ?? -.greatestFiniteMagnitude
    }

    /// 앞 조각에서 이어진 칸인가
    var isContinuation: Bool {
        cell.contentPlacement.isContinuation
    }

    /// 문단이 위에서부터 차례로 놓였는가
    private var isInOrder: Bool {
        cell.paragraphList.isInOrder ?? false
    }

    /// 절단선을 지나게 두지 않는 자리
    struct UncutSpan {
        let top: CGFloat
        let bottom: CGFloat

        func crosses(_ cutY: CGFloat) -> Bool {
            top < cutY - 0.5 && bottom > cutY + 0.5
        }
    }

    /// 한 줄 문단들. 칸의 맨 위에 선 것은 올릴 자리가 없어 뺀다.
    func singleLineSpans(above cutY: CGFloat) -> [UncutSpan] {
        paragraphs(above: cutY).filter {
            $0.lineCount <= 1 && $0.rect.minY > contentTop + 0.5
        }.map { UncutSpan(top: $0.rect.minY, bottom: min($0.lastLineBottom, $0.cutBottom)) }
    }

    /// `cutY`보다 위에서 시작하면서 줄이나 글자가 `top` 아래로 나가는 문단들의 줄
    func textLines(from top: CGFloat, to cutY: CGFloat) -> [HwpTableForcedCutLines] {
        paragraphs(above: cutY).filter { $0.reaches(below: top) }.compactMap {
            HwpTableForcedCutLines($0, above: cutY, contentTop: contentTop)
        }
    }

    /// 겹쳐 그리는 표와 앵커 문단은 가르지 않는다 — 둘 가운데 높은 상단부터 표의 바닥까지. 표는 앵커 문단의 위 간격을 두기
    /// 전에 놓여 글보다 위에서 시작할 수 있으므로, 앵커가 `cutY` 아래여도 표가 위에서 시작하면 센다 (PR 리뷰). 앵커가
    /// 칸의 맨 위 문단이면 위에 남길 것이 없어 뺀다.
    func overlaySpans(above cutY: CGFloat) -> [UncutSpan] {
        guard !objects.overlayTables.isEmpty, !cell.paragraphList.isEmpty else { return [] }
        let first = firstTop
        let limit = lastAnchorTop(ofTablesAbove: cutY)
        func span(_ table: HwpNestedTableFrame) -> UncutSpan? {
            guard table.anchorTop > first + 0.5, table.anchorTop <= limit else { return nil }
            // 앵커의 상단부터 첫 줄의 베이스라인까지에서 자르면 글이 아래로 가고 표도 따라간다 (PR 리뷰).
            let span = UncutSpan(
                top: min(table.anchorTop, table.rect.minY),
                bottom: max(
                    table.contentBottom, table.anchorTop + 1, (firstBaseline(ofAnchorOf: table) ?? 0) + 0.5
                )
            )
            return span.top < cutY - 0.5 ? span : nil
        }
        return [objects.overlayTables.lined, objects.overlayTables.placed].flatMap { tables in
            guard isInOrder else { return tables.compactMap(span) }
            // 따로 든 표들 뒤로는 앵커 차례다 — 앞 조각에 앵커를 두고 온 표들은 건너뛴다.
            let ordered = tables.end(from: tables.leadingCount) { $0.anchorTop <= first + 0.5 }
            let near = tables[ordered...].prefix { $0.anchorTop <= limit }
            return tables[..<tables.leadingCount].compactMap(span) + near.compactMap(span)
        }
    }

    /// `table`의 앵커 문단이 이 칸에 있으면 그 첫 줄의 베이스라인
    private func firstBaseline(ofAnchorOf table: HwpNestedTableFrame) -> CGFloat? {
        guard let index = cell.contentPlacement.anchorPosition(of: table)?.paragraph,
              cell.paragraphList.indices ~= index
        else { return nil }
        let paragraph = cell.paragraphList[index]
        return (paragraph.remainder?.frames ?? paragraph.frame.lines[...]).first.map {
            paragraph.rect.minY + $0.baseline
        }
    }

    /// `cutY` 위에서 시작하는 겹침 표의 앵커 문단 가운데 가장 낮은 상단. 위 간격은 앞 문단 바로 아래부터이므로, 문단이 차례대로
    /// 놓였으면 `cutY`를 넘는 첫 문단까지다 — 그 뒤 문단의 표는 `cutY` 아래에서 시작한다.
    private func lastAnchorTop(ofTablesAbove cutY: CGFloat) -> CGFloat {
        guard isInOrder else { return .greatestFiniteMagnitude }
        let paragraphs = cell.paragraphList
        let next = paragraphs.end(from: 0) { $0.rect.maxY < cutY + 0.5 }
        guard next < paragraphs.count else { return .greatestFiniteMagnitude }
        return max(cutY, paragraphs[next].rect.minY + 0.5)
    }

    // MARK: 나누기

    /// 첫 줄부터 아래로 가는 문단들 — 앵커 문단을 따라가는 개체는 이 문단들의 것이 아래로 간다.
    fileprivate struct MovedParagraphs {
        /// 그 첫 문단. 문단이 차례대로 놓였으면 여기부터 모두다.
        var first: Int
        /// 차례대로 놓이지 않은 칸의 것들
        var scattered: Set<Int>?
        /// 가장 높은 상단
        var top = CGFloat.greatestFiniteMagnitude

        func contains(_ paragraph: Int) -> Bool {
            scattered?.contains(paragraph) ?? (paragraph >= first)
        }
    }

    /// 문단을 나눈 자리
    private struct Division {
        var top: [HwpLaidOutParagraph]
        var bottom = HwpTableCellParagraphs([])
        var moved: MovedParagraphs
        var numbering: Numbering

        /// 아래로 가는 문단들의 상단
        var bottomTop: CGFloat? {
            switch numbering {
            case .suffix: bottom.first?.rect.minY
            case .scattered: bottom.map(\.rect.minY).min()
            }
        }
    }

    /// 개체를 나눈 자리
    private struct ObjectDivision {
        let top: HwpTableCellObjects
        let bottom: HwpTableCellObjects
        /// 이어진 칸으로서 문서에서 떼는 몫
        let continuedCount: Int
        /// 아래로 가는 개체들의 상단
        var bottomTop: CGFloat?
    }

    /// 아래 조각의 줄·문단 번호 (`HwpTableCellContentPlacement`)
    private enum Numbering {
        /// 이 줄부터 통째로 아래에 있다.
        case suffix(HwpTableCellContentPlacement.LinePosition)
        /// 문단마다 아래 조각에서 놓인 자리와 그 문단에서 두고 온 줄 수. 다 두고 왔으면 nil이다.
        case scattered([(paragraph: Int, lines: Int)?])
    }

    /// `cutY`의 위·아래 조각과, 이어진 칸으로서 문서에서 떼는 몫. `columnHeight`는 `Divider.columnHeight`다.
    mutating func divided(
        at cutY: CGFloat, columnHeight: CGFloat? = nil
    ) -> (top: HwpTableCellFrame, bottom: HwpTableCellFrame, continuedCount: Int) {
        let division = isInOrder ? divideParagraphs(at: cutY) : scatterParagraphs(at: cutY)
        let objects = divideObjects(at: cutY, division, columnHeight: columnHeight)
        let frames = HwpTableSplitter.splitRect(cell.cellFrame, at: cutY)
        // 절단선이 내용 사이를 지나면 두 조각 모두 원래 정렬 몫이 남지 않는다. 내용이 통째로 한쪽에
        // 남으면 그 조각의 내용은 정렬로 내려간 자리 그대로다 — 다시 자를 때 걷을 수 있게 남긴다.
        func placement(leaving offset: CGFloat, whole: Bool) -> HwpTableCellContentPlacement {
            var placement = cell.contentPlacement
            placement.alignmentOffset = whole ? max(0, offset) : 0
            return placement
        }
        let offset = cell.contentPlacement.alignmentOffset
        let kept = cell.replacingContents(
            frame: frames.top, paragraphs: .init(division.top), objects: objects.top
        )
        // 쪽에 쌓이는 조각이 남은 칸 전체의 자리를 붙들지 않게 한다 (PR 리뷰).
        let top = kept.withContentPlacement(placement(
            leaving: offset, whole: division.bottom.isEmpty && objects.bottom.isEmpty
        ).limited(to: kept))
        var below = placement(
            leaving: offset - frames.top.height,
            whole: division.top.isEmpty && objects.top.isEmpty
        )
        // 위 여백은 앞 조각에 두고 왔다 — 온전히 있는 것으로 치면 다시 자를 때 내용을 조각 위로 올린다 (PR 리뷰).
        below.remainingTopMargin = [division.bottomTop, objects.bottomTop].compactMap { $0 }.min().map {
            min(max(0, $0 - below.alignmentOffset - frames.bottom.minY), below.topMargin)
        }
        switch division.numbering {
        case let .suffix(line):
            let bottom = cell.replacingContents(
                frame: frames.bottom, paragraphs: division.bottom, objects: objects.bottom
            ).withContentPlacement(below.dropping(paragraphs: line.paragraph, lines: line.line))
            return (top, bottom, objects.continuedCount)
        case let .scattered(places):
            func position(
                _ line: HwpTableCellContentPlacement.LinePosition
            ) -> HwpTableCellContentPlacement.LinePosition? {
                guard places.indices.contains(line.paragraph), let place = places[line.paragraph]
                else { return nil }
                var moved = line
                moved.paragraph = place.paragraph
                if line.stackedTable == nil {
                    moved.line -= place.lines
                }
                return moved.line < 0 ? nil : moved
            }
            let bottom = cell.replacingContents(
                frame: frames.bottom, paragraphs: division.bottom,
                objects: objects.bottom.relisted {
                    below.renumbered($0, below: position)
                }
            )
            let placement = below.renumbered(below: position).limited(to: bottom)
            return (top, bottom.withContentPlacement(placement), objects.continuedCount)
        }
    }

    /// 문단 하나의 두 몫
    private enum Share {
        case above
        /// 줄을 쟀으면 그 값을 갖춘 문단이다 — 단보다 큰 줄은 여러 쪽에서 다시 잰다.
        case below(HwpLaidOutParagraph)
        case split(top: HwpLaidOutParagraph, bottom: HwpLaidOutParagraph, lineCount: Int)

        var isAbove: Bool {
            guard case .above = self else { return false }
            return true
        }
    }

    /// 절단선에 걸친 문단은 줄 단위로 나눈다 (`HwpTableForcedCutLines`). 줄 정보가 없으면 통째로 위에 남긴다.
    private func share(of paragraph: HwpLaidOutParagraph, at cutY: CGFloat) -> Share {
        // 높이가 없는 문단도 절단선에서 시작하면 아래다 — 글은 그 아래에 그려진다 (PR 리뷰).
        let start = paragraph.rect.minY
        guard start < cutY - 0.5 else { return .below(paragraph) }
        guard paragraph.reaches(below: cutY) else { return .above }
        let paragraph = paragraph.measuredForCuts
        guard var fitting = HwpTableForcedCutLines(
            paragraph, above: cutY, contentTop: contentTop
        )?.leading(at: cutY), fitting.count < paragraph.lineCount else { return .above }
        guard fitting.count > 0 else { return .below(paragraph) }
        let lines = paragraph.remainingLines
        let height = paragraph.cutBottom - start
        // 절단선을 넘겨 남긴 줄의 전진량이 저장본 줄 캐시의 높이보다 크면 아래 조각의 높이가 음수가 된다 (PR 리뷰).
        if fitting.height >= height {
            fitting.height = max(cutY - start, lines.compressed(fitting.height, into: height))
        }
        let pieces = HwpTableSplitter.fragments(
            of: paragraph, lines: lines, topLineCount: fitting.count, cutY: start + fitting.height
        )
        return .split(top: pieces.top, bottom: pieces.bottom, lineCount: fitting.count)
    }

    /// 차례대로 놓인 문단들 — 하나가 아래로 가면 뒤 문단도 모두 아래다.
    private func divideParagraphs(at cutY: CGFloat) -> Division {
        let paragraphs = cell.paragraphList
        var top: [HwpLaidOutParagraph] = []
        for (index, paragraph) in paragraphs.enumerated() {
            let share = share(of: paragraph, at: cutY)
            // 음수 문단 간격으로 줄어든 상자 밖에 줄이 남은 문단이 갈리면 절단선 위에서 시작하는 뒤 문단은 따로 본다.
            if !share.isAbove, index + 1 < paragraphs.count,
               paragraphs[index + 1].rect.minY < cutY - 0.5
            {
                return scatterParagraphs(at: cutY)
            }
            switch share {
            case .above:
                top.append(paragraph)
            case let .below(paragraph):
                return Division(
                    top: top, bottom: paragraphs.dropping(index, head: paragraph),
                    moved: .init(first: index, top: paragraph.rect.minY),
                    numbering: .suffix(.init(paragraph: index, line: 0))
                )
            case let .split(above, below, lineCount):
                let next = index + 1
                return Division(
                    top: top + [above], bottom: paragraphs.dropping(index, head: below),
                    moved: .init(
                        first: next, top: next < paragraphs.count
                            ? paragraphs[next].rect.minY : .greatestFiniteMagnitude
                    ),
                    numbering: .suffix(.init(paragraph: index, line: lineCount))
                )
            }
        }
        return Division(
            top: top, moved: .init(first: paragraphs.count),
            numbering: .suffix(.init(paragraph: paragraphs.count, line: 0))
        )
    }

    /// 음수 문단 간격으로 겹치거나 거꾸로 놓인 문단들 — 저마다 제자리로 가른다 (PR 리뷰). 앞 문단을 따라 보내면 절단선
    /// 위에 놓인 뒤 문단이 아래 조각의 상단 위에 그려진다. 조각마다 모두 다시 보므로 문서의 몫에서 뗀다
    /// (`divideObjects`).
    private func scatterParagraphs(at cutY: CGFloat) -> Division {
        var top: [HwpLaidOutParagraph] = []
        var bottom: [HwpLaidOutParagraph] = []
        var places: [(paragraph: Int, lines: Int)?] = []
        var scattered: Set<Int> = []
        var movedTop = CGFloat.greatestFiniteMagnitude
        for (index, paragraph) in cell.paragraphList.enumerated() {
            switch share(of: paragraph, at: cutY) {
            case .above:
                top.append(paragraph)
                places.append(nil)
            case let .below(paragraph):
                places.append((bottom.count, 0))
                bottom.append(paragraph)
                scattered.insert(index)
                movedTop = min(movedTop, paragraph.rect.minY)
            case let .split(above, below, lineCount):
                top.append(above)
                places.append((bottom.count, lineCount))
                bottom.append(below)
            }
        }
        return Division(
            top: top, bottom: .init(bottom),
            moved: .init(
                first: scattered.min() ?? places.count, scattered: scattered, top: movedTop
            ),
            numbering: .scattered(places)
        )
    }

    /// 개체를 조각에 배정한다. 그림은 절단면에 걸치면 양쪽 조각에 각자의 가시 영역 클립으로 배정한다 — rect 축소는
    /// 비트맵 스케일 왜곡이라 저작 기하를 유지하고 클립으로 자른다 (R32 #2, 한글: 절단면 클립). 도형·글상자는 잘라
    /// 그릴 수 없어 중심(midY)으로, 쌓인 중첩 표는 상단으로 한 조각에 배정한다 (손실 방지, #13). 칸이 담지 않는
    /// 겹침 개체는 그려진 자리와 상관없이 앵커 문단을 따라가고(`HwpTableCellContentPlacement.freeOverlays`), 겹쳐
    /// 그리는 표도 그렇다 — 절단선이 그 문단 위로 올라가 있다. 앵커를 앞 조각에 두고 온 표와 앵커가 칸의 맨 위 문단인
    /// 표는 그려진 자리로 본다.
    private mutating func divideObjects(
        at cutY: CGFloat, _ division: Division, columnHeight: CGFloat?
    ) -> ObjectDivision {
        // 하나씩 아래로 옮긴 문단
        let movedParagraphs = division.moved.scattered == nil ? 0 : division.bottom.count
        guard !objects.isEmpty else {
            return ObjectDivision(
                top: objects, bottom: objects, continuedCount: HwpTableContinuationBudget.continuedCount(
                    slicedImages: 0, movedContents: movedParagraphs
                )
            )
        }
        var divider = Divider(
            cutY: cutY, columnHeight: columnHeight, firstTop: firstTop, moved: division.moved,
            reader: reader
        )
        let stackedTables = divider.divided(objects.stackedTables)
        let overlayTables = divider.divided(objects.overlayTables)
        let images = divider.divided(objects.images)
        let shapes = divider.divided(objects.shapes)
        let textboxes = divider.divided(objects.textboxes)
        return ObjectDivision(
            top: HwpTableCellObjects(
                stackedTables: stackedTables.top, overlayTables: overlayTables.top,
                images: images.top, shapes: shapes.top, textboxes: textboxes.top
            ),
            bottom: HwpTableCellObjects(
                stackedTables: stackedTables.bottom, overlayTables: overlayTables.bottom,
                images: images.bottom, shapes: shapes.bottom, textboxes: textboxes.bottom
            ),
            continuedCount: HwpTableContinuationBudget.continuedCount(
                slicedImages: divider.slicedCount,
                movedContents: divider.movedCount + movedParagraphs
            ),
            bottomTop: divider.bottomTop
        )
    }
}

/// 칸의 개체를 절단선에서 위·아래로 나눈다.
private struct Divider {
    let cutY: CGFloat
    /// 단의 높이. 있으면 자를 수 없는 단보다 큰 개체를 가운데가 아니라 **더 많이 보이는** 조각에 둔다 — 가운데로 고르면
    /// 단의 맨 위에서 시작한 개체가 다음 조각의 위로 반 넘게 나간다.
    let columnHeight: CGFloat?
    /// 칸의 맨 위 문단의 상단
    let firstTop: CGFloat
    let moved: HwpTableCellForcedCut.MovedParagraphs
    var reader: HwpTableCellObjectReader
    /// 두 조각에 모두 실린 그림의 수
    private(set) var slicedCount = 0
    /// 통째로 넘기지 못하고 하나씩 아래로 옮긴 개체의 수
    private(set) var movedCount = 0
    /// 아래로 보낸 것들의 상단
    private(set) var bottomTop: CGFloat?

    mutating func divided<Object: HwpTableCellObject>(
        _ list: HwpTableCellObjectList<Object>
    ) -> (top: HwpTableCellObjectList<Object>, bottom: HwpTableCellObjectList<Object>) {
        let lined = division(of: list.lined)
        let placed = division(of: list.placed)
        movedCount += lined.moved.count + placed.moved.count
        return (
            .init(unordered: lined.kept + placed.kept),
            list.replacing(
                lined: lined.rest, placed: placed.rest.prepending(lined.moved + placed.moved)
            )
        )
    }

    /// 위에 남는 것과 하나씩 아래로 옮긴 것, 통째로 아래로 가는 나머지
    private mutating func division<Object: HwpTableCellObject>(
        of list: HwpTableCellContentList<Object>
    ) -> (kept: [Object], moved: [Object], rest: HwpTableCellContentList<Object>) {
        var kept: [Object] = []
        var moved: [Object] = []
        for index in list.indices {
            if let rest = list.rest(from: index), movesAll(rest) {
                noteBottom(rest.drawnTop)
                return (kept, moved, list.dropping(index))
            }
            let object = list[index]
            let place = object.uncut(in: &reader)
            if !place.isFree, let portions = object.portions(at: cutY) {
                kept += [portions.top].compactMap { $0 }
                moved += [portions.bottom].compactMap { $0 }
                slicedCount += portions.top != nil && portions.bottom != nil ? 1 : 0
                if portions.bottom != nil {
                    noteBottom(place.drawnTop)
                }
            } else if goesDown(place) {
                moved.append(object)
                noteBottom(place.drawnTop)
            } else {
                kept.append(object)
            }
        }
        return (kept, moved, .init([]))
    }

    private mutating func noteBottom(_ top: CGFloat) {
        bottomTop = min(bottomTop ?? top, top)
    }

    private func goesDown(_ place: HwpUncutCellObject) -> Bool {
        let followsAnchor = place.anchor.line.map { moved.contains($0.paragraph) }
            ?? (place.anchor.top >= moved.top - 0.5)
        if place.isFree {
            return followsAnchor
        }
        return isBelowCut(place.cutTop, drawnTop: place.drawnTop)
            || place.overlaps && followsAnchor && isTied(toAnchorAt: place.anchor.top)
    }

    /// 겹쳐 그리는 표가 `top`에서 시작하는 앵커 문단과 함께 움직이는가. 절단선은 칸의 맨 위 문단 위로는 올라가지 못하므로
    /// (`overlaySpans`), 그 문단을 따라 보내면 위 간격에 놓인 표가 아래 조각의 상단 위에 그려진다 (PR 리뷰).
    private func isTied(toAnchorAt top: CGFloat) -> Bool {
        top > firstTop + 0.5
    }

    /// 절단선 아래에 실을 자리인가. 단보다 큰 개체는 가운데가 절단선 아래여도 위에 남을 수 있다. 하나씩 볼 때와 한데 볼 때가
    /// 같이 쓴다 — 따로 어림하면 단의 맨 위 가까이에서 시작한 뒤 줄의 개체가 함께 내려간다 (PR 리뷰).
    private func isBelowCut(_ cutTop: CGFloat, drawnTop: CGFloat) -> Bool {
        min(cutTop, drawnTop + (columnHeight ?? .infinity) / 2) >= cutY
    }

    /// 한데 본 것들이 모두 온전히 아래로 가는 것이 확실한가 (`goesDown`).
    private func movesAll(_ rest: HwpTableCellObjectExtent) -> Bool {
        guard moved.scattered == nil else { return false }
        let first = reader.placement
            .undroppedPosition(.init(paragraph: moved.first, line: 0)).paragraph
        if rest.overlaps {
            return isBelowCut(rest.cutTop, drawnTop: rest.drawnTop)
                || rest.line?.paragraph ?? .max >= first && rest.anchorTop >= moved.top - 0.5
                && isTied(toAnchorAt: rest.overlayAnchorTop)
        }
        return rest.freeParagraph >= first
            && isBelowCut(rest.cutTop, drawnTop: rest.drawnTop)
    }
}
