import CoreGraphics

/// 캡션이 있는 표에서 갈리지 않는 행들의 묶음.
///
/// 행의 높이와 이어진 합친 칸들을 표마다 한 번만 센다 — 조각마다 남은 행을 다시 재면 문단이 많은 행이나 합친 칸이
/// 어긋나게 이어진 표에서 조각의 수만큼 느려진다.
struct HwpTableRowGroups {
    /// 한 조각에 함께 실을 첫 행들.
    struct Group: Equatable {
        var count = 1
        /// 행 아래로 나간 줄까지의 높이.
        var height: CGFloat
        /// 행과 합친 칸의 아래 끝. 이 아래에서 시작하는 행은 묶음에 들지 않는다.
        var bottom: CGFloat
        /// 합친 칸들의 묶음인가. 아니면 묶이지 않는 행 하나이고, 그 행은 나눌 수 있다.
        var isMerged = false
        /// 묶이지 않은 행에서 시작하는 합친 칸까지의 높이.
        var overhang: CGFloat = 0

        /// 다른 행 아래에 실을 때의 높이. 묶이지 않은 합친 칸은 단의 맨 위에서만 조각 밖으로 나간다.
        var stackedHeight: CGFloat {
            max(height, overhang)
        }
    }

    /// 행 하나.
    private struct Row {
        let top: CGFloat
        /// 행과 거기서 시작하는 합친 칸의 아래 끝.
        let bottom: CGFloat
        /// 거기에 행 아래로 나간 줄까지.
        let drawnBottom: CGFloat
        /// 거기서 시작하는 합친 칸의 글과 개체까지.
        let contentBottom: CGFloat
        let single: Group
        /// 여기서 시작하는 합친 칸들이 이어지는 데까지의 끝. 그 행들에서 시작하는 합친 칸이 더 아래로 이어지면
        /// 거기까지다.
        var chain: (end: Int, bottom: CGFloat, drawnBottom: CGFloat)

        init(_ row: HwpTableRowFrame, at index: Int) {
            top = row.rowFrame.minY
            bottom = HwpTableSplitter.spannedBottom(of: row)
            drawnBottom = HwpTableSplitter.drawnBottom(of: row)
            contentBottom = HwpTableSplitter.mergedContentBottom(of: row)
            single = Group(
                height: HwpTableSplitter.minimumRowHeight([row], isCaptioned: true), bottom: row.rowFrame.maxY,
                overhang: max(bottom, drawnBottom) - top
            )
            chain = (index + 1, bottom, drawnBottom)
        }
    }

    /// 온전한 단의 높이.
    let columnHeight: CGFloat
    private var rows: [Row]
    /// 합친 칸이 시작하는 행인가.
    private var startsMergedCells: [Bool]

    init(rows: [HwpTableRowFrame], columnHeight: CGFloat) {
        self.columnHeight = columnHeight
        self.rows = rows.enumerated().map { Row($1, at: $0) }
        startsMergedCells = rows.map { $0.cells.contains { $0.rowSpan > 1 } }
        // 뒤에서부터 세면 이미 센 사슬을 건너뛰므로 행마다 한 번씩만 본다.
        for index in rows.indices.reversed() {
            follow(from: index)
        }
    }

    /// `index`번째 행이 `row`로 바뀌었다 — 나뉜 행의 아래 조각이 그 자리에 남는다.
    mutating func replace(at index: Int, with row: HwpTableRowFrame) {
        rows[index] = Row(row, at: index)
        startsMergedCells[index] = row.cells.contains { $0.rowSpan > 1 }
        follow(from: index)
    }

    private mutating func follow(from index: Int) {
        guard startsMergedCells[index] else { return }
        var chain = rows[index].chain
        while chain.end < rows.count, rows[chain.end].top < chain.bottom - HwpTableSplitter.fitTolerance {
            let next = rows[chain.end].chain
            chain = (next.end, max(chain.bottom, next.bottom), max(chain.drawnBottom, next.drawnBottom))
        }
        rows[index].chain = chain
    }

    /// `index`번째 행에서 시작하는, 한 단에 들어가는 합친 칸들의 묶음. 큰 것부터다 — 합친 칸들이 이어지는 데까지
    /// 보고, 다음은 그 행의 칸들이 걸친 행까지만 본다. 그것도 길면 첫 행과 거기서 시작하는 합친 칸의 글까지만
    /// 본다 — 칸을 가르지 못하므로 그 글도 나누지 못한다. 행 아래로 나간 줄은 높이에만 들고 행을 잇지 않는다.
    func merged(at index: Int) -> some Sequence<Group> {
        let candidates = startsMergedCells[index] ? [chain(at:), span(at:), content(at:)] : []
        return candidates.lazy.compactMap { $0(index) }
            .filter { $0.height <= columnHeight + HwpTableSplitter.fitTolerance }
    }

    /// `index`번째 행에서 시작하는, 갈리지 않는 행들 — 합친 칸들의 묶음이거나, 묶이지 않는 행 하나.
    func first(at index: Int) -> Group {
        merged(at: index).first { _ in true } ?? single(at: index)
    }

    func single(at index: Int) -> Group {
        rows[index].single
    }

    /// 첫 행과 거기서 시작하는 합친 칸의 글. 글이 행 안에서 끝나면 여느 행 하나와 같으므로 없다.
    private func content(at index: Int) -> Group? {
        var group = rows[index].single
        let height = rows[index].contentBottom - rows[index].top
        guard height > group.height + HwpTableSplitter.fitTolerance else { return nil }
        (group.height, group.isMerged) = (height, true)
        return group
    }

    private func chain(at index: Int) -> Group? {
        let chain = rows[index].chain
        return Group(
            count: chain.end - index, height: max(1, chain.drawnBottom - rows[index].top), bottom: chain.bottom,
            isMerged: true
        )
    }

    /// 그 행의 칸들이 걸친 행들. 더 내려가는 칸이 시작하는 행 앞에서 끝낸다 — 그 행은 여느 행처럼 남은 자리와
    /// 견주고(`HwpTableSplitter.fillSegment`), 안 들어가면 제 각주와 함께 다음 조각에 남는다. 더 내려가는 칸이 없으면
    /// 이어지는 데까지(`chain`)와 같다 — 다시 세면 끝이 같은 칸들이 행마다 시작하는 표에서 느리다.
    private func span(at index: Int) -> Group? {
        let (top, bottom) = (rows[index].top, rows[index].bottom)
        guard rows[index].chain.bottom > bottom else { return chain(at: index) }
        var group = Group(height: max(1, rows[index].drawnBottom - top), bottom: bottom, isMerged: true)
        for row in rows[(index + 1)...] {
            guard row.top < bottom - HwpTableSplitter.fitTolerance,
                  row.bottom <= bottom + HwpTableSplitter.fitTolerance,
                  group.height <= columnHeight + HwpTableSplitter.fitTolerance
            else { break }
            group.count += 1
            group.height = max(group.height, row.drawnBottom - top)
        }
        return group
    }
}
