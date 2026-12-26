import CoreGraphics
import CoreHwp
import Foundation

// MARK: - 다음 조각이 담아야 하는 행 높이와 반복 제목 행

extension HwpTableSplitter {
    /// 표 76 bit 2 (제목 줄 자동 반복): 첫 행부터 연속으로 모든 셀이
    /// 제목 셀 (표 79 bit 2)인 행 수.
    static func repeatingHeaderRowCount(of table: CoreHwp.HwpTable) -> Int {
        guard table.tableProperty.repeatsHeaderRow else { return 0 }
        var rowIsHeader: [Int: Bool] = [:]
        for cell in table.cellArray {
            guard let property = cell.header.cellProperty else { continue }
            let row = Int(property.rowAddress)
            rowIsHeader[row] = (rowIsHeader[row] ?? true) && cell.header.isHeader
        }
        var count = 0
        while rowIsHeader[count] == true {
            count += 1
        }
        return count
    }

    /// 표를 통째로 낼 때의 블록 높이. 레이아웃 높이(`flowBlockHeight`)는 셀 간격이 있는 표에서 첫 행 앞 간격
    /// 한 칸을 더 담는데 `segmentFrame`이 그것을 지우므로, 들어가는지는 이 값으로 본다.
    static func emittedHeight(of frame: HwpTableFrame) -> CGFloat {
        guard let top = frame.rows.first?.rowFrame.minY else { return frame.flowBlockHeight }
        return frame.rows.reduce(0) { max($0, $1.rowFrame.maxY - top) }
    }

    /// 조각에 실린 가장 아래 행 번호 — 갈라진 행도 센다.
    static func lastRow(of fill: SegmentFill) -> Int? {
        lastRow(of: fill.segment)
    }

    /// `rows`의 칸이 시작하는 가장 아래 행 번호
    static func lastRow(of rows: [HwpTableRowFrame]) -> Int? {
        rows.lazy.flatMap(\.cells).map(\.row).max()
    }

    static func minimumRowHeight(_ rows: HwpTableRows) -> CGFloat {
        rows.isEmpty ? 1 : rows.rowFrame(at: rows.startIndex).height
    }

    /// 시작 행에 걸린 rowspan 셀까지 포함한 첫 행의 실제 높이 (물리 행 높이와
    /// 병합 셀 하단 중 큰 값 − 행 상단). 이 스팬이 남은 공간을 넘는데 새 페이지엔
    /// 들어가면 caller가 스팬 그룹을 통째로 다음 페이지에 유지해, 병합 셀 하단이
    /// 세그먼트 밖에 그려지거나 이월에서 사라지는 것을 막는다 (#3).
    static func firstRowSpanningHeight(_ rows: HwpTableRows) -> CGFloat {
        guard let first = rows.indices.first else { return 1 }
        return max(1, rows.extent(at: first) - rows.rowFrame(at: first).minY)
    }

    /// 행을 자르지 않는 나눔에서 첫 행부터 한 묶음으로 옮기는 행들의 높이 — 병합 칸으로 이어진 행과, 아직 안
    /// 나온 반복 제목 행(`headerRowCount`개). 병합 칸이 서로 엇갈려 이어지면 그 끝까지다: 한글은 그 묶음이 다
    /// 안 들어가면 통째로 다음 단에서 시작한다 (12.30 실측). `limit`을 넘으면 nil — 옮겨도 들어갈 곳이 없다.
    static func mergedGroupHeight(
        _ rows: HwpTableRows, headerRowCount: Int = 0, limit: CGFloat
    ) -> CGFloat? {
        guard !rows.isEmpty else { return nil }
        let group = mergedGroup(rows, headerRowCount: headerRowCount, limit: limit)
        return fits(group.height, in: limit) ? max(1, group.height) : nil
    }

    /// 첫 행부터 한 묶음인 행들의 높이와 수. `limit`을 넘는 행에서 세기를 멈춘다.
    static func mergedGroup(
        _ rows: HwpTableRows, headerRowCount: Int = 0,
        limit: CGFloat = .greatestFiniteMagnitude
    ) -> (height: CGFloat, rowCount: Int) {
        let top = rows.isEmpty ? 0 : rows.rowFrame(at: rows.startIndex).minY
        var bottom = top
        var count = 0
        for row in rows.indices {
            guard count < max(1, headerRowCount) || rows.rowFrame(at: row).minY < bottom - 0.5,
                  fits(bottom - top, in: limit)
            else { break }
            bottom = max(bottom, rows.extent(at: row))
            count += 1
        }
        return (bottom - top, count)
    }

