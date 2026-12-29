import CoreGraphics

/// 조각으로 나누는 표의 남은 행들 — 조각을 낼 때마다 앞에서부터 줄어든다.
///
/// 병합 칸의 글이 덮는 행들보다 높으면 덮는 마지막 행을 늘리고 그 앞 행들을 같은 만큼 올린다. 그런 칸은 조각마다 또
/// 늘어날 수 있어, 그때마다 사이의 행들을 옮겨 만들면 긴 표가 쪽 수 × 행 수만큼 든다 (PR 리뷰). 그래서 원래 행
/// 배열을 함께 쓰고 바뀐 첫 행과 늘어난 높이만 적어, 행은 꺼낼 때 옮긴다.
struct HwpTableRows: RandomAccessCollection, Sendable {
    private let base: [HwpTableRowFrame]
    private var range: Range<Int>
    /// 원래 행 대신 놓는 행 — 앞 조각에서 갈렸거나 병합 칸의 나머지를 얹은 첫 행
    private var head: (index: Int, row: HwpTableRowFrame, carriedCount: Int)?
    private var growth = HwpTableRowGrowth([:])
    /// 여러 번 갈라 보려고 미리 갖춘 행들 (`preparingCuts(within:)`) — `first`행부터 원래 행 대신 쓴다.
    private var prepared: (first: Int, rows: [HwpTableRowFrame]) = (0, [])
    /// 지난번에 첫 행이 시작하지 못하게 막은 칸 — 다시 물을 때 그 칸부터 본다 (`HwpTableSplitter.notingBlockingCell`).
    private var blocking: (row: Int, cell: Int)?

    /// 행마다 그 행과 이어진 마지막 행 (`unitEnd(at:)`) — 이어진 행이 없으면 빈 배열이다.
    private let unitEnds: [Int]

    /// `joinsCovered`면 병합 칸들이 다 덮은 행을 앞 행과 잇는다 — 행 경계에서만 가르는 '셀 단위로 나눔' 표다.
    init(_ rows: [HwpTableRowFrame], joinsCovered: Bool = false) {
        base = rows
        range = rows.indices
        unitEnds = joinsCovered ? Self.unitEnds(of: rows) : []
    }

    private static func unitEnds(of rows: [HwpTableRowFrame]) -> [Int] {
        guard rows.dropFirst().contains(where: \.cells.isEmpty) else { return [] }
        // 칸이 끝나는 행 바로 뒤의 행들
        let borders = Set(rows.lazy.flatMap(\.cells).map { $0.row + $0.rowSpan })
        var bottom = -CGFloat.greatestFiniteMagnitude
        let isCovered = rows.enumerated().map { index, row in
            defer { bottom = Swift.max(bottom, row.extent) }
            return row.cells.isEmpty && !borders.contains(index)
                && bottom > row.rowFrame.minY + HwpTableSplitter.edgeTolerance
        }
        var ends = Array(rows.indices)
        for row in rows.indices.dropLast().reversed() where isCovered[row + 1] {
            ends[row] = ends[row + 1]
        }
        return ends
    }

    /// `position`행과 한 행처럼 이어진 마지막 행 — 시작하는 칸 없이 병합 칸들이 다 덮은 행은 앞 행과 갈리지 않는다. 그 사이의
    /// 경계는 어느 칸의 것도 아니고, 앞 행의 높이는 내용과 상관없이 1pt가 되기도 한다 (PR 리뷰).
    func unitEnd(at position: Int) -> Int {
        unitEnds.isEmpty ? position : Swift.min(unitEnds[position], endIndex - 1)
    }

    /// 첫 행부터 `height` 안에서 끝나는 행들의 바닥 — 이어진 행들(`unitEnd(at:)`)은 마지막 행의 바닥만이다. 첫 행의 상단부터
    /// 재며 오름차순이다.
    func rowBottoms(within height: CGFloat) -> [CGFloat] {
        guard let first = indices.first else { return [] }
        let top = rowFrame(at: first).minY
        var bottoms: [CGFloat] = []
        var row = first
        while row < endIndex {
            let end = unitEnd(at: row)
            let bottom = rowFrame(at: end).maxY - top
            guard HwpTableSplitter.fits(bottom, in: height) else { break }
            bottoms.append(bottom)
            row = end + 1
        }
        return bottoms
    }

