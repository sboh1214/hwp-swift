import CoreGraphics
import CoreHwp
import Foundation

/// 칸 내용이 칸 상자 안에 놓인 자리 — 칸 안쪽 여백과 세로 정렬.
///
/// 쪽 끝에서 잘린 행의 두 조각은 각자의 상자 안에서 내용을 다시 놓는다 (한글 12.30 실측: 가운데
/// 정렬 칸의 한 줄은 위 조각의 가운데에 선다). 다 놓은 좌표만으로는 여백과 정렬 몫을 되찾을 수
/// 없어 레이아웃이 함께 싣는다.
struct HwpTableCellContentPlacement: Sendable, Hashable {
    var topMargin: CGFloat = 0
    var bottomMargin: CGFloat = 0
    var alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top
    /// 세로 정렬이 내용을 내린 양 (pt) — 위 정렬이면 0.
    var alignmentOffset: CGFloat = 0
}

extension HwpTableCellFrame {
    func withContentPlacement(_ placement: HwpTableCellContentPlacement) -> HwpTableCellFrame {
        var copy = self
        copy.contentPlacement = placement
        return copy
    }
}

// MARK: - 쪽 끝에서 행 자르기

/// 표 76의 '쪽 경계에서 나눔'(`split`) 표가 쪽 끝에서 행을 자르는 규칙 — 한글 12.30 실측
/// (2026-12-25, 자리 차지 표와 글 앞으로 표가 같다).
///
/// - 남은 자리에 안 들어가는 행은 **새 쪽에 들어가는 행이라도** 그 자리에서 자른다. 위 조각의
///   상자는 쪽 끝까지 차고, 내용은 줄 단위로 나뉜다.
/// - 그 행에서 시작하는 칸마다 첫 줄이 위 조각에 들어가야 자른다 — 한 칸이라도 못 들어가면
///   (큰 글자처럼 취급 개체를 담은 칸 등) 행 전체가 다음 쪽으로 간다. 줄이 들어가려면 칸 여백과
///   줄 상자에 더해 약 141 HWPUNIT이 남아야 한다 (한 줄 1350 ✗ / 1500 ✓, 두 줄 2900 ✗ / 3100 ✓,
///   세 줄 4500 ✗ — 줄 1000 + 간격 600, 칸 여백 141 + 141).
/// - 내용이 위 조각에 다 들어가고 행 높이만 남으면, 남은 높이가 1150 HWPUNIT 이하일 때 사라지고
///   1250 이상일 때 다음 쪽에 빈 조각으로 선다.
/// - 위 행에서 내려온 병합 칸도 같은 자리에서 갈라지고, 아래 조각은 다음 쪽 첫 행에 붙는다.
extension HwpTableSplitter {
    /// 줄이 위 조각에 들어가려면 칸 여백·줄 상자 말고도 남아야 하는 높이 (pt, 141 HWPUNIT).
    static let rowCutSlack: CGFloat = 1.41
    /// 내용 없이 남은 행 높이가 이보다 크지 않으면 다음 쪽에 조각을 내지 않는다 (pt) — 실측
    /// 1150과 1250 HWPUNIT 사이.
    static let droppedRowRemainder: CGFloat = 12

    typealias SegmentFill = (
        segment: [HwpTableRowFrame], consumed: Int, replacement: HwpTableRowFrame?
    )

    /// `remaining` 높이를 쪽 끝까지 채운 조각. 첫 행을 이 자리에서 시작할 수 없으면 nil —
    /// 호출자가 새 쪽으로 넘기고, 빈 쪽에서도 nil이면 `fillSegment`의 강제 절단으로 진행한다.
    ///
    /// `consumed`·`replacement`의 뜻은 `fillSegment`와 같다. 병합 칸이 행 경계에서 갈리면
    /// `replacement`는 그 칸의 아래 조각을 얹은 **다음 행**이다.
    static func fillToPageEnd(
        rows: ArraySlice<HwpTableRowFrame>, remaining: CGFloat
    ) -> SegmentFill? {
        guard let first = rows.first, remaining > 0 else { return nil }
        let pageEnd = first.rowFrame.minY + remaining
        var segment: [HwpTableRowFrame] = []
        for row in rows {
            guard row.rowFrame.maxY > pageEnd else {
                segment.append(row)
                continue
            }
            if let cut = cutRow(row, at: pageEnd) {
                let consumed = segment.count + (cut.bottom == nil ? 1 : 0)
                segment.append(cut.top)
                return splittingOpenSpans(
                    (segment, consumed, cut.bottom), at: pageEnd,
                    next: cut.bottom ?? rows.dropFirst(consumed).first
                )
            }
            guard let last = segment.last else { return nil }
            return splittingOpenSpans(
                (segment, segment.count, nil), at: last.rowFrame.maxY, next: row
            )
        }
        return (segment, segment.count, nil)
    }

