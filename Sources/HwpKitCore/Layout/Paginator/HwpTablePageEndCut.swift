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
    /// 칸이 담지 않는 겹침 개체(`HwpParagraphObjectCollector.floatsFreeOfContainer`)의 원본 순서(칸 안에서
    /// 겹치지 않는 번호) → 앵커 문단 상단에서 그려진 자리까지의 거리. 조각의 높이에도, 행을 가를 수 있는지에도
    /// 들지 않고 앵커 문단을 따라간다.
    var freeOverlays: [Int: CGFloat] = [:]
    /// 줄 안 개체의 원본 순서 → 나누기 전 칸에서 놓인 줄. 저장본 줄 캐시가 우리 줄들보다 낮거나 줄 간격이 글자보다
    /// 좁으면 개체가 제 문단·제 줄의 상자 밖에 그려져, 그려진 자리만으로는 어느 줄의 것인지 모른다. 남은 조각들이
    /// 함께 쓰므로 조각마다 고쳐 적지 않는다 — 조각에서의 자리는 `linePosition(of:)`로 묻는다.
    var lineObjects: [Int: LinePosition] = [:]
    /// 앞 조각에 두고 온 문단 수와, 지금 첫 문단에서 두고 온 줄 수
    private(set) var dropped = LinePosition(paragraph: 0, line: 0)

    /// 앞 조각에서 이어진 아래 조각인가 — 첫 줄부터 안 들어가 두고 온 것이 없는 조각도 그렇다.
    private(set) var isContinuation = false

    /// 칸 안의 줄 하나 — 몇 번째 문단의 몇 번째 줄인가.
    struct LinePosition: Sendable, Hashable, Comparable {
        var paragraph: Int
        var line: Int

        static func < (lhs: LinePosition, rhs: LinePosition) -> Bool {
            (lhs.paragraph, lhs.line) < (rhs.paragraph, rhs.line)
        }
    }

    /// 줄 안 개체가 이 조각에서 놓인 줄. 줄 안 개체가 아니거나 그 줄이 앞 조각에 있으면 nil.
    func linePosition(of order: Int) -> LinePosition? {
        guard let line = lineObjects[order], line >= dropped else { return nil }
        let paragraph = line.paragraph - dropped.paragraph
        return LinePosition(
            paragraph: paragraph, line: paragraph == 0 ? line.line - dropped.line : line.line
        )
    }

    /// 앞 조각에 있는 줄의 개체인가 — 쪽보다 큰 그림을 잘라 이은 나머지가 그렇다.
    func isLineRemainder(_ order: Int) -> Bool {
        lineObjects[order].map { $0 < dropped } ?? false
    }

    /// 이 조각의 줄이 나누기 전 칸에서 놓인 자리 (`linePosition(of:)`의 역).
    func undroppedPosition(_ position: LinePosition) -> LinePosition {
        LinePosition(
            paragraph: dropped.paragraph + position.paragraph,
            line: position.paragraph == 0 ? dropped.line + position.line : position.line
        )
    }

    /// 앞 문단 `paragraphs`개와 그 다음 문단의 앞줄 `lines`개를 다른 조각에 두고 온 조각의 자리.
    func dropping(paragraphs: Int, lines: Int) -> HwpTableCellContentPlacement {
        var copy = self
        copy.dropped = undroppedPosition(LinePosition(paragraph: paragraphs, line: lines))
        copy.isContinuation = true
        return copy
    }

    /// `cell`에 있는 줄 안 개체의 자리만 남긴 사본 — 쪽에 쌓이는 조각이 남은 칸 전체의 자리를 붙들지 않게 한다.
    func limited(to cell: HwpTableCellFrame) -> HwpTableCellContentPlacement {
        guard !lineObjects.isEmpty else { return self }
        var copy = self
        copy.lineObjects = [:]
        let orders = cell.images.map(\.sourceOrder) + cell.shapes.map(\.sourceOrder)
            + cell.textboxes.map(\.sourceOrder)
        for order in orders {
            copy.lineObjects[order] = lineObjects[order]
        }
        return copy
    }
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
///   세 줄 4500 ✗ — 줄 1000 + 간격 600, 칸 여백 141 + 141). 빈 문단도 한 줄로 센다.
/// - 내용이 위 조각에 다 들어가고 행 높이만 남으면, 남은 높이가 1150 HWPUNIT 이하일 때 사라지고
///   1250 이상일 때 다음 쪽에 빈 조각으로 선다.
/// - 위 행에서 내려온 **병합 칸**도 쪽 끝에서 갈라지고, 아래 조각은 다음 쪽 첫 행에 붙는다. 다음 행이
///   이 쪽에서 시작하지 못해도 그렇다 — 그때는 위 조각의 마지막 행이 쪽 끝까지 늘어난다.
/// - 그 병합 칸을 쪽 끝에서 가를 수 없으면(첫 줄이 큰 개체라 안 들어가는 등) 칸이 시작한 행부터 통째로
///   다음 쪽으로 간다.
/// - 아래 조각에 남은 내용이 남은 행들보다 높으면 병합 칸이 덮는 마지막 행이 늘어난다. 병합 칸에 줄이
///   남아 있으면 남은 행 높이가 짧아도 버리지 않는다.
/// - 제목 줄 반복이 켜진 표의 제목 행은 자르지 않고 묶어서 옮긴다 — 다 안 들어가면 표가 통째로 다음
///   쪽에서 시작한다.
extension HwpTableSplitter {
    /// 줄이 위 조각에 들어가려면 칸 여백·줄 상자 말고도 남아야 하는 높이 (pt, 141 HWPUNIT).
    static let rowCutSlack: CGFloat = 1.41
    /// 내용 없이 남은 행 높이가 이보다 크지 않으면 다음 쪽에 조각을 내지 않는다 (pt) — 실측
    /// 1150과 1250 HWPUNIT 사이.
    static let droppedRowRemainder: CGFloat = 12
    /// 행 경계가 같은지 볼 때의 여유 (pt)
    private static let edgeTolerance: CGFloat = 0.5
    /// 행 높이를 도로 더해 만든 쪽 끝이 그 행의 바닥과 어긋나는 몫 (pt)
    private static let roundingTolerance: CGFloat = 0.01