    var startIndex: Int {
        range.lowerBound
    }

    var endIndex: Int {
        range.upperBound
    }

    subscript(bounds: Range<Int>) -> HwpTableRows {
        var copy = self
        copy.range = bounds
        return copy
    }

    subscript(position: Int) -> HwpTableRowFrame {
        if let head, head.index == position {
            return head.row
        }
        let row = preparedRow(at: position) ?? base[position]
        let raised = growth.lift(from: position)
        guard raised != 0 else { return row }
        return HwpTableRowFrame(
            rowFrame: rowFrame(at: position),
            cells: row.cells.map { cell in
                let last = lastRow(endingAt: cell.cellFrame.maxY, from: position) { base[$0].rowFrame }
                return cell.shifted(by: -raised)
                    .stretched(toBottom: cell.cellFrame.maxY - growth.lift(from: last + 1))
            }
        )
    }

    private func preparedRow(at position: Int) -> HwpTableRowFrame? {
        let index = position - prepared.first
        return prepared.rows.indices.contains(index) ? prepared.rows[index] : nil
    }

    /// 첫 행의 상단부터 `height` 안에서 시작하는 행들의 칸을 갈라 볼 준비를 마친 것 (`HwpTableCellFrame.preparedForCuts`).
    /// 이어진 각주가 물러나기를 기다리는 표는 쪽마다 같은 행을 다시 갈라 본다 — 그때마다 칸의 내용을 모두 훑으면 쪽 수 ×
    /// 칸 내용이 든다 (PR 리뷰).
    func preparingCuts(within height: CGFloat) -> HwpTableRows {
        guard let first = indices.first else { return self }
        let bottom = rowFrame(at: first).minY + height
        let reached = indices.prefix { rowFrame(at: $0).minY < bottom }
        func prepared(_ row: HwpTableRowFrame, above limit: CGFloat) -> HwpTableRowFrame {
            HwpTableRowFrame(
                rowFrame: row.rowFrame, cells: row.cells.map { $0.preparedForCuts(above: limit) }
            )
        }
        var copy = self
        copy.prepared = (first, reached.map {
            // 원래 행은 늘어난 높이만큼 올리기 전의 자리에 있다.
            prepared(preparedRow(at: $0) ?? base[$0], above: bottom + growth.lift(from: $0))
        })
        if let head, head.index == first {
            copy.head = (head.index, prepared(head.row, above: bottom), head.carriedCount)
        }
        return copy
    }

    /// 첫 행을 막은 칸의 순번
    var blockingCell: Int? {
        get { blocking.flatMap { $0.row == startIndex ? $0.cell : nil } }
        set { blocking = newValue.map { (startIndex, $0) } }
    }

    /// `position`행의 자리 — 칸을 옮기지 않고 상자만 셈한다.
    func rowFrame(at position: Int) -> CGRect {
        if let head, head.index == position {
            return head.row.rowFrame
        }
        let frame = base[position].rowFrame
        let raised = growth.lift(from: position)
        guard raised != 0 else { return frame }
        return CGRect(
            x: frame.minX, y: frame.minY - raised, width: frame.width,
            height: frame.height + raised - growth.lift(from: position + 1)
        )
    }

    /// `position`행이 차지하는 바닥 (`HwpTableRowFrame.extent`) — 칸을 옮기지 않고 셈한다. 뒤 행이 늘어난 만큼 올라가도
    /// 가장 아래에서 끝나는 칸은 그대로다.
    func extent(at position: Int) -> CGFloat {
        if let head, head.index == position {
            return head.row.extent
        }
        let extent = base[position].extent
        guard growth.lift(from: position) != 0 else { return extent }
        let last = lastRow(endingAt: extent, from: position) { base[$0].rowFrame }
        return extent - growth.lift(from: last + 1)
    }

