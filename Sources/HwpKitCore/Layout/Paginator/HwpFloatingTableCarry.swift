import CoreGraphics
import CoreHwp
import Foundation

/// 쪽 끝을 넘는 글 앞으로·글 뒤로 표 — 이 쪽부터 나눠 놓고 남은 조각을 다음 단·쪽에 잇는다.
///
/// 한글 12.30 실측(2026-12-25)의 규칙:
///
/// - 나눔이 있는 표(표 76 bits 0-1)는 앵커 자리에서 시작해 본문 하단(그 쪽 각주 영역 상단)에서 아래
///   바깥 여백을 뺀 자리까지 채우고, 나머지는 다음 단·쪽 본문 상단 + 위 바깥 여백에서 잇는다. 가로 자리는
///   단·문단 기준이면 그 단에서 다시 정렬하고 종이·쪽 기준이면 그대로다. 세로 오프셋은 첫 조각에만 든다. 제목
///   줄 반복도 조각마다 든다.
/// - 나눔이 없고 쪽 영역 안으로 제한된 표는 통째로 다음 단·쪽 본문 상단으로 간다 (빈 쪽보다 커도 같다 —
///   거기서 넘친다).
/// - 본문 흐름은 어느 쪽이든 표를 못 본 듯 앵커 줄에서 이어진다. 글이 먼저 끝나거나 쪽 나누기·새
///   구역이 오면 남은 조각을 다 낸 뒤에 간다.
///
/// 어느 쪽·어느 단에 언제 놓을지는 `HwpPaginator`가 정하고, 여기는 남은 행과 조각 하나의 블록만 만든다.
struct HwpFloatingTableCarry {
    let table: CoreHwp.HwpTable
    /// 첫 조각이 놓인(또는 놓일 자리가 없던) 쪽의 0-기반 인덱스 — 남은 조각은 이 뒤 쪽부터다.
    let startPageIndex: Int
    private let original: HwpTableFrame
    private let margins: HwpObjectAnchorGeometry.OuterMargins
    private let repeatedRows: [HwpTableRowFrame]
    private let repeatedCellCount: Int
    /// 조각마다 얹는 `repeatedRows`의 사본 — 처음 되풀이할 때 만든다.
    private var repeatedHeader: HwpTableSplitter.RepeatedHeader?
    /// 되풀이한 제목과 첫 본문 행 사이의 셀 간격
    private let headerGap: CGFloat
    /// 되풀이한 제목이 차지하는 높이 (`headerGap`까지)
    private let repeatedHeight: CGFloat
    /// 세로 기준이 쪽인 표인가 — 조각마다 다음 **쪽**으로 가고 가로 자리는 첫 조각 그대로다. 세로 기준이
    /// 문단이면 남은 단부터 잇는다.
    let isPageAnchored: Bool
    /// 첫 조각의 가로 자리 — 종이·쪽 기준인 표는 조각마다 이 자리다: 다음 단의 조각도 앞 조각에 겹쳐 그려지는데,
    /// 한글이 그렇게 그린다. 단·문단 기준이면 옮겨 간 단의 폭에서 정렬을 다시 잰다 (`fragmentX`).
    private let originX: CGFloat
    /// 앵커 문단의 왼쪽·오른쪽 여백 — 문단 기준의 폭에서 뺀다.
    private let paragraphMargins: (left: CGFloat, right: CGFloat)
    private var rows: HwpTableRows
    /// `rows`를 여러 번 갈라 볼 준비를 마친 높이 (`prepareToWait`)
    private var preparedHeight: CGFloat = 0
    /// 다음 쪽의 높이마다, 남은 행이 거기서는 시작하는가 (`starts(in:)`)
    private var startsByRoom: [CGFloat: Bool] = [:]
    /// 이 자리에서 채워 보다 시작하지 못한 가장 큰 높이 (`nextFill`)
    private var blockedRoom: CGFloat = 0
    /// 아직 놓지 않은 반복 제목 행 — 그 행들은 자르지 않고 묶어 옮기며, 반복은 다 놓은 뒤부터다. 묶음이 쪽보다
    /// 커도 앵커 단에서는 가르지 않는다: 한글은 그 단을 비우고 다음 단에서 시작한다 (12.30 실측 2026-12-26). 한글은
    /// 거기 통째로 두어 넘치게 하는데, 우리는 거기서 강제로 갈라 잇는다.
    private var unplacedHeaderRows: Int
    /// 더 낼 수 있는 조각 수 — 표 하나의 조각 상한(`maximumTableSegments`)에서 센다.
    private var remainingFragments: Int
    /// 지금 놓는 자리의 `Slot.laterRoom`
    private var laterRoom: CGFloat?
    /// 뒤 단에 들어가는 묶음도 넘기지 않고 가르는가 (`fragments(in:onFinalPage:budget:)`)
    private var cutsGroups = false
    /// 지금 놓는 조각을 내기 전에 남은 문서의 몫
    private var budget = HwpTableContinuationBudget()
    /// 지금까지 낸 조각들이 그린 앞쪽 행 수 (가른 행도 그린 행이다)
    private var drawnRowCount = 0
    /// 조각을 하나라도 냈는가 — 그 뒤는 문서의 몫(`HwpTableContinuationBudget`)을 쓰는 이어지는 조각이다.
    private(set) var hasStarted = false

