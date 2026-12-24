import CoreGraphics
import CoreHwp
import Foundation

/// 줄 단위 캐럿 이동.
///
/// 이동은 **문단 목록**(구역 본문 또는 셀 하나)을 따라간다. 본문에서는 표를 건너뛴다 — 표는 문단에
/// 달린 개체라 줄 순서에 들지 않는다. 셀에서는 그 셀의 줄을 다 지난 뒤 같은 표의 위·아래 칸으로,
/// 표의 끝에서는 표를 품은 문단 쪽으로 나간다.
extension HwpEditorTextLocator {
    package enum VerticalDirection: Hashable, Sendable {
        case up
        case down
    }

    /// 한 줄 위·아래의 캐럿. `preferredX`는 이동을 시작한 캐럿의 x다 — 짧은 줄을 지나도 원래 열로
    /// 돌아오도록 호출자가 들고 있는다. 더 갈 줄이 없으면 nil.
    package func caret(
        from caret: HwpEditorCaret, moving direction: VerticalDirection, preferredX: CGFloat
    ) -> HwpEditorCaret? {
        guard var line = lineLocation(of: caret) else { return nil }
        while let next = location(after: line, direction, preferredX: preferredX) {
            // 번호 라벨만 있는 줄에는 캐럿이 못 서고 라벨 뒤, 곧 떠나온 줄로 되돌아온다 — 그런 줄은
            // 지나간다.
            if let found = self.caret(next, atX: preferredX), lineLocation(of: found) == next {
                return found
            }
            line = next
        }
        return nil
    }

    /// 캐럿이 선 줄의 처음. 문단 첫 줄에서는 번호 라벨 뒤다.
    package func lineStart(of caret: HwpEditorCaret) -> HwpEditorCaret? {
        guard let location = lineLocation(of: caret), let line = line(at: location) else {
            return nil
        }
        return normalized(location, offset: line.stringRange.location, affinity: .downstream)
    }

    /// 캐럿이 선 줄의 끝. 접힌 줄이면 다음 줄 머리와 같은 자리라 affinity가 `.upstream`이다.
    package func lineEnd(of caret: HwpEditorCaret) -> HwpEditorCaret? {
        guard let location = lineLocation(of: caret), let line = line(at: location) else {
            return nil
        }
        let text = geometry.units(forPage: location.pageIndex)[location.unitOrdinal]
            .attributedString
        let lines = geometry.drawnLines(
            pageIndex: location.pageIndex, unitOrdinal: location.unitOrdinal
        )
        let end = HwpSelectionGeometry.editorEnd(of: line, in: text)
        return normalized(
            location, offset: end,
            affinity: HwpSelectionGeometry.editorAffinity(
                at: end, inLine: location.lineIndex, of: lines, text: text
            )
        )
    }

    // MARK: 줄 찾기

    func lineLocation(of caret: HwpEditorCaret) -> LineLocation? {
        let position = caret.position
        guard let ordinal = geometry.unitOrdinal(of: position) else { return nil }
        let lines = geometry.drawnLines(pageIndex: position.pageIndex, unitOrdinal: ordinal)
        let text = geometry.units(forPage: position.pageIndex)[ordinal].attributedString
        return LineLocation(
            pageIndex: position.pageIndex, unitOrdinal: ordinal,
            lineIndex: HwpSelectionGeometry.editorLineIndex(
                in: lines, text: text, offset: position.characterOffset, affinity: caret.affinity
            )
        )
    }

    private func line(at location: LineLocation) -> HwpDrawnLine? {
        let lines = geometry.drawnLines(
            pageIndex: location.pageIndex, unitOrdinal: location.unitOrdinal
        )
        return lines.indices.contains(location.lineIndex) ? lines[location.lineIndex] : nil
    }

