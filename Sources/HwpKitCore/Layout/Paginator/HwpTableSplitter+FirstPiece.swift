import CoreGraphics
import Foundation

// MARK: - 한 단에 실을 첫 덩어리의 높이 (캡션 자리를 비울지 정한다)

extension HwpTableSplitter {
    /// 첫 행의 높이. 캡션이 있는 표는 행 아래로 나간 줄까지 본다.
    static func minimumRowHeight(
        _ rows: ArraySlice<HwpTableRowFrame>, isCaptioned: Bool
    ) -> CGFloat {
        guard let row = rows.first else { return 1 }
        return isCaptioned
            ? drawnBottom(of: row, countingMergedCells: false) - row.rowFrame.minY : row.rowFrame.height
    }

    /// 시작 행에 걸린 rowspan 셀까지 포함한 첫 행의 실제 높이 (물리 행 높이와
    /// 병합 셀 하단 중 큰 값 − 행 상단). 이 스팬이 남은 공간을 넘는데 새 페이지엔
    /// 들어가면 caller가 스팬 그룹을 통째로 다음 페이지에 유지해, 병합 셀 하단이
    /// 세그먼트 밖에 그려지거나 이월에서 사라지는 것을 막는다 (#3).
    static func firstRowSpanningHeight(_ rows: ArraySlice<HwpTableRowFrame>) -> CGFloat {
        guard let row = rows.first else { return 1 }
        return max(1, spannedBottom(of: row) - row.rowFrame.minY)
    }

    /// 행과 거기서 시작하는 합친 칸의 아래 끝.
    static func spannedBottom(of row: HwpTableRowFrame) -> CGFloat {
        row.cells.reduce(row.rowFrame.maxY) { partial, cell in
            cell.rowSpan > 1 ? max(partial, cell.cellFrame.maxY) : partial
        }
    }

    /// 높이를 더하고 뺀 차례가 달라 생기는 소수점 오차. 꼭 맞는 묶음을 안 들어간다고 보지 않게 한다.
    static let fitTolerance: CGFloat = 0.01

    /// 첫 행을 나눠 실을 수 있는 가장 낮은 자리 — 칸마다 첫 줄 가운데 가장 높은 줄. 이보다 낮은
    /// 자리에서는 글이 하나도 실리지 않아 빈 조각만 이어진다. 빈 문단은 줄 프레임이 없어 문단의
    /// 높이가 그 줄이다. 높은 줄이 다른 칸의 줄보다 아래에서 시작하면 그 줄은 다음 조각으로 간다.
    static func minimumSliceHeight(_ rows: ArraySlice<HwpTableRowFrame>) -> CGFloat {
        guard let row = rows.first else { return 1 }
        let height = minimumRowHeight(rows, isCaptioned: true)
        let lines = row.cells.compactMap(\.paragraphs.first).map { paragraph in
            CGRect(
                x: 0, y: paragraph.rect.minY - row.rowFrame.minY, width: 0,
                height: max(firstLineHeight(of: paragraph), singleLineRect(of: paragraph).height)
            )
        }
        guard let tallest = lines.map(\.height).max(), var cut = lines.map(\.maxY).min()
        else { return max(1, height) }
        // 아무 줄도 가르지 않고 적어도 한 줄을 싣는 절단선 가운데 맨 위의 것.
        for line in lines.sorted(by: { $0.minY < $1.minY }) where line.minY < cut {
            cut = max(cut, line.maxY)
        }
        return max(1, min(tallest, cut, height))
    }

    static func firstLineHeight(of paragraph: HwpLaidOutParagraph) -> CGFloat {
        paragraph.frame.lines.count > 1
            ? lineAdvances(of: paragraph).first ?? paragraph.rect.height
            : singleLineRect(of: paragraph).height
    }

