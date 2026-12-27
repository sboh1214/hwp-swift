import CoreGraphics
import CoreHwp
import Foundation

/// 칸 내용이 칸 상자 안에 놓인 자리 — 칸 안쪽 여백과 세로 정렬.
///
/// 쪽 끝에서 잘린 행의 두 조각은 각자의 상자 안에서 내용을 다시 놓는다 (한글 12.30 실측: 가운데
/// 정렬 칸의 한 줄은 위 조각의 가운데에 선다). 다 놓은 좌표만으로는 여백과 정렬 몫을 되찾을 수
/// 없어 레이아웃이 함께 싣는다.
struct HwpTableCellContentPlacement: Sendable, Hashable {
    /// 원본 표의 몇 번째 칸인가 (`cellArray` 서수) — 같은 행·열 주소를 쓰는 칸들을 가른다. 손으로 만든 칸은 nil이다.
    var cellIndex: Int?
    var topMargin: CGFloat = 0
    var bottomMargin: CGFloat = 0
    /// 쪽보다 큰 행을 그 자리에서 자른 아래 조각(`HwpTableCellForcedCut`)의 내용 위에 실제로 빈 높이 — 위 여백을 앞 조각에
    /// 두고 와 내용이 조각 상단에 붙는다. `topMargin`을 넘지 않고, nil이면 `topMargin` 그대로다.
    var remainingTopMargin: CGFloat?
    var alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top
    /// 세로 정렬이 내용을 내린 양 (pt) — 위 정렬이면 0.
    var alignmentOffset: CGFloat = 0
    /// 칸이 담지 않는 겹침 개체(`HwpParagraphObjectCollector.floatsFreeOfContainer`)의 원본 순서(칸 안에서
    /// 겹치지 않는 번호) → 나누기 전 칸에서 앵커 문단의 순번. 조각의 높이에도, 행을 가를 수 있는지에도 들지 않고
    /// 앵커 문단을 따라간다. 자리로는 앵커를 가릴 수 없다 — 음수 문단 간격으로 높이가 0이 된 문단은 다음 문단과
    /// 상단이 같다 (PR 리뷰).
    var freeOverlays: [Int: Int] = [:]
    /// 줄 안 개체의 원본 순서 → 나누기 전 칸에서 놓인 줄. 저장본 줄 캐시가 우리 줄들보다 낮거나 줄 간격이 글자보다
    /// 좁으면 개체가 제 문단·제 줄의 상자 밖에 그려져, 그려진 자리만으로는 어느 줄의 것인지 모른다. 남은 조각들이
    /// 함께 쓰므로 조각마다 고쳐 적지 않는다 — 조각에서의 자리는 `linePosition(of:)`로 묻는다.
    var lineObjects: [Int: LinePosition] = [:]
    /// 앞 조각에 두고 온 문단 수와, 지금 첫 문단에서 두고 온 줄 수
    private(set) var dropped = LinePosition(paragraph: 0, line: 0)

    /// 앞 조각에서 이어진 아래 조각인가 — 첫 줄부터 안 들어가 두고 온 것이 없는 조각도 그렇다.
    private(set) var isContinuation = false
    /// 감싼 링크를 개체에 고정했는가 (`HwpTableCellFrame.resolvedForCut`)
    fileprivate var isResolved = false

    /// 내용 위에 놓인 위 여백
    var leadingMargin: CGFloat {
        remainingTopMargin ?? topMargin
    }

    /// 칸 안의 줄 하나 — 몇 번째 문단의 몇 번째 줄인가.
    struct LinePosition: Sendable, Hashable, Comparable {
        var paragraph: Int
        var line: Int
        /// 줄이 아니라 문단 아래에 쌓인 중첩 표면 그 원본 순서 — 제 문단의 모든 줄보다 뒤, 다음 문단보다 앞이다.
        var stackedTable: Int?

        /// 위에 두고 온 `dropped` 다음에 오는 자리. `dropped`가 문단 중간이면 그 문단의 줄 번호만 당긴다.
        func dropping(_ dropped: LinePosition) -> LinePosition {
            var copy = self
            copy.paragraph -= dropped.paragraph
            if copy.paragraph == 0, stackedTable == nil {
                copy.line -= dropped.line
            }
            return copy
        }

