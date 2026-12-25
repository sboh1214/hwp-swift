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
    /// 첫 줄이 위 조각에 들어가고 잘린 자리에 걸친 개체가 없다 — 이 칸이 행을 자르게 두는가.
    let startsAboveCut: Bool

    /// 위·아래 문단과 가른 자리 (아래가 없으면 nil).
    private typealias Division = (
        top: HwpTableCellParagraphs, bottom: HwpTableCellParagraphs, cut: HwpTableCellCut?
    )

    var hasBottomContent: Bool {
        cut != nil
    }

    init(_ cell: HwpTableCellFrame, cutAt cutY: CGFloat) {
        source = cell
        let placement = cell.contentPlacement
        // 조각을 나누기 전에 감싼 링크를 개체에 고정한다 (`HwpTableSplitter.splitCell`과 같다, R58). 아래 조각은
        // 이미 고정했다 — 다시 찾으면 쪽마다 남은 문단의 글자 속성을 모두 훑는다.
        let resolved = placement.isContinuation ? cell : cell.resolvingWrapperURLs()
        let aligned = resolved.movingContents(by: -placement.alignmentOffset)
        var reader = HwpTableCellObjectReader(aligned)
        let objects = aligned.objects.indexed(by: &reader)
        let limit = cutY - placement.bottomMargin - HwpTableSplitter.rowCutSlack
        let division = Self.divide(
            aligned.paragraphList, nestedTables: objects.nestedTables, limit: limit
        )
        let divided = HwpTableCellObjectDivider(
            objects, reader: reader, cut: division.cut, cutY: cutY
        )
        cut = division.cut
        bottomParagraphs = division.bottom
        bottomObjects = divided.bottom
        bottomLead = division.bottom.first.map(\.spacingBefore) ?? 0
        let topFrame = CGRect(
            x: cell.cellFrame.minX, y: cell.cellFrame.minY,
            width: cell.cellFrame.width, height: max(0, cutY - cell.cellFrame.minY)
        )
        let kept = aligned.replacingContents(
            frame: topFrame, paragraphs: division.top, objects: divided.top
        )
        top = kept.realigned(placement.limited(to: kept))
        bottomContentHeight = division.cut.map { [bottomLead] cut in
            let text = division.bottom.last?.lastLineBottom ?? -CGFloat.greatestFiniteMagnitude
            return max(0, max(text, divided.bottomExtent) - cut.start) + bottomLead
        } ?? 0
        startsAboveCut = !divided.straddles
            && (!division.top.isEmpty || cell.paragraphList.isEmpty)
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
            frame: frame, paragraphs: bottomParagraphs,
            objects: bottomObjects.liftingFirstParagraph(by: cut.lineLift, placement: placement)
        )
        .withContentPlacement(placement)
        .movingContents(by: shift)
        .realigned(placement)
    }

    /// 줄 상자 아래가 `limit`을 넘지 않는 줄까지 위, 나머지는 아래. 중첩 표는 제 문단에 딸려 있어
    /// (`HwpNestedTableFrame.anchorTop`) 그 표가 안 들어가면 문단째 아래로 간다 — 앵커 줄만 위에 남기지 않는다.
    private static func divide(
        _ paragraphs: HwpTableCellParagraphs,
        nestedTables nested: HwpTableCellContentList<HwpNestedTableFrame>, limit: CGFloat
    ) -> Division {
        // 중첩 표는 문단 순서로 들어 있어 문단과 나란히 위에서부터 한 번만 짚는다 — 문단마다 다시 훑으면 문단 많은
        // 칸이 쪽마다 이차가 된다.
        var nextNested = 0
        for (index, paragraph) in paragraphs.enumerated() {
            let nextTop = index + 1 < paragraphs.count
                ? paragraphs[index + 1].rect.minY : .greatestFiniteMagnitude
            var nestedBottom = -CGFloat.greatestFiniteMagnitude
            while nextNested < nested.count, nested[nextNested].anchorTop < nextTop - 0.5 {
                nestedBottom = max(nestedBottom, nested[nextNested].contentBottom)
                nextNested += 1
            }
            // 이 문단부터 통째로 아래로 가는 나눔.
            var movingWhole: Division {
                (
                    .init(Array(paragraphs.prefix(index))), paragraphs.dropping(index),
                    HwpTableCellCut(
                        start: paragraph.rect.minY, line: .init(paragraph: index, line: 0)
                    )
                )
            }
            guard nestedBottom <= limit else { return movingWhole }
            if let blankLine = paragraph.blankLineBottom {
                guard blankLine <= limit else { return movingWhole }
                continue
            }
            let fitting = paragraph.fittingLines(limit: limit)
            guard fitting.count < paragraph.frame.lines.count else { continue }
            guard fitting.count > 0 else { return movingWhole }
            let pieces = HwpTableSplitter.fragments(
                of: paragraph, topLineCount: fitting.count, cutY: fitting.bottom
            )
            return (
                .init(paragraphs.prefix(index) + [pieces.top]),
                paragraphs.dropping(index, head: pieces.bottom),
                HwpTableCellCut(
                    start: fitting.bottom, line: .init(paragraph: index, line: fitting.count),
                    firstLine: fitting.drawnBottom
                )
            )
        }
        return (paragraphs, .init([]), nil)
    }
}