    /// 조각에 실린 병합 칸 가운데 `cutY` 아래로 뻗은 것을 가르고, 아래 조각을 다음 행에 얹는다.
    private static func splittingOpenSpans(
        _ fill: SegmentFill, at cutY: CGFloat, next: HwpTableRowFrame?
    ) -> SegmentFill {
        guard let next, fill.segment.contains(where: { row in
            row.cells.contains { $0.rowSpan > 1 && $0.cellFrame.maxY > cutY + 0.5 }
        }) else { return fill }
        var carried: [HwpTableCellFrame] = []
        let segment = fill.segment.map { row in
            HwpTableRowFrame(rowFrame: row.rowFrame, cells: row.cells.map { cell in
                guard cell.rowSpan > 1, cell.cellFrame.maxY > cutY + 0.5 else { return cell }
                let pieces = CellPieces(cell, cutAt: cutY)
                carried.append(pieces.bottomFrame(minY: next.rowFrame.minY))
                return pieces.top
            })
        }
        return (segment, fill.consumed, HwpTableRowFrame(
            rowFrame: next.rowFrame, cells: carried + next.cells
        ))
    }

    /// 행을 `cutY`에서 자른 두 조각. 이 자리에서 자를 수 없으면 nil, 내용이 위에 다 들어가고
    /// 남은 높이가 버릴 만큼 작으면 `bottom`이 nil이다.
    private static func cutRow(
        _ row: HwpTableRowFrame, at cutY: CGFloat
    ) -> (top: HwpTableRowFrame, bottom: HwpTableRowFrame?)? {
        guard cutY > row.rowFrame.minY, !row.cells.isEmpty else { return nil }
        var pieces: [CellPieces] = []
        for cell in row.cells {
            let piece = CellPieces(cell, cutAt: cutY)
            guard piece.startsAboveCut else { return nil }
            pieces.append(piece)
        }
        let topFrame = CGRect(
            x: row.rowFrame.minX, y: row.rowFrame.minY,
            width: row.rowFrame.width, height: cutY - row.rowFrame.minY
        )
        let top = HwpTableRowFrame(rowFrame: topFrame, cells: pieces.map(\.top))
        let leftover = row.rowFrame.maxY - cutY
        // 병합 칸이 이 행에서 시작하면 아래 조각이 다음 행까지 이어지므로 조각을 버리지 않는다.
        if leftover <= droppedRowRemainder, pieces.allSatisfy({ !$0.hasBottomContent }),
           row.cells.allSatisfy({ $0.rowSpan == 1 })
        {
            return (top, nil)
        }
        // 아래 조각은 원래 행 바닥에 맞춘다 — 뒤 행들의 좌표를 옮기지 않아도 된다 (조각의 원점은
        // `segmentFrame`이 첫 행 상단으로 다시 잡는다). 내용이 더 필요하면 위로 늘린다.
        let height = pieces.reduce(leftover) { partial, piece in
            max(partial, piece.bottomHeight - (piece.source.cellFrame.maxY - row.rowFrame.maxY))
        }
        let minY = row.rowFrame.maxY - height
        return (top, HwpTableRowFrame(
            rowFrame: CGRect(
                x: row.rowFrame.minX, y: minY, width: row.rowFrame.width, height: height
            ),
            cells: pieces.map { $0.bottomFrame(minY: minY) }
        ))
    }
}

