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
    /// 아래로 가는 내용이 시작하는 자리 (정렬을 걷은 좌표). 없으면 nil.
    private let bottomStart: CGFloat?
    /// 아래 조각 맨 위에 남길 문단 위 간격 — 통째로 옮긴 문단의 것이다 (한글 12.30 실측). 문단 안에서
    /// 갈랐으면 0이다.
    private let bottomLead: CGFloat
    private let bottomParagraphs: [HwpLaidOutParagraph]
    /// 정렬을 걷은 원래 칸 — 아래 조각의 개체를 여기서 고른다.
    private let topAligned: HwpTableCellFrame
    /// 아래 내용의 높이 (문단 위 간격부터 마지막 줄 상자 아래까지)
    private let bottomContentHeight: CGFloat
    /// 첫 줄이 위 조각에 들어가고 잘린 자리에 걸친 개체가 없다 — 이 칸이 행을 자르게 두는가.
    let startsAboveCut: Bool

    /// 위·아래 문단과 아래 내용이 시작하는 자리 (아래가 없으면 nil).
    private typealias Division = (
        top: [HwpLaidOutParagraph], bottom: [HwpLaidOutParagraph], bottomStart: CGFloat?
    )

    var hasBottomContent: Bool {
        bottomStart != nil
    }

    init(_ cell: HwpTableCellFrame, cutAt cutY: CGFloat) {
        // 조각을 나누기 전에 감싼 링크를 개체에 고정한다 (`HwpTableSplitter.splitCell`과 같다, R58).
        source = cell
        let placement = cell.contentPlacement
        let aligned = cell.resolvingWrapperURLs()
            .movingContents(by: -placement.alignmentOffset)
        topAligned = aligned
        let limit = cutY - placement.bottomMargin - HwpTableSplitter.rowCutSlack
        let division = Self.divide(aligned, limit: limit)
        bottomStart = division.bottomStart
        bottomParagraphs = division.bottom
        bottomLead = division.bottom.first.map(\.spacingBefore) ?? 0
        let split = division.bottomStart ?? .greatestFiniteMagnitude
        let topFrame = CGRect(
            x: cell.cellFrame.minX, y: cell.cellFrame.minY,
            width: cell.cellFrame.width, height: max(0, cutY - cell.cellFrame.minY)
        )
        top = aligned.piece(frame: topFrame, paragraphs: division.top) { $0 < split - 0.5 }
            .realigned(placement)
        bottomContentHeight = division.bottomStart.map { start in
            max(0, aligned.contentBottom(of: division.bottom) {
                !$0.isFree && $0.anchor >= start - 0.5
            } - start)
        }.map { [bottomLead] in $0 + bottomLead } ?? 0
        let straddles = aligned.objects.contains { object in
            !object.isFree && object.anchor < split - 0.5
                && object.bottom > (object.overlaps ? cutY : min(split, cutY)) + 0.5
        }
        startsAboveCut = !straddles && (!division.top.isEmpty || cell.paragraphs.isEmpty)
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
        guard let bottomStart else {
            return topAligned.piece(frame: frame, paragraphs: []) { _ in false }
                .realigned(source.contentPlacement)
        }
        let shift = minY + source.contentPlacement.topMargin + bottomLead - bottomStart
        return topAligned.piece(frame: frame, paragraphs: bottomParagraphs) {
            $0 >= bottomStart - 0.5
        }
        .movingContents(by: shift)
        .realigned(source.contentPlacement)
    }

    /// 줄 상자 아래가 `limit`을 넘지 않는 줄까지 위, 나머지는 아래. 중첩 표는 제 문단에 딸려 있어
    /// (`HwpNestedTableFrame.anchorTop`) 그 표가 안 들어가면 문단째 아래로 간다 — 앵커 줄만 위에 남기지 않는다.
    private static func divide(
        _ cell: HwpTableCellFrame, limit: CGFloat
    ) -> Division {
        let paragraphs = cell.paragraphs
        // 중첩 표를 문단과 나란히 위에서부터 한 번만 짚는다 — 문단마다 다시 훑거나 남은 문단을 베끼면
        // 문단 많은 칸이 쪽마다 이차가 된다.
        let nested = cell.nestedTables.sorted { $0.anchorTop < $1.anchorTop }
        var nextNested = 0
        for (index, paragraph) in paragraphs.enumerated() {
            let nextTop = index + 1 < paragraphs.count
                ? paragraphs[index + 1].rect.minY : .greatestFiniteMagnitude
            var nestedBottom = -CGFloat.greatestFiniteMagnitude
            while nextNested < nested.count, nested[nextNested].anchorTop < nextTop - 0.5 {
                nestedBottom = max(nestedBottom, nested[nextNested].contentBottom)
                nextNested += 1
            }
            // 이 문단부터 통째로 아래로 가는 나눔. 남은 문단은 나누는 자리에서 한 번만 베낀다.
            var movingWhole: Division {
                (Array(paragraphs[..<index]), Array(paragraphs[index...]), paragraph.rect.minY)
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
                paragraphs[..<index] + [pieces.top], [pieces.bottom] + paragraphs[(index + 1)...],
                fitting.bottom
            )
        }
        return (paragraphs, [], nil)
    }
}