    init(
        table: CoreHwp.HwpTable,
        frame: HwpTableFrame,
        originX: CGFloat,
        paragraphMargins: (left: CGFloat, right: CGFloat) = (0, 0),
        startPageIndex: Int,
        fragmentLimit: Int
    ) {
        self.table = table
        remainingFragments = fragmentLimit
        self.startPageIndex = startPageIndex
        self.originX = originX
        self.paragraphMargins = paragraphMargins
        original = frame
        rows = HwpTableRows(
            frame.rows, joinsCovered: table.tableProperty.pageBreakMode == .byCell
        )
        margins = Self.margins(of: table)
        isPageAnchored = table.commonCtrlProperty.propertyInfo.verticalRelativeTo == .page
        repeatedRows = Array(
            frame.rows.prefix(HwpTableSplitter.repeatingHeaderRowCount(of: table))
        )
        repeatedCellCount = HwpTableContinuationBudget.cellCount(of: repeatedRows)
        headerGap = Self.cellSpacing(of: table)
        repeatedHeight = HwpTableSplitter.repeatedHeaderHeight(repeatedRows) + headerGap
        unplacedHeaderRows = repeatedRows.count
    }

    /// 문서의 어느 표인가 — 탐색 목록이 잘린 표를 찾을 때 쓴다.
    var occurrence: HwpTableOccurrence? {
        original.occurrence
    }

    /// 조각의 위·아래에 두는 자리 — 바깥 여백과, 셀 간격이 있는 표면 첫 행 앞과 끝 행 뒤의 간격이다. 한글은 그
    /// 간격을 조각마다 두고 쪽에 들어가는지도 그 높이로 본다 (12.30 실측). 되풀이한 제목 아래의 간격도 그렇다.
    static func margins(of table: CoreHwp.HwpTable) -> HwpObjectAnchorGeometry.OuterMargins {
        var margins = HwpObjectAnchorGeometry.OuterMargins(table.commonCtrlProperty)
        let spacing = cellSpacing(of: table)
        margins.top += spacing
        margins.bottom += spacing
        return margins
    }

    private static func cellSpacing(of table: CoreHwp.HwpTable) -> CGFloat {
        max(0, HwpUnits.points(fromHwpUnit16: table.tableProperty.cellSpacing))
    }

    /// 남은 행이 없거나 조각 상한에 걸렸다.
    var isFinished: Bool {
        rows.isEmpty || remainingFragments <= 0
    }

    /// 다 내지 못했으면 지금까지 그린 앞쪽 행 수 — 끝난(`isFinished`) 뒤에 물으면 그 뒤 행은 문서에 없다.
    var rowLimit: Int? {
        rows.isEmpty ? nil : drawnRowCount
    }

    /// 문서의 몫이 다해 더 이어지지 못하는 표면 거기서 그만둔다.
    mutating func abandonIfStopped(by budget: HwpTableContinuationBudget) {
        if isStopped(by: budget) {
            remainingFragments = 0
        }
    }