/// 칸 하나를 쪽 끝에서 가른 두 조각의 내용.
///
/// 정렬을 걷은(위 정렬) 자리에서 줄을 위에서부터 세어 들어가는 만큼 위 조각에 두고, 나머지는
/// 아래 조각의 위 여백에서 다시 시작한다. 문단에 붙은 중첩 표와 개체는 가르지 않는다 — 줄 안에 놓인
/// 글자처럼 취급 표는 제 줄과 함께 가고(한글 12.30 실측: 표를 담은 줄이 안 들어가면 앞 줄은 두고 그
/// 줄부터 다음 쪽), 문단 아래에 쌓인 표는 문단째 간다.
private struct CellPieces {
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
        top = aligned.piece(frame: topFrame, paragraphs: division.top) { $0.minY < split - 0.5 }
            .realigned(placement)
        bottomContentHeight = division.bottomStart.map { start in
            max(0, aligned.contentBottom(of: division.bottom) { $0.minY >= start - 0.5 } - start)
        } ?? 0
        let straddles = aligned.objectRects.contains { rect in
            rect.minY < split - 0.5 && rect.maxY > min(split, cutY) + 0.5
        }
        startsAboveCut = !straddles && (!division.top.isEmpty || cell.paragraphs.isEmpty)
    }

    /// 아래 조각이 담을 높이 — 아래 내용이 없으면 0.
    var bottomHeight: CGFloat {
        guard hasBottomContent else { return 0 }
        return source.contentPlacement.topMargin + bottomContentHeight
            + source.contentPlacement.bottomMargin
    }

    /// 원래 칸 바닥에 맞춘 아래 조각. `minY`는 조각이 실릴 행의 상단이다.
    func bottomFrame(minY: CGFloat) -> HwpTableCellFrame {
        let frame = CGRect(
            x: source.cellFrame.minX, y: minY,
            width: source.cellFrame.width, height: max(0, source.cellFrame.maxY - minY)
        )
        guard let bottomStart else {
            return topAligned.piece(frame: frame, paragraphs: []) { _ in false }
                .realigned(source.contentPlacement)
        }
        let shift = minY + source.contentPlacement.topMargin - bottomStart
        return topAligned.piece(frame: frame, paragraphs: bottomParagraphs) {
            $0.minY >= bottomStart - 0.5
        }
        .movingContents(by: shift)
        .realigned(source.contentPlacement)
    }

    /// 줄 상자 아래가 `limit`을 넘지 않는 줄까지 위, 나머지는 아래. 문단 뒤에 쌓인 중첩 표가 안
    /// 들어가면 문단째 아래로 간다 — 빈 앵커 줄만 위에 남기지 않는다. 줄 안의 표는 줄이 담는다.
    private static func divide(
        _ cell: HwpTableCellFrame, limit: CGFloat
    ) -> (top: [HwpLaidOutParagraph], bottom: [HwpLaidOutParagraph], bottomStart: CGFloat?) {
        var top: [HwpLaidOutParagraph] = []
        for (index, paragraph) in cell.paragraphs.enumerated() {
            let rest = Array(cell.paragraphs[(index + 1)...])
            let nextTop = rest.first?.rect.minY ?? .greatestFiniteMagnitude
            let nestedBottom = cell.nestedTables.filter { !$0.sitsInLine }.map(\.rect)
                .filter { $0.minY >= paragraph.rect.minY && $0.minY < nextTop - 0.5 }
                .map(\.maxY).max()
            if let nestedBottom, nestedBottom > limit {
                return (top, [paragraph] + rest, paragraph.rect.minY)
            }
            let advances = HwpTableSplitter.lineAdvances(of: paragraph)
            var fitting = 0
            var lineTop = paragraph.rect.minY
            for (line, advance) in zip(paragraph.frame.lines, advances) {
                guard lineTop + line.boxHeight <= limit else { break }
                lineTop += advance
                fitting += 1
            }
            if fitting == advances.count {
                top.append(paragraph)
                continue
            }
            guard fitting > 0 else { return (top, [paragraph] + rest, paragraph.rect.minY) }
            let pieces = HwpTableSplitter.fragments(
                of: paragraph, topLineCount: fitting, cutY: lineTop
            )
            return (top + [pieces.top], [pieces.bottom] + rest, lineTop)
        }
        return (top, [], nil)
    }
}

private extension HwpTableCellFrame {
    /// 문단이 아닌 내용의 상자 — 가르지 않는 것들. 줄 안의 표는 줄 상자가 담으므로 뺀다.
    var objectRects: [CGRect] {
        nestedTables.filter { !$0.sitsInLine }.map(\.rect)
            + images.map(\.visibleRect) + shapes.map(\.rect) + textboxes.map(\.rect)
    }

    /// `paragraphs`와 고른 개체의 바닥 — 문단은 마지막 줄 상자 아래까지다 (#193).
    func contentBottom(
        of paragraphs: [HwpLaidOutParagraph], including: (CGRect) -> Bool
    ) -> CGFloat {
        let text = paragraphs.last.map { paragraph -> CGFloat in
            guard let line = paragraph.frame.lines.last else { return paragraph.rect.maxY }
            let above = HwpTableSplitter.lineAdvances(of: paragraph).dropLast().reduce(0, +)
            return paragraph.rect.minY + above + line.boxHeight
        }
        return (objectRects.filter(including).map(\.maxY) + [text].compactMap { $0 }).max() ?? 0
    }

    /// 상자는 두고 내용만 옮긴 사본.
    func movingContents(by deltaY: CGFloat) -> HwpTableCellFrame {
        guard deltaY != 0 else { return self }
        let moved = offsetBy(deltaY: deltaY)
        return moved.piece(frame: cellFrame, paragraphs: moved.paragraphs) { _ in true }
    }

    /// 상자와 문단을 바꾸고 상자 규칙에 맞는 개체만 남긴 사본.
    func piece(
        frame: CGRect, paragraphs: [HwpLaidOutParagraph], keeping keeps: (CGRect) -> Bool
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
            nestedTables: nestedTables.filter { keeps($0.rect) },
            images: images.filter { keeps($0.visibleRect) },
            shapes: shapes.filter { keeps($0.rect) },
            textboxes: textboxes.filter { keeps($0.rect) }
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