    /// 한 줄짜리(또는 빈) 문단에서 쪽 끝을 넘으면 안 되는 부분 — 줄 간격은 넘어도 된다. 줄 간격이 100%보다
    /// 좁으면 줄 상자가 문단보다 높다.
    static func singleLineRect(of paragraph: HwpLaidOutParagraph) -> CGRect {
        var rect = paragraph.rect
        if let line = paragraph.frame.lines.first, line.boxHeight > 0 {
            rect.size.height = line.boxHeight
        } else {
            rect.size.height -= paragraph.frame.trailingGap
        }
        return rect
    }

    /// 첫 행을 높이 `height`에서 자를 때 글이 제자리에 실리는가 — 어느 칸이든 첫 줄이 실리고, 모든 칸의 줄에
    /// 맞는 절단선이 있으며 그 선이 한 줄짜리 문단이나 안쪽 표를 지나지 않는다. 그런 것은 통째로 위 조각에
    /// 남아 절단선 아래로 넘치고, 줄에 맞지 않게 자른 칸의 글은 다음 조각 위로 올라간다 (`slicedParagraph`).
    static func keepsLines(_ rows: ArraySlice<HwpTableRowFrame>, at height: CGFloat) -> Bool {
        guard let row = rows.first,
              minimumRowHeight(rows, isCaptioned: true) > height + fitTolerance
        else { return true }
        let limit = row.rowFrame.minY + height
        guard let cut = alignedCut(for: row, proposed: limit, keepsUnsplittable: true),
              keepsLineBoxes(of: row, cutAt: cut, above: limit)
        else { return false }
        let holdsAFirstLine = row.cells.contains { cell in
            guard let first = cell.paragraphs.first else { return false }
            return first.rect.minY + firstLineHeight(of: first) <= cut + 0.5
        }
        let unsplittable = row.cells.flatMap { cell in
            cell.paragraphs.filter { $0.frame.lines.count <= 1 }.map(singleLineRect(of:))
                + cell.nestedTables.map(drawnRect(of:))
        }
        return holdsAFirstLine
            && !unsplittable.contains { $0.minY < cut - 0.5 && $0.maxY > cut + 0.5 }
    }

    /// 표의 조각에서 행 아래로 나간 줄까지의 높이. `countingOverhang`이 거짓이면, 합친 칸이 이 조각의 행보다 더
    /// 내려간 몫은 그 칸의 글과 개체가 있는 데까지만 센다.
    static func drawnHeight(of rows: [HwpTableRowFrame], countingOverhang: Bool = true) -> CGFloat {
        guard let top = rows.first?.rowFrame.minY else { return 0 }
        let bottom = countingOverhang ? .infinity
            : (rows.map(\.rowFrame.maxY).max() ?? top) + fitTolerance
        return rows.reduce(0) { height, row in
            guard spannedBottom(of: row) > bottom else { return max(height, drawnBottom(of: row) - top) }
            return max(
                height, drawnBottom(of: row, countingMergedCells: false) - top, mergedContentBottom(of: row) - top
            )
        }
    }

    /// 행에서 시작하는 합친 칸에 든 글과 개체의 아래 끝. 합친 칸이 없으면 행의 위 끝이다.
    static func mergedContentBottom(of row: HwpTableRowFrame) -> CGFloat {
        row.cells.reduce(row.rowFrame.minY) { $1.rowSpan > 1 ? max($0, contentBottom(of: $1)) : $0 }
    }

    /// 칸에 든 글과 개체의 아래 끝. 빈 칸이면 칸의 위 끝이다.
    private static func contentBottom(of cell: HwpTableCellFrame) -> CGFloat {
        let objects = cell.images.map(\.rect.maxY) + cell.shapes.map(\.rect.maxY)
            + cell.textboxes.map(\.rect.maxY) + cell.nestedTables.map { drawnRect(of: $0).maxY }
        return (cell.paragraphs.map(drawnBottom(of:)) + objects).max() ?? cell.cellFrame.minY
    }
}
