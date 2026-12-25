import CoreGraphics

/// 조각으로 나누는 표의 남은 행들 — 조각을 낼 때마다 앞에서부터 줄어든다.
///
/// 병합 칸의 글이 덮는 행들보다 높으면 덮는 마지막 행을 늘리고 그 앞 행들을 같은 만큼 올린다. 그런 칸은 조각마다 또
/// 늘어날 수 있어, 그때마다 사이의 행들을 옮겨 만들면 긴 표가 쪽 수 × 행 수만큼 든다 (PR 리뷰). 그래서 원래 행
/// 배열을 함께 쓰고 바뀐 첫 행과 늘어난 높이만 적어, 행은 꺼낼 때 옮긴다.
struct HwpTableRows: RandomAccessCollection, Sendable {
    /// 늘어난 행 하나
    struct Growth: Sendable {
        let row: Int
        var height: CGFloat
    }

    private let base: [HwpTableRowFrame]
    private var range: Range<Int>
    /// 원래 행 대신 놓는 행 — 앞 조각에서 갈렸거나 병합 칸의 나머지를 얹은 첫 행
    private var head: (index: Int, row: HwpTableRowFrame, carriedCount: Int)?
    /// 늘어난 행들과, 그 행부터 뒤로 늘어난 높이의 합 — 행 순서.
    private var growth: [(row: Int, total: CGFloat)] = []

    init(_ rows: [HwpTableRowFrame]) {
        base = rows
        range = rows.indices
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
        let row = base[position]
        let raised = lift(from: position)
        guard raised != 0 else { return row }
        return HwpTableRowFrame(
            rowFrame: rowFrame(at: position),
            cells: row.cells.map { cell in
                let last = lastRow(endingAt: cell.cellFrame.maxY, from: position) { base[$0].rowFrame }
                return cell.shifted(by: -raised)
                    .stretched(toBottom: cell.cellFrame.maxY - lift(from: last + 1))
            }
        )
    }

    /// `position`행의 자리 — 칸을 옮기지 않고 상자만 셈한다.
    func rowFrame(at position: Int) -> CGRect {
        if let head, head.index == position {
            return head.row.rowFrame
        }
        let frame = base[position].rowFrame
        let raised = lift(from: position)
        guard raised != 0 else { return frame }
        return CGRect(
            x: frame.minX, y: frame.minY - raised, width: frame.width,
            height: frame.height + raised - lift(from: position + 1)
        )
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
    /// 칸 가운데 앞 조각에서 이어진 것의 수다.
    func replacingFirst(
        with row: HwpTableRowFrame, carriedCount: Int, growing grown: [Growth] = []
    ) -> HwpTableRows {
        var copy = self
        copy.head = (startIndex, row, carriedCount)
        guard !grown.isEmpty || !growth.isEmpty else { return copy }
        var heights = Dictionary(grown.map { ($0.row, $0.height) }, uniquingKeysWith: +)
        for (index, entry) in growth.enumerated() {
            let rest = index + 1 < growth.count ? growth[index + 1].total : 0
            heights[entry.row, default: 0] += entry.total - rest
        }
        var total: CGFloat = 0
        copy.growth = heights.filter { $0.key > startIndex }.sorted { $0.key > $1.key }.map {
            total += $0.value
            return ($0.key, total)
        }.reversed()
        return copy
    }

    /// `position`부터 뒤의 행들이 늘어난 높이 — `position`행의 위 끝이 올라간 거리다.
    private func lift(from position: Int) -> CGFloat {
        guard let last = growth.last, position <= last.row else { return 0 }
        var lower = 0
        var upper = growth.count - 1
        while lower < upper {
            let middle = (lower + upper) / 2
            if growth[middle].row >= position {
                upper = middle
            } else {
                lower = middle + 1
            }
        }
        return growth[lower].total
    }

    /// 첫 행의 칸 가운데 앞 조각에도 그린 것의 수 — 쪽이 행 사이에서 끝났으면 걸친 병합 칸만이다. 그 행의 새 칸은 처음
    /// 그린다 (PR 리뷰).
    var continuedCellCount: Int {
        head.map { $0.index == startIndex ? $0.carriedCount : 0 } ?? 0
    }

    /// 첫 행부터 바뀐 마지막 행까지
    var changed: HwpTableRows {
        prefix(Swift.max(head == nil ? 0 : 1, (growth.last?.row ?? startIndex - 1) + 1 - startIndex))
    }
}