    /// `maxY`에서 끝나는 칸이 덮는 마지막 행 (이분 탐색). 병합 칸은 조각마다 다시 물으므로, 남은 행을 앞에서부터
    /// 훑으면 칸 수 × 남은 행 수가 조각마다 든다 (PR 리뷰). 앞의 몇 행만 떼어 낸 목록이라도 원래 표에서 찾는다 —
    /// 칸은 그 목록 밖에서 끝날 수 있고, 떼어 낸 끝에서 멈추면 그 뒤 행이 늘어난 몫을 놓친다 (PR 리뷰).
    func lastRow(endingAt maxY: CGFloat) -> Int {
        lastRow(endingAt: maxY, from: startIndex, frame: rowFrame(at:))
    }

    private func lastRow(
        endingAt maxY: CGFloat, from first: Int, frame: (Int) -> CGRect
    ) -> Int {
        var lower = first
        var upper = base.count - 1
        while lower < upper {
            let middle = (lower + upper) / 2
            if frame(middle).maxY >= maxY - HwpTableSplitter.edgeTolerance {
                upper = middle
            } else {
                lower = middle + 1
            }
        }
        return lower
    }

    /// 첫 행을 `row`로 바꾸고 `grown`의 행들을 늘린 것. `row`에는 늘어난 몫이 이미 들어 있다. `carriedCount`는 `row`의
    /// 칸 가운데 앞 조각에도 실린 것의 몫이다 (`HwpTableContinuationBudget.continuedCount`).
    func replacingFirst(
        with row: HwpTableRowFrame, carriedCount: Int, growing grown: HwpTableRowGrowth = .init([:])
    ) -> HwpTableRows {
        var copy = self
        copy.head = (startIndex, row, carriedCount)
        copy.growth = growth.adding(grown, after: startIndex)
        copy.blocking = nil
        return copy
    }

    /// 첫 행의 칸 가운데 앞 조각에도 그린 것의 몫 — 쪽이 행 사이에서 끝났으면 걸친 병합 칸만이다. 그 행의 새 칸은
    /// 처음 그린다 (PR 리뷰).
    var continuedCellCount: Int {
        head.map { $0.index == startIndex ? $0.carriedCount : 0 } ?? 0
    }

    /// 첫 행부터 바뀐 마지막 행까지
    var changed: HwpTableRows {
        prefix(Swift.max(head == nil ? 0 : 1, (growth.lastRow ?? startIndex - 1) + 1 - startIndex))
    }
}

/// 늘어난 행들 — 행마다 늘어난 높이를 뒤에서부터 더해 둔다. 병합 칸이 저마다 다른 행을 늘릴 수 있어, 칸마다 늘어난 행을
/// 모두 더하면 조각 하나가 칸 수의 제곱이 된다 (PR 리뷰).
struct HwpTableRowGrowth: Sendable {
    /// 늘어난 행과, 그 행부터 뒤로 늘어난 높이의 합 — 행 순서
    private let rows: [(row: Int, total: CGFloat)]

    /// 행 → 늘어난 높이
    init(_ heights: [Int: CGFloat]) {
        var total: CGFloat = 0
        rows = heights.sorted { $0.key > $1.key }.map {
            total += $0.value
            return ($0.key, total)
        }.reversed()
    }

    var lastRow: Int? {
        rows.last?.row
    }

    /// `position`부터 뒤의 행들이 늘어난 높이 — `position`행의 위 끝이 올라간 거리다.
    func lift(from position: Int) -> CGFloat {
        guard let last = rows.last, position <= last.row else { return 0 }
        var lower = 0
        var upper = rows.count - 1
        while lower < upper {
            let middle = (lower + upper) / 2
            if rows[middle].row >= position {
                upper = middle
            } else {
                lower = middle + 1
            }
        }
        return rows[lower].total
    }

    /// `other`까지 늘린 것에서 `row` 뒤의 행들만 남긴 것
    func adding(_ other: HwpTableRowGrowth, after row: Int) -> HwpTableRowGrowth {
        guard !rows.isEmpty || !other.rows.isEmpty else { return self }
        let heights = heights.merging(other.heights, uniquingKeysWith: +)
        return HwpTableRowGrowth(heights.filter { $0.key > row })
    }

    private var heights: [Int: CGFloat] {
        Dictionary(uniqueKeysWithValues: rows.enumerated().map { index, entry in
            (entry.row, entry.total - (index + 1 < rows.count ? rows[index + 1].total : 0))
        })
    }
}