        /// `dropping(_:)`의 역
        func undropping(_ dropped: LinePosition) -> LinePosition {
            var copy = self
            copy.paragraph += dropped.paragraph
            if paragraph == 0, stackedTable == nil {
                copy.line += dropped.line
            }
            return copy
        }

        static func < (lhs: LinePosition, rhs: LinePosition) -> Bool {
            (lhs.paragraph, lhs.stackedTable ?? -1, lhs.line)
                < (rhs.paragraph, rhs.stackedTable ?? -1, rhs.line)
        }
    }

    /// 줄 안 개체가 이 조각에서 놓인 줄. 줄 안 개체가 아니거나 그 줄이 앞 조각에 있으면 nil.
    func linePosition(of order: Int) -> LinePosition? {
        guard let line = lineObjects[order], line >= dropped else { return nil }
        return line.dropping(dropped)
    }

    /// 겹침 개체가 이 조각에서 딸린 줄 — 앵커 문단의 첫 줄이다. 칸이 담는 개체면 nil.
    func overlayPosition(of order: Int) -> LinePosition? {
        freeOverlays[order].map(firstLine(ofParagraph:))
    }

    /// 나누기 전 칸의 `paragraph`번째 문단의 첫 줄이 이 조각에서 놓인 자리. 앞 조각에 두고 왔으면 첫 줄보다 앞이다.
    func firstLine(ofParagraph paragraph: Int) -> LinePosition {
        LinePosition(paragraph: paragraph, line: 0).dropping(dropped)
    }

    /// 중첩 표가 이 조각에서 딸린 자리 — 겹쳐 그리는 표는 앵커 문단의 첫 줄, 쌓인 표는 앵커 문단의 줄들 뒤다. 앵커를 모르면
    /// nil이다.
    func anchorPosition(of table: HwpNestedTableFrame) -> LinePosition? {
        table.overlay?.paragraph.map(firstLine(ofParagraph:))
            ?? stackedPosition(of: table)?.dropping(dropped)
    }

    /// 쌓인 중첩 표가 나누기 전 칸에서 딸린 자리
    private func stackedPosition(of table: HwpNestedTableFrame) -> LinePosition? {
        table.stackedParagraph.map {
            LinePosition(paragraph: $0, line: 0, stackedTable: table.sourceOrder)
        }
    }

    /// 앞 조각에 있는 줄의 개체인가 — 쪽보다 큰 그림을 잘라 이은 나머지가 그렇다.
    func isLineRemainder(_ order: Int) -> Bool {
        lineObjects[order].map { $0 < dropped } ?? false
    }

    /// 이 조각의 줄이 나누기 전 칸에서 놓인 자리 (`linePosition(of:)`의 역).
    func undroppedPosition(_ position: LinePosition) -> LinePosition {
        position.undropping(dropped)
    }

    /// 앞 문단 `paragraphs`개와 그 다음 문단의 앞줄 `lines`개를 다른 조각에 두고 온 조각의 자리.
    func dropping(paragraphs: Int, lines: Int) -> HwpTableCellContentPlacement {
        var copy = self
        copy.dropped = undroppedPosition(LinePosition(paragraph: paragraphs, line: lines))
        copy.isContinuation = true
        return copy
    }

    /// 문단을 저마다 제자리로 가른 아래 조각의 자리 — 앞에서부터 두고 온 것이 아니라 문단 번호를 새로 매긴다. `below`는
    /// 이 조각의 줄이 아래 조각에서 놓인 자리고, 위에 남으면 nil이다.
    func renumbered(below: (LinePosition) -> LinePosition?) -> HwpTableCellContentPlacement {
        var copy = self
        copy.freeOverlays = freeOverlays.mapValues { renumbered($0, below: below) }
        copy.lineObjects = lineObjects.mapValues { line in
            Self.renumbered(line < dropped ? nil : below(line.dropping(dropped)))
        }
        // 0번은 두고 온 문단이다.
        copy.dropped = LinePosition(paragraph: 1, line: 0)
        copy.isContinuation = true
        return copy
    }

    /// `renumbered(below:)`가 나누기 전 칸의 `paragraph`번째 문단에 매기는 번호
    func renumbered(_ paragraph: Int, below: (LinePosition) -> LinePosition?) -> Int {
        let line = firstLine(ofParagraph: paragraph)
        return Self.renumbered(line.paragraph < 0 || line.line < 0 ? nil : below(line)).paragraph
    }