private extension HwpLaidOutParagraph {
    /// 줄 프레임을 비운 빈 문단이면 그 한 줄 상자의 아래.
    var blankLineBottom: CGFloat? {
        frame.lines.isEmpty ? rect.maxY - (frame.trailingGap ?? 0) : nil
    }

    /// `rect` 위에 비워 둔 문단 위 간격 — 측정 높이에는 들고 `rect`에는 안 든다. 문단을 가른 조각은 0이다.
    var spacingBefore: CGFloat {
        max(0, frame.totalHeight - rect.height)
    }

    /// 마지막 줄 상자의 아래 (빈 문단이면 그 한 줄).
    ///
    /// 저장본 줄 캐시로 잰 높이가 우리 줄들보다 낮으면(캐시 한 줄 ↔ CoreText 네 줄) 캐시가 정본이다 —
    /// 문단 바닥에서 캐시의 마지막 줄 상자 아래 몫(`HwpParagraphFrame.trailingGap`)을 뺀다. 우리가 잰 문단이
    /// 바닥을 넘는 것은 줄 간격이 글자보다 좁아서라 그 줄 상자가 정본이다.
    var textBottom: CGFloat {
        guard let last = frame.lines.last else { return blankLineBottom ?? rect.maxY }
        let advances = HwpTableSplitter.lineAdvances(of: self)
        let measured = rect.minY + advances.dropLast().reduce(0, +) + last.boxHeight
        guard !heightIsMeasured else { return measured }
        return min(measured, rect.maxY - min(rect.height, frame.trailingGap ?? 0))
    }

    /// 줄 상자 아래가 `limit`을 넘지 않는 앞줄 수와 그 다음 줄이 시작하는 자리.
    ///
    /// 줄 전진량의 합이 캐시 높이보다 크면 자리는 그 비율로 줄인다 — 더한 값 그대로 자르면 문단 바닥을
    /// 넘어 아래 조각의 높이가 음수가 된다.
    func fittingLines(limit: CGFloat) -> (count: Int, bottom: CGFloat) {
        guard textBottom > limit else { return (frame.lines.count, rect.maxY) }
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
        return (count, rect.minY + (total > rect.height ? height * rect.height / total : height))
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
        return aligned.piece(frame: frame, paragraphs: aligned.paragraphs) { _ in true }
            .realigned(contentPlacement)
    }
}