    /// 첫 조각은 언제나 내고, 이어지는 조각은 문서의 몫이 있어야 낸다.
    private func isStopped(by budget: HwpTableContinuationBudget) -> Bool {
        hasStarted && !budget.continuesFloating(rows)
    }

    /// 조각 하나를 놓을 자리.
    struct Slot {
        /// 바깥 여백까지의 높이
        let room: CGFloat
        /// 자를 자리가 없는 행도 잘라서 놓는 빈 단인가 (진행 보장)
        var isFresh = true
        /// 다음 쪽 단의 높이 — 있으면 거기에 통째로 들어갈 행은 빈 단에서도 자르지 않고 넘긴다.
        var nextPageHeight: CGFloat?
        /// 이 쪽의 각주에 겹쳐 쓰면 남는 높이 — 각주 때문에만 못 시작하는 묶음은 자르지 않고 각주 위에 겹쳐
        /// 놓는다. 겹쳐 놓는 조각에는 뒤 행도 각주가 없을 때처럼 담는다: 한글은 이월한 조각을 언제나 그렇게 놓는다 (12.30 실측).
        var roomOverNotes: CGFloat?
        /// 문서의 마지막 쪽에서 이 표가 뒤에 쓸 단들의 가장 큰 높이 — 이을 단이 없으면 0이다. 마지막 쪽이 아니면 nil이다.
        var laterRoom: CGFloat?
    }

    /// 이 표가 뒤에 쓸 자리들(`slots`)의 가장 큰 높이 (`Slot.laterRoom`) — 앞 내용이 있는 단에서는 바깥 여백을 버리지 않고, 빈
    /// 단에서는 각주에 겹칠 수도 있다.
    func largestRoom(in slots: some Sequence<Slot>) -> CGFloat {
        slots.reduce(0) {
            max($0, $1.isFresh ? $1.roomOverNotes ?? $1.room : $1.room - margins.vertical)
        }
    }

    /// 조각 하나를 놓을 단과 그 안의 상단
    struct Place {
        let top: CGFloat
        let column: CGRect
        var slot: Slot
    }

    /// 한 쪽에 남은 자리들에 차례로 놓을 조각들. 문서의 마지막 쪽이면 뒤 단에 들어가는 묶음을 통째로 넘기는 것과 행 경계에서
    /// 가르는 것을 모두 놓아 보고, 갈라야 더 멀리 갈 때만 가른다 (PR 리뷰) — 거기서 넘긴 행은 그려지지 않는다.
    mutating func fragments(
        in places: [Place], onFinalPage: Bool, budget: inout HwpTableContinuationBudget
    ) -> [AnyHwpBlock] {
        guard onFinalPage else { return place(in: places, budget: &budget) }
        var places = places
        for index in places.indices {
            places[index].slot.laterRoom = largestRoom(in: places.dropFirst(index + 1).map(\.slot))
        }
        var (intact, intactBudget) = (self, budget)
        let blocks = intact.place(in: places, budget: &intactBudget)
        if places.count > 1, !intact.rows.isEmpty {
            var (cut, cutBudget) = (self, budget)
            cut.cutsGroups = true
            let blocks = cut.place(in: places, budget: &cutBudget)
            if cut.drawn > intact.drawn {
                (self, budget) = (cut, cutBudget)
                return blocks
            }
        }
        (self, budget) = (intact, intactBudget)
        return blocks
    }

    private mutating func place(
        in places: [Place], budget: inout HwpTableContinuationBudget
    ) -> [AnyHwpBlock] {
        places.compactMap {
            nextFragment(top: $0.top, in: $0.column, slot: $0.slot, budget: &budget)
        }
    }

    /// 지금까지 그린 앞쪽 행 수와, 덜 그린 높이(pt)의 음수
    private var drawn: (rows: Int, left: Int) {
        guard let first = rows.first, let last = rows.last else { return (drawnRowCount, 0) }
        return (
            drawnRowCount, -Int((last.rowFrame.maxY - first.rowFrame.minY).rounded(.up))
        )
    }

