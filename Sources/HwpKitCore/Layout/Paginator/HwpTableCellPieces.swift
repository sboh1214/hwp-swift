import CoreGraphics
import CoreHwp
import Foundation

/// 칸 하나를 쪽 끝에서 가른 두 조각의 내용.
///
/// 정렬을 걷은(위 정렬) 자리에서 줄을 위에서부터 세어 들어가는 만큼 위 조각에 두고, 나머지는
/// 아래 조각의 위 여백에서 다시 시작한다. 문단에 붙은 중첩 표와 개체는 가르지 않는다.
struct HwpTableCellPieces {
    let source: HwpTableCellFrame
    let top: HwpTableCellFrame
    /// 아래 조각의 내용. 아래로 가는 것이 없으면 nil.
    private let bottom: Bottom?
    /// 첫 줄이 위 조각에 들어가고 잘린 자리에 걸친 개체가 없다 — 이 칸이 행을 자르게 두는가. 거짓이면 막은 내용을 보낼
    /// 때(`sendsCrossing`)만 두 조각을 쓴다.
    let startsAboveCut: Bool
    /// 이어진 칸으로서 문서에서 떼는 몫 (`HwpTableContinuationBudget.continuedCount`)
    let continuedCount: Int

    /// 아래 조각의 내용 (정렬을 걷은, 가르기 전의 좌표)
    private struct Bottom {
        let paragraphs: HwpTableCellParagraphs
        let objects: HwpTableCellObjects
        var placement: HwpTableCellContentPlacement
        /// 조각의 위 여백 아래에 올 자리
        let start: CGFloat
        /// 가장 낮은 줄 상자나 개체의 바닥
        let end: CGFloat

        /// 이 조각에서 버린 여백(`droppingExhaustedMargins`)도 다음 조각에서는 다시 본다. 다음 조각은 온전한 위 여백 아래에서
        /// 시작한다.
        func withMargins(of cell: HwpTableCellFrame) -> Bottom {
            var copy = self
            copy.placement = placement.withMargins(of: cell.contentPlacement)
            copy.placement.remainingTopMargin = nil
            return copy
        }
    }

    /// 위·아래 문단과 가른 자리 (아래가 없으면 nil).
    private struct Division {
        let top: HwpTableCellParagraphs
        var bottom = HwpTableCellParagraphs([])
        var cut: HwpTableCellCut?
        /// 앞 문단의 중첩 표가 위 조각에 남는가
        var keepsLeadingTable = false
    }

    /// 칸을 가르는 방식
    private enum Mode {
        /// 들어가는 만큼 위에 둔다.
        case fitting
        /// 막은 떠 있는 개체와 중첩 표를 아래로 보낸다.
        case sending
        /// 이미 이어진 조각이라 더 보내지 않는다 — 맨 위 내용은 안 들어가도 위에 둔다.
        case advancing
    }

    var hasBottomContent: Bool {
        bottom != nil
    }

