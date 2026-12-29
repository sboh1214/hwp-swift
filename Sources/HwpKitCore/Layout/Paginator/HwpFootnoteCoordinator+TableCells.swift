import CoreGraphics
import CoreHwp

// MARK: - 셀 각주가 예약할 높이 (표의 조각 크기를 정하기 전에 잰다)

extension HwpFootnoteCoordinator {
    /// 각주를 찾아 내려가는 컨테이너의 깊이. 본문 문단이 0, 흐름에 놓인 표의 칸이 1이다.
    static let maximumDepth = 3

    /// 셀 각주가 예약할 높이. 쪽의 첫 각주에는 구분선이, 뒤 각주에는 사이 간격이 붙어 쪽마다 다르다.
    struct TableNoteRoom {
        /// 지금 쪽에서.
        var here: CGFloat = 0
        /// 각주가 없는 새 쪽에서. 앞 각주가 이어져 이 쪽에 새 각주를 못 싣는 때에는 `here`와 달리 0이
        /// 아니다.
        var fresh: CGFloat = 0
    }

    /// `childParagraphs`에서 그리지 않는 표와 칸의 문단을 걷지 않게 한 것. 표가 너무 크거나 칸의 자리가 격자 밖이면
    /// 그리지 않는다. 자식의 서수가 번호 열쇠이므로 그리지 않는 칸의 문단도 컨트롤만 비워 자리에 남긴다. 캡션 표와, 줄에
    /// 캡션 표가 있는 문단(`holdsEndnotes`)에만 쓴다 — 그 밖의 표는 종전대로 모두 걷는다.
    ///
    /// 글상자나 머리말 안의 표도 비운다. 글상자의 것은 흐름이 따로 놓을 때 제 각주를 걷고, 머리말의 것은 그리지 않는다.
    /// `keepsFlowTables`면 남긴다.
    static func drawn(
        _ childParagraphs: @escaping ChildParagraphs, keepsFlowTables: Bool = false
    ) -> ChildParagraphs {
        { ctrl in
            guard case let .table(table) = ctrl else {
                let children = childParagraphs(ctrl)
                switch ctrl {
                case .footnote, .endnote: return children
                default: return keepsFlowTables ? children : children.map { (withoutTables($0), $1) }
                }
            }
            guard let grid = HwpTableLayout.grid(of: table),
                  table.cellArray.contains(where: { $0.paragraphArray.contains { $0.ctrlHeaderArray != nil } })
            else { return [] }
            let accepted = HwpTableLayout.acceptedCells(of: table, rowCount: grid.rows, columnCount: grid.columns)
            guard accepted.count < table.cellArray.count else { return childParagraphs(ctrl) }
            let drawn = Set(accepted.map(\.index))
            return table.cellArray.enumerated().flatMap { index, cell in
                cell.paragraphArray.map { paragraph in
                    var paragraph = paragraph
                    if !drawn.contains(index) {
                        paragraph.ctrlHeaderArray = nil
                    }
                    return (paragraph, .table)
                }
            }
        }
    }

    /// 문단의 표를 비운 것. 표의 자리는 남긴다.
    private static func withoutTables(_ paragraph: CoreHwp.HwpParagraph) -> CoreHwp.HwpParagraph {
        var paragraph = paragraph
        for (ordinal, ctrl) in (paragraph.ctrlHeaderArray ?? []).enumerated() {
            guard case var .table(table) = ctrl else { continue }
            table.cellArray = []
            paragraph.ctrlHeaderArray?[ordinal] = .table(table)
        }
        return paragraph
    }