    /// `renumbered(below:)`가 중첩 표의 앵커 문단을 고쳐 적은 사본
    func renumbered(
        _ table: HwpNestedTableFrame, below: (LinePosition) -> LinePosition?
    ) -> HwpNestedTableFrame {
        var copy = table
        copy.overlay?.paragraph = table.overlay?.paragraph.map { renumbered($0, below: below) }
        copy.stackedParagraph = stackedPosition(of: table).map { stacked in
            let position = stacked.dropping(dropped)
            return Self.renumbered(position.paragraph < 0 ? nil : below(position)).paragraph
        }
        return copy
    }

    private static func renumbered(_ line: LinePosition?) -> LinePosition {
        line.map { LinePosition(paragraph: $0.paragraph + 1, line: $0.line) }
            ?? LinePosition(paragraph: 0, line: 0)
    }

    /// `cell`에 있는 개체의 자리만 남긴 사본 — 쪽에 쌓이는 조각이 남은 칸 전체의 자리를 붙들지 않게 하고, 번호를 조각마다
    /// 고쳐 적는 칸(`renumbered(below:)`)이 이미 나간 개체까지 다시 적지 않게 한다.
    func limited(to cell: HwpTableCellFrame) -> HwpTableCellContentPlacement {
        guard !lineObjects.isEmpty || !freeOverlays.isEmpty else { return self }
        var copy = self
        copy.lineObjects = [:]
        copy.freeOverlays = [:]
        let orders = cell.images.map(\.sourceOrder) + cell.shapes.map(\.sourceOrder)
            + cell.textboxes.map(\.sourceOrder)
        for order in orders {
            copy.lineObjects[order] = lineObjects[order]
            copy.freeOverlays[order] = freeOverlays[order]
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

    /// 조각을 나누기 **전에** 감싼 링크를 개체에 고정하고 문단이 차례대로 놓였는지 잰 사본 — 나눈 뒤에는 마커 문단이 반대
    /// 조각에 있어 (문단, 서수) 조회가 실패한다 (R58). 아래 조각은 이미 고정했다 — 다시 찾으면 쪽마다 남은 문단의
    /// 글자 속성을 모두 훑는다.
    func resolvedForCut() -> HwpTableCellFrame {
        guard !contentPlacement.isContinuation, !contentPlacement.isResolved else {
            return checkingParagraphOrder()
        }
        var placement = contentPlacement
        placement.isResolved = true
        return resolvingWrapperURLs().checkingParagraphOrder().withContentPlacement(placement)
    }

    /// `limit` 위의 여러 높이에서 갈라 볼 칸을 미리 갖춘 사본 — 칸의 내용을 모두 훑는 일(링크·문단 차례·개체 차례)과
    /// 갈릴 수 있는 문단의 줄 자리를 재는 일을 한 번에 한다.
    func preparedForCuts(above limit: CGFloat) -> HwpTableCellFrame {
        let resolved = resolvedForCut()
        var reader = HwpTableCellObjectReader(resolved)
        return resolved.replacingContents(
            frame: cellFrame,
            paragraphs: resolved.paragraphList
                .measuringLines(above: limit + contentPlacement.alignmentOffset),
            objects: resolved.objects.indexed(by: &reader)
        )
        .withBorderContext(borderContext)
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
    static let edgeTolerance: CGFloat = 0.5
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
    /// 행들)은 자르지 않는다. `cutsBlockedSpans`면 시작 못 하는 병합 칸도 막은 내용을 아래로 보내고 가른다. 단이 끝나기 전에
    /// 행 경계에서 끝내는 조각이면 `room`이 단에 남은 높이다. `endRow` 뒤의 행은 이 자리에서 시작하지 못한다고 본다 — 거기까지
    /// 뻗은 병합 칸은 쪽 끝까지 이어 그린다 (PR 리뷰).
    static func fillToPageEnd(
        rows: HwpTableRows, remaining: CGFloat, headerRowCount: Int = 0,
        cutsBlockedSpans: Bool = false, room: CGFloat? = nil, endRow: Int = .max
    ) -> SegmentFill? {
        guard let first = rows.first, remaining > 0 else { return nil }
        let pageEnd = first.rowFrame.minY + remaining
        guard !headerOverflows(rows.prefix(headerRowCount), at: pageEnd) else { return nil }
        if !cutsBlockedSpans, let index = rows.blockingCell, first.cells.indices.contains(index),
           blocksStart(first.cells[index], of: first, at: pageEnd)
        {
            return nil
        }
        guard let overflowing = rows.indices.first(where: {
            $0 > endRow || rows.rowFrame(at: $0).maxY > pageEnd + roundingTolerance
        }) else {
            return SegmentFill(segment: Array(rows), consumed: rows.count)
        }
        // 이 조각이 끝나는 행 — `cut`이 있으면 그 행을 쪽 끝에서 가르고, 없으면 그 행 앞에서 끝난다.
        let (boundary, spans) = openSpans(
            in: rows[..<overflowing], at: pageEnd, sendsCrossing: cutsBlockedSpans,
            columnEnd: first.rowFrame.minY + max(remaining, room ?? 0)
        )
        var cut: [HwpTableCellPieces]?
        if boundary == overflowing, boundary <= endRow {
            // 시작하는 칸이 없는 행은 덮은 병합 칸들과 함께 갈린다. 쪽 끝이 그 앞 셀 간격이면 가를 행이 없다.
            let crossing = rows[boundary]
            let cutsCoveredRow = crossing.cells.isEmpty && !spans.isEmpty
                && pageEnd > crossing.rowFrame.minY + roundingTolerance
            cut = cutsCoveredRow
                ? [] : cutPieces(of: crossing, at: pageEnd, sendsCrossing: cutsBlockedSpans)
        }
        guard boundary > rows.startIndex || cut != nil else { return nil }
        // 행 앞에서 끝나면 그 경계와 견주고, 행을 가르면 쪽 끝에 들어가는지를 본다 — 여유를 섞으면 거의 들어가는
        // 제목 행이 갈린다.
        let bottom = cut == nil
            ? rows.rowFrame(at: boundary - 1).maxY + edgeTolerance : pageEnd + roundingTolerance
        let header = rows.prefix(headerRowCount)
        if let last = header.indices.last {
            // 마지막 제목 행부터 본다 — 쪽보다 큰 묶음의 칸을 조각마다 모두 훑지 않는다.
            guard rows.rowFrame(at: last).maxY <= bottom, extent(of: header) <= bottom else {
                return nil
            }
        }
        guard let cut else {
            return endingBefore(boundary, of: rows, spans: spans, pageEnd: pageEnd)
        }
        return cutting(rows, at: boundary, pieces: cut, spans: spans, pageEnd: pageEnd)
    }

    /// 묶어서 옮길 제목 행들이 `pageEnd`에서 끝나는 조각에 다 들어갈 수 없는가 — 칸을 가르기 전에 높이로만 본다.
    private static func headerOverflows(_ header: HwpTableRows, at pageEnd: CGFloat) -> Bool {
        guard let last = header.indices.last else { return false }
        let bottom = pageEnd + edgeTolerance + roundingTolerance
        return header.rowFrame(at: last).maxY > bottom || extent(of: header) > bottom
    }

    /// 첫 행의 칸 하나만으로 표가 `pageEnd` 위에서 시작하지 못하는가 — 쪽 끝을 넘는데 거기서 가를 수도 없다.
    private static func blocksStart(
        _ cell: HwpTableCellFrame, of row: HwpTableRowFrame, at pageEnd: CGFloat
    ) -> Bool {
        (cell.rowSpan > 1 || row.rowFrame.maxY > pageEnd + roundingTolerance)
            && cell.cellFrame.maxY > pageEnd + edgeTolerance + roundingTolerance
            && !HwpTableCellPieces(cell, cutAt: pageEnd).startsAboveCut
    }

    /// `remaining` 높이에서 시작하지 못한 행들에, 첫 행의 어느 칸이 막았는지 적은 것.
    ///
    /// 이어진 각주가 물러나기를 기다리는 표는 쪽마다 다시 묻는다. 막은 칸이 행의 뒤쪽에 있으면 그때마다 앞 칸들을 모두
    /// 갈라 두 조각을 만들고 버리므로, 다음번에는 막았던 칸부터 본다 (PR 리뷰).
    static func notingBlockingCell(
        in rows: HwpTableRows, remaining: CGFloat, headerRowCount: Int
    ) -> HwpTableRows {
        guard let first = rows.first, remaining > 0 else { return rows }
        let pageEnd = first.rowFrame.minY + remaining
        guard !headerOverflows(rows.prefix(headerRowCount), at: pageEnd) else { return rows }
        if let index = rows.blockingCell, first.cells.indices.contains(index),
           blocksStart(first.cells[index], of: first, at: pageEnd)
        {
            return rows
        }
        var noted = rows
        noted.blockingCell = first.cells.firstIndex {
            blocksStart($0, of: first, at: pageEnd)
        }
        return noted
    }

    /// 빈 자리에서도 `fillToPageEnd`가 시작하지 못하는 행들을 `remaining`에서 강제로 자른 조각 (진행 보장).
    ///
    /// 묶어서 옮길 제목 행이 안 들어가는 것뿐이면 보통 행처럼 쪽 끝에서 가른다. 병합 칸이 시작하지 못해서면
    /// 막은 내용을 아래로 보내고 가른다 — 한글 12.30 실측 (2026-12-25): 쪽보다 높은 줄 안 개체가 든 병합 칸은 쪽
    /// 끝까지 빈 칸으로 서고 개체는 다음 단에 놓인다. 떠 있는 개체는 글을 두고 저만 간다. `fillSegment`는 들어가는 행을 통째로 담아, 거기서 뒤 행까지
    /// 뻗은 병합 칸이 조각 밖으로 넘치고 나머지는 어디에도 안 그려진다.
    static func forcedPageEndFill(
        rows: HwpTableRows, remaining: CGFloat, room: CGFloat? = nil
    ) -> SegmentFill {
        fillWithoutGroups(rows: rows, remaining: remaining, room: room)
            ?? fillSegment(rows: rows, remaining: remaining)
    }

    /// '셀 단위로 나눔' 표의 조각 — 행을 자르지 않고 담는다 (`fillSegment`). 옮길 자리가 없어 가운데에서 끝내는 병합
    /// 묶음은 들어가는 마지막 행 경계에서 병합 칸만 가른다: 조각 밖으로 뻗은 몫은 각주나 쪽 밖을 덮고 다음 조각에서
    /// 사라진다. 한글은 묶음을 통째로 두어 쪽 밖으로 넘친다 (12.30 실측).
    ///
    /// 묶어서 옮기는 제목 행(`headerRowCount`개)이 들어가는 자리면 그 안에서 시작하는 묶음 앞에서는 끝내지 않는다 — 제목을
    /// 함께 두려고 넘긴 자리에서 제목이 갈린다.
    ///
    /// 담은 행들 바로 뒤에서 묶음이 시작하면 그것도 묻는다 — 넘겨도 갈릴 묶음(`GroupFate.cut`)은 여기서부터 가른다.
    static func fillWholeRows(
        rows: HwpTableRows, remaining: CGFloat, headerRowCount: Int = 0,
        fate: (HwpTableRows) -> GroupFate
    ) -> SegmentFill {
        let keepsHeader = headerRowCount > 1
            && headerHeight(rows.prefix(headerRowCount), in: remaining) != nil
        let fill = fillSegment(rows: rows, remaining: remaining) {
            !(keepsHeader && $0.startIndex < rows.startIndex + headerRowCount) && fate($0) == .moved
        }
        guard let top = rows.first?.rowFrame.minY, let bottom = fill.segment.last?.rowFrame.maxY
        else { return fill }
        // 첫 행의 병합 칸이 어느 경계에서도 못 보이면 그래도 가장 아래 경계다.
        let whole = rowBottoms(rows, within: remaining).last
            ?? rows.rowBottoms(within: remaining).last
        if extent(of: fill.segment) <= bottom + edgeTolerance {
            guard fill.rest == nil, fill.consumed < rows.count, let whole, whole > bottom - top,
                  fate(rows.dropFirst(fill.consumed)) == .cut
            else { return fill }
        }
        // 행 경계에서는 첫 행의 칸이 한 줄도 못 보이면 쪽 끝에서 가른다 — 빈 띠만 남기고 글과 각주가 갈린다 (PR 리뷰).
        return whole.flatMap { fillToPageEnd(rows: rows, remaining: $0) }
            ?? fillToPageEnd(rows: rows, remaining: remaining)
            ?? forcedPageEndFill(rows: rows, remaining: whole ?? remaining, room: remaining)
    }

    /// 첫 행부터 `height` 안에서 끝나는 행들의 바닥 (`HwpTableRows.rowBottoms(within:)`) — 첫 행의 병합 칸이 한 줄도 못 보이는
    /// 앞쪽 경계는 뺀다. 어디서도 못 보이면 비어 있다.
    static func rowBottoms(_ rows: HwpTableRows, within height: CGFloat) -> [CGFloat] {
        let bottoms = rows.rowBottoms(within: height)
        guard let first = rows.first, first.cells.contains(where: { $0.rowSpan > 1 }) else {
            return bottoms
        }
        let blocked = bottoms.lastFitting { bottom in
            first.cells.contains { blocksStart($0, of: first, at: first.rowFrame.minY + bottom) }
        }
        return blocked.map { blocked in bottoms.filter { $0 > blocked } } ?? bottoms
    }

    /// 이 조각에 다 안 들어가는 병합 묶음을 어떻게 하는가.
    enum GroupFate {
        /// 묶음 앞에서 끝낸다 — 넘긴 자리에 통째로 들어간다.
        case moved
        /// 넘겨도 갈린다 — 이 조각에서 행 경계로 가른다.
        case cut
        /// 빈 쪽보다 크다 — 담은 행들과 이어졌으면 여기서 가르고, 따로 시작하면 다음 조각에 맡긴다.
        case tooTall
    }

    /// 제목 묶음을 풀고, 이 자리에서 시작하지 못하는 병합 칸은 빈 칸으로 세워서라도 쪽 끝까지 채운 조각. 첫 행의 첫 줄도
    /// 안 들어가 그릴 것이 없으면 nil이다.
    static func fillWithoutGroups(
        rows: HwpTableRows, remaining: CGFloat, room: CGFloat? = nil, endRow: Int = .max
    ) -> SegmentFill? {
        fillToPageEnd(rows: rows, remaining: remaining, endRow: endRow)
            ?? fillToPageEnd(
                rows: rows, remaining: remaining, cutsBlockedSpans: true, room: room, endRow: endRow
            )
            .flatMap { fill in
                // 끝난 행도 없이 내용을 모두 아래로 보낸 띠는 아무것도 그리지 않는다 (PR 리뷰).
                fill.consumed > 0 || fill.segment.contains { row in
                    row.cells.contains { !$0.paragraphList.isEmpty || !$0.objects.isEmpty }
                } ? fill : nil
            }
    }

    /// 뒤가 없는 '셀 단위로 나눔' 조각 — 남긴 행은 그려지지 않으므로, 병합 칸이 조각을 넘어도 제 높이가 들어가는 행은 모두 담고
    /// 병합 칸을 그 끝에서 가른다. 거기서 시작하지 못하는 병합 칸은 빈 칸으로 세운다.
    static func fillLastRows(rows: HwpTableRows, remaining: CGFloat) -> SegmentFill {
        guard let whole = rowBottoms(rows, within: remaining).last,
              let fill = fillToPageEnd(
                  rows: rows, remaining: whole, cutsBlockedSpans: true, room: remaining
              )
        else { return fillWholeRows(rows: rows, remaining: remaining) { _ in .cut } }
        return fill
    }

    /// 행들이 차지하는 바닥 — 뒤 행까지 뻗은 병합 칸을 함께 센다.
    static func extent(of rows: some Collection<HwpTableRowFrame>) -> CGFloat {
        rows.reduce(-CGFloat.greatestFiniteMagnitude) { max($0, $1.extent) }
    }

    /// 남은 행들이 차지하는 바닥 — 늘어난 행을 옮겨 만들지 않는다 (`HwpTableRows.extent(at:)`).
    static func extent(of rows: HwpTableRows) -> CGFloat {
        rows.indices.reduce(-CGFloat.greatestFiniteMagnitude) { max($0, rows.extent(at: $1)) }
    }

    /// 조각 경계를 넘어 뻗은 병합 칸 하나 — 시작 행의 인덱스, 그 행 안의 자리, 쪽 끝에서 가른 두 조각.
    private struct OpenSpan {
        let row: Int
        let cell: Int
        let pieces: HwpTableCellPieces
    }

    /// `rows`(쪽에 들어가는 행들) 가운데 조각에 담을 행의 끝과, 그 아래로 뻗은 병합 칸들을 `cutY`에서 가른 것 — 행
    /// 순서. `sendsCrossing`이 아니면 이 자리에서 시작하지 못하는 병합 칸은 담지 않는다: 그 칸이 시작한 행 앞에서 끝낸다.
    ///
    /// 끝을 앞으로 물리면 그 자리에 걸친 병합 칸이 새로 생긴다. 바닥이 낮은 칸부터 보면 칸마다 한 번만 본다 — 물릴 때마다
    /// 앞 행을 다시 훑으면 엇갈려 이어진 칸들에서 행 수의 제곱이 든다 (PR 리뷰).
    private static func openSpans(
        in rows: HwpTableRows, at cutY: CGFloat, sendsCrossing: Bool, columnEnd: CGFloat
    ) -> (boundary: Int, spans: [OpenSpan]) {
        let candidates = zip(rows.indices, rows).flatMap { row, frame in
            frame.cells.enumerated().compactMap { index, cell in
                cell.rowSpan > 1 ? (row: row, index: index, cell: cell) : nil
            }
        }
        let bottomUp = candidates.indices.sorted {
            candidates[$0].cell.cellFrame.maxY > candidates[$1].cell.cellFrame.maxY
        }
        var boundary = rows.endIndex
        var spans: [OpenSpan] = []
        for position in bottomUp {
            let (row, index, cell) = candidates[position]
            guard boundary > rows.startIndex,
                  cell.cellFrame.maxY > rows.rowFrame(at: boundary - 1).maxY + edgeTolerance
            else { break }
            guard row < boundary else { continue }
            let pieces = HwpTableCellPieces(
                cell, cutAt: cutY, sendsCrossing: sendsCrossing, columnEnd: columnEnd
            )
            if pieces.startsAboveCut || sendsCrossing {
                spans.append(OpenSpan(row: row, cell: index, pieces: pieces))
            } else {
                boundary = row
            }
        }
        return (
            boundary,
            spans.filter { $0.row < boundary }.sorted { ($0.row, $0.cell) < ($1.row, $1.cell) }
        )
    }

    /// 행의 칸들을 `cutY`에서 가른 조각. 이 자리에서 시작하지 못하는 칸이 있으면 nil이다.
    ///
    /// `sendsCrossing`이면 그런 칸에 뒤 행까지 뻗은 병합 칸이 있을 때 막힌 칸마다 막은 내용을 아래로 보내고 가른다 — 위
    /// 행에서 내려온 병합 칸(`openSpans`)과 같고, 한글은 옆의 보통 칸도 그렇다 (12.30 실측 2026-12-26). 보통 칸만 막혔으면
    /// 종전대로 `fillSegment`가 그 자리에서 자른다.
    private static func cutPieces(
        of row: HwpTableRowFrame, at cutY: CGFloat, sendsCrossing: Bool
    ) -> [HwpTableCellPieces]? {
        guard cutY > row.rowFrame.minY + roundingTolerance, !row.cells.isEmpty else { return nil }
        var pieces: [HwpTableCellPieces] = []
        var blockedSpan = false
        for cell in row.cells {
            let piece = HwpTableCellPieces(cell, cutAt: cutY)
            guard piece.startsAboveCut || sendsCrossing else { return nil }
            blockedSpan = blockedSpan || !piece.startsAboveCut && cell.rowSpan > 1
                && cell.cellFrame.maxY > row.rowFrame.maxY + edgeTolerance
            pieces.append(piece)
        }
        guard !pieces.allSatisfy(\.startsAboveCut) else { return pieces }
        return blockedSpan ? pieces.map {
            $0.startsAboveCut
                ? $0 : HwpTableCellPieces($0.source, cutAt: cutY, sendsCrossing: true)
        } : nil
    }

    /// `rows`에서 `boundary` 앞까지의 행 — 열린 병합 칸은 위 조각으로 바꿔 넣는다.
    private static func topRows(
        _ rows: HwpTableRows, spans: [OpenSpan]
    ) -> [HwpTableRowFrame] {
        guard !spans.isEmpty else { return Array(rows) }
        let byRow = Dictionary(grouping: spans, by: \.row)
        return zip(rows.indices, rows).map { index, row in
            guard let spans = byRow[index] else { return row }
            var cells = row.cells
            for span in spans {
                cells[span.cell] = span.pieces.top
            }
            return HwpTableRowFrame(rowFrame: row.rowFrame, cells: cells)
        }
    }

    /// 다음 행(`boundary`)이 이 쪽에서 시작하지 못하는 조각 — 걸친 병합 칸이 있으면 쪽 끝에서 가르고
    /// 마지막 행을 거기까지 늘린다.
    private static func endingBefore(
        _ boundary: Int, of rows: HwpTableRows, spans: [OpenSpan], pageEnd: CGFloat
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
            segment: segment, consumed: segment.count, rest: continuation(
                rows[boundary...], top: rows.rowFrame(at: boundary).minY,
                carried: spans.map(\.pieces), own: nil
            )
        )
    }

    /// `boundary` 행을 쪽 끝에서 자른 조각.
    private static func cutting(
        _ rows: HwpTableRows, at boundary: Int,
        pieces: [HwpTableCellPieces], spans: [OpenSpan], pageEnd: CGFloat
    ) -> SegmentFill {
        let row = rows.rowFrame(at: boundary)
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
                segment: segment, consumed: above.count, rest: continuation(
                    rows[boundary...], top: pageEnd, carried: carried, own: pieces
                )
            )
        }
        let rest = rows[(boundary + 1)...]
        let reaching = carried.filter { $0.source.cellFrame.maxY > row.maxY + edgeTolerance }
        return SegmentFill(
            segment: segment, consumed: above.count + 1, rest: rest.first.flatMap {
                continuation(rest, top: $0.rowFrame.minY, carried: reaching, own: nil)
            }
        )
    }