    /// `sendsCrossing`이면 떠 있는 개체로 막힌 칸도 가른다 — 쪽 끝에 걸린 그 개체를 아래 조각으로 보낸다
    /// (`HwpTableCellObjectDivider`). 절단선 위에서 행이 적어도 하나 끝나면 `columnEnd`가 단의 끝이다 — 절단선은 그 위의 행
    /// 경계일 수 있다.
    init(
        _ cell: HwpTableCellFrame, cutAt cutY: CGFloat, sendsCrossing: Bool = false,
        columnEnd: CGFloat? = nil
    ) {
        source = cell
        var mode: Mode = !sendsCrossing ? .fitting
            : cell.contentPlacement.isContinuation ? .advancing : .sending
        var aligned = cell.resolvedForCut()
            .movingContents(by: -cell.contentPlacement.alignmentOffset)
        if mode == .advancing {
            aligned = aligned.droppingExhaustedMargins(cutAt: cutY)
        }
        let placement = cell.contentPlacement.withMargins(of: aligned.contentPlacement)
        let limit = cutY - placement.bottomMargin - HwpTableSplitter.rowCutSlack
        let topFrame = CGRect(
            x: cell.cellFrame.minX, y: cell.cellFrame.minY,
            width: cell.cellFrame.width, height: max(0, cutY - cell.cellFrame.minY)
        )
        func topPiece(
            _ paragraphs: HwpTableCellParagraphs, _ objects: HwpTableCellObjects
        ) -> HwpTableCellFrame {
            let isInOrder = aligned.paragraphList.isInOrder ?? true
            let kept = aligned.replacingContents(
                frame: topFrame, paragraphs: isInOrder ? paragraphs : paragraphs.checkingOrder(),
                objects: objects
            )
            return kept.realigned(placement.limited(to: kept))
        }
        var reader = HwpTableCellObjectReader(aligned)
        let objects = aligned.objects.indexed(by: &reader)
        let finishesRow = columnEnd != nil
        let height = limit - aligned.cellFrame.minY - placement.leadingMargin
        let columnHeight = height + max(0, (columnEnd ?? cutY) - cutY)
        // 다음 조각은 여백을 다시 지킨다.
        let nextColumnHeight = (columnEnd ?? cutY) - cell.cellFrame.minY - HwpTableSplitter.rowCutSlack
            - cell.contentPlacement.topMargin - cell.contentPlacement.bottomMargin
        // 거의 남지 않은 자리에서 제자리로 가르면 조금씩만 나아가 쪽이 폭주한다. 행이 끝나는 조각은 그럴 일이 없으므로 글이
        // 멀리 밀려난 줄이면 가르고, 조금 걸치는 보통 줄은 그대로 둔다.
        let isNarrow = height <= HwpTableSplitter.droppedRowRemainder
        let lowest = isNarrow ? limit + HwpTableSplitter.droppedRowRemainder : limit
        if mode == .advancing, finishesRow,
           Self.fitsNextColumn(lowest, aligned.paragraphList, reader: reader, height: nextColumnHeight)
        {
            mode = .sending
        } else if mode == .advancing, finishesRow || !isNarrow,
                  Self.startsBelow(lowest, aligned.paragraphList, reader: reader)
        {
            let split = Self.cutInPlace(
                aligned, at: max(limit, aligned.cellFrame.minY), columnHeight: columnHeight,
                pullsUp: false, finishesRow: finishesRow
            )
            startsAboveCut = false
            top = topPiece(split.top.paragraphList, split.top.objects)
            bottom = split.bottom?.withMargins(of: cell)
            continuedCount = split.continuedCount
            return
        }
        let division = Self.divide(
            aligned.paragraphList, objects: objects, reader: reader, limit: limit, mode: mode
        )
        let divided = HwpTableCellObjectDivider(
            objects, reader: reader, cut: division.cut, cutY: cutY, sendsCrossing: sendsCrossing
        )
        startsAboveCut = !divided.straddles
            && (!division.top.isEmpty || division.keepsLeadingTable
                || cell.paragraphList.isEmpty && division.cut == nil)
        let scattered = division.bottom.scatteredExtent
        let isStuck = mode == .advancing && division.top.isEmpty && divided.top.isEmpty
        if isStuck, scattered != nil {
            // 겹쳐 놓인 문단의 첫 문단이 쪽 끝보다 아래에 있으면 내용 차례로는 아무것도 못 싣는다.
            let split = Self.cutInPlace(
                aligned, at: limit, columnHeight: columnHeight, pullsUp: true
            )
            if !split.top.paragraphList.isEmpty || !split.top.objects.isEmpty {
                top = topPiece(split.top.paragraphList, split.top.objects)
                bottom = split.bottom?.withMargins(of: cell)
                continuedCount = split.continuedCount
                return
            }
        }
        top = topPiece(division.top, divided.top)
        continuedCount = HwpTableContinuationBudget.continuedCount(
            slicedImages: divided.slicedCount, movedContents: divided.movedCount
        )
        bottom = divided.cut.map { cut in
            // 통째로 옮긴 문단은 문단 위 간격도 옮긴다 (한글 12.30 실측). 문단 안에서 갈랐으면 0이다.
            let lead = division.bottom.first.map {
                $0.rect.minY <= cut.start + 0.5 ? $0.spacingBefore : 0
            } ?? 0
            let start = cut.start - lead
            // 음수 문단 간격으로 첫 문단보다 위에 놓인 뒤 문단도, 줄 간격이 좁아 쪽 끝에서 자른 그림 옆에 놓인 문단도 조각
            // 안에 둔다 (PR 리뷰).
            let highest = scattered?.top ?? division.bottom.first.map { $0.rect.minY - lead } ?? start
            let text = scattered?.bottom ?? division.bottom.last?.lastLineBottom
                ?? -CGFloat.greatestFiniteMagnitude
            return Bottom(
                paragraphs: division.bottom, objects: divided.bottom,
                placement: placement.dropping(
                    paragraphs: cut.dropped.paragraphs, lines: cut.dropped.lines
                ),
                // 아무것도 못 싣고 넘어가면 첫 문단이 맨 위에 와야 다음 조각이 나아간다.
                start: isStuck ? start : min(start, highest),
                end: max(text, divided.bottomExtent, cut.start)
            ).withMargins(of: cell)
        }
    }

