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
    ///
    /// `unnumberedCount`는 이 행들보다 먼저 이 쪽에 걷힐, 아직 번호를 안 매긴 각주의 수다.
    mutating func anticipatedTableCellFootnoteRoom(
        cellsByRow: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]],
        rows: ClosedRange<Int>,
        isCaptioned: Bool,
        unnumberedCount: Int = 0,
        environment: Environment,
        childParagraphs: ChildParagraphs,
        numbering: HwpNumberingScope.TableCells? = nil
    ) -> TableNoteRoom {
        guard isCaptioned || !reservationStopsAtSplit else { return TableNoteRoom() }
        let cells = Self.cellsInRows(cellsByRow, rows: rows, isCaptioned: isCaptioned)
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
        let nextNumber = footnoteCounter + unnumberedCount
        let freshNumber = shape?.numberingModeRawValue == 2
            ? HwpPaginator.initialNoteNumber(startingNumber: shape?.startingNumber)
            : nextNumber
        return TableNoteRoom(
            here: reservationStopsAtSplit ? 0
                : total(firstNumber: nextNumber, firstOnPage: pendingFootnotes.isEmpty && unnumberedCount == 0),
            fresh: isCaptioned ? total(firstNumber: freshNumber, firstOnPage: true) : 0
        )
    }

    /// 표 하나의 셀 각주가 적어도 차지할 높이의 누적표. 이어지는 합친 칸의 묶음은 행마다 거기서 시작하는 것을
    /// 물으므로, 그때마다 남은 행의 각주를 다 재면 느리다.
    final class TableNoteFloor {
        /// 앞의 행들의 각주. 행의 수마다 하나씩이다.
        fileprivate var sums: [(body: CGFloat, landed: Int)] = [(0, 0)]
        /// 각주가 이 쪽에서 끊기는 행. 그 뒤의 각주는 이 쪽에 실리지 않는다.
        fileprivate var stops: [Int] = []
    }

    /// `rows`의 셀 각주가 각주 없는 새 쪽에서 적어도 예약할 높이. 가장 좁은 첫 번호로 재므로 실제 번호로 잰 것보다
    /// 크지 않다. 같은 행은 한 번만 잰다.
    mutating func minimumTableCellFootnoteHeight(
        cellsByRow: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]],
        rows: ClosedRange<Int>,
        floor: TableNoteFloor,
        environment: Environment,
        childParagraphs: ChildParagraphs,
        numbering: HwpNumberingScope.TableCells?
    ) -> CGFloat {
        while floor.sums.count <= rows.upperBound + 1 {
            let row = floor.sums.count - 1
            var state = PreflightState(preview: 1, stopped: false, walksTables: true)
            var sum = floor.sums[row]
            for cell in cellsByRow[row] ?? [] {
                sum.body += cellFootnoteBody(
                    of: cell, state: &state, isCaptioned: true, environment: environment,
                    childParagraphs: childParagraphs, numbering: numbering
                )
            }
            sum.landed += state.landed
            floor.sums.append(sum)
            if state.stopped {
                floor.stops.append(row)
            }
        }
        let start = max(0, rows.lowerBound)
        let last = min(rows.upperBound, floor.stops.first { $0 >= start } ?? rows.upperBound)
        guard start <= last else { return 0 }
        return Self.preflightTotal(
            body: floor.sums[last + 1].body - floor.sums[start].body,
            landed: floor.sums[last + 1].landed - floor.sums[start].landed,
            metrics: footnoteReservationMetrics(environment: environment), firstOnPage: true
        )
    }

    /// 캡션이 있는 표의 행을 앞에서부터 더 실어 가며 재는 셀 각주.
    struct TableNoteTally {
        fileprivate var state: PreflightState
        fileprivate var body: CGFloat = 0
        /// 다음에 잴 행.
        fileprivate var nextRow: Int
    }

    /// `row`번째 행부터 잴 준비.
    func tableNoteTally(from row: Int) -> TableNoteTally {
        TableNoteTally(
            state: PreflightState(preview: footnoteCounter, stopped: reservationStopsAtSplit, walksTables: true),
            nextRow: row
        )
    }

    /// `row`번째 행의 셀 각주까지 이어서 재고, 지금 쪽에서 예약할 높이를 돌려준다.
    mutating func extend(
        _ tally: inout TableNoteTally,
        through row: Int,
        cellsByRow: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]],
        environment: Environment,
        childParagraphs: ChildParagraphs,
        numbering: HwpNumberingScope.TableCells?
    ) -> CGFloat {
        while tally.nextRow <= row {
            for cell in Self.cellsInRows(
                cellsByRow, rows: tally.nextRow ... tally.nextRow, isCaptioned: true
            ) {
                tally.body += cellFootnoteBody(
                    of: cell, state: &tally.state, isCaptioned: true, environment: environment,
                    childParagraphs: childParagraphs, numbering: numbering
                )
            }
            tally.nextRow += 1
        }
        return Self.preflightTotal(
            body: tally.body, landed: tally.state.landed,
            metrics: footnoteReservationMetrics(environment: environment),
            firstOnPage: pendingFootnotes.isEmpty
        )
    }

    /// 행마다의 셀 각주 수. 수집처럼 안쪽 표의 각주도 센다.
    static func tableCellFootnoteCounts(
        _ cellsByRow: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]], childParagraphs: ChildParagraphs
    ) -> [Int: Int] {
        cellsByRow.mapValues { cells in
            cells.lazy.flatMap(\.cell.paragraphArray).reduce(0) {
                $0 + footnoteCount(in: $1, childParagraphs: childParagraphs, walksTables: true, depth: 1)
            }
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