    /// `height`가 `room`에 들어가는가 — 들어가는지 묻는 쪽과 채우는 쪽이 같은 여유로 본다. 갈리면 들어간다고 본
    /// 병합 묶음을 첫 행에서 끊어 병합 칸이 조각 밖으로 나간다.
    static func fits(_ height: CGFloat, in room: CGFloat) -> Bool {
        height <= room + roundingTolerance
    }

    /// `remaining` 높이를 쪽 끝까지 채운 조각. 첫 행을 이 자리에서 시작할 수 없으면 nil —
    /// 호출자가 새 쪽으로 넘기고, 빈 쪽에서도 nil이면 `fillSegment`의 강제 절단으로 진행한다.
    ///
    /// `headerRowCount`는 `rows` 앞쪽에 남은, 반복할 제목 행 수다 — 그 행들(과 그 병합 칸이 덮는
    /// 행들)은 자르지 않는다. `cutsBlockedSpans`면 시작 못 하는 병합 칸도 막은 내용을 아래로 보내고 가른다.
    static func fillToPageEnd(
        rows: ArraySlice<HwpTableRowFrame>, remaining: CGFloat, headerRowCount: Int = 0,
        cutsBlockedSpans: Bool = false
    ) -> SegmentFill? {
        guard let first = rows.first, remaining > 0 else { return nil }
        let pageEnd = first.rowFrame.minY + remaining
        guard let overflowing = rows.firstIndex(where: {
            $0.rowFrame.maxY > pageEnd + roundingTolerance
        }) else {
            return SegmentFill(segment: Array(rows), consumed: rows.count)
        }
        // 이 조각이 끝나는 행 — `cut`이 있으면 그 행을 쪽 끝에서 가르고, 없으면 그 행 앞에서 끝난다.
        var boundary = overflowing
        var spans = openSpans(in: rows[..<boundary], at: pageEnd, sendsCrossing: cutsBlockedSpans)
        // 시작하는 칸이 없는 행은 덮은 병합 칸들과 함께 갈린다. 쪽 끝이 그 앞 셀 간격이면 가를 행이 없다.
        let cutsCoveredRow = rows[boundary].cells.isEmpty && !spans.isEmpty
            && pageEnd > rows[boundary].rowFrame.minY + roundingTolerance
        var cut = cutsCoveredRow ? [] : cutPieces(of: rows[boundary], at: pageEnd)
        while !cutsBlockedSpans,
              let blocked = spans.first(where: { !$0.pieces.startsAboveCut })?.row
        {
            boundary = blocked
            cut = nil
            spans = openSpans(in: rows[..<boundary], at: pageEnd)
        }
        guard boundary > rows.startIndex || cut != nil else { return nil }
        // 행 앞에서 끝나면 그 경계와 견주고, 행을 가르면 쪽 끝에 들어가는지를 본다 — 여유를 섞으면 거의 들어가는
        // 제목 행이 갈린다.
        let bottom = cut == nil
            ? rows[boundary - 1].rowFrame.maxY + edgeTolerance : pageEnd + roundingTolerance
        guard headerRowCount == 0 || extent(of: rows.prefix(headerRowCount)) <= bottom else {
            return nil
        }
        guard let cut else {
            return endingBefore(boundary, of: rows, spans: spans, pageEnd: pageEnd)
        }
        return cutting(rows, at: boundary, pieces: cut, spans: spans, pageEnd: pageEnd)
    }