    /// 맨 위에 선 문단의 첫 줄에서 글이 `limit`보다 아래에 그려지는가 — 쪽보다 큰 줄 안 개체나 문단 위 간격이 글을 밀어
    /// 내렸다. 그 줄을 통째로 위 조각에 두면 글이 쪽 밖으로 나가 사라진다 (PR 리뷰).
    private static func startsBelow(
        _ limit: CGFloat, _ paragraphs: HwpTableCellParagraphs, reader: HwpTableCellObjectReader
    ) -> Bool {
        guard let first = paragraphs.first, first.rect.minY <= reader.contentTop + 0.5,
              let line = (first.remainder?.frames ?? first.frame.lines[...]).first,
              first.rect.minY + line.baseline > limit
        else { return false }
        return HwpTableForcedCutLines.visibleTextSize(
            in: line.attributedRange, of: (first.remainder?.source ?? first).attributedString
        ) != nil
    }

    /// 맨 위에 선 문단의 첫 줄이 `limit`을 넘지만 높이가 `height`인 단에는 온전히 들어가는가 — 행 경계에서 끝나는 짧은 조각에
    /// 두면 도형이 조각 밖으로 나가고 한 줄의 글과 갈린다 (PR 리뷰). 글뿐인 줄은 글자가 넘을 때만이다.
    private static func fitsNextColumn(
        _ limit: CGFloat, _ paragraphs: HwpTableCellParagraphs, reader: HwpTableCellObjectReader,
        height: CGFloat
    ) -> Bool {
        guard let first = paragraphs.first, first.rect.minY <= reader.contentTop + 0.5,
              let line = (first.remainder?.frames ?? first.frame.lines[...]).first,
              first.spacingBefore + line.boxHeight <= height
        else { return false }
        return line.inlineAnchors.isEmpty
            ? startsBelow(limit, paragraphs, reader: reader)
            : first.rect.minY + line.boxHeight > limit
    }

    /// 문단마다 제자리로 가른다 (`HwpTableCellForcedCut`) — 줄의 글은 놓인 조각에, 그림은 잘라 양쪽에 간다.
    /// `pullsUp`이면 아래로 가는 문단들을 다음 조각의 맨 위에서 시작하고, 아니면 절단선과의 거리를 지킨다. 행이 끝나는 조각에
    /// 아무것도 남지 않으면(`finishesRow`) 절단선 위에서 시작하던 것도 다음 조각의 맨 위에 온다.
    private static func cutInPlace(
        _ cell: HwpTableCellFrame, at limit: CGFloat, columnHeight: CGFloat, pullsUp: Bool,
        finishesRow: Bool = false
    ) -> (top: HwpTableCellFrame, bottom: Bottom?, continuedCount: Int) {
        var cut = HwpTableCellForcedCut(cell)
        let cutY = HwpTableSplitter.lineAlignedCut(
            for: [cut], contentTop: cut.contentTop, proposed: limit
        )
        let pieces = cut.divided(at: cutY, columnHeight: columnHeight)
        let paragraphs = pieces.bottom.paragraphList.checkingOrder()
        let objects = pieces.bottom.objects
        guard !paragraphs.isEmpty || !objects.isEmpty else {
            return (pieces.top, nil, pieces.continuedCount)
        }
        var reader = HwpTableCellObjectReader(pieces.bottom)
        // 칸이 담지 않는 겹침 개체는 조각을 키우지 않는다.
        let held = objects.bottoms(by: &reader).held
        let extent = paragraphs.scatteredExtent
        let bottom = extent?.bottom ?? paragraphs.last?.lastLineBottom ?? cutY
        var start = cutY
        if let top = extent?.top ?? paragraphs.first?.rect.minY {
            if pullsUp {
                start = held > -.greatestFiniteMagnitude ? min(top, cutY) : top
            } else if finishesRow, pieces.top.paragraphList.isEmpty, pieces.top.objects.isEmpty {
                start = min(top, cutY)
            }
        }
        return (pieces.top, Bottom(
            paragraphs: paragraphs, objects: objects, placement: pieces.bottom.contentPlacement,
            start: start, end: max(bottom, held, cutY)
        ), pieces.continuedCount)
    }

