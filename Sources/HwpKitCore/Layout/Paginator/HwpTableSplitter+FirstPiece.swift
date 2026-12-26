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
                + cell.nestedTables.map(\.boxRect)
        }
        return holdsAFirstLine
            && !unsplittable.contains { $0.minY < cut - 0.5 && $0.maxY > cut + 0.5 }
    }

    /// 한 조각에 함께 실을 첫 행들.
    struct Group {
        var count = 1
        /// 행 아래로 나간 줄까지의 높이.
        var height: CGFloat
        /// 행과 합친 칸의 아래 끝. 이 아래에서 시작하는 행은 묶음에 들지 않는다.
        var bottom: CGFloat
        /// 합친 칸들의 묶음인가. 아니면 묶이지 않는 행 하나다.
        var isMerged = false
    }

    /// 캡션이 있는 표에서 갈리지 않는 첫 행들 — 합친 칸들의 묶음이거나, 묶이지 않는 첫 행 하나.
    static func firstGroup(_ rows: ArraySlice<HwpTableRowFrame>, capacity: CGFloat) -> Group {
        mergedGroup(rows, capacity: capacity) ?? Group(
            height: minimumRowHeight(rows, isCaptioned: true), bottom: rows.first?.rowFrame.maxY ?? 0
        )
    }

    /// 높이 `capacity`인 단에 들어가는 `mergedGroups` 가운데 가장 큰 것.
    static func mergedGroup(
        _ rows: ArraySlice<HwpTableRowFrame>, capacity: CGFloat
    ) -> Group? {
        mergedGroups(rows, capacity: capacity).first { _ in true }
    }

    /// 높이 `capacity`인 단에 들어가는, 첫 행에서 시작하는 합친 칸들이 걸친 행들. 큰 것부터 본다 — 그 행들에서
    /// 시작하는 합친 칸이 더 아래로 이어지면 거기까지 한 덩어리로 보고, 다음은 첫 행의 칸들이 걸친 행까지만
    /// 본다. 행 아래로 나간 줄은 높이에만 들고 행을 잇지 않는다.
    static func mergedGroups(
        _ rows: ArraySlice<HwpTableRowFrame>, capacity: CGFloat
    ) -> some Sequence<Group> {
        let spans = rows.first?.cells.contains { $0.rowSpan > 1 } ?? false
        return (spans ? [true, false] : []).lazy
            .map { group(rows, followingChain: $0, limit: capacity + fitTolerance) }
            .filter { $0.height <= capacity + fitTolerance }
    }

    /// 첫 행의 칸들이 걸친 행들. `followingChain`이면 거기서 시작하는 합친 칸이 내려간 데까지 잇고, 아니면 더
    /// 내려가는 칸이 시작하는 행 앞에서 끝낸다 — 그 행은 여느 행처럼 남은 자리와 견주고(`fillSegment`), 안
    /// 들어가면 제 각주와 함께 다음 조각에 남는다. 높이가 `limit`을 넘으면 더 보지 않는다.
    private static func group(
        _ rows: ArraySlice<HwpTableRowFrame>, followingChain: Bool, limit: CGFloat
    ) -> Group {
        let top = rows.first?.rowFrame.minY ?? 0
        var group = Group(
            count: 0, height: 1, bottom: rows.first.map(spannedBottom(of:)) ?? top, isMerged: true
        )
        for row in rows {
            // 높이가 거의 없는 첫 행도 묶음에 든다.
            guard group.count == 0 || row.rowFrame.minY < group.bottom - fitTolerance, group.height <= limit
            else { break }
            let bottom = spannedBottom(of: row)
            if followingChain {
                group.bottom = max(group.bottom, bottom)
            }
            guard bottom <= group.bottom + fitTolerance else { break }
            group.count += 1
            group.height = max(group.height, drawnBottom(of: row) - top)
        }
        return group
    }

    /// 표의 조각에서 행 아래로 나간 줄까지의 높이.
    static func drawnHeight(of rows: [HwpTableRowFrame]) -> CGFloat {
        guard let top = rows.first?.rowFrame.minY else { return 0 }
        return rows.reduce(0) { max($0, drawnBottom(of: $1) - top) }
    }
}
