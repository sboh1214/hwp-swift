import CoreGraphics

/// 캡션이 있고 칸에 각주가 달린 표의 조각을 어느 행에서 끝낼지.
///
/// 각주는 쪽의 폭으로 놓이므로 한 단에 실은 행의 각주가 모든 단의 아래를 덮는다. 앞 단을 다 채우면 뒤 단의
/// 행이 제 각주와 함께 다음 쪽으로 밀리고, 앞 단을 일찍 끝내면 그 자리가 빈다. 그래서 이 쪽에 실을 행을 먼저
/// 정한다 — 그 행들의 각주만큼 줄인 단들에 차례로 채워 다 들어가는 가장 많은 행이다.
struct HwpTableNotePlan {
    /// 다음 조각에 실을 높이와 행의 수. 행 아래로 나간 줄 옆에 놓일 행도 제 각주의 자리가 없으면 싣지 않는다.
    struct Segment: Equatable {
        var height: CGFloat
        var maximumRowCount = Int.max
        /// `maximumRowCount`가 각주의 자리를 비우려는 것인가. 거짓이면 가르지 못하는 합친 칸이 다음 행을 막은 것이다.
        var endsForNotes = false

        /// `count`행을 실은 조각이 각주의 자리를 비우느라 끝났는가.
        func endsForNotes(after count: Int) -> Bool {
            endsForNotes && count == maximumRowCount
        }

        /// 앞에서 센 행의 수마다, 거기서 시작하는 덩어리.
        var groups: [Int: HwpTableRowGroups.Group] = [:]
    }

    /// 어느 행부터 싣는 뒤 단.
    struct LaterColumn {
        /// 행과 각주가 쓸 높이.
        var height: CGFloat
        /// 되풀이한 제목의 줄을 덮지 않고 이 쪽에 각주를 놓을 수 있는 높이.
        var noteRoom = CGFloat.infinity
    }

    /// 이 쪽의 뒤 단들.
    struct LaterColumns {
        var count = 0
        /// 앞에서 `start`번째 행의 덩어리 `first`부터 싣는 단. `notes`는 그 덩어리까지의 각주 예약이다 — 되풀이할
        /// 제목과 여백은 첫 덩어리와 그 각주가 함께 들어가야 그린다. 앞 덩어리부터 차례로 한 번씩 묻는다.
        var column: (_ start: Int, _ first: HwpTableRowGroups.Group, _ notes: CGFloat) -> LaterColumn
            = { _, _, _ in .init(height: 0) }
    }

    /// 갈리지 않는 행들의 덩어리.
    private struct Piece {
        /// 첫 행의 앞에 놓인 행의 수.
        let start: Int
        let group: HwpTableRowGroups.Group
        let top: CGFloat

        /// 이 덩어리까지의 행의 수.
        var end: Int {
            start + group.count
        }

        /// 단의 맨 위에 실을 때 행 아래로 나간 줄까지의 아래 끝.
        var bottom: CGFloat {
            top + max(1, group.height)
        }

        /// 다른 덩어리 아래에 실을 때의 아래 끝. 묶이지 않은 합친 칸이 다 들어가야 싣는다.
        var stackedBottom: CGFloat {
            top + max(1, group.stackedHeight)
        }
    }

    private let pieces: [Piece]
    /// 앞에서부터 덩어리 하나씩 더 실을 때의 각주 예약.
    private let notes: [CGFloat]
    /// 덩어리마다, 거기서 시작하는 뒤 단. 각주가 없으면 이 단을 채우기만 하면 되므로 비었다.
    private let laterColumns: [LaterColumn]
    private let laterCount: Int

    /// `group`은 앞에서 센 행의 수마다 거기서 시작하는 덩어리다. 놓을 때와 같은 덩어리여야 하고, 앞 덩어리부터
    /// 차례로 한 번씩 묻는다. 앞의 행만으로 `reach`를 채운 뒤의 덩어리는 이 쪽에 실리지 않는다. 행 사이의 간격은
    /// 단을 넘길 때마다 하나씩 없어지므로 그만큼은 세지 않는다. `notes`는 앞에서부터 센 행의 수마다의 각주
    /// 예약이다. 각주만으로 단의 높이 `noteLimit`을 넘긴 뒤의 덩어리도 이 쪽에 실리지 않으므로 묻지 않는다 —
    /// 덩어리를 고르는 데에도 각주를 재므로 쪽마다 남은 행을 다 물으면 느리다.
    init(
        rows: ArraySlice<HwpTableRowFrame>, reach: CGFloat, noteLimit: CGFloat, later: LaterColumns = .init(),
        group: (Int) -> HwpTableRowGroups.Group, notes measureNotes: (Int) -> CGFloat
    ) {
        var pieces: [Piece] = []
        var notes: [CGFloat] = []
        let tableTop = rows.first?.rowFrame.minY ?? 0
        var widestGap: CGFloat = 0
        var rest = rows
        while let top = rest.first?.rowFrame.minY, notes.last ?? 0 <= noteLimit,
              top - tableTop - CGFloat(later.count) * widestGap <= reach
        {
            let start = pieces.last?.end ?? 0
            let group = group(start)
            pieces.append(Piece(start: start, group: group, top: top))
            notes.append(measureNotes(start + group.count))
            let last = rest.prefix(group.count).last
            rest = rest.dropFirst(group.count)
            if let last, let next = rest.first {
                widestGap = max(widestGap, next.rowFrame.minY - last.rowFrame.maxY)
            }
        }
        (self.pieces, self.notes) = (pieces, notes)
        laterCount = notes.last ?? 0 > 0 ? later.count : 0
        laterColumns = laterCount > 0
            ? zip(pieces, notes).map { later.column($0.start, $0.group, $1) } : []
    }