    /// 표 조각을 강제로라도 놓을 만큼 빈 단인가 — 각주가 절반 넘게 차지한 단에서는 안 들어가는 행을 자르지
    /// 않고 각주가 빠진 뒤 쪽을 기다린다.
    static func isFresh(room: CGFloat, columnHeight: CGFloat, half: CGFloat) -> Bool {
        room >= min(columnHeight, half) - 0.5
    }

    /// `top`(위 바깥 여백 앞)부터 `slot`에 놓을 다음 조각. 이 자리에 하나도 못 놓거나 조각 상한에 걸렸으면
    /// nil이다. 첫 조각은 언제나 내고, 이어지는 조각은 낼 때마다 문서의 몫(`budget`)에서 뗀다.
    mutating func nextFragment(
        top: CGFloat, in column: CGRect, slot: Slot, budget: inout HwpTableContinuationBudget
    ) -> AnyHwpBlock? {
        let before = rows
        guard !isFinished, !isStopped(by: budget) else { return nil }
        blockedRoom = 0
        laterRoom = slot.laterRoom
        self.budget = budget
        guard let taken = takeFill(slot, repeatsHeader: repeatedCellCount <= budget.headerCells)
        else {
            prepareToWait(for: slot, in: column)
            return nil
        }
        preparedHeight = 0
        startsByRoom = [:]
        guard let segment = HwpTableSplitter.segmentFrame(
            rows: taken.fill.segment, original: original, header: taken.header,
            headerGap: headerGap, keepsBorderPatterns: !hasStarted || budget.keepsBorderPatterns(
                header: taken.header, segment: taken.fill.segment, of: before
            )
        )
        else { return nil }
        if hasStarted {
            budget.chargeFloating(before, headerCells: taken.header == nil ? 0 : repeatedCellCount)
        }
        remainingFragments -= 1
        hasStarted = true
        if let lastRow = HwpTableSplitter.lastRow(of: taken.fill) {
            drawnRowCount = max(drawnRowCount, lastRow + 1)
        }
        let property = table.commonCtrlProperty
        return AnyHwpBlock(
            frame: CGRect(
                origin: CGPoint(x: fragmentX(in: column), y: top + taken.topMargin),
                size: segment.outerFrame.size
            ),
            kind: .table,
            payload: .table(segment),
            source: HwpBlockSource(controlInstanceId: property.instanceId),
            paintPlane: property.propertyInfo.textWrap == .behindText ? .behind : .front,
            zOrder: property.zOrder
        )
    }

    /// 이 자리에 못 놓은 표는 각주가 물러날 때까지 쪽마다 같은 행을 다시 갈라 본다 — 갈라 볼 준비를 한 번만 한다
    /// (`HwpTableRows.preparingCuts(within:)`). 이 자리가 좁아도 뒤 쪽의 자리는 넓을 수 있어 단 높이까지 갖춘다 (PR 리뷰).
    /// 막은 칸은 자리가 아니라 채워 본 높이에서 찾는다 — 바깥 여백 때문에만 안 들어가는 칸은 자리의 높이로는 막지 않아, 쪽마다
    /// 모든 칸을 다시 가른다 (PR 리뷰).
    private mutating func prepareToWait(for slot: Slot, in column: CGRect) {
        let height = max(
            column.height, slot.room, slot.nextPageHeight ?? 0, slot.roomOverNotes ?? 0
        )
        if height > preparedHeight {
            rows = rows.preparingCuts(within: height)
            preparedHeight = height
        }
        guard table.tableProperty.pageBreakMode == .split, blockedRoom > 0 else { return }
        rows = HwpTableSplitter.notingBlockingCell(
            in: rows, remaining: blockedRoom, headerRowCount: unplacedHeaderRows
        )
    }

    /// 다음 쪽의 `room` 높이에서는 남은 행을 자르지 않고 시작하는가. 기다리는 쪽마다 같은 높이를 묻고, 시작하는 자리면 그
    /// 조각을 다 만들어 보므로 한 번만 채워 본다 (PR 리뷰).
    private mutating func starts(in room: CGFloat) -> Bool {
        if let starts = startsByRoom[room] {
            return starts
        }
        let starts = nextFill(room: room, forced: false) != nil
        startsByRoom[room] = starts
        return starts
    }

