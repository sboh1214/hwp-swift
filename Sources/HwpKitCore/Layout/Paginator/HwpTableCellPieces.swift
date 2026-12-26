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
    /// 가른 자리. 아래로 가는 내용이 없으면 nil.
    private let cut: HwpTableCellCut?
    /// 아래 조각 맨 위에 남길 문단 위 간격 — 통째로 옮긴 문단의 것이다 (한글 12.30 실측). 문단 안에서
    /// 갈랐으면 0이다.
    private let bottomLead: CGFloat
    private let bottomParagraphs: HwpTableCellParagraphs
    private let bottomObjects: HwpTableCellObjects
    /// 아래 내용의 높이 (문단 위 간격부터 마지막 줄 상자 아래까지)
    private let bottomContentHeight: CGFloat
    /// 첫 줄이 위 조각에 들어가고 잘린 자리에 걸친 개체가 없다 — 이 칸이 행을 자르게 두는가. 거짓이면 막은 내용을 보낼
    /// 때(`sendsCrossing`)만 두 조각을 쓴다.
    let startsAboveCut: Bool
    /// 이어진 칸으로서 문서에서 떼는 몫 (`HwpTableContinuationBudget.continuedCount`)
    let continuedCount: Int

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
        cut != nil
    }

    /// `sendsCrossing`이면 떠 있는 개체로 막힌 칸도 가른다 — 쪽 끝에 걸린 그 개체를 아래 조각으로 보낸다
    /// (`HwpTableCellObjectDivider`).
    init(_ cell: HwpTableCellFrame, cutAt cutY: CGFloat, sendsCrossing: Bool = false) {
        source = cell
        let placement = cell.contentPlacement
        // 조각을 나누기 전에 감싼 링크를 개체에 고정한다 (`HwpTableCellForcedCut`과 같다, R58). 아래 조각은
        // 이미 고정했다 — 다시 찾으면 쪽마다 남은 문단의 글자 속성을 모두 훑는다.
        let resolved = placement.isContinuation ? cell : cell.resolvingWrapperURLs()
        let aligned = resolved.movingContents(by: -placement.alignmentOffset)
        var reader = HwpTableCellObjectReader(aligned)
        let objects = aligned.objects.indexed(by: &reader)
        let limit = cutY - placement.bottomMargin - HwpTableSplitter.rowCutSlack
        let mode: Mode = sendsCrossing ? (placement.isContinuation ? .advancing : .sending) : .fitting
        let division = Self.divide(
            aligned.paragraphList, objects: objects, reader: reader, limit: limit, mode: mode
        )
        let divided = HwpTableCellObjectDivider(
            objects, reader: reader, cut: division.cut, cutY: cutY, sendsCrossing: sendsCrossing
        )
        let cut = divided.cut
        self.cut = cut
        bottomParagraphs = division.bottom
        bottomObjects = divided.bottom
        continuedCount = HwpTableContinuationBudget.continuedCount(
            slicedImages: divided.slicedCount, movedContents: divided.movedCount
        )
        bottomLead = division.bottom.first.map { first in
            cut.map { first.rect.minY <= $0.start + 0.5 } ?? false ? first.spacingBefore : 0
        } ?? 0
        let topFrame = CGRect(
            x: cell.cellFrame.minX, y: cell.cellFrame.minY,
            width: cell.cellFrame.width, height: max(0, cutY - cell.cellFrame.minY)
        )
        let kept = aligned.replacingContents(
            frame: topFrame, paragraphs: division.top, objects: divided.top
        )
        top = kept.realigned(placement.limited(to: kept))
        bottomContentHeight = cut.map { [bottomLead] cut in
            let text = division.bottom.last?.lastLineBottom ?? -CGFloat.greatestFiniteMagnitude
            return max(0, max(text, divided.bottomExtent) - cut.start) + bottomLead
        } ?? 0
        startsAboveCut = !divided.straddles
            && (!division.top.isEmpty || division.keepsLeadingTable
                || cell.paragraphList.isEmpty && division.cut == nil)
    }

    /// 아래 조각이 담을 높이 — 아래 내용이 없으면 0. 칸 높이 상한은 표를 놓을 때와 같다.
    var bottomHeight: CGFloat {
        guard hasBottomContent else { return 0 }
        return min(
            HwpTableLayout.maximumCellHeight,
            source.contentPlacement.topMargin + bottomContentHeight
                + source.contentPlacement.bottomMargin
        )
    }

    /// `minY`(조각이 실릴 행의 상단)부터 `maxY`까지의 아래 조각.
    func bottomFrame(minY: CGFloat, maxY: CGFloat) -> HwpTableCellFrame {
        let frame = CGRect(
            x: source.cellFrame.minX, y: minY,
            width: source.cellFrame.width, height: max(0, maxY - minY)
        )
        guard let cut else {
            return source.replacingContents(frame: frame, paragraphs: .init([]), objects: .init())
                .realigned(source.contentPlacement)
        }
        let placement = source.contentPlacement
            .dropping(paragraphs: cut.line.paragraph, lines: cut.line.line)
        let shift = minY + placement.topMargin + bottomLead - cut.start
        return source.replacingContents(
            frame: frame, paragraphs: bottomParagraphs, objects: bottomObjects
        )
        .withContentPlacement(placement)
        .movingContents(by: shift)
        .realigned(placement)
    }

    /// 줄 상자 아래가 `limit`을 넘지 않는 줄까지 위, 나머지는 아래. 중첩 표는 제 문단에 딸려 있어 그 표가 안
    /// 들어가면 문단째 아래로 간다 — 앵커 줄만 위에 남기지 않는다.
    /// 강제로 가를 때는 첫 문단을 남기고 문단 아래에 쌓인 표부터 보낸다 (겹쳐 그리는 표는
    /// `HwpTableCellObjectDivider`가 보낸다) — 문단째 보내면 행이 끝날 때까지 빈 칸만 이어진다.
    private static func divide(
        _ paragraphs: HwpTableCellParagraphs, objects: HwpTableCellObjects,
        reader: HwpTableCellObjectReader, limit: CGFloat, mode: Mode
    ) -> Division {
        /// 앞 문단의 개체가 맨 위에 있으면 그 개체가 조각을 채우므로 뒤 내용은 안 들어가는 대로 넘긴다.
        func staysAtTop(_ rect: CGRect) -> Bool {
            mode == .advancing && rect.minY <= reader.contentTop + 0.5
        }
        // `index`번째 문단까지에 딸린 표인가 — 쌓인 표는 다음 문단(상단 `nextTop`)보다 위에 있다.
        func belongs(_ table: HwpNestedTableFrame, through index: Int, before nextTop: CGFloat) -> Bool {
            table.overlay?.paragraph.map {
                reader.placement.firstLine(ofParagraph: $0).paragraph <= index
            } ?? (table.anchorTop < nextTop - 0.5)
        }
        var stacks = NestedTableCursor(objects.stackedTables.placed, limit: limit)
        var overlays = [objects.overlayTables.lined, objects.overlayTables.placed]
            .map { NestedTableCursor($0, limit: limit) }
        // 앞 조각에 두고 온 문단의 표가 첫 문단보다 위에 쌓여 있으면 그 표들도 위에서부터 담는다. 남은 문단이 없으면
        // 쌓인 표가 모두 그렇다.
        let firstTop = paragraphs.first?.rect.minY ?? .greatestFiniteMagnitude
        var keepsLeadingTable = false
        for index in overlays.indices {
            overlays[index].skip { belongs($0, through: -1, before: firstTop) }
        }
        while let table = stacks.next(where: { belongs($0, through: -1, before: firstTop) }) {
            guard table.contentBottom <= limit || (!keepsLeadingTable && staysAtTop(table.rect)) else {
                return Division(
                    top: .init([]), bottom: paragraphs,
                    cut: HwpTableCellCut(start: table.rect.minY, line: .init(paragraph: 0, line: 0)),
                    keepsLeadingTable: keepsLeadingTable
                )
            }
            keepsLeadingTable = true
        }
        for (index, paragraph) in paragraphs.enumerated() {
            let nextTop = index + 1 < paragraphs.count
                ? paragraphs[index + 1].rect.minY : .greatestFiniteMagnitude
            let blockedStack = stacks.firstBlocked {
                belongs($0, through: index, before: nextTop)
            }?.rect.minY
            var isBlocked = blockedStack != nil
            for kind in overlays.indices {
                let blocked = overlays[kind].firstBlocked {
                    belongs($0, through: index, before: nextTop)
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
            if let blankLine = paragraph.blankLineBottom {
                guard blankLine <= limit || keepsFirstLine else { return movingWhole }
            } else {
                let lines = paragraph.remainingLines
                if let fitting = paragraph.fittingLines(
                    lines, limit: limit, minimum: keepsFirstLine ? 1 : 0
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
                    cut: HwpTableCellCut(
                        start: blockedStack, line: .init(paragraph: index + 1, line: 0)
                    ),
                    keepsLeadingTable: keepsLeadingTable
                )
            }
        }
        return Division(top: paragraphs, keepsLeadingTable: keepsLeadingTable)
    }
}

/// 문단과 나란히 위에서부터 짚어 가는 중첩 표들 — 문단마다 처음부터 훑으면 문단 많은 칸이 쪽마다 이차가 된다.
private struct NestedTableCursor {
    private let tables: HwpTableCellContentList<HwpNestedTableFrame>
    private let limit: CGFloat
    private var index = 0

    init(_ tables: HwpTableCellContentList<HwpNestedTableFrame>, limit: CGFloat) {
        self.tables = tables
        self.limit = limit
    }

    /// `belongs`인 다음 표. 없으면 nil.
    mutating func next(where belongs: (HwpNestedTableFrame) -> Bool) -> HwpNestedTableFrame? {
        guard index < tables.count else { return nil }
        let table = tables[index]
        guard belongs(table) else { return nil }
        index += 1
        return table
    }

    /// `belongs`인 표들을 지난다.
    mutating func skip(while belongs: (HwpNestedTableFrame) -> Bool) {
        index = tables.end(from: index, while: belongs)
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
    /// 줄 전진량의 합이 캐시 높이보다 크면 자리는 그 비율로 줄인다 — 더한 값 그대로 자르면 문단 바닥을
    /// 넘어 아래 조각의 높이가 음수가 된다.
    fileprivate func fittingLines(
        _ lines: HwpParagraphRemainder, limit: CGFloat, minimum: Int
    ) -> (count: Int, bottom: CGFloat, drawnBottom: CGFloat)? {
        let lowest = overrunsCache
            ? lastLineBottom : max(lastLineBottom, rect.minY + lines.upperBoxBottom)
        guard lowest > limit else { return nil }
        let fitting = lines.fitting(limit: limit - rect.minY, minimum: minimum)
        let total = lines.lastLineTop + max(1, rect.height - lines.lastLineTop)
        let scale = total > rect.height ? rect.height / total : 1
        return (
            fitting.count, rect.minY + fitting.height * scale, rect.minY + fitting.height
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
            // 문단은 표를 놓을 때처럼 마지막 줄 상자 아래까지다 (#193).
            let bottom = max(
                paragraphList.last?.lastLineBottom ?? cellFrame.minY, objects.bottom(by: &reader)
            )
            let slack = cellFrame.maxY - placement.bottomMargin - bottom
            if slack > 0.5 {
                placement.alignmentOffset = placement.alignment == .center ? slack / 2 : slack
            }
        }
        return movingContents(by: placement.alignmentOffset).withContentPlacement(placement)
    }
}