    /// 빈 자리에서도 `fillToPageEnd`가 시작하지 못하는 행들을 `remaining`에서 강제로 자른 조각 (진행 보장).
    ///
    /// 묶어서 옮길 제목 행이 안 들어가는 것뿐이면 보통 행처럼 쪽 끝에서 가른다. 병합 칸이 시작하지 못해서면
    /// 막은 내용을 아래로 보내고 가른다 — 한글 12.30 실측 (2026-12-25): 쪽보다 높은 줄 안 개체가 든 병합 칸은 쪽
    /// 끝까지 빈 칸으로 서고 개체는 다음 단에 놓인다. 떠 있는 개체는 글을 두고 저만 간다. `fillSegment`는 들어가는 행을 통째로 담아, 거기서 뒤 행까지
    /// 뻗은 병합 칸이 조각 밖으로 넘치고 나머지는 어디에도 안 그려진다.
    static func forcedPageEndFill(
        rows: ArraySlice<HwpTableRowFrame>, remaining: CGFloat
    ) -> SegmentFill {
        fillToPageEnd(rows: rows, remaining: remaining)
            ?? fillToPageEnd(rows: rows, remaining: remaining, cutsBlockedSpans: true)
            ?? fillSegment(rows: rows, remaining: remaining)
    }

    /// '셀 단위로 나눔' 표의 조각 — 행을 자르지 않고 담는다 (`fillSegment`). 옮길 자리가 없어 가운데에서 끝내는 병합
    /// 묶음은 들어가는 마지막 행 경계에서 병합 칸만 가른다: 조각 밖으로 뻗은 몫은 각주나 쪽 밖을 덮고 다음 조각에서
    /// 사라진다. 한글은 묶음을 통째로 두어 쪽 밖으로 넘친다 (12.30 실측).
    static func fillWholeRows(
        rows: ArraySlice<HwpTableRowFrame>, remaining: CGFloat,
        keepsGroup: (ArraySlice<HwpTableRowFrame>) -> Bool
    ) -> SegmentFill {
        let fill = fillSegment(rows: rows, remaining: remaining, keepsGroup: keepsGroup)
        guard let top = rows.first?.rowFrame.minY, let bottom = fill.segment.last?.rowFrame.maxY,
              extent(of: fill.segment) > bottom + edgeTolerance
        else { return fill }
        let whole = rows.prefix { fits($0.rowFrame.maxY - top, in: remaining) }
        return forcedPageEndFill(
            rows: rows, remaining: whole.last.map { $0.rowFrame.maxY - top } ?? remaining
        )
    }

    /// 행들이 차지하는 바닥 — 뒤 행까지 뻗은 병합 칸을 함께 센다.
    static func extent(of rows: some Collection<HwpTableRowFrame>) -> CGFloat {
        rows.reduce(-CGFloat.greatestFiniteMagnitude) { partial, row in
            row.cells.reduce(max(partial, row.rowFrame.maxY)) { extent, cell in
                cell.rowSpan > 1 ? max(extent, cell.cellFrame.maxY) : extent
            }
        }
    }

    /// 조각 경계를 넘어 뻗은 병합 칸 하나 — 시작 행의 인덱스, 그 행 안의 자리, 쪽 끝에서 가른 두 조각.
    private struct OpenSpan {
        let row: Int
        let cell: Int
        let pieces: HwpTableCellPieces
    }

    /// `rows`(조각에 담을 행들)의 바닥 아래로 뻗은 병합 칸들을 `cutY`에서 가른 것 — 행 순서.
    private static func openSpans(
        in rows: ArraySlice<HwpTableRowFrame>, at cutY: CGFloat, sendsCrossing: Bool = false
    ) -> [OpenSpan] {
        guard let bottom = rows.last?.rowFrame.maxY else { return [] }
        return rows.indices.flatMap { row in
            rows[row].cells.indices.compactMap { index in
                let cell = rows[row].cells[index]
                guard cell.rowSpan > 1, cell.cellFrame.maxY > bottom + edgeTolerance else {
                    return nil
                }
                return OpenSpan(
                    row: row, cell: index, pieces: HwpTableCellPieces(
                        cell, cutAt: cutY, sendsCrossing: sendsCrossing
                    )
                )
            }
        }
    }