    /// `column`에 놓는 조각의 가로 자리. 한글은 폭이 다른 단으로 가면 왼쪽·가운데·오른쪽 정렬을 그 단에서 다시
    /// 잰다 (12.30 실측 2026-12-26).
    private func fragmentX(in column: CGRect) -> CGFloat {
        let property = table.commonCtrlProperty
        guard !isPageAnchored, let reference = HwpObjectAnchorGeometry.columnReference(
            property.propertyInfo.horizontalRelativeTo, in: column,
            paragraphMargins: paragraphMargins
        ) else { return originX }
        return HwpObjectAnchorGeometry.tableOriginX(
            property, width: original.outerFrame.width, reference: reference
        )
    }

    /// 조각 하나에 담을 것 — 행들과, 그 위에 제목을 되풀이하는가.
    private struct Piece {
        let fill: HwpTableSplitter.SegmentFill
        let repeatsHeader: Bool
    }

    /// `slot`에 놓을 다음 조각의 행들과 그 위에 되풀이할 제목(없으면 nil)을 꺼낸다.
    private mutating func takeFill(_ slot: Slot, repeatsHeader: Bool) -> (
        fill: HwpTableSplitter.SegmentFill, header: HwpTableSplitter.RepeatedHeader?,
        topMargin: CGFloat
    )? {
        guard !rows.isEmpty, let (piece, keepsMargins) = placement(
            in: slot,
            repeatsHeader: repeatsHeader && unplacedHeaderRows == 0 && !repeatedRows.isEmpty
        ) else { return nil }
        if piece.repeatsHeader {
            repeatedHeader = repeatedHeader ?? .init(repeatedRows)
        }
        piece.fill.advance(&rows)
        unplacedHeaderRows = max(0, unplacedHeaderRows - piece.fill.consumed)
        return (
            piece.fill, piece.repeatsHeader ? repeatedHeader : nil, keepsMargins ? margins.top : 0
        )
    }

    /// `slot`에 놓을 조각과, 바깥 여백을 지키는가. 여백 안에 안 들어가는 묶음은 여백을 버려 보고, 그래도 안 들어가면
    /// 이 쪽의 각주에 겹쳐 보고, 마지막에 가른다.
    private mutating func placement(
        in slot: Slot, repeatsHeader: Bool
    ) -> (piece: Piece, keepsMargins: Bool)? {
        let margin = margins.vertical
        let isExhausted = slot.isFresh && exhaustsMargins(in: slot.room)
        if !isExhausted,
           let piece = piece(in: slot.room - margin, repeatsHeader: repeatsHeader)
        {
            return (piece, true)
        }
        guard slot.isFresh else {
            return lastPiece(in: slot, repeatsHeader: repeatsHeader).map { ($0, true) }
        }
        // 여백만 버리면 놓이는 묶음은 자르지 않는다 — 다음 쪽에서 그래도 같으면 이 단에 놓는다 (PR 리뷰, 한글 12.30
        // 실측 2026-12-26). 이 단의 여백이 다한 것도 다음 쪽을 먼저 본다 (PR 리뷰).
        let dropsMargins = table.tableProperty.pageBreakMode != .none || isExhausted
        if dropsMargins,
           slot.nextPageHeight.map({ exhaustsMargins(in: $0) || !starts(in: $0 - margin) }) ?? true,
           let piece = piece(in: slot.room, repeatsHeader: repeatsHeader)
        {
            return (piece, false)
        }
        guard slot.nextPageHeight.map({
            let next = $0 - (dropsMargins ? 0 : margin)
            return !starts(in: next) && !keepsLeast(from: slot.room, in: next)
        }) ?? true else { return nil }
        let overNotes = slot.roomOverNotes ?? slot.room
        if !exhaustsMargins(in: overNotes),
           let piece = piece(in: overNotes - margin, repeatsHeader: repeatsHeader)
        {
            return (piece, true)
        }
        if dropsMargins, let piece = piece(in: overNotes, repeatsHeader: repeatsHeader) {
            return (piece, false)
        }
        let room = isExhausted ? slot.room : slot.room - margin
        if keepsLeast(from: room, in: overNotes) {
            let fits = HwpTableSplitter.fits(leastHeight(in: overNotes), in: overNotes - margin)
            return leastPiece(
                in: fits ? overNotes - margin : overNotes, repeatsHeader: repeatsHeader
            ).map { ($0, fits) }
        }
        return forcedPiece(in: room, repeatsHeader: repeatsHeader).map { ($0, !isExhausted) }
    }

