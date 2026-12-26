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
    }

    /// 이 쪽의 뒤 단들. `height`는 되풀이할 제목과 여백과 캡션 자리를 뺀 한 단의 높이다.
    struct LaterColumns {
        var count = 0
        var height: CGFloat = 0
    }

    /// 갈리지 않는 행들의 덩어리.
    private struct Piece {
        /// 이 덩어리까지의 행의 수.
        let end: Int
        let top: CGFloat
        /// 행 아래로 나간 줄까지의 높이.
        let height: CGFloat
    }

    /// `end`번째 덩어리 앞까지 실은 단.
    private struct Column {
        var end: Int
        var height: CGFloat = 0
    }

    private let pieces: [Piece]
    private let measureNotes: (Int) -> CGFloat

    /// `first`는 첫 덩어리다. 행이 `reach`보다 아래에서 시작하는 덩어리는 이 쪽에 실리지 않는다.
    /// `notes`는 앞에서부터 센 행들의 각주 예약이다.
    init(
        rows: ArraySlice<HwpTableRowFrame>, first: HwpTableSplitter.Group,
        columnHeight: CGFloat, reach: CGFloat, notes: @escaping (Int) -> CGFloat
    ) {
        measureNotes = notes
        guard let top = rows.first?.rowFrame.minY else {
            pieces = []
            return
        }
        var pieces = [Piece(end: first.count, top: top, height: max(1, first.height))]
        while let last = pieces.last, case let rest = rows.dropFirst(last.end),
              let next = rest.first, next.rowFrame.minY - top <= reach
        {
            let group = HwpTableSplitter.firstGroup(rest, capacity: columnHeight)
            pieces.append(Piece(end: last.end + group.count, top: next.rowFrame.minY, height: group.height))
        }
        self.pieces = pieces
    }

    /// 높이가 `room`인 이 단에 실을 조각. 뒤 단까지 보아 이 쪽에 행이 가장 많이 실리게 끝낸다. 첫 덩어리와 그
    /// 각주도 안 들어가면 nil이다. `skipsColumn`이면 이 단에 아무것도 싣지 않아야 더 실릴 때도 nil이다. 각주는
    /// `noteRoom`까지만 놓을 수 있다.
    func segment(
        room: CGFloat, noteRoom: CGFloat, later: LaterColumns = .init(), skipsColumn: Bool = false
    ) -> Segment? {
        let rooms = [room] + Array(repeating: later.height, count: later.count)
        func columns(holding count: Int, besides notes: CGFloat) -> [Column]? {
            guard notes <= noteRoom, let columns = fill(count, into: rooms.map { $0 - notes }),
                  skipsColumn || columns[0].end > 0
            else { return nil }
            return columns
        }
        var best: (columns: [Column], notes: CGFloat)?
        // 덜 실으면 각주도 줄어 더 쉽게 들어가므로 반씩 줄여 찾는다.
        var (count, limit) = (0, pieces.count)
        while count < limit {
            let middle = (count + limit + 1) / 2
            let notes = notes(through: middle)
            if let columns = columns(holding: middle, besides: notes) {
                best = (columns, notes)
                count = middle
            } else {
                limit = middle - 1
            }
        }
        guard var best else { return nil }
        // 제 각주와 한 단에 못 들어가는 다음 덩어리는 빈 단에서부터 나눠 싣는다.
        if count < pieces.count {
            let notes = notes(through: count + 1)
            let own = notes - best.notes
            if pieces[count].height + own > later.height + HwpTableSplitter.fitTolerance, later.height > notes,
               let columns = columns(holding: count, besides: notes), columns.count < rooms.count
            {
                best.columns = columns
            }
        }
        let column = best.columns[0]
        guard column.end > 0 else { return nil }
        return Segment(height: column.height, maximumRowCount: pieces[column.end - 1].end)
    }

    /// 덩어리 `count`개를 높이가 `rooms`인 단에 차례로 채운다. 다 들어가지 않으면 nil이다. 쓰지 않은 뒤 단은
    /// 돌려주지 않는다.
    private func fill(_ count: Int, into rooms: [CGFloat]) -> [Column]? {
        var columns = [Column(end: 0)]
        var start = 0
        for (index, piece) in pieces.prefix(count).enumerated() {
            while true {
                let column = columns[columns.count - 1]
                let height = max(column.height, piece.top - pieces[start].top + piece.height)
                if height <= rooms[columns.count - 1] + HwpTableSplitter.fitTolerance {
                    columns[columns.count - 1] = Column(end: index + 1, height: height)
                    break
                }
                guard columns.count < rooms.count else { return nil }
                columns.append(Column(end: index))
                start = index
            }
        }
        return columns
    }

    /// 앞에서부터 덩어리 `count`개의 각주 예약.
    private func notes(through count: Int) -> CGFloat {
        measureNotes(pieces[count - 1].end)
    }
}