    /// 아래 조각이 담을 높이 — 아래 내용이 없으면 0. 칸 높이 상한은 표를 놓을 때와 같다.
    var bottomHeight: CGFloat {
        guard let bottom else { return 0 }
        return min(
            HwpTableLayout.maximumCellHeight,
            source.contentPlacement.topMargin + bottom.end - bottom.start
                + source.contentPlacement.bottomMargin
        )
    }

    /// `minY`(조각이 실릴 행의 상단)부터 `maxY`까지의 아래 조각.
    func bottomFrame(minY: CGFloat, maxY: CGFloat) -> HwpTableCellFrame {
        let frame = CGRect(
            x: source.cellFrame.minX, y: minY,
            width: source.cellFrame.width, height: max(0, maxY - minY)
        )
        guard let bottom else {
            return source.replacingContents(frame: frame, paragraphs: .init([]), objects: .init())
                .realigned(source.contentPlacement)
        }
        return source.replacingContents(
            frame: frame, paragraphs: bottom.paragraphs, objects: bottom.objects
        )
        .withContentPlacement(bottom.placement)
        .movingContents(by: minY + bottom.placement.topMargin - bottom.start)
        .realigned(bottom.placement)
    }

    /// 줄 상자 아래가 `limit`을 넘지 않는 줄까지 위, 나머지는 아래. 중첩 표는 제 문단에 딸려 있어 그 표가 안
    /// 들어가면 문단째 아래로 간다 — 앵커 줄만 위에 남기지 않는다.
    /// 강제로 가를 때는 첫 문단을 남기고 문단 아래에 쌓인 표부터 보낸다 (겹쳐 그리는 표는
    /// `HwpTableCellObjectDivider`가 보낸다) — 문단째 보내면 행이 끝날 때까지 빈 칸만 이어진다.
    private static func divide(
        _ paragraphs: HwpTableCellParagraphs, objects: HwpTableCellObjects,
        reader: HwpTableCellObjectReader, limit: CGFloat, mode: Mode
    ) -> Division {
        var reader = reader
        let cutY = limit + reader.placement.bottomMargin + HwpTableSplitter.rowCutSlack
        // 앞 문단의 개체가 맨 위에 있으면 그 개체가 조각을 채우므로 뒤 내용은 안 들어가는 대로 넘긴다.
        func staysAtTop(_ rect: CGRect) -> Bool {
            mode == .advancing && rect.minY <= reader.contentTop + 0.5
        }
        // 제자리로 자를 때 저만 내려온 표는 앵커를 알아도 따로 있다.
        var stacks = NestedTableCursor(
            [objects.stackedTables.lined, objects.stackedTables.placed],
            placement: reader.placement, limit: limit
        )
        var overlays = [objects.overlayTables.lined, objects.overlayTables.placed]
            .map { NestedTableCursor([$0], placement: reader.placement, limit: limit) }
        // 앞 조각에 두고 온 문단의 표가 첫 문단보다 위에 쌓여 있으면 그 표들도 위에서부터 담는다. 남은 문단이 없으면
        // 쌓인 표가 모두 그렇다.
        let firstTop = paragraphs.first?.rect.minY ?? .greatestFiniteMagnitude
        var keepsLeadingTable = false
        for index in overlays.indices {
            overlays[index].skip { reader.placement.has($0, through: -1, before: firstTop) }
        }
        while let table = stacks.next(where: {
            reader.placement.has($0, through: -1, before: firstTop)
        }) {
            guard table.contentBottom <= limit || (!keepsLeadingTable && staysAtTop(table.rect)) else {
                return Division(
                    top: .init([]), bottom: paragraphs, cut: reader.placement.cut(before: table, paragraph: 0),
                    keepsLeadingTable: keepsLeadingTable
                )
            }
            keepsLeadingTable = true
        }
        for (index, paragraph) in paragraphs.enumerated() {
            let nextTop = index + 1 < paragraphs.count
                ? paragraphs[index + 1].rect.minY : .greatestFiniteMagnitude
            let blockedStack = stacks.firstBlocked {
                reader.placement.has($0, through: index, before: nextTop)
            }
            var isBlocked = blockedStack != nil
            for kind in overlays.indices {
                let blocked = overlays[kind].firstBlocked {
                    reader.placement.has($0, through: index, before: nextTop)
                }
                isBlocked = isBlocked || blocked != nil
            }
            let isFirst = index == 0 && !keepsLeadingTable
            let keepsFirstLine = isFirst && staysAtTop(paragraph.rect)
            // 이 문단부터 통째로 아래로 가는 나눔.
            var movingWhole: Division {
                Division(
                    top: .init(Array(paragraphs.prefix(index))), bottom: paragraphs.dropping(index),
                    cut: HwpTableCellCut(
                        start: paragraph.rect.minY, line: .init(paragraph: index, line: 0)
                    ),
                    keepsLeadingTable: keepsLeadingTable
                )
            }
            guard !isBlocked || keepsFirstLine || (isFirst && mode == .sending) else {
                return movingWhole
            }
            // 상단이 쪽 끝 아래면 줄을 볼 것 없이 넘긴다 — 위 간격이 여러 쪽에 걸친 긴 문단의 줄을 쪽마다 모두 재게 된다.
            guard keepsFirstLine || paragraph.rect.minY <= limit else { return movingWhole }
            if let blankLine = paragraph.blankLineBottom {
                guard blankLine <= limit || keepsFirstLine else { return movingWhole }
            } else {
                let lines = paragraph.remainingLines
                // 저장본의 줄보다 아래까지 그려지는 문단은 줄에 놓인 개체가 쪽 끝을 넘을 때만 그려지는 자리로 본다.
                let losesObject = paragraph.overrunsCache
                    && objects.drawnLineBottom(ofParagraph: index, by: &reader) > cutY + 0.5
                if let fitting = paragraph.fittingLines(
                    lines, limit: limit, minimum: keepsFirstLine ? 1 : 0, cutsOverrun: losesObject
                ) {
                    if fitting.count > 0 {
                        let pieces = HwpTableSplitter.fragments(
                            of: paragraph, lines: lines, topLineCount: fitting.count,
                            cutY: fitting.bottom
                        )
                        return Division(
                            top: .init(paragraphs.prefix(index) + [pieces.top]),
                            bottom: paragraphs.dropping(index, head: pieces.bottom),
                            cut: HwpTableCellCut(
                                start: fitting.bottom,
                                line: .init(paragraph: index, line: fitting.count),
                                firstLine: fitting.drawnBottom
                            ),
                            keepsLeadingTable: keepsLeadingTable
                        )
                    }
                    // 저장본의 줄이 더 많아 다 안 들어가는 한 줄이라도, 칸의 첫 줄이 들어가면 한글은 행을 가른다.
                    guard paragraph.lineCount == 1,
                          keepsFirstLine || (index == 0 && paragraph.drawnLastLineBottom <= limit)
                    else { return movingWhole }
                }
            }
            if let blockedStack {
                return Division(
                    top: .init(Array(paragraphs.prefix(index + 1))),
                    bottom: paragraphs.dropping(index + 1),
                    cut: reader.placement.cut(before: blockedStack, paragraph: index + 1),
                    keepsLeadingTable: keepsLeadingTable
                )
            }
        }
        return Division(top: paragraphs, keepsLeadingTable: keepsLeadingTable)
    }
}