    /// 바깥 여백이 `room` 높이의 단을 거의 다 차지하는가 — 그러면 여백을 버린다: 자투리마다 자른 조각만 내면 쪽이
    /// 폭주한다. 그 자투리에 통째로 들어가는 행이 있으면 한글처럼 여백을 지킨다 (12.30 실측).
    private mutating func exhaustsMargins(in room: CGFloat) -> Bool {
        let inside = room - margins.vertical
        return inside < HwpTableSplitter.droppedRowRemainder
            && nextFill(room: inside, forced: false).map(\.consumed) ?? 0 == 0
    }

    /// `room` 높이에 놓을 조각. 한글은 이어지는 조각마다 언제나 제목을 되풀이한다 — 각주에 겹치거나 단을 넘쳐도 그렇다
    /// (12.30 실측 2026-12-26). 우리는 제목과 함께 들어가면 되풀이하고, 제목 때문에 안 들어가면 그 조각만 뺀다.
    private mutating func piece(in room: CGFloat, repeatsHeader: Bool) -> Piece? {
        if repeatsHeader, let fill = nextFill(room: room - repeatedHeight, forced: false),
           Self.advances(fill, room: room - repeatedHeight)
        {
            return Piece(fill: fill, repeatsHeader: true)
        }
        return nextFill(room: room, forced: false).map { Piece(fill: $0, repeatsHeader: false) }
    }

    /// 어디에도 안 들어가는 묶음을 `room`에서 가른 조각 (진행 보장). 제목을 빼면 가르지 않고 놓이는 것(`leastHeight`)은 제목
    /// 때문에 자르지 않고, 제목 아래에 첫 줄도 안 들어가 글이 조각 밖(각주 위)에 그려질 자리면 그 조각에는 되풀이하지 않는다.
    private mutating func forcedPiece(in room: CGFloat, repeatsHeader: Bool) -> Piece? {
        let height = leastHeight(in: room)
        let body = room - repeatedHeight
        let cutsForHeader = table.tableProperty.pageBreakMode == .byCell
            && HwpTableSplitter.fits(height, in: room) && !HwpTableSplitter.fits(height, in: body)
        func bare() -> Piece? {
            nextFill(room: room, forced: true).map { Piece(fill: $0, repeatsHeader: false) }
        }
        guard repeatsHeader, body > 0, !cutsForHeader,
              let fill = nextFill(room: body, forced: true), Self.advances(fill, room: body)
        else { return bare() }
        let fit = Self.textFit(fill)
        if fit < .whole, let bare = bare(), Self.textFit(bare.fill) > fit {
            return bare
        }
        return Piece(fill: fill, repeatsHeader: true)
    }

    /// 문서의 마지막 쪽에서 뒤 단에도 못 놓는 묶음은 넘기면 그려지지 않으므로, 여기 들어가는 행까지 갈라 놓는다 — 자리 차지
    /// 표가 마지막 쪽에서 하는 것(`HwpPaginator.finalPagePiece`·`finalPageFill`)과 같다. 빈 단은 `placement`가 여백을 버리는
    /// 것부터 본다.
    private mutating func lastPiece(in slot: Slot, repeatsHeader: Bool) -> Piece? {
        guard let laterRoom = slot.laterRoom else { return nil }
        let room = slot.room - margins.vertical
        switch table.tableProperty.pageBreakMode {
        case .none:
            return nil
        case .split:
            guard cutsGroups || fill(room: laterRoom, forced: false) == nil else { return nil }
            return HwpTableSplitter.fillWithoutGroups(rows: rows, remaining: room)
                .map { Piece(fill: $0, repeatsHeader: false) }
        default:
            guard HwpTableSplitter.fits(HwpTableSplitter.minimumRowHeight(rows), in: room),
                  cutsGroups || HwpTableSplitter.mergedGroupHeight(
                      rows, headerRowCount: unplacedHeaderRows, limit: laterRoom
                  ) == nil
            else { return nil }
            return forcedPiece(in: room, repeatsHeader: repeatsHeader)
        }
    }