    /// 다음 쪽부터의 행들 — 첫 행에 병합 칸의 아래 조각(`carried`)을 얹고, `own`이 있으면 첫 행 자체가 잘린 행의
    /// 아래 조각이다. 바뀐 것이 없으면 nil이다.
    ///
    /// 아래 조각은 원래 바닥에 맞춘다 — 뒤 행들의 좌표를 옮기지 않아도 된다 (조각의 원점은
    /// `segmentFrame`이 첫 행 상단으로 다시 잡는다). 내용이 더 필요하면 칸이 덮는 마지막 행을 위로
    /// 늘리고 그 앞 행들을 같은 만큼 올린다 — 첫 행만 만들고 나머지는 늘어난 높이만 적는다 (`HwpTableRows`).
    private static func continuation(
        _ rows: HwpTableRows, top: CGFloat,
        carried: [HwpTableCellPieces], own: [HwpTableCellPieces]?
    ) -> HwpTableRows? {
        let pieces = carried + (own ?? [])
        guard let source = rows.first, !pieces.isEmpty else { return nil }
        let growth = rowGrowth(rows, top: top, pieces: pieces)
        // `maxY`에서 끝나던 칸의 새 바닥
        func bottom(endingAt maxY: CGFloat) -> CGFloat {
            maxY - growth.lift(from: rows.lastRow(endingAt: maxY) + 1)
        }
        let raised = growth.lift(from: rows.startIndex)
        let minY = top - raised
        let kept = (own == nil ? source.cells : []).map { cell in
            cell.shifted(by: -raised).stretched(toBottom: bottom(endingAt: cell.cellFrame.maxY))
        }
        let continued = pieces.map {
            $0.bottomFrame(minY: minY, maxY: bottom(endingAt: $0.source.cellFrame.maxY))
        }
        return rows.replacingFirst(with: HwpTableRowFrame(
            rowFrame: CGRect(
                x: source.rowFrame.minX, y: minY, width: source.rowFrame.width,
                height: source.rowFrame.maxY - growth.lift(from: rows.startIndex + 1) - minY
            ),
            // 표 배치(`HwpTableLayout.rows`)와 같은 열 순서 — 선택·복사가 이 순서를 따른다.
            cells: (continued + kept).sorted { $0.column < $1.column }
        ), carriedCount: pieces.reduce(0) { $0 + $1.continuedCount }, growing: growth)
    }

    /// 아래 조각들의 내용을 담으려면 늘려야 하는 행들
    private static func rowGrowth(
        _ rows: HwpTableRows, top: CGFloat, pieces: [HwpTableCellPieces]
    ) -> HwpTableRowGrowth {
        let demands = pieces.map { piece -> (row: Int, lacking: CGFloat) in
            let end = piece.source.cellFrame.maxY
            return (rows.lastRow(endingAt: end), piece.bottomHeight - (end - top))
        }
        var heights: [Int: CGFloat] = [:]
        var total: CGFloat = 0
        for demand in demands.sorted(by: { $0.row < $1.row }) where demand.lacking > total {
            heights[demand.row, default: 0] += demand.lacking - total
            total = demand.lacking
        }
        return HwpTableRowGrowth(heights)
    }
}