    /// 주어진 grid 행들의 셀 각주가 예약할 높이 — pending/reserved/counter를
    /// 바꾸지 않고 측정만 한다 (표 세그먼트 크기 산정 전 예약용, collect와 동형
    /// 필터). 셀 각주가 없으면 0이라 표 배치가 기존과 동일하다.
    ///
    /// 캡션이 있는 표는 수집(`collectTableCellFootnotes`)과 같은 깊이까지 안쪽 표의 각주도 잰다. 캡션이 없는
    /// 표는 종전대로 안쪽 표를 건너뛰고, `fresh`를 재지 않고 0으로 둔다.
    ///
    /// `unnumberedCount`는 이 행들보다 먼저 이 쪽에 걷힐, 아직 번호를 안 매긴 각주의 수다. `fresh`가 `freshLimit`을
    /// 넘으면 넘은 데서 재기를 멈춘다 — 합친 칸이 길게 이어진 표는 행마다 거기서 시작하는 묶음을 물으므로, 그때마다
    /// 묶음의 각주를 다 재면 느리다.
    mutating func anticipatedTableCellFootnoteRoom(
        cellsByRow: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]],
        rows: some RandomAccessCollection<Int>,
        isCaptioned: Bool,
        unnumberedCount: Int = 0,
        freshLimit: CGFloat = .infinity,
        environment: Environment,
        childParagraphs: @escaping ChildParagraphs,
        numbering: HwpNumberingScope.TableCells? = nil
    ) -> TableNoteRoom {
        guard isCaptioned || !reservationStopsAtSplit else { return TableNoteRoom() }
        // 앞에서 멈출 수 있는 표는 행마다 필요할 때 꺼낸다.
        let rows = rows.lazy.flatMap { cellsByRow[$0] ?? [] }
        let cells = isCaptioned ? AnySequence(rows) : AnySequence(rows.sorted { $0.index < $1.index })
        let childParagraphs = isCaptioned ? Self.drawn(childParagraphs) : childParagraphs
        let metrics = footnoteReservationMetrics(environment: environment)
        var measured: [Int: (body: CGFloat, landed: Int)] = [:]
        // 번호의 자릿수가 바뀌면 각주의 줄 수도 바뀔 수 있어 첫 번호마다 따로 잰다.
        func total(firstNumber: Int, firstOnPage: Bool, limit: CGFloat = .infinity) -> CGFloat {
            func total(_ notes: (body: CGFloat, landed: Int)) -> CGFloat {
                Self.preflightTotal(
                    body: notes.body, landed: notes.landed, metrics: metrics, firstOnPage: firstOnPage
                )
            }
            let notes = measured[firstNumber] ?? cellFootnoteBody(
                cells: cells, firstNumber: firstNumber, isCaptioned: isCaptioned, environment: environment,
                childParagraphs: childParagraphs, numbering: numbering
            ) { total($0) <= limit }
            measured[firstNumber] = notes
            return total(notes)
        }
        let nextNumber = footnoteCounter + unnumberedCount
        let freshNumber = numberOnFreshPage(after: nextNumber, environment: environment)
        let fresh = isCaptioned ? total(firstNumber: freshNumber, firstOnPage: true, limit: freshLimit) : 0
        guard fresh <= freshLimit else { return TableNoteRoom(here: fresh, fresh: fresh) }
        return TableNoteRoom(
            here: reservationStopsAtSplit ? 0
                : total(firstNumber: nextNumber, firstOnPage: pendingFootnotes.isEmpty && unnumberedCount == 0),
            fresh: fresh
        )
    }

    /// 새 쪽에 놓을 때 매길 각주 번호.
    private func numberOnFreshPage(after number: Int, environment: Environment) -> Int {
        let shape = environment.footnoteShape
        return shape?.numberingModeRawValue == 2
            ? HwpPaginator.initialNoteNumber(startingNumber: shape?.startingNumber)
            : number
    }

    /// 문단의 각주와, 그 줄에 글자처럼 놓은 표들(`tables`)의 셀 각주가 함께 예약할 높이. 셀 각주는 문단을 다 놓고
    /// 표를 그릴 때 걷는다. `ordinals`는 문단의 각주 가운데 지금 쪽에서 걷을 것과, 앞 줄을 이 쪽에 남기고 나머지를
    /// 새 쪽에 놓을 때 거기서 걷을 것이다. nil이면 문단의 각주를 한꺼번에 걷는다.
    /// `freshNumber`는 새 쪽에서 첫 각주에 매길 번호고, nil이면 그 쪽의 첫 번호다.
    mutating func anticipatedFootnoteRoom(
        for paragraph: CoreHwp.HwpParagraph,
        inlineTables tables: [(ordinal: Int, table: CoreHwp.HwpTable)],
        ordinals: (here: Range<Int>, fresh: Range<Int>)?,
        freshNumber: Int? = nil,
        environment: Environment,
        childParagraphs: @escaping ChildParagraphs,
        numbering: HwpNumberingScope?
    ) -> TableNoteRoom {
        let metrics = footnoteReservationMetrics(environment: environment)
        func total(_ ordinals: Range<Int>?, _ state: PreflightState, firstOnPage: Bool) -> CGFloat {
            var state = state
            var body = anticipatedFootnoteBodyHeight(
                for: paragraph, state: &state, environment: environment,
                childParagraphs: childParagraphs, numbering: numbering, ordinals: ordinals
            )
            state.walksTables = true
            let childParagraphs = Self.drawn(childParagraphs)
            // 저장된 쪽 나눔에서 갈린 각주 뒤의 것은 이 쪽에 놓지 않으므로 표를 훑지 않는다.
            for (ordinal, table) in tables where !state.stopped {
                let numbering = numbering?.container(controlIndex: ordinal).tableCells(of: table)
                let isCaptioned = HwpTableLayout.drawnCaption(of: table) != nil
                for cell in Self.cellsInRows(
                    HwpTableLayout.cellRowIndex(for: table), rows: nil, isCaptioned: isCaptioned
                ) {
                    body += cellFootnoteBody(
                        of: cell, state: &state, isCaptioned: true, environment: environment,
                        childParagraphs: childParagraphs, numbering: numbering
                    )
                }
            }
            return Self.preflightTotal(
                body: body, landed: state.landed, metrics: metrics, firstOnPage: firstOnPage
            )
        }
        // 이 쪽에 남는 줄의 각주가 번호를 먼저 쓴다.
        var kept = PreflightState(preview: footnoteCounter, stopped: false, countsOnly: true, deferredNumbers: [:])
        if let ordinals, ordinals.here.lowerBound < ordinals.fresh.lowerBound {
            _ = anticipatedFootnoteBodyHeight(
                for: paragraph, state: &kept, environment: environment, childParagraphs: childParagraphs,
                numbering: numbering, ordinals: ordinals.here.lowerBound ..< ordinals.fresh.lowerBound,
                collectsNested: false
            )
        }
        let freshNumber = freshNumber ?? numberOnFreshPage(after: kept.preview, environment: environment)
        return TableNoteRoom(
            here: total(
                ordinals?.here, PreflightState(preview: footnoteCounter, stopped: reservationStopsAtSplit),
                firstOnPage: pendingFootnotes.isEmpty
            ),
            fresh: total(
                ordinals?.fresh,
                PreflightState(preview: freshNumber, stopped: false, deferredNumbers: kept.deferredNumbers),
                firstOnPage: true
            )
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
        childParagraphs: @escaping ChildParagraphs,
        numbering: HwpNumberingScope.TableCells?
    ) -> CGFloat {
        let childParagraphs = Self.drawn(childParagraphs)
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
        _ cellsByRow: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]], childParagraphs: @escaping ChildParagraphs
    ) -> [Int: Int] {
        let childParagraphs = drawn(childParagraphs)
        return cellsByRow.mapValues { cells in
            cells.lazy.flatMap(\.cell.paragraphArray).reduce(0) {
                $0 + footnoteCount(in: $1, childParagraphs: childParagraphs, walksTables: true, depth: 1)
            }
        }
    }

    /// 캡션 표 하나에서 칸마다 재어 둔 각주. 합친 칸이 길게 이어진 표는 행마다 같은 칸을 다시 묻는다 — 문단마다 재어 둔
    /// 높이(`footnoteHeightCache`)를 찾아 더하기만 해도 각주나 칸이 길면 느리다.
    struct CellNoteHeights {
        fileprivate struct Key: Hashable {
            let cell: Int
            let firstNumber: Int
        }

        fileprivate struct Entry {
            let body: CGFloat
            let landed: Int
            let nextNumber: Int
            let stopped: Bool
        }

        private var host: HwpParagraphPath?
        private var controlIndex = 0
        fileprivate var entries: [Key: Entry] = [:]

        /// 다른 표를 재기 시작하면 비운다.
        fileprivate mutating func begin(_ table: HwpNumberingScope.Container) {
            guard host != table.hostPath || controlIndex != table.controlIndex else { return }
            (host, controlIndex, entries) = (table.hostPath, table.controlIndex, [:])
        }
    }

    /// 셀 각주들의 본문 높이 합과 그 수. 첫 각주의 번호는 `firstNumber`다. `continues`가 거짓이면 멈춘다.
    private mutating func cellFootnoteBody(
        cells: AnySequence<(index: Int, cell: CoreHwp.HwpTableCell)>,
        firstNumber: Int,
        isCaptioned: Bool,
        environment: Environment,
        childParagraphs: ChildParagraphs,
        numbering: HwpNumberingScope.TableCells?,
        while continues: ((body: CGFloat, landed: Int)) -> Bool
    ) -> (body: CGFloat, landed: Int) {
        var state = PreflightState(preview: firstNumber, stopped: false, walksTables: isCaptioned)
        var body: CGFloat = 0
        let remembers = isCaptioned && numbering != nil
        if remembers, let numbering { cellNoteHeights.begin(numbering.container) }
        for cell in cells {
            guard !state.stopped, continues((body, state.landed)) else { break }
            let key = CellNoteHeights.Key(cell: cell.index, firstNumber: state.preview)
            if remembers, let known = cellNoteHeights.entries[key] {
                body += known.body
                state.landed += known.landed
                (state.preview, state.stopped) = (known.nextNumber, known.stopped)
                continue
            }
            let landed = state.landed
            let height = cellFootnoteBody(
                of: cell, state: &state, isCaptioned: isCaptioned, environment: environment,
                childParagraphs: childParagraphs, numbering: numbering
            )
            body += height
            if remembers {
                cellNoteHeights.entries[key] = .init(
                    body: height, landed: state.landed - landed, nextNumber: state.preview, stopped: state.stopped
                )
            }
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