    /// 조각에 담은 글이 제 칸 안에 있는가 — 줄 간격까지 다 있거나(`whole`), 글자까지만 있거나(`text`), 칸 밖으로 나간다.
    private enum TextFit: Int, Comparable {
        case outside, text, whole

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    private static func textFit(_ fill: HwpTableSplitter.SegmentFill) -> TextFit {
        var fit = TextFit.whole
        for cell in fill.segment.lazy.flatMap(\.cells) {
            let bottom = cell.cellFrame.maxY + HwpTableSplitter.edgeTolerance
            for paragraph in cell.paragraphs where paragraph.rect.maxY > bottom {
                guard paragraph.lastLineBottom <= bottom else { return .outside }
                fit = .text
            }
        }
        return fit
    }

    /// '셀 단위로 나눔' 표가 `room` 높이의 단에서 갈리지 않게 담아야 하는 높이 — 자리 차지 표와 같다: 묶음, 그것이 안
    /// 들어가면 첫 행의 병합 칸과 제목 행, 그것도 안 들어가면 첫 행이다.
    private func leastHeight(in room: CGFloat) -> CGFloat {
        HwpTableSplitter.unsplittableHeight(rows, headerRowCount: unplacedHeaderRows, limit: room)
    }

    /// 빈 단에도 안 들어가는 묶음을 행 경계에서 가를 때, `room`에는 안 들어가는 첫 병합 칸이나 첫 행이 `taller`에는
    /// 들어가는가. '셀 단위로 나눔'은 행을 자르지 않으므로 그것은 묶음처럼 여백을 버리거나 각주에 겹쳐서라도 통째로 놓는다.
    private func keepsLeast(from room: CGFloat, in taller: CGFloat) -> Bool {
        let height = leastHeight(in: taller)
        return table.tableProperty.pageBreakMode == .byCell && !HwpTableSplitter.fits(height, in: room)
            && HwpTableSplitter.fits(height, in: taller)
    }

    /// `keepsLeast`인 것부터 `room` 높이에 놓은 조각 — 제목은 함께 들어갈 때만 되풀이한다. 각주에 겹쳐 놓을 때도 묶음처럼 뒤
    /// 행까지 담는다 (PR 리뷰, `Slot.roomOverNotes`).
    private mutating func leastPiece(in room: CGFloat, repeatsHeader: Bool) -> Piece? {
        let height = leastHeight(in: room)
        let repeats = repeatsHeader && HwpTableSplitter.fits(repeatedHeight + height, in: room)
        return nextFill(room: room - (repeats ? repeatedHeight : 0), forced: true)
            .map { Piece(fill: $0, repeatsHeader: repeats) }
    }

    /// 되풀이한 제목 뒤의 조각이 표를 줄이는가 — 행을 끝내거나, 줄이 나가거나, 빈 조각이라도 버리는 높이보다
    /// 크다. 한글은 한 줄이라도 들어가면 제목을 되풀이한다. 줄이 다 나간 행이 단마다 0.04pt씩만 줄면 쪽이
    /// 폭주하므로 (#13과 같은 방어) 그런 조각에는 되풀이하지 않는다.
    private static func advances(_ fill: HwpTableSplitter.SegmentFill, room: CGFloat) -> Bool {
        fill.consumed > 0 || room > HwpTableSplitter.droppedRowRemainder
            || fill.segment.contains { $0.cells.contains { !$0.paragraphs.isEmpty } }
    }

    /// `room` 높이에 담을 행들 — 표의 쪽 경계 나눔 방식대로. 못 담으면 그 높이를 적어 둔다.
    private mutating func nextFill(room: CGFloat, forced: Bool) -> HwpTableSplitter.SegmentFill? {
        let fill = fill(room: room, forced: forced)
        if fill == nil {
            blockedRoom = max(blockedRoom, room)
        }
        return fill
    }