private extension HwpTableCellContentPlacement {
    /// `index`번째 문단까지에 딸린 표인가 — 앵커를 모르는 표는 다음 문단(상단 `nextTop`)보다 위에 있는가로 본다.
    func has(_ table: HwpNestedTableFrame, through index: Int, before nextTop: CGFloat) -> Bool {
        anchorPosition(of: table).map { $0.paragraph <= index } ?? (table.anchorTop < nextTop - 0.5)
    }

    /// 쌓인 표부터 아래로 보내는 자리. 앵커를 모르는 표는 상단(`start`)으로 가른다.
    func cut(before table: HwpNestedTableFrame, paragraph: Int) -> HwpTableCellCut {
        HwpTableCellCut(
            start: table.rect.minY,
            line: anchorPosition(of: table) ?? .init(paragraph: paragraph, line: 0)
        )
    }

    /// 위·아래 여백만 `other`의 것으로 바꾼 사본
    func withMargins(
        of other: HwpTableCellContentPlacement
    ) -> HwpTableCellContentPlacement {
        var copy = self
        copy.topMargin = other.topMargin
        copy.bottomMargin = other.bottomMargin
        copy.remainingTopMargin = other.remainingTopMargin
        return copy
    }
}

private extension HwpTableCellFrame {
    /// 칸 여백이 이어진 조각을 거의 다 차지해 첫 줄도 안 들어가면 이 조각에서만 여백을 버린 사본 — 지키면 글이 조각
    /// 밖이나 여백 안에 한 줄씩만 놓이고, 여백만 담은 빈 조각이 상한까지 이어지기도 한다 (PR 리뷰). 한 줄이라도
    /// 들어가면 한글처럼 조각마다 여백을 지킨다. 한글은 안 들어가면 글을 그리지 않는다 (12.30 실측 2026-12-26).
    func droppingExhaustedMargins(cutAt cutY: CGFloat) -> HwpTableCellFrame {
        let top = cellFrame.minY + contentPlacement.leadingMargin
        let limit = cutY - contentPlacement.bottomMargin - HwpTableSplitter.rowCutSlack
        guard limit - top <= HwpTableSplitter.droppedRowRemainder else { return self }
        if let first = paragraphList.first {
            let line = (first.remainder?.frames ?? first.frame.lines[...]).first
            let bottom = line.map { first.rect.minY + $0.boxHeight }
                ?? first.blankLineBottom ?? first.rect.maxY
            guard bottom > limit else { return self }
        }
        var placement = contentPlacement
        placement.topMargin = 0
        placement.bottomMargin = 0
        placement.remainingTopMargin = nil
        return movingContents(by: -contentPlacement.leadingMargin).withContentPlacement(placement)
    }
}

