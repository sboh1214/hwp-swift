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
    private let bottomParagraphs: [HwpLaidOutParagraph]
    /// 정렬을 걷은 원래 칸 — 아래 조각의 개체를 여기서 고른다.
    private let topAligned: HwpTableCellFrame
    /// 아래 내용의 높이 (마지막 줄 상자 아래까지)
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
        let split = division.bottomStart ?? .greatestFiniteMagnitude
        let topFrame = CGRect(
            x: cell.cellFrame.minX, y: cell.cellFrame.minY,
            width: cell.cellFrame.width, height: max(0, cutY - cell.cellFrame.minY)
        )
        top = aligned.piece(frame: topFrame, paragraphs: division.top) { $0 < split - 0.5 }
            .realigned(placement)
        bottomContentHeight = division.bottomStart.map { start in
            max(0, aligned.contentBottom(of: division.bottom) { $0 >= start - 0.5 } - start)
        } ?? 0
        let straddles = aligned.objects.contains { object in
            object.anchor < split - 0.5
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
        let shift = minY + source.contentPlacement.topMargin - bottomStart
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
            let fitting = fittingLines(of: paragraph, limit: limit)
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

    /// 줄 상자 아래가 `limit`을 넘지 않는 앞줄 수와 그 다음 줄이 시작하는 자리.
    private static func fittingLines(
        of paragraph: HwpLaidOutParagraph, limit: CGFloat
    ) -> (count: Int, bottom: CGFloat) {
        var count = 0
        var lineTop = paragraph.rect.minY
        let advances = HwpTableSplitter.lineAdvances(of: paragraph)
        for (line, advance) in zip(paragraph.frame.lines, advances) {
            guard lineTop + line.boxHeight <= limit else { break }
            lineTop += advance
            count += 1
        }
        return (count, lineTop)
    }
}

private extension HwpLaidOutParagraph {
    /// 줄 프레임을 비운 빈 문단이면 그 한 줄 상자의 아래 (`HwpParagraphFrame.blankLineTrailingGap`).
    var blankLineBottom: CGFloat? {
        frame.lines.isEmpty ? rect.maxY - (frame.blankLineTrailingGap ?? 0) : nil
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

private extension HwpTableCellFrame {
    /// 문단이 아닌 내용 — 가르지 않는 것들. `anchor`는 어느 조각에 딸리는지 가르는 자리이고, `overlaps`는
    /// 뒤 문단과 나란히 놓이는 것(겹쳐 그리는 중첩 표)이다.
    var objects: [(anchor: CGFloat, bottom: CGFloat, overlaps: Bool)] {
        nestedTables.map { ($0.anchorTop, $0.contentBottom, $0.isOverlay) }
            + (images.map(\.visibleRect) + shapes.map(\.rect) + textboxes.map(\.rect))
            .map { ($0.minY, $0.maxY, false) }
    }

    /// `paragraphs`와 고른 개체의 바닥 — 문단은 마지막 줄 상자 아래까지다 (#193).
    func contentBottom(
        of paragraphs: [HwpLaidOutParagraph], including: (CGFloat) -> Bool
    ) -> CGFloat {
        let text = paragraphs.last.map { paragraph -> CGFloat in
            guard let line = paragraph.frame.lines.last else {
                return paragraph.blankLineBottom ?? paragraph.rect.maxY
            }
            let above = HwpTableSplitter.lineAdvances(of: paragraph).dropLast().reduce(0, +)
            return paragraph.rect.minY + above + line.boxHeight
        }
        return (objects.filter { including($0.anchor) }.map(\.bottom) + [text].compactMap { $0 })
            .max() ?? 0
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
            images: images.filter { keeps($0.visibleRect.minY) },
            shapes: shapes.filter { keeps($0.rect.minY) },
            textboxes: textboxes.filter { keeps($0.rect.minY) }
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
