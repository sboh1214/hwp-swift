import CoreGraphics
import CoreHwp

// MARK: - 셀 각주가 예약할 높이 (표의 조각 크기를 정하기 전에 잰다)

extension HwpFootnoteCoordinator {
    /// 셀 각주가 예약할 높이. 쪽의 첫 각주에는 구분선이, 뒤 각주에는 사이 간격이 붙어 쪽마다 다르다.
    struct TableNoteRoom {
        /// 지금 쪽에서.
        var here: CGFloat = 0
        /// 각주가 없는 새 쪽에서. 앞 각주가 이어져 이 쪽에 새 각주를 못 싣는 때에는 `here`와 달리 0이
        /// 아니다.
        var fresh: CGFloat = 0
    }

    /// 주어진 grid 행 범위의 셀 각주가 예약할 높이 — pending/reserved/counter를
    /// 바꾸지 않고 측정만 한다 (표 세그먼트 크기 산정 전 예약용, collect와 동형
    /// 필터). 셀 각주가 없으면 0이라 표 배치가 기존과 동일하다.
    ///
    /// 캡션이 있는 표는 수집(`collectTableCellFootnotes`)과 같은 깊이까지 안쪽 표의 각주도 잰다. 캡션이 없는
    /// 표는 종전대로 안쪽 표를 건너뛰고, `fresh`를 재지 않고 0으로 둔다.
    mutating func anticipatedTableCellFootnoteRoom(
        cellsByRow: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]],
        rows: ClosedRange<Int>,
        isCaptioned: Bool,
        environment: Environment,
        childParagraphs: ChildParagraphs,
        numbering: HwpNumberingScope.TableCells? = nil
    ) -> TableNoteRoom {
        guard isCaptioned || !reservationStopsAtSplit else { return TableNoteRoom() }
        let cells = Self.cellsInRows(cellsByRow, rows: rows)
        let metrics = footnoteReservationMetrics(environment: environment)
        var measured: [Int: (body: CGFloat, landed: Int)] = [:]
        // 번호의 자릿수가 바뀌면 각주의 줄 수도 바뀔 수 있어 첫 번호마다 따로 잰다.
        func total(firstNumber: Int, firstOnPage: Bool) -> CGFloat {
            let notes = measured[firstNumber] ?? cellFootnoteBody(
                cells: cells, firstNumber: firstNumber, isCaptioned: isCaptioned,
                environment: environment, childParagraphs: childParagraphs, numbering: numbering
            )
            measured[firstNumber] = notes
            return Self.preflightTotal(
                body: notes.body, landed: notes.landed, metrics: metrics, firstOnPage: firstOnPage
            )
        }
        let shape = environment.footnoteShape
        let freshNumber = shape?.numberingModeRawValue == 2
            ? HwpPaginator.initialNoteNumber(startingNumber: shape?.startingNumber)
            : footnoteCounter
        return TableNoteRoom(
            here: reservationStopsAtSplit ? 0
                : total(firstNumber: footnoteCounter, firstOnPage: pendingFootnotes.isEmpty),
            fresh: isCaptioned ? total(firstNumber: freshNumber, firstOnPage: true) : 0
        )
    }

    /// 캡션이 있는 표의 행 `rows`를 앞에서부터 한 행씩 더 실을 때마다 셀 각주가 지금 쪽에서 예약할 높이.
    mutating func anticipatedTableCellFootnoteHeights(
        cellsByRow: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]],
        rows: ClosedRange<Int>,
        environment: Environment,
        childParagraphs: ChildParagraphs,
        numbering: HwpNumberingScope.TableCells?
    ) -> [CGFloat] {
        guard !reservationStopsAtSplit else { return rows.map { _ in 0 } }
        let metrics = footnoteReservationMetrics(environment: environment)
        var notes: (body: CGFloat, state: PreflightState) = (0, .init(preview: 0, stopped: false))
        var lastIndex = Int.max
        return rows.map { row in
            var cells = Self.cellsInRows(cellsByRow, rows: row ... row)
            if let first = cells.first, first.index < lastIndex {
                // 앞 행보다 먼저 저장된 칸이 있으면 각주의 순서가 바뀐다. 거둘 때(`collectTableCellFootnotes`)처럼
                // 실을 칸을 처음부터 저장된 순서로 잰다.
                cells = Self.cellsInRows(cellsByRow, rows: rows.lowerBound ... row)
                notes = (0, .init(preview: footnoteCounter, stopped: false, walksTables: true))
            }
            for cell in cells {
                notes.body += cellFootnoteBody(
                    of: cell, state: &notes.state, isCaptioned: true, environment: environment,
                    childParagraphs: childParagraphs, numbering: numbering
                )
            }
            lastIndex = cells.last?.index ?? lastIndex
            return Self.preflightTotal(
                body: notes.body, landed: notes.state.landed, metrics: metrics,
                firstOnPage: pendingFootnotes.isEmpty
            )
        }
    }

    /// 셀 각주들의 본문 높이 합과 그 수. 첫 각주의 번호는 `firstNumber`다.
    private mutating func cellFootnoteBody(
        cells: [(index: Int, cell: CoreHwp.HwpTableCell)],
        firstNumber: Int,
        isCaptioned: Bool,
        environment: Environment,
        childParagraphs: ChildParagraphs,
        numbering: HwpNumberingScope.TableCells?
    ) -> (body: CGFloat, landed: Int) {
        var state = PreflightState(preview: firstNumber, stopped: false, walksTables: isCaptioned)
        var body: CGFloat = 0
        for cell in cells {
            body += cellFootnoteBody(
                of: cell, state: &state, isCaptioned: isCaptioned, environment: environment,
                childParagraphs: childParagraphs, numbering: numbering
            )
        }
        return (body, state.landed)
    }

    /// 칸 하나의 각주들의 본문 높이.
    private mutating func cellFootnoteBody(
        of cell: (index: Int, cell: CoreHwp.HwpTableCell),
        state: inout PreflightState,
        isCaptioned: Bool,
        environment: Environment,
        childParagraphs: ChildParagraphs,
        numbering: HwpNumberingScope.TableCells?
    ) -> CGFloat {
        var body: CGFloat = 0
        for (paragraphIndex, paragraph) in cell.cell.paragraphArray.enumerated() {
            body += anticipatedFootnoteBodyHeight(
                for: paragraph,
                depth: isCaptioned ? 1 : 0,
                state: &state,
                environment: environment,
                childParagraphs: childParagraphs,
                numbering: numbering?.paragraph(cellIndex: cell.index, paragraphIndex: paragraphIndex)
            )
        }
        return body
    }
}
