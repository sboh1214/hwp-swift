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
        segmentFrame(rows: frame.rows, original: frame, repeatedHeaderRows: [])?
            .outerFrame.height ?? frame.flowBlockHeight
    }

    /// 조각에 실린 가장 아래 행 번호 — 갈라진 행도 센다.
    static func lastRow(of fill: SegmentFill) -> Int? {
        fill.segment.lazy.flatMap(\.cells).map(\.row).max()
    }

    static func minimumRowHeight(_ rows: ArraySlice<HwpTableRowFrame>) -> CGFloat {
        rows.first?.rowFrame.height ?? 1
    }

    /// 시작 행에 걸린 rowspan 셀까지 포함한 첫 행의 실제 높이 (물리 행 높이와
    /// 병합 셀 하단 중 큰 값 − 행 상단). 이 스팬이 남은 공간을 넘는데 새 페이지엔
    /// 들어가면 caller가 스팬 그룹을 통째로 다음 페이지에 유지해, 병합 셀 하단이
    /// 세그먼트 밖에 그려지거나 이월에서 사라지는 것을 막는다 (#3).
    static func firstRowSpanningHeight(_ rows: ArraySlice<HwpTableRowFrame>) -> CGFloat {
        guard let row = rows.first else { return 1 }
        let extent = row.cells.reduce(row.rowFrame.maxY) { partial, cell in
            cell.rowSpan > 1 ? max(partial, cell.cellFrame.maxY) : partial
        }
        return max(1, extent - row.rowFrame.minY)
    }

    /// 행을 자르지 않는 나눔에서 다음 조각이 적어도 담아야 하는 높이 — 첫 행의 병합 묶음과, 아직 안 나온
    /// 반복 제목 행(`headerRowCount`개) 묶음 가운데 높은 쪽. 한글은 제목 행이 일부만 들어가면 표를 다음
    /// 쪽에서 시작한다.
    static func unsplittableHeight(
        _ rows: ArraySlice<HwpTableRowFrame>, headerRowCount: Int
    ) -> CGFloat {
        max(firstRowSpanningHeight(rows), repeatedHeaderHeight(rows.prefix(headerRowCount)))
    }

    /// 반복 제목 행들의 높이. 병합 칸이 본문 행까지 뻗으면 그 바닥까지 센다 — `segmentFrame`이 붙이는
    /// 제목 사본의 높이와 같아야 이어지는 조각이 쪽을 넘지 않는다 (#3, 라운드6 #29 정합).
    static func repeatedHeaderHeight(_ rows: some Collection<HwpTableRowFrame>) -> CGFloat {
        guard let first = rows.first else { return 0 }
        return extent(of: rows) - first.rowFrame.minY
    }
}