/// 문단과 나란히 위에서부터 짚어 가는 중첩 표들 — 문단마다 처음부터 훑으면 문단 많은 칸이 쪽마다 이차가 된다.
private struct NestedTableCursor {
    private let lists: [HwpTableCellContentList<HwpNestedTableFrame>]
    private let placement: HwpTableCellContentPlacement
    private let limit: CGFloat
    private var indices: [Int]

    init(
        _ lists: [HwpTableCellContentList<HwpNestedTableFrame>],
        placement: HwpTableCellContentPlacement, limit: CGFloat
    ) {
        self.lists = lists
        self.placement = placement
        self.limit = limit
        indices = lists.map { _ in 0 }
    }

    /// `belongs`인 다음 표 — 여러 목록이면 앞에 딸린 것부터다. 없으면 nil.
    mutating func next(where belongs: (HwpNestedTableFrame) -> Bool) -> HwpNestedTableFrame? {
        var first: (list: Int, table: HwpNestedTableFrame)?
        for list in lists.indices where indices[list] < lists[list].count {
            let table = lists[list][indices[list]]
            guard belongs(table), first.map({ precedes(table, $0.table) }) ?? true else { continue }
            first = (list, table)
        }
        guard let first else { return nil }
        indices[first.list] += 1
        return first.table
    }

    private func precedes(_ table: HwpNestedTableFrame, _ other: HwpNestedTableFrame) -> Bool {
        guard let line = placement.anchorPosition(of: table),
              let otherLine = placement.anchorPosition(of: other)
        else { return table.anchorTop < other.anchorTop }
        return line < otherLine
    }

    /// `belongs`인 표들을 지난다.
    mutating func skip(while belongs: (HwpNestedTableFrame) -> Bool) {
        for list in lists.indices {
            indices[list] = lists[list].end(from: indices[list], while: belongs)
        }
    }

    /// `belongs`인 표들을 지나고, 그 가운데 안 들어가는 첫 표를 낸다. 그 뒤의 표는 하나씩 보지 않는다 — 긴 문단에
    /// 딸린 표가 많으면 그 문단이 끝날 때까지 쪽마다 모두 다시 훑는다.
    mutating func firstBlocked(
        while belongs: (HwpNestedTableFrame) -> Bool
    ) -> HwpNestedTableFrame? {
        while let table = next(where: belongs) {
            if table.contentBottom > limit {
                skip(while: belongs)
                return table
            }
        }
        return nil
    }
}

extension HwpLaidOutParagraph {
    /// 줄 프레임을 비운 빈 문단이면 그 한 줄 상자의 아래.
    var blankLineBottom: CGFloat? {
        lineCount == 0 ? rect.maxY - (trailingGap ?? 0) : nil
    }

    /// `rect` 위에 비워 둔 문단 위 간격 — 측정 높이에는 들고 `rect`에는 안 든다. 문단을 가른 조각은 0이다.
    var spacingBefore: CGFloat {
        remainder == nil ? max(0, frame.totalHeight - rect.height) : 0
    }