/// 칸의 문단이 아닌 내용 하나 — 쪽 끝에서 가르지 않는다.
private struct UncutObject {
    /// 어느 조각에 딸리는지 가르는 자리
    let anchor: CGFloat
    let bottom: CGFloat
    /// 뒤 문단과 나란히 놓이는가 (겹쳐 그리는 중첩 표)
    var overlaps = false
    /// 칸이 담지 않는가 (`HwpTableCellContentPlacement.freeOverlays`)
    var isFree = false
}

private extension HwpTableCellFrame {
    var objects: [UncutObject] {
        let drawn = images.map { ($0.visibleRect, $0.sourceOrder) }
            + shapes.map { ($0.rect, $0.sourceOrder) }
            + textboxes.map { ($0.rect, $0.sourceOrder) }
        return nestedTables.map {
            UncutObject(anchor: $0.anchorTop, bottom: $0.contentBottom, overlaps: $0.isOverlay)
        } + drawn.map { rect, order in
            UncutObject(
                anchor: anchor(of: rect, order: order), bottom: rect.maxY,
                isFree: contentPlacement.freeOverlays[order] != nil
            )
        }
    }

    /// 그려진 개체가 딸린 자리 — 칸이 담지 않는 겹침 개체는 앵커 문단의 상단, 나머지는 그려진 상단이다.
    private func anchor(of rect: CGRect, order: Int) -> CGFloat {
        rect.minY - (contentPlacement.freeOverlays[order] ?? 0)
    }

    /// `paragraphs`와 고른 개체의 바닥 — 문단은 마지막 줄 상자 아래까지다 (#193).
    func contentBottom(
        of paragraphs: [HwpLaidOutParagraph], including: (UncutObject) -> Bool
    ) -> CGFloat {
        (objects.filter(including).map(\.bottom)
            + [paragraphs.last?.textBottom].compactMap { $0 }).max() ?? 0
    }

    /// 상자는 두고 내용만 옮긴 사본.
    func movingContents(by deltaY: CGFloat) -> HwpTableCellFrame {
        guard deltaY != 0 else { return self }
        let moved = offsetBy(deltaY: deltaY)
        return moved.piece(frame: cellFrame, paragraphs: moved.paragraphs) { _ in true }
    }

    /// 상자와 문단을 바꾸고 딸린 자리(`objects`의 `anchor`)가 맞는 개체만 남긴 사본.
    func piece(
        frame: CGRect, paragraphs: [HwpLaidOutParagraph], keeping keeps: (CGFloat) -> Bool
    ) -> HwpTableCellFrame {
        HwpTableCellFrame(
            cellFrame: frame,
            row: row,
            column: column,
            rowSpan: rowSpan,
            columnSpan: columnSpan,
            paragraphs: paragraphs,
            borders: borders,
            fillColor: fillColor,
            nestedTables: nestedTables.filter { keeps($0.anchorTop) },
            images: images.filter { keeps(anchor(of: $0.visibleRect, order: $0.sourceOrder)) },
            shapes: shapes.filter { keeps(anchor(of: $0.rect, order: $0.sourceOrder)) },
            textboxes: textboxes.filter { keeps(anchor(of: $0.rect, order: $0.sourceOrder)) }
        )
        .withContentPlacement(contentPlacement)
    }

    /// 위 정렬로 놓인 내용을 이 상자에서 저작 정렬로 다시 놓는다 (`HwpTableLayout.verticallyAligned`와
    /// 같은 규칙).
    func realigned(_ placement: HwpTableCellContentPlacement) -> HwpTableCellFrame {
        var placement = placement
        placement.alignmentOffset = 0
        let bottom = contentBottom(of: paragraphs) { _ in true }
        let slack = cellFrame.maxY - placement.bottomMargin - bottom
        if placement.alignment != .top, slack > 0.5, !paragraphs.isEmpty {
            placement.alignmentOffset = placement.alignment == .center ? slack / 2 : slack
        }
        return movingContents(by: placement.alignmentOffset).withContentPlacement(placement)
    }
}