    private func location(
        after start: LineLocation, _ direction: VerticalDirection, preferredX: CGFloat
    ) -> LineLocation? {
        let step = direction == .down ? 1 : -1
        let count = geometry.drawnLines(
            pageIndex: start.pageIndex, unitOrdinal: start.unitOrdinal
        ).count
        if (0 ..< count).contains(start.lineIndex + step) {
            return LineLocation(
                pageIndex: start.pageIndex, unitOrdinal: start.unitOrdinal,
                lineIndex: start.lineIndex + step
            )
        }
        guard let path = geometry.units(forPage: start.pageIndex)[start.unitOrdinal].paragraphPath,
              let paragraph = laidOutParagraph(at: path, near: start.pageIndex),
              let fragment = paragraph.fragments.firstIndex(where: {
                  $0.pageIndex == start.pageIndex && $0.unitOrdinal == start.unitOrdinal
              })
        else { return nil }
        if paragraph.fragments.indices.contains(fragment + step) {
            return edgeLine(of: paragraph.fragments[fragment + step], entering: direction)
        }
        return location(leaving: paragraph.editPath, from: start, direction, preferredX: preferredX)
    }

    /// 문단을 벗어난 다음 줄 — 같은 목록의 이웃 문단, 이웃 칸, 표를 품은 목록의 차례로 찾는다.
    private func location(
        leaving editPath: HwpEditPath,
        from start: LineLocation,
        _ direction: VerticalDirection,
        preferredX: CGFloat
    ) -> LineLocation? {
        var path = editPath
        while true {
            if let next = neighborParagraph(of: path, direction, near: start.pageIndex) {
                return next
            }
            guard !path.steps.isEmpty else { return nil }
            if let next = neighborCell(
                of: path, direction, near: start.pageIndex, preferredX: preferredX
            ) {
                return next
            }
            path.steps.removeLast()
            if let next = hostLine(of: path, from: start, direction) {
                return next
            }
        }
    }

    /// 같은 목록의 이웃 문단에서 처음 만나는 줄. 그려지지 않은 문단은 건너뛴다.
    private func neighborParagraph(
        of path: HwpEditPath, _ direction: VerticalDirection, near page: Int
    ) -> LineLocation? {
        var current = path
        // 숨은 문단이 길게 이어진 문서에서 한 번의 키 입력이 끝없이 찾지 않게 한다.
        for _ in 0 ..< 256 {
            guard let next = sibling(of: current, direction) else { return nil }
            if let found = edgeLine(of: next, entering: direction, near: page) {
                return found
            }
            current = next
        }
        return nil
    }

    private func sibling(of path: HwpEditPath, _ direction: VerticalDirection) -> HwpEditPath? {
        let step = direction == .down ? 1 : -1
        let next = path.sibling(at: path.indexInList + step)
        if paragraph(at: next) != nil {
            return next
        }
        guard path.steps.isEmpty else { return nil }
        var section = path.section + step
        while sections.indices.contains(section), sections[section].paragraph.isEmpty {
            section += step
        }
        guard sections.indices.contains(section) else { return nil }
        let index = direction == .down ? 0 : sections[section].paragraph.count - 1
        return HwpEditPath(section: section, paragraph: index)
    }

    /// 같은 표에서 바로 아래(위) 줄의 칸 가운데 `preferredX`에 가장 가까운 칸.
    private func neighborCell(
        of path: HwpEditPath, _ direction: VerticalDirection, near page: Int, preferredX: CGFloat
    ) -> LineLocation? {
        var host = path
        guard let step = host.steps.popLast(),
              let table = paragraph(at: host).flatMap({ Self.table(in: $0, control: step.control) }),
              table.cellArray.indices.contains(step.cell),
              let current = table.cellArray[step.cell].header.cellProperty
        else { return nil }
        let top = Int(current.rowAddress)
        let bottom = top + max(1, Int(current.rowSpan))
        let rows = table.cellArray.map { cell -> Range<Int>? in
            cell.header.cellProperty.map {
                Int($0.rowAddress) ..< Int($0.rowAddress) + max(1, Int($0.rowSpan))
            }
        }
        let columns = table.cellArray.map { cell -> Range<Int>? in
            cell.header.cellProperty.map {
                Int($0.columnAddress) ..< Int($0.columnAddress) + max(1, Int($0.columnSpan))
            }
        }
        let currentColumns = columns[step.cell] ?? 0 ..< 0
        // 그려지지 않은 줄은 건너뛰되, 다음에 볼 줄은 언제나 실제 칸이 있는 줄이다.
        var row = direction == .down ? bottom : top - 1
        while true {
            let cells = rows.indices.filter { $0 != step.cell && rows[$0]?.contains(row) == true }
            let candidates = cells.compactMap { cell -> CellCandidate? in
                let count = table.cellArray[cell].paragraphArray.count
                guard count > 0 else { return nil }
                var target = host
                target.steps.append(.init(
                    control: step.control, cell: cell,
                    paragraph: direction == .down ? 0 : count - 1
                ))
                return edgeLine(of: target, entering: direction, near: page).map {
                    CellCandidate(
                        line: $0, distance: horizontalDistance(of: $0, to: preferredX),
                        isSameColumn: columns[cell]?.overlaps(currentColumns) == true
                    )
                }
            }
            if let nearest = Self.nearest(in: candidates) {
                return nearest
            }
            let spans = rows.compactMap { $0 }
            let next: Int? = if direction == .down {
                spans.map(\.lowerBound).filter { $0 > row }.min()
            } else {
                spans.map { $0.upperBound - 1 }.filter { $0 < row }.max()
            }
            guard let next else { return nil }
            row = next
        }
    }