    /// 마지막 줄 상자의 아래 — 세로 정렬이 칸 바닥에 맞추는 자리다 (`HwpTableLayout.verticallyAligned`, #193).
    /// 줄이 겹치면 그 위 큰 줄은 칸 밖으로 흘러 나간다 (한글 실측).
    ///
    /// 높이가 저장본 줄 캐시인 문단은 줄 수가 우리와 달라도 캐시의 마지막 줄 상자가 정본이다 — 문단 바닥에서 그
    /// 아래 몫(`HwpParagraphFrame.trailingGap`)을 뺀다.
    var lastLineBottom: CGFloat {
        if let blankLineBottom {
            return blankLineBottom
        }
        return heightIsMeasured
            ? drawnLastLineBottom : rect.maxY - min(rect.height, trailingGap ?? 0)
    }

    /// 첫 줄 상자의 아래 — 줄 간격은 세지 않는다.
    var firstLineBottom: CGFloat {
        guard lineCount > 1, let first = (remainder?.frames ?? frame.lines[...]).first
        else { return lastLineBottom }
        return rect.minY + first.boxHeight
    }

    /// 제자리로 자를 때(`HwpTableCellForcedCut`)의 문단 바닥. 보통은 상자의 바닥이다 — 줄끼리는 전진량의 경계에서 가른다.
    ///
    /// 음수 문단 간격이 상자를 마지막 줄의 반도 안 되게 줄였으면 그 줄 상자의 아래다 (PR 리뷰) — 상자의 바닥으로 고르면
    /// 절단선에서 시작하는 글이 위 조각에 남아 통째로 그 밖에 그려진다. 우리 줄이 캐시와 다른 문단은 캐시가 정본이다.
    var cutBottom: CGFloat {
        let lines = remainder?.frames ?? frame.lines[...]
        guard let first = lines.first, let last = lines.last, lines.count == 1 || !overrunsCache
        else { return rect.maxY }
        let top = rect.minY + last.origin.y - first.origin.y
        let bottom = lastLineBottom
        return rect.maxY - top < (bottom - top) / 2 ? bottom : rect.maxY
    }

    /// 제자리로 자를 때 이 문단의 줄이나 글자가 `cutY` 아래로 나가는가 — 줄 간격보다 큰 개체가 든 줄의 글은 문단
    /// 바닥보다 아래에 그려진다 (PR 리뷰). 저장본 줄 캐시보다 줄이 많아 문단 아래로 넘친 줄은 보지 않는다 — 그 줄은 가르지
    /// 않아도 뒤 내용과 겹쳐 있어, 아래로 보내면 다음 조각의 첫 내용을 덮는다.
    func reaches(below cutY: CGFloat) -> Bool {
        let bottom = cutBottom
        guard bottom <= cutY + 0.5 else { return true }
        guard (remainder?.frames ?? frame.lines[...]).contains(where: { bottom + $0.baseline > cutY })
        else { return false }
        let lines = remainingLines
        guard rect.minY + lines.lastLineTop < bottom else { return false }
        var top = rect.minY
        return lines.frames.enumerated().contains { index, line in
            defer { top += lines.advance(ofLine: index, height: bottom - rect.minY) }
            return top + line.baseline > cutY
        }
    }

    /// 우리 줄들이 저장본 줄 캐시의 마지막 줄 상자보다 아래까지 그려지는가 — 캐시와 줄 수가 다른 문단이다.
    ///
    /// 문단 바닥이 아니라 **캐시의 마지막 줄 상자**로 가린다 — 문단 높이에는 문단 아래 간격이 들어 있어, 간격이
    /// 크면 넘친 줄이 그 안에 숨는다.
    var overrunsCache: Bool {
        !heightIsMeasured && lineCount > 0 && drawnLastLineBottom > lastLineBottom + 0.5
    }

    /// 우리 줄들 가운데 마지막 줄 상자가 그려지는 자리의 아래
    fileprivate var drawnLastLineBottom: CGFloat {
        let lines = remainder?.frames ?? frame.lines[...]
        guard let first = lines.first, let last = lines.last else { return rect.maxY }
        return rect.minY + last.origin.y - first.origin.y + last.boxHeight
    }

