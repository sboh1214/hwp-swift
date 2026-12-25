import CoreGraphics
import Foundation

// MARK: - 한 단에 실을 첫 덩어리의 높이 (캡션 자리를 비울지 정한다)

extension HwpTableSplitter {
    /// 첫 행을 나눠 실을 수 있는 가장 낮은 자리 — 칸마다 첫 줄 가운데 가장 높은 줄. 이보다 낮은
    /// 자리에서는 글이 하나도 실리지 않아 빈 조각만 이어진다. 빈 문단은 줄 프레임이 없어 문단의
    /// 높이가 그 줄이다.
    static func minimumSliceHeight(_ rows: ArraySlice<HwpTableRowFrame>) -> CGFloat {
        guard let row = rows.first else { return 1 }
        let line = row.cells
            .compactMap { $0.paragraphs.first.map { lineAdvances(of: $0).first ?? $0.rect.height } }
            .max() ?? row.rowFrame.height
        return max(1, min(line, row.rowFrame.height))
    }

    /// `overhead`와 함께 한 단에 실을 첫 조각의 가장 낮은 높이. 세로로 합친 칸은 나누지 못하므로 단에
    /// 들어가는 묶음은 통째로, 그 밖에는 한 줄이다. 캡션 자리를 비울지는 이 높이로 정한다.
    static func minimumSegmentHeight(
        _ rows: ArraySlice<HwpTableRowFrame>, overhead: CGFloat, capacity: CGFloat
    ) -> CGFloat {
        mergedGroupHeight(rows, capacity: capacity - overhead).map { overhead + $0 }
            ?? minimumSliceHeight(rows)
    }

    /// 첫 행을 높이 `height`에서 자를 때 글이 제자리에 실리는가 — 어느 칸이든 첫 줄이 실리고, 줄에 맞춘
    /// 절단선이 한 줄짜리 문단을 지나지 않는다. 그런 문단은 통째로 위 조각에 남아 절단선 아래로 넘친다
    /// (`slicedParagraph`).
    static func keepsLines(_ rows: ArraySlice<HwpTableRowFrame>, at height: CGFloat) -> Bool {
        guard let row = rows.first, row.rowFrame.height > height else { return true }
        let cut = lineAlignedCut(
            for: row, proposed: row.rowFrame.minY + height, keepsSingleLines: true
        )
        let holdsAFirstLine = row.cells.contains { cell in
            cell.paragraphs.first.map { paragraph in
                paragraph.rect.minY + (lineAdvances(of: paragraph).first ?? paragraph.rect.height)
                    <= cut + 0.5
            } ?? false
        }
        return holdsAFirstLine && !row.cells.flatMap(\.paragraphs).contains {
            $0.frame.lines.count <= 1 && $0.rect.minY < cut - 0.5 && $0.rect.maxY > cut + 0.5
        }
    }

    /// 첫 행에서 시작하는 합친 칸들이 걸친 행들의 높이. 그 행들에서 시작하는 합친 칸이 더 아래로 이어지면
    /// 거기까지 한 덩어리다. 합친 칸이 없거나 `capacity`에 안 들어가면 nil이다.
    static func mergedGroupHeight(
        _ rows: ArraySlice<HwpTableRowFrame>, capacity: CGFloat
    ) -> CGFloat? {
        guard rows.first?.cells.contains(where: { $0.rowSpan > 1 }) == true else { return nil }
        let top = rows.first?.rowFrame.minY ?? 0
        var bottom = top
        for row in rows {
            guard bottom == top || row.rowFrame.minY < bottom - 0.01 else { break }
            bottom = max(bottom, row.rowFrame.minY + firstRowSpanningHeight([row]))
            guard bottom - top <= capacity else { return nil }
        }
        return max(1, bottom - top)
    }
}