    /// 이 쪽에 실릴 수 있는 행에 각주가 있는가.
    var holdsNotes: Bool {
        notes.last ?? 0 > 0
    }

    /// 높이가 `room`인 이 단에 실을 조각. 뒤 단까지 보아 이 쪽에 행이 가장 많이 실리게 끝낸다. 첫 덩어리와 그
    /// 각주도 안 들어가면 nil이다. `skipsColumn`이면 이 단에 아무것도 싣지 않아야 더 실릴 때도 nil이다. 각주는
    /// `noteRoom`까지만 놓을 수 있다.
    func segment(room: CGFloat, noteRoom: CGFloat, skipsColumn: Bool = false) -> Segment? {
        /// 앞의 덩어리 `count`개가 이 쪽에 다 실리게 이 단을 끝낼 가장 뒤의 자리.
        func end(holding count: Int, besides notes: CGFloat, laterCount: Int) -> Int? {
            guard notes <= noteRoom else { return nil }
            let finishes = startsFinishing(count, in: laterCount, heights: laterColumns.prefix(count).map {
                notes <= $0.noteRoom ? $0.height - notes : 0
            })
            let last = columnEnd(from: 0, height: room - notes, limit: count)
            return stride(from: last, through: skipsColumn ? 0 : 1, by: -1).first { finishes[$0] }
        }
        var best: (end: Int, notes: CGFloat)?
        // 덜 실으면 각주도 줄어 더 쉽게 들어가므로 반씩 줄여 찾는다.
        var (count, limit) = (0, pieces.count)
        while count < limit {
            let middle = (count + limit + 1) / 2
            let notes = notes[middle - 1]
            if let end = end(holding: middle, besides: notes, laterCount: laterCount) {
                best = (end, notes)
                count = middle
            } else {
                limit = middle - 1
            }
        }
        guard var best else { return nil }
        // 제 각주와 한 단에 못 들어가는 다음 덩어리는 빈 단에서부터 나눠 싣는다.
        if count < pieces.count, laterCount > 0 {
            let (notes, piece, height) = (notes[count], pieces[count], laterColumns[count].height)
            if piece.bottom - piece.top + notes - best.notes > height + HwpTableSplitter.fitTolerance,
               height > notes,
               let end = end(holding: count, besides: notes, laterCount: laterCount - 1)
            {
                best.end = end
            }
        }
        guard best.end > 0 else { return nil }
        let column = pieces[..<best.end]
        return Segment(
            height: column.dropFirst().reduce(pieces[0].bottom) { max($0, $1.stackedBottom) } - pieces[0].top,
            maximumRowCount: pieces[best.end - 1].end,
            endsForNotes: columnEnd(from: 0, height: room, limit: pieces.count) > best.end,
            groups: Dictionary(uniqueKeysWithValues: column.map { ($0.start, $0.group) })
        )
    }

    /// 덩어리마다(와 끝에서), 거기서부터 `count`번째 덩어리까지 뒤 단 `columnCount`개에 다 실리는가. `heights`는
    /// 덩어리마다 거기서 시작하는 단의 높이다.
    private func startsFinishing(_ count: Int, in columnCount: Int, heights: [CGFloat]) -> [Bool] {
        var finishes = Array(repeating: false, count: count) + [true]
        guard columnCount > 0 else { return finishes }
        // 높이가 같은 단은 뒤에서 시작할수록 더 뒤에서 끝난다.
        var ends: [Int] = []
        var known: [CGFloat: Int] = [:]
        for (start, height) in heights.enumerated() {
            let end = columnEnd(from: start, height: height, limit: count, known: known[height] ?? 0)
            known[height] = end
            ends.append(end)
        }
        for _ in 0 ..< columnCount {
            let previous = finishes
            // 이 단을 끝내면 나머지가 다 실리는 가장 가까운 자리.
            var next = count
            for start in (0 ..< count).reversed() {
                finishes[start] = previous[start] || ends[start] >= next
                next = previous[start] ? start : next
            }
            guard finishes != previous else { break }
        }
        return finishes
    }

    /// 높이가 `height`인 단에 `start`번째 덩어리부터 실을 때 안 들어가는 첫 덩어리. `known` 앞까지는 들어간다.
    private func columnEnd(from start: Int, height: CGFloat, limit: Int, known: Int = 0) -> Int {
        let bottom = pieces[start].top + height + HwpTableSplitter.fitTolerance
        guard start < limit, known > start || pieces[start].bottom <= bottom else { return start }
        var end = max(start + 1, known)
        while end < limit, pieces[end].stackedBottom <= bottom {
            end += 1
        }
        return end
    }
}
