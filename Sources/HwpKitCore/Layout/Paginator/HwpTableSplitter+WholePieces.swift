import CoreGraphics

// MARK: - 절단선이 지나면 안 되는 것 (캡션이 있는 안쪽 표와, 그런 표와 한 행에 놓인 한 줄짜리 문단)

extension HwpTableRowFrame {
    /// 캡션이 있는 안쪽 표가 있는 행인가. 그런 행만 나누지 못하는 것을 쪽 끝에 걸치지 않게 자른다 — 다른 행은
    /// 종전대로 나눈다.
    var holdsCaptionedTable: Bool {
        cells.contains(where: \.holdsCaptionedTable)
    }
}

extension HwpTableCellFrame {
    var holdsCaptionedTable: Bool {
        nestedTables.contains { $0.table.caption != nil }
    }
}

extension HwpTableSplitter {
    /// 절단선이 지날 수 있는 문단의 자리와, 줄마다의 전진량과, 전진량보다 높은 줄 상자의 아래(문단 위 끝에서).
    typealias CutCandidate = (rect: CGRect, advances: [CGFloat], tallLines: [Int: CGFloat])

    /// 전진량보다 높은 줄 상자의 아래. 가운데 줄도 마지막 줄보다 아래로 내려갈 수 있다.
    static func tallLineBottoms(
        of lines: [HwpLineFrame], advances: [CGFloat]
    ) -> [Int: CGFloat] {
        var bottoms: [Int: CGFloat] = [:]
        var top: CGFloat = 0
        for (index, (line, advance)) in zip(lines, advances).enumerated() {
            if line.boxHeight > advance {
                bottoms[index] = top + line.boxHeight
            }
            top += advance
        }
        return bottoms
    }

    /// 어느 칸의 줄도 가르지 않는 절단선. 그런 자리가 없으면 nil이다. `keepsUnsplittable`이거나 캡션이 있는 안쪽
    /// 표가 있는 행이면 한 줄짜리 문단과 안쪽 표도 가르지 않는다.
    ///
    /// 나누지 못하는 것을 다음 조각으로 보내느라 이 조각에 아무것도 안 남으면 그것을 피하지 않는다 — 다음 단에도
    /// 안 들어가는 표 때문에 빈 띠만 있는 쪽이 생긴다.
    static func alignedCut(
        for row: HwpTableRowFrame,
        proposed cutY: CGFloat,
        keepsUnsplittable: Bool
    ) -> CGFloat? {
        guard keepsUnsplittable || row.holdsCaptionedTable else {
            return alignedCut(for: row, proposed: cutY, around: [])
        }
        let room = cutY - row.rowFrame.minY
        let firstBottom = firstContentBottom(of: row)
        let pieces = wholePieces(in: row).filter {
            $0.minY > row.rowFrame.minY + 1
                && ($0.height <= room || firstBottom <= $0.minY + 0.5)
        }
        // 빈 단에도 안 들어가는 높은 줄은 쪽 끝을 넘기더라도 놓는다. 캡션 자리 때문이면 `keepsLines`가 알린다.
        let cut = alignedCut(for: row, proposed: cutY, around: pieces, keepsLineBoxes: true)
            ?? alignedCut(for: row, proposed: cutY, around: pieces)
        guard let cut, cut < cutY, firstBottom > cut + 0.5 else { return cut }
        if let boxed = alignedCut(for: row, proposed: cutY, around: [], keepsLineBoxes: true),
           firstBottom <= boxed + 0.5
        {
            return boxed
        }
        return alignedCut(for: row, proposed: cutY, around: [])
    }

    /// `cut`에서 자를 때 위 조각에 남는, 여러 줄인 문단의 줄 상자가 모두 `limit` 위에서 끝나는가.
    static func keepsLineBoxes(of row: HwpTableRowFrame, cutAt cut: CGFloat, above limit: CGFloat) -> Bool {
        row.cells.flatMap(\.paragraphs).filter { $0.frame.lines.count > 1 }.allSatisfy { paragraph in
            var bottom = paragraph.rect.minY
            for (line, advance) in zip(paragraph.frame.lines, lineAdvances(of: paragraph)) {
                guard bottom + advance <= cut + 0.5 else { return true }
                guard bottom + line.boxHeight <= limit + 0.5 else { return false }
                bottom += advance
            }
            return true
        }
    }