    private func fill(room: CGFloat, forced: Bool) -> HwpTableSplitter.SegmentFill? {
        switch table.tableProperty.pageBreakMode {
        case .none:
            let height = (rows.last?.rowFrame.maxY ?? 0) - (rows.first?.rowFrame.minY ?? 0)
            return forced || HwpTableSplitter.fits(height, in: room)
                ? HwpTableSplitter.SegmentFill(segment: Array(rows), consumed: rows.count) : nil
        case .split:
            return HwpTableSplitter.fillToPageEnd(
                rows: rows, remaining: room, headerRowCount: unplacedHeaderRows
            ) ?? (forced ? HwpTableSplitter.forcedPageEndFill(rows: rows, remaining: room) : nil)
        default:
            // 남은 행은 다음 단에서 잇는다 — 이어진 병합 칸들의 가운데에서 끝내지 않는다. 더 낼 조각이 없으면 남긴 행은
            // 그려지지 않으므로 담을 수 있는 데까지 담는다.
            let isWhole = HwpTableSplitter.mergedGroupHeight(
                rows, headerRowCount: unplacedHeaderRows, limit: room
            ) != nil
            guard isWhole || forced else { return nil }
            let fill = HwpTableSplitter.fillWholeRows(
                rows: rows, remaining: room, headerRowCount: unplacedHeaderRows
            ) { [laterRoom, cutsGroups] group in
                cutsGroups
                    || laterRoom.map { HwpTableSplitter.mergedGroupHeight(group, limit: $0) == nil } ?? false
                    ? .cut : .moved
            }
            return stops(after: fill)
                ? HwpTableSplitter.fillLastRows(rows: rows, remaining: room) : fill
        }
    }

    /// `fill`을 내고 나면 남은 행을 더 못 내는가 — 이을 단이 없거나, 표의 조각 상한이나 문서의 몫이 다한다.
    private func stops(after fill: HwpTableSplitter.SegmentFill) -> Bool {
        guard !fill.finishes(rows) else { return false }
        guard laterRoom ?? .greatestFiniteMagnitude > 0, remainingFragments > 1 else { return true }
        var budget = budget
        if hasStarted {
            budget.chargeFloating(rows, headerCells: 0)
        }
        var rest = rows
        fill.advance(&rest)
        return !budget.continuesFloating(rest)
    }
}

extension HwpFloatingTableCarry {
    /// 줄에 자리를 잡지만 글리프는 없는 글자 — 탭·빈칸들과 그리지 않는 하이픈(24)·묶음 빈칸(30)·고정폭 빈칸(31)
    static let blankCharacters: Set<CoreHwp.WCHAR> = [9, 24, 30, 31, 0x20, 0xA0, 0x3000]

    /// 문단에 줄 위에 보이는 것이 없는가 — 공백·문단 끝·그리지 않는 글자(`HwpTextRunBuilder.controlText`의
    /// 묶음 빈칸 30·고정폭 빈칸 31·하이픈 24)와 폭 0 컨트롤 표식뿐이고 글자처럼 취급
    /// 개체도 없다. 번호·글머리표처럼 만들어 붙이는 글과 빈칸·탭에 그려지는 장식은 부르는 쪽이 본다. 책갈피·찾아보기 표시·새 번호만 든
    /// 문단을 한글이 빈 문단과 같게 놓는 것은 실측했다 (12.30, 2026-12-25).
    static func holdsNoText(_ paragraph: CoreHwp.HwpParagraph) -> Bool {
        let characters = paragraph.paraText?.charArray ?? []
        guard characters.allSatisfy({
            $0.type != .char || [10, 13].contains($0.value) || blankCharacters.contains($0.value)
        }) else { return false }
        return (paragraph.ctrlHeaderArray ?? []).allSatisfy { ctrl in
            switch ctrl {
            case let .table(table): !table.commonCtrlProperty.propertyInfo.treatAsChar
            case .section, .column, .header, .footer, .pageNumberPosition, .pageHide,
                 .bookmark, .indexmark, .newNumber: true
            default: false
            }
        }
    }
}