    /// 행을 자르지 않는 나눔에서 다음 조각이 적어도 담아야 하는 높이 — `mergedGroupHeight`. 그 묶음이 빈 쪽
    /// (`limit`)보다 크면 첫 행의 병합 칸과 제목 행까지만, 그것도 크면 첫 행만 본다: 어느 쪽에서든 병합 칸을 행
    /// 경계에서 가르므로, 넘겨서 지킬 것은 그 행뿐이다.
    static func unsplittableHeight(
        _ rows: HwpTableRows, headerRowCount: Int, limit: CGFloat
    ) -> CGFloat {
        if let group = mergedGroupHeight(rows, headerRowCount: headerRowCount, limit: limit) {
            return group
        }
        let start = max(
            firstRowSpanningHeight(rows),
            headerHeight(rows.prefix(headerRowCount), in: limit) ?? .greatestFiniteMagnitude
        )
        return fits(start, in: limit) ? start : minimumRowHeight(rows)
    }

    /// 첫 행부터 각 행까지 담는 데 드는 높이(병합 칸 포함) 가운데 `lower`부터 `upper`까지의 것 — 오름차순이고
    /// `lower` 자신이 맨 앞이다.
    static func rowExtents(
        _ rows: HwpTableRows, from lower: CGFloat, through upper: CGFloat
    ) -> [CGFloat] {
        guard let first = rows.indices.first, lower <= upper else { return [] }
        let top = rows.rowFrame(at: first).minY
        var heights = [lower]
        for row in rows.indices {
            let height = max(heights[heights.count - 1], rows.extent(at: row) - top)
            guard height <= upper else { break }
            heights.append(height)
        }
        return heights
    }

    /// 첫 행부터 각 행의 바닥까지의 높이 가운데 `upper`까지의 것 — 뒤 행까지 뻗은 병합 칸은 세지 않는다. 오름차순이다.
    static func rowBottoms(_ rows: HwpTableRows, through upper: CGFloat) -> [CGFloat] {
        guard let first = rows.indices.first else { return [] }
        let top = rows.rowFrame(at: first).minY
        var heights: [CGFloat] = []
        for row in rows.indices {
            let height = rows.rowFrame(at: row).maxY - top
            guard fits(height, in: upper) else { break }
            heights.append(height)
        }
        return heights
    }

    /// 반복 제목 행들의 높이. 병합 칸이 본문 행까지 뻗으면 그 바닥까지 센다 — `segmentFrame`이 붙이는
    /// 제목 사본의 높이와 같아야 이어지는 조각이 쪽을 넘지 않는다 (#3, 라운드6 #29 정합).
    static func repeatedHeaderHeight(_ rows: some Collection<HwpTableRowFrame>) -> CGFloat {
        guard let first = rows.first else { return 0 }
        return extent(of: rows) - first.rowFrame.minY
    }

    /// 묶어서 옮길 제목 행들(`header`)의 높이 — `limit`에 안 들어가면 nil이다. 마지막 제목 행부터 본다: 쪽보다 큰 묶음의
    /// 행을 물을 때마다 모두 훑지 않는다.
    static func headerHeight(_ header: HwpTableRows, in limit: CGFloat) -> CGFloat? {
        guard let first = header.indices.first, let last = header.indices.last else { return 0 }
        let top = header.rowFrame(at: first).minY
        guard fits(header.rowFrame(at: last).maxY - top, in: limit) else { return nil }
        let height = extent(of: header) - top
        return fits(height, in: limit) ? height : nil
    }
}

extension [CGFloat] {
    /// 앞쪽만 조건을 지키는 목록에서 조건을 지키는 마지막 값 (이분 탐색).
    func lastFitting(_ fits: (CGFloat) -> Bool) -> CGFloat? {
        var lower = startIndex
        var upper = endIndex
        while lower < upper {
            let middle = (lower + upper) / 2
            if fits(self[middle]) {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower > startIndex ? self[lower - 1] : nil
    }
}