    /// 줄 상자 아래가 `limit`을 넘지 않는 앞줄 수와 그 다음 줄이 시작하는 자리(`bottom`), 그 줄이 그려진
    /// 자리(`drawnBottom`). 줄이 모두 들어가면 nil. 안 들어가도 앞의 `minimum`줄은 센다.
    ///
    /// 모두 들어가려면 가장 낮은 줄 상자까지 들어가야 한다 — 줄 간격이 글자보다 좁고 글자 크기가 섞이면 마지막 줄이
    /// 아니라 그 위 큰 글자 줄의 상자다. 한글도 그 줄이 안 들어가면 행을 가르지 않는다 (12.30 실측). 줄들이
    /// 캐시를 넘으면 앞 줄의 자리도 캐시와 달라 캐시의 마지막 줄 상자만 본다.
    ///
    /// `minimum`줄은 안 들어가도 위에 두므로 견주지 않는다 — 쪽보다 큰 개체 옆에 좁게 놓인 뒤 줄들이 다 들어가면 마지막
    /// 줄도 위다 (PR 리뷰).
    ///
    /// 줄 전진량의 합이 캐시 높이보다 크면 자리는 그 비율로 줄인다 — 더한 값 그대로 자르면 문단 바닥을
    /// 넘어 아래 조각의 높이가 음수가 된다.
    ///
    /// `cutsOverrun`이면 캐시의 마지막 줄 상자가 들어가도 우리 줄에서 가른다 — 넘친 줄의 개체가 쪽 밖에 그려진다.
    fileprivate func fittingLines(
        _ lines: HwpParagraphRemainder, limit: CGFloat, minimum: Int, cutsOverrun: Bool
    ) -> (count: Int, bottom: CGFloat, drawnBottom: CGFloat)? {
        let lowest = overrunsCache
            ? lastLineBottom : max(lastLineBottom, rect.minY + lines.upperBoxBottom(from: minimum))
        guard cutsOverrun || lowest > limit else { return nil }
        let fitting = lines.fitting(limit: limit - rect.minY, minimum: minimum)
        return (
            fitting.count, rect.minY + lines.compressed(fitting.height, into: rect.height),
            rect.minY + fitting.height
        )
    }
}

extension HwpTableCellFrame {
    /// 바닥만 `maxY`로 바꾼 칸 — 내용은 새 상자에서 저작 정렬로 다시 놓는다. 바닥이 그대로면 그대로다.
    func stretched(toBottom maxY: CGFloat) -> HwpTableCellFrame {
        guard abs(maxY - cellFrame.maxY) > 0.001 else { return self }
        let aligned = movingContents(by: -contentPlacement.alignmentOffset)
        let frame = CGRect(
            x: cellFrame.minX, y: cellFrame.minY,
            width: cellFrame.width, height: max(0, maxY - cellFrame.minY)
        )
        return aligned.replacingContents(
            frame: frame, paragraphs: aligned.paragraphList, objects: aligned.objects
        )
        .realigned(contentPlacement)
    }
}

private extension HwpTableCellFrame {
    /// 위 정렬로 놓인 내용을 이 상자에서 저작 정렬로 다시 놓는다 (`HwpTableLayout.verticallyAligned`와
    /// 같은 규칙). 문단이 앞 조각에 남아 개체뿐인 조각도 정렬한다 (12.30 실측, PR 리뷰).
    func realigned(_ placement: HwpTableCellContentPlacement) -> HwpTableCellFrame {
        var placement = placement
        placement.alignmentOffset = 0
        if placement.alignment != .top, !paragraphList.isEmpty || !objects.isEmpty {
            var reader = HwpTableCellObjectReader(self)
            let objects = objects.bottoms(by: &reader)
            // 문단은 표를 놓을 때처럼 마지막 줄 상자 아래까지다 (#193). 차례대로 놓이지 않은 조각은 가장 낮은 문단까지다.
            let bottom = max(
                paragraphList.scatteredExtent?.bottom ?? paragraphList.last?.lastLineBottom
                    ?? cellFrame.minY,
                objects.all
            )
            let slack = cellFrame.maxY - placement.bottomMargin - bottom
            if slack > 0.5 {
                // 저장본의 줄보다 아래에 그려진 개체를 조각 밖으로 내리지 않는다.
                placement.alignmentOffset = min(
                    placement.alignment == .center ? slack / 2 : slack,
                    max(0, cellFrame.maxY - objects.drawn)
                )
            }
        }
        return movingContents(by: placement.alignmentOffset).withContentPlacement(placement)
    }
}