    private struct CellCandidate {
        let line: LineLocation
        let distance: CGFloat
        let isSameColumn: Bool
    }

    /// 가로로 가장 가까운 칸. 여백 없는 칸의 머리는 왼쪽 칸의 끝과 같은 x라 거리가 같으므로, 그때는
    /// 떠난 칸과 같은 열을 고른다.
    private static func nearest(in candidates: [CellCandidate]) -> LineLocation? {
        candidates.min {
            ($0.distance, $0.isSameColumn ? 0 : 1) < ($1.distance, $1.isSameColumn ? 0 : 1)
        }?.line
    }

    private func horizontalDistance(of location: LineLocation, to x: CGFloat) -> CGFloat {
        let rect = geometry.units(forPage: location.pageIndex)[location.unitOrdinal].rect
        return max(rect.minX - x, x - rect.maxX, 0)
    }

    /// 표를 품은 문단의 줄 가운데 표를 나와 처음 만나는 줄 — 품은 문단의 글줄은 표의 앞에도
    /// 뒤에도 놓일 수 있어 화면의 자리로 가른다.
    private func hostLine(
        of path: HwpEditPath, from start: LineLocation, _ direction: VerticalDirection
    ) -> LineLocation? {
        guard let host = paragraphPath(for: path),
              let paragraph = laidOutParagraph(at: host, near: start.pageIndex),
              let current = line(at: start)
        else { return nil }
        let fragments = direction == .down
            ? paragraph.fragments : paragraph.fragments.reversed()
        for fragment in fragments {
            let lines = geometry.drawnLines(
                pageIndex: fragment.pageIndex, unitOrdinal: fragment.unitOrdinal
            )
            let indices = direction == .down ? Array(lines.indices) : lines.indices.reversed()
            for index in indices {
                let line = lines[index]
                let isPast = switch direction {
                case .down:
                    (fragment.pageIndex, line.boxTop + 0.5)
                        >= (start.pageIndex, current.boxTop + current.boxHeight)
                case .up:
                    (fragment.pageIndex, line.boxTop + line.boxHeight - 0.5)
                        <= (start.pageIndex, current.boxTop)
                }
                if isPast {
                    return LineLocation(
                        pageIndex: fragment.pageIndex, unitOrdinal: fragment.unitOrdinal,
                        lineIndex: index
                    )
                }
            }
        }
        return nil
    }

    private func edgeLine(
        of path: HwpEditPath, entering direction: VerticalDirection, near page: Int
    ) -> LineLocation? {
        guard let paragraph = paragraphPath(for: path).flatMap({
            laidOutParagraph(at: $0, near: page)
        }), let fragment = direction == .down
            ? paragraph.fragments.first : paragraph.fragments.last
        else { return nil }
        return edgeLine(of: fragment, entering: direction)
    }

    private func edgeLine(
        of fragment: Fragment, entering direction: VerticalDirection
    ) -> LineLocation {
        let count = geometry.drawnLines(
            pageIndex: fragment.pageIndex, unitOrdinal: fragment.unitOrdinal
        ).count
        return LineLocation(
            pageIndex: fragment.pageIndex, unitOrdinal: fragment.unitOrdinal,
            lineIndex: direction == .down ? 0 : max(0, count - 1)
        )
    }
}