    /// 행의 칸들을 `cutY`에서 가른 조각. 이 자리에서 시작하지 못하는 칸이 있으면 nil.
    private static func cutPieces(
        of row: HwpTableRowFrame, at cutY: CGFloat
    ) -> [HwpTableCellPieces]? {
        guard cutY > row.rowFrame.minY + roundingTolerance, !row.cells.isEmpty else { return nil }
        var pieces: [HwpTableCellPieces] = []
        for cell in row.cells {
            let piece = HwpTableCellPieces(cell, cutAt: cutY)
            guard piece.startsAboveCut else { return nil }
            pieces.append(piece)
        }
        return pieces
    }

    /// `rows`에서 `boundary` 앞까지의 행 — 열린 병합 칸은 위 조각으로 바꿔 넣는다.
    private static func topRows(
        _ rows: ArraySlice<HwpTableRowFrame>, spans: [OpenSpan]
    ) -> [HwpTableRowFrame] {
        guard !spans.isEmpty else { return Array(rows) }
        let byRow = Dictionary(grouping: spans, by: \.row)
        return rows.indices.map { index in
            guard let spans = byRow[index] else { return rows[index] }
            var cells = rows[index].cells
            for span in spans {
                cells[span.cell] = span.pieces.top
            }
            return HwpTableRowFrame(rowFrame: rows[index].rowFrame, cells: cells)
        }
    }

    /// 다음 행(`boundary`)이 이 쪽에서 시작하지 못하는 조각 — 걸친 병합 칸이 있으면 쪽 끝에서 가르고
    /// 마지막 행을 거기까지 늘린다.
    private static func endingBefore(
        _ boundary: Int, of rows: ArraySlice<HwpTableRowFrame>, spans: [OpenSpan], pageEnd: CGFloat
    ) -> SegmentFill {
        let above = rows[..<boundary]
        var segment = topRows(above, spans: spans)
        guard !spans.isEmpty, let last = segment.last else {
            return SegmentFill(segment: segment, consumed: segment.count)
        }
        let bottom = last.rowFrame.maxY
        for index in segment.indices {
            var frame = segment[index].rowFrame
            if index == segment.count - 1 {
                frame.size.height = pageEnd - frame.minY
            }
            segment[index] = HwpTableRowFrame(
                rowFrame: frame, cells: segment[index].cells.map { cell in
                    abs(cell.cellFrame.maxY - bottom) <= edgeTolerance
                        ? cell.stretched(toBottom: pageEnd) : cell
                }
            )
        }
        return SegmentFill(
            segment: segment, consumed: segment.count,
            replacements: continuation(
                rows[boundary...], top: rows[boundary].rowFrame.minY,
                carried: spans.map(\.pieces), own: nil
            )
        )
    }

    /// `boundary` 행을 쪽 끝에서 자른 조각.
    private static func cutting(
        _ rows: ArraySlice<HwpTableRowFrame>, at boundary: Int,
        pieces: [HwpTableCellPieces], spans: [OpenSpan], pageEnd: CGFloat
    ) -> SegmentFill {
        let row = rows[boundary].rowFrame
        let above = rows[..<boundary]
        let segment = topRows(above, spans: spans) + [HwpTableRowFrame(
            rowFrame: CGRect(
                x: row.minX, y: row.minY, width: row.width, height: pageEnd - row.minY
            ),
            cells: pieces.map(\.top)
        )]
        let carried = spans.map(\.pieces)
        // 병합 칸이 이 행에서 시작해 다음 행까지 이어지면 조각을 버리지 않는다.
        let drops = row.maxY - pageEnd <= droppedRowRemainder
            && pieces.allSatisfy {
                !$0.hasBottomContent && $0.source.cellFrame.maxY <= row.maxY + edgeTolerance
            }
            && carried.allSatisfy { !$0.hasBottomContent }
        guard drops else {
            return SegmentFill(
                segment: segment, consumed: above.count,
                replacements: continuation(
                    rows[boundary...], top: pageEnd, carried: carried, own: pieces
                )
            )
        }
        let rest = rows[(boundary + 1)...]
        let reaching = carried.filter { $0.source.cellFrame.maxY > row.maxY + edgeTolerance }
        return SegmentFill(
            segment: segment, consumed: above.count + 1,
            replacements: rest.first.map {
                continuation(rest, top: $0.rowFrame.minY, carried: reaching, own: nil)
            } ?? []
        )
    }

