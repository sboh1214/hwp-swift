import CoreGraphics
import Foundation

// MARK: - 절단선이 지나면 안 되는 것 (캡션이 있는 안쪽 표와, 그런 표와 한 행에 놓인 한 줄짜리 문단)

extension HwpTableRowFrame {
    /// 캡션이 있는 안쪽 표가 있는 행인가. 그런 행만 나누지 못하는 것을 쪽 끝에 걸치지 않게 자른다 — 다른 행은
    /// 종전대로 나눈다. 그 표를 실은 뒤의 조각도 같은 행이다.
    var keepsPiecesWhole: Bool {
        cells.contains(where: \.keepsPiecesWhole)
    }
}

extension HwpTableCellFrame {
    /// 안쪽 표의 칸에 든 표도 본다 — 그 캡션이 쪽 끝에 걸쳐도 안쪽 표를 통째로 보내야 한다.
    var holdsCaptionedTable: Bool {
        nestedTables.contains(where: \.table.holdsCaption)
    }

    /// 캡션이 있는 안쪽 표가 있거나, 앞 조각에 실은 칸인가.
    var keepsPiecesWhole: Bool {
        splitContext.followsCaptionedTable || holdsCaptionedTable
    }
}

extension HwpTableFrame {
    /// 이 표나 칸에 든 표에 캡션이 있는가.
    var holdsCaption: Bool {
        caption != nil || rows.contains { $0.cells.contains(where: \.holdsCaptionedTable) }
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
        guard keepsUnsplittable || row.keepsPiecesWhole else {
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

    /// 문단이 그리는 줄의 아래 끝. 고정 줄 간격에서 큰 개체가 든 줄은 문단보다 아래로 내려간다. 저장된 높이보다 우리
    /// 줄이 많은 문단은 글꼴이 달라 생긴 것이므로 저장된 줄을 따른다. 어느 쪽이든 마지막 줄의 줄 간격은 세지 않는다.
    static func drawnBottom(of paragraph: HwpLaidOutParagraph) -> CGFloat {
        let lines = paragraph.frame.lines
        guard let first = lines.first, let last = lines.last,
              paragraph.heightIsMeasured || last.origin.y - first.origin.y < paragraph.rect.height - 0.5
        else { return paragraph.rect.maxY - paragraph.frame.trailingGap }
        return paragraph.rect.minY + (lines.map { $0.origin.y - first.origin.y + $0.boxHeight }.max() ?? 0)
    }

    /// 행이 그리는 줄의 아래 끝. 한글은 표를 놓을 쪽을 행의 높이가 아니라 이 자리로 정한다 — 26pt 행에 50pt 글자가
    /// 들었으면 50pt가 남아야 놓는다(12.30 실측). 캡션이 없는 표도 같지만 우리는 종전대로 행의 높이만 본다.
    static func drawnBottom(of row: HwpTableRowFrame, countingMergedCells: Bool = true) -> CGFloat {
        var bottom = row.rowFrame.maxY
        for cell in row.cells where countingMergedCells || cell.rowSpan <= 1 {
            if cell.rowSpan > 1 {
                bottom = max(bottom, cell.cellFrame.maxY)
            }
            for paragraph in cell.paragraphs {
                let line = drawnBottom(of: paragraph)
                // 저장된 행 높이와 우리 줄 높이의 소수점 차이는 보지 않는다.
                bottom = line > bottom + 0.5 ? line : bottom
            }
            for nested in cell.nestedTables where !nested.isOverlay {
                let line = drawnRect(of: nested).maxY
                bottom = line > bottom + 0.5 ? line : bottom
            }
        }
        return bottom
    }

    /// 칸에 든 표와 캡션의 자리. 글자처럼 취급하지 않는 표는 제 칸 아래로 나간 줄까지다. 한글이 그렇다 — 26pt 안쪽
    /// 표의 첫 줄에 50pt 글자가 있으면, 그런 표는 50pt가 남은 쪽에만 놓고 글자처럼 취급한 표는 26pt만 남아도
    /// 놓는다(12.30 실측).
    static func drawnRect(of nested: HwpNestedTableFrame) -> CGRect {
        var rect = nested.boxRect
        guard !nested.isTreatedAsChar else { return rect }
        let bottom = nested.table.rows.reduce(rect.maxY) { max($0, nested.rect.minY + drawnBottom(of: $1)) }
        rect.size.height = bottom > rect.maxY + 0.5 ? bottom - rect.minY : rect.height
        return rect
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
            cell.nestedTables.map(drawnRect(of:))
                + cell.paragraphs.filter { $0.frame.lines.count <= 1 && $0.rect.height > 0 }
                .map(singleLineRect(of:))
        }
    }

    /// 행에서 가장 먼저 끝나는 줄이나 개체의 아래. 이보다 높은 절단선 위에는 온전히 놓이는 것이 없다. 개체의 글자만
    /// 있는 줄은 그 개체로 센다 — 표를 문단 아래에 쌓으면 그 줄에는 아무것도 보이지 않는다. 빈 줄도 보이지 않으므로,
    /// 행에 다른 것이 없을 때만 센다.
    private static func firstContentBottom(of row: HwpTableRowFrame) -> CGFloat {
        var lowest = CGFloat.greatestFiniteMagnitude
        var blankLowest = lowest
        for cell in row.cells {
            for paragraph in cell.paragraphs {
                if let bottom = firstVisibleLineBottom(of: paragraph) {
                    lowest = min(lowest, bottom)
                } else if !paragraph.attributedString.string.contains("\u{FFFC}") {
                    blankLowest = min(blankLowest, paragraph.rect.minY + firstLineHeight(of: paragraph))
                }
            }
            for nested in cell.nestedTables {
                lowest = min(lowest, drawnRect(of: nested).maxY)
            }
            let objects = cell.images.map(\.rect) + cell.shapes.map(\.rect) + cell.textboxes.map(\.rect)
            lowest = objects.map(\.maxY).reduce(lowest, min)
        }
        return lowest < .greatestFiniteMagnitude ? lowest : blankLowest
    }

    /// 글이 보이는 첫 줄의 아래. 글이 없는 문단이면 nil이다. 마지막 줄의 줄 간격은 세지 않는다 — 표를 그 줄 바로
    /// 아래에 쌓으므로, 표 위의 절단선이 그 간격을 지난다(`visibleRect`).
    private static func firstVisibleLineBottom(of paragraph: HwpLaidOutParagraph) -> CGFloat? {
        let text = paragraph.attributedString.string as NSString
        let firstBottom = paragraph.rect.minY + firstLineHeight(of: paragraph)
        let lastBottom = visibleRect(of: paragraph, besideCaptionedTable: true).maxY
        var bottom = paragraph.rect.minY
        for (index, (line, advance)) in zip(paragraph.frame.lines, lineAdvances(of: paragraph)).enumerated() {
            bottom = min(bottom + advance, lastBottom)
            let range = NSIntersectionRange(line.attributedRange, NSRange(location: 0, length: text.length))
            if !HwpTableLayout.PlacedCellContent.isBlank(text.substring(with: range)) {
                return index == 0 ? firstBottom : bottom
            }
        }
        // 줄에 들지 않은 글은 첫 줄로 본다.
        return HwpTableLayout.PlacedCellContent.isBlank(text as String) ? nil : firstBottom
    }

    /// 캡션이 있는 안쪽 표가 있는 행을 가르고 나니 아래 조각에 칸의 안쪽 여백만 남았는가. 그러면 행을 거기서
    /// 끝낸다 — 남기면 다음 쪽에 빈 띠만 놓인다. 더 보낼 곳이 없는 표가 절단선을 넘은 채 위 조각에 남을 때도
    /// 그렇다. 내용이 가장 많은 칸에도 여백 위에 빈자리가 있으면 행의 저작 높이이므로 남긴다. 빈자리는 그 칸의 내용과
    /// 여백으로 잰다 — 다른 칸의 것을 섞으면 남은 저작 높이를 여백으로 친다.
    static func leavesOnlyPadding(
        of row: HwpTableRowFrame,
        in fragments: (top: HwpTableRowFrame, bottom: HwpTableRowFrame)
    ) -> Bool {
        guard row.keepsPiecesWhole, fragments.bottom.cells.allSatisfy({ cell in
            cell.rowSpan <= 1 && cell.paragraphs.isEmpty && cell.nestedTables.isEmpty
                && cell.images.isEmpty && cell.shapes.isEmpty && cell.textboxes.isEmpty
        }) else { return false }
        guard let fewest = row.cells.map(\.splitContext.blank).min(), fewest > fitTolerance else { return true }
        return row.cells.filter { $0.splitContext.blank <= fewest + fitTolerance }.allSatisfy { cell in
            // 글 앞·뒤로 놓여 칸의 자리를 쓰지 않는 표는 행보다 아래로 나가도 행의 높이와 무관하다.
            let bottom = cell.nestedTables.filter { !$0.isOverlay }.map(\.boxRect.maxY)
                .reduce(fragments.top.rowFrame.maxY, max)
            return row.rowFrame.maxY - bottom - cell.splitContext.padding <= fitTolerance
        }
    }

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