    /// 한 줄짜리 문단과 안쪽 표. 한글처럼 캡션과 표를 함께 아래 조각으로 보내고, 한 줄짜리 문단의 줄에 놓인 표는
    /// 그 줄과 함께 보낸다 — 줄은 표의 위 바깥 여백만큼 위에서 시작한다.
    private static func wholePieces(in row: HwpTableRowFrame) -> [CGRect] {
        row.cells.flatMap { cell in
            cell.nestedTables.map(\.boxRect)
                + cell.paragraphs.filter { $0.frame.lines.count <= 1 && $0.rect.height > 0 }
                .map(singleLineRect(of:))
        }
    }

    /// 행에서 가장 먼저 끝나는 줄이나 개체의 아래. 이보다 높은 절단선 위에는 온전히 놓이는 것이 없다.
    private static func firstContentBottom(of row: HwpTableRowFrame) -> CGFloat {
        var lowest = CGFloat.greatestFiniteMagnitude
        for cell in row.cells {
            for paragraph in cell.paragraphs {
                lowest = min(lowest, paragraph.rect.minY + firstLineHeight(of: paragraph))
            }
            for nested in cell.nestedTables {
                lowest = min(lowest, nested.boxRect.maxY)
            }
            let objects = cell.images.map(\.rect) + cell.shapes.map(\.rect) + cell.textboxes.map(\.rect)
            lowest = objects.map(\.maxY).reduce(lowest, min)
        }
        return lowest
    }

    /// 캡션이 있는 안쪽 표가 있는 행을 가르고 나니 아래 조각에 칸의 안쪽 여백만 남았는가. 그러면 행을 거기서
    /// 끝낸다 — 남기면 다음 쪽에 빈 띠만 놓인다. 더 보낼 곳이 없는 표가 절단선을 넘은 채 위 조각에 남을 때도
    /// 그렇다. 한 줄이 들어갈 만큼 높으면 행의 저작 높이이므로 남긴다.
    static func leavesOnlyPadding(
        of row: HwpTableRowFrame,
        in fragments: (top: HwpTableRowFrame, bottom: HwpTableRowFrame)
    ) -> Bool {
        guard row.holdsCaptionedTable, fragments.bottom.cells.allSatisfy({ cell in
            cell.rowSpan <= 1 && cell.paragraphs.isEmpty && cell.nestedTables.isEmpty
                && cell.images.isEmpty && cell.shapes.isEmpty && cell.textboxes.isEmpty
        }) else { return false }
        let bottom = fragments.top.cells.flatMap(\.nestedTables).map(\.boxRect.maxY)
            .reduce(fragments.top.rowFrame.maxY, max)
        return row.rowFrame.maxY - bottom < Self.lowestLineHeight
    }

    /// 보통 글 한 줄(10pt)의 높이. 이보다 낮은 띠에는 글이 놓이지 않는다.
    private static let lowestLineHeight: CGFloat = 10

    /// 여러 줄인 문단에서 쪽 끝을 넘으면 안 되는 부분. 캡션이 있는 표가 있는 칸에서는 마지막 줄의 줄 간격을
    /// 뺀다 — 표를 마지막 줄 바로 아래에 쌓으므로, 표 위로 끌어올린 절단선이 그 간격을 지난다.
    static func visibleRect(
        of paragraph: HwpLaidOutParagraph, besideCaptionedTable: Bool
    ) -> CGRect {
        var rect = paragraph.rect
        guard besideCaptionedTable,
              let line = paragraph.frame.lines.last, line.boxHeight > 0,
              let last = lineAdvances(of: paragraph).last
        else { return rect }
        rect.size.height -= max(0, last - line.boxHeight)
        return rect
    }
}