extension HwpLaidOutParagraph {
    /// 줄 프레임을 비운 빈 문단이면 그 한 줄 상자의 아래.
    var blankLineBottom: CGFloat? {
        frame.lines.isEmpty ? rect.maxY - (frame.trailingGap ?? 0) : nil
    }

    /// `rect` 위에 비워 둔 문단 위 간격 — 측정 높이에는 들고 `rect`에는 안 든다. 문단을 가른 조각은 0이다.
    var spacingBefore: CGFloat {
        max(0, frame.totalHeight - rect.height)
    }

    /// 가장 낮은 줄 상자의 아래 (빈 문단이면 그 한 줄). 줄 간격이 글자보다 좁고 글자 크기가 섞이면 마지막 줄이
    /// 아니라 그 위 큰 글자 줄의 상자다 — 한글도 그 줄이 안 들어가면 행을 가르지 않는다 (12.30 실측).
    ///
    /// 저장본 줄 캐시로 잰 높이가 우리 줄들보다 낮으면(캐시 한 줄 ↔ CoreText 네 줄) 캐시가 정본이다 —
    /// 문단 바닥에서 캐시의 마지막 줄 상자 아래 몫(`HwpParagraphFrame.trailingGap`)을 뺀다. 우리가 잰 문단이
    /// 바닥을 넘는 것은 줄 간격이 글자보다 좁아서라 그 줄 상자가 정본이다.
    var textBottom: CGFloat {
        let boxes = lineBoxes
        // 줄들이 캐시의 마지막 줄 상자를 넘으면 앞 줄의 자리도 캐시와 다르다.
        return boxes.overrunsCache ? boxes.last : max(boxes.above, boxes.last)
    }

    /// 마지막 줄 상자의 아래 — 세로 정렬이 칸 바닥에 맞추는 자리다 (`HwpTableLayout.verticallyAligned`, #193).
    /// 줄이 겹치면 그 위 큰 줄은 칸 밖으로 흘러 나간다 (한글 실측).
    var lastLineBottom: CGFloat {
        lineBoxes.last
    }

    /// 우리 줄들이 저장본 줄 캐시의 마지막 줄 상자보다 아래까지 그려지는가 — 캐시와 줄 수가 다른 문단이다.
    var overrunsCache: Bool {
        lineBoxes.overrunsCache
    }

    /// 마지막 줄 상자의 아래와 그 위 줄들 가운데 가장 낮은 상자의 아래.
    ///
    /// 캐시와 줄 수가 같은지는 문단 바닥이 아니라 **캐시의 마지막 줄 상자**로 가린다 — 문단 높이에는 문단 아래
    /// 간격이 들어 있어, 간격이 크면 넘친 줄이 그 안에 숨는다.
    private var lineBoxes: (above: CGFloat, last: CGFloat, overrunsCache: Bool) {
        var above = -CGFloat.greatestFiniteMagnitude
        guard let last = frame.lines.last else {
            return (above, blankLineBottom ?? rect.maxY, false)
        }
        var top = rect.minY
        let advances = HwpTableSplitter.lineAdvances(of: self)
        for (line, advance) in zip(frame.lines.dropLast(), advances) {
            above = max(above, top + line.boxHeight)
            top += advance
        }
        let measured = top + last.boxHeight
        guard !heightIsMeasured else { return (above, measured, false) }
        let cached = rect.maxY - min(rect.height, frame.trailingGap ?? 0)
        return (above, min(measured, cached), measured > cached + 0.5)
    }

    /// 줄 상자 아래가 `limit`을 넘지 않는 앞줄 수와 그 다음 줄이 시작하는 자리(`bottom`), 그 줄이 그려진
    /// 자리(`drawnBottom`).
    ///
    /// 줄 전진량의 합이 캐시 높이보다 크면 자리는 그 비율로 줄인다 — 더한 값 그대로 자르면 문단 바닥을
    /// 넘어 아래 조각의 높이가 음수가 된다.
    func fittingLines(
        limit: CGFloat
    ) -> (count: Int, bottom: CGFloat, drawnBottom: CGFloat) {
        guard textBottom > limit else { return (frame.lines.count, rect.maxY, rect.maxY) }
        let advances = HwpTableSplitter.lineAdvances(of: self)
        var count = 0
        var height: CGFloat = 0
        for (line, advance) in zip(frame.lines, advances) {
            guard count + 1 < frame.lines.count,
                  rect.minY + height + line.boxHeight <= limit
            else { break }
            height += advance
            count += 1
        }
        let total = advances.reduce(0, +)
        return (
            count, rect.minY + (total > rect.height ? height * rect.height / total : height),
            rect.minY + height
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
    /// 같은 규칙).
    func realigned(_ placement: HwpTableCellContentPlacement) -> HwpTableCellFrame {
        var placement = placement
        placement.alignmentOffset = 0
        if placement.alignment != .top, let last = paragraphList.last {
            var reader = HwpTableCellObjectReader(self)
            // 문단은 표를 놓을 때처럼 마지막 줄 상자 아래까지다 (#193).
            let bottom = max(last.lastLineBottom, objects.bottom(by: &reader))
            let slack = cellFrame.maxY - placement.bottomMargin - bottom
            if slack > 0.5 {
                placement.alignmentOffset = placement.alignment == .center ? slack / 2 : slack
            }
        }
        return movingContents(by: placement.alignmentOffset).withContentPlacement(placement)
    }
}