    /// 다음 쪽 앞머리의 행들 — 첫 행에 병합 칸의 아래 조각(`carried`)을 얹고, `own`이 있으면 첫 행
    /// 자체가 잘린 행의 아래 조각이다. 바뀌는 행까지만 돌려준다 (바뀐 것이 없으면 비어 있다).
    ///
    /// 아래 조각은 원래 바닥에 맞춘다 — 뒤 행들의 좌표를 옮기지 않아도 된다 (조각의 원점은
    /// `segmentFrame`이 첫 행 상단으로 다시 잡는다). 내용이 더 필요하면 칸이 덮는 마지막 행을 위로
    /// 늘리고 그 앞 행들을 같은 만큼 올린다.
    private static func continuation(
        _ rows: ArraySlice<HwpTableRowFrame>, top: CGFloat,
        carried: [HwpTableCellPieces], own: [HwpTableCellPieces]?
    ) -> [HwpTableRowFrame] {
        let pieces = carried + (own ?? [])
        guard !pieces.isEmpty else { return [] }
        let start = rows.startIndex
        let growth = rowGrowth(rows, top: top, pieces: pieces)
        // `row` 뒤 행들이 늘어난 만큼 — 그 행의 바닥이 올라가는 양.
        func lift(below row: Int) -> CGFloat {
            growth.reduce(0) { $1.row > row ? $0 + $1.height : $0 }
        }
        return (start ... (growth.last?.row ?? start)).map { index in
            let source = rows[index]
            let isFirst = index == start
            let raised = lift(below: index - 1)
            let minY = (isFirst ? top : source.rowFrame.minY) - raised
            let ownCells = isFirst && own != nil ? [] : source.cells
            let kept = ownCells.map { cell in
                let bottom = cell.cellFrame.maxY
                    - lift(below: lastRow(endingAt: cell.cellFrame.maxY, in: rows[index...]))
                return cell.offsetBy(deltaY: -raised).stretched(toBottom: bottom)
            }
            let continued = (isFirst ? pieces : []).map { piece in
                let end = piece.source.cellFrame.maxY
                return piece.bottomFrame(
                    minY: minY, maxY: end - lift(below: lastRow(endingAt: end, in: rows))
                )
            }
            return HwpTableRowFrame(
                rowFrame: CGRect(
                    x: source.rowFrame.minX, y: minY, width: source.rowFrame.width,
                    height: source.rowFrame.maxY - lift(below: index) - minY
                ),
                // 표 배치(`HwpTableLayout.rows`)와 같은 열 순서 — 선택·복사가 이 순서를 따른다.
                cells: continued.isEmpty
                    ? kept : (continued + kept).sorted { $0.column < $1.column }
            )
        }
    }

    /// 아래 조각들의 내용을 담으려면 늘려야 하는 행과 그 높이 — 행 순서.
    private static func rowGrowth(
        _ rows: ArraySlice<HwpTableRowFrame>, top: CGFloat, pieces: [HwpTableCellPieces]
    ) -> [(row: Int, height: CGFloat)] {
        var growth: [(row: Int, height: CGFloat)] = []
        let demands = pieces.map { piece -> (row: Int, lacking: CGFloat) in
            let end = piece.source.cellFrame.maxY
            return (lastRow(endingAt: end, in: rows), piece.bottomHeight - (end - top))
        }
        for demand in demands.sorted(by: { $0.row < $1.row }) {
            let lacking = demand.lacking - growth.reduce(0) { $0 + $1.height }
            guard lacking > 0 else { continue }
            if growth.last?.row == demand.row {
                growth[growth.count - 1].height += lacking
            } else {
                growth.append((demand.row, lacking))
            }
        }
        return growth
    }

    /// `maxY`에서 끝나는 칸이 덮는 마지막 행 (이분 탐색). 병합 칸은 조각마다 다시 물으므로, 남은 행을 앞에서부터
    /// 훑으면 칸 수 × 남은 행 수가 조각마다 든다 (PR 리뷰).
    private static func lastRow(
        endingAt maxY: CGFloat, in rows: ArraySlice<HwpTableRowFrame>
    ) -> Int {
        var lower = rows.startIndex
        var upper = rows.endIndex - 1
        while lower < upper {
            let middle = (lower + upper) / 2
            if rows[middle].rowFrame.maxY >= maxY - edgeTolerance {
                upper = middle
            } else {
                lower = middle + 1
            }
        }
        return lower
    }
}
