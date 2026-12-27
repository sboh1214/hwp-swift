import CoreHwp
import Foundation

/// 화면의 글자 자리(`HwpTextPosition`)와 모델의 글자 자리(`HwpEditPosition`)를 오가는 조회기.
///
/// 조판 한 벌에 하나를 만들어 쓰고 다시 조판하면 버린다 — 화면 자리는 조판마다 바뀌고 모델
/// 자리는 그렇지 않으므로, 편집기는 캐럿을 모델 자리로 들고 있다가 여기서 화면 자리를 얻는다.
/// `sections`는 그 조판이 받은 배열(`HwpFile.displaySectionArray`)과 같아야 한다.
///
/// 본문 문단과 표 셀 문단(중첩 표 포함)만 다룬다. 각주·글상자·메모·쪽 머리말, 그리고 다음 쪽에
/// 되풀이된 제목 행은 nil이다. 화면의 조각이 모델 문단의 조판 문자열과 다르면(조판과 `sections`가
/// 어긋난 상태) 엉뚱한 글자를 고치는 대신 역시 nil을 준다.
///
/// 쪽마다 처음 필요할 때 색인하고 문단이 놓인 쪽은 힌트 쪽부터 찾으므로, 1,030쪽 문서에서도
/// 캐럿 하나를 찾는 데 문서를 훑지 않는다. 공유 캐시라 한 스레드(메인)에서만 쓴다.
package final class HwpEditorTextLocator {
    package let geometry: HwpSelectionGeometry
    let sections: [CoreHwp.HwpSection]
    private let builder: HwpTextRunBuilder
    private let index: HwpIndex
    /// `sections`로 조판된 쪽들. nil이면 모든 쪽이다. 나머지 쪽에는 옛 문단 번호가 새겨져 있어 그
    /// 쪽까지 뒤지면 다른 문단을 같은 문단의 조각으로 본다.
    let pages: IndexSet?
    private lazy var numbering = HwpParagraphNumbering.generate(sections: sections, index: index)

    /// 지금까지 색인한 쪽 — 테스트가 "문서를 훑지 않는다"를 여기서 센다.
    private(set) var pageIndexes: [Int: PageIndex] = [:]
    private var laidOutParagraphs: [HwpParagraphPath: LaidOutParagraph] = [:]
    /// 표(품은 문단의 경로 + 컨트롤 서수) → 셀마다 첫 문단의 자식 서수. 셀이 많은 표에서 단위마다
    /// 접두 합을 다시 세지 않게 한다.
    private var cellOffsets: [HwpParagraphPath: [Int]] = [:]

    /// - Parameter numbering: 조판이 쓴 번호 표 (`HwpPaginator.paragraphNumbering`). nil이면
    ///   처음 필요할 때 같은 입력으로 만든다.
    package init(
        geometry: HwpSelectionGeometry,
        sections: [CoreHwp.HwpSection],
        index: HwpIndex,
        fontResolver: HwpFontResolver,
        numbering: HwpParagraphNumbering? = nil,
        pages: IndexSet? = nil
    ) {
        self.pages = pages
        self.geometry = geometry
        self.sections = sections
        self.index = index
        builder = HwpTextRunBuilder(index: index, fontResolver: fontResolver)
        if let numbering {
            self.numbering = numbering
        }
    }

    // MARK: 자리 변환

    /// 화면 자리 → 모델 자리. 편집할 수 없는 글자면 nil.
    package func editPosition(for position: HwpTextPosition) -> HwpEditPosition? {
        guard let ordinal = geometry.unitOrdinal(of: position),
              let path = editablePath(pageIndex: position.pageIndex, unitOrdinal: ordinal),
              let paragraph = laidOutParagraph(at: path, near: position.pageIndex),
              let fragment = paragraph.fragments.first(where: {
                  $0.pageIndex == position.pageIndex && $0.unitOrdinal == ordinal
              })
        else { return nil }
        let output = fragment.output.lowerBound
            + min(max(position.characterOffset, 0), fragment.output.count)
        return HwpEditPosition(
            path: paragraph.editPath, offset: paragraph.map.wcharOffset(forOutput: output)
        )
    }

    /// 모델 자리 → 화면 자리. `nearPage`는 캐럿이 있던 쪽처럼 가까울 것으로 보이는 쪽이다.
    ///
    /// 문단이 쪽·단에 걸쳐 나뉜 경계에서는 `affinity`가 앞 조각의 끝과 뒤 조각의 처음을 가른다.
    /// 한 줄 끝(10) 뒤는 언제나 뒤 조각이다. 그려지지 않은 문단이면 nil.
    package func textPosition(
        for position: HwpEditPosition,
        affinity: HwpCaretAffinity = .downstream,
        nearPage: Int? = nil
    ) -> HwpTextPosition? {
        guard let path = paragraphPath(for: position.path),
              let paragraph = laidOutParagraph(at: path, near: nearPage)
        else { return nil }
        let output = paragraph.map.outputOffset(forWchar: position.offset)
        guard let fragment = paragraph.fragment(containing: output, affinity: affinity) else {
            return nil
        }
        return textPosition(in: fragment, at: output - fragment.output.lowerBound)
    }

    /// 조각 안 자리 → 화면 자리 (범위 밖이면 가까운 끝).
    func textPosition(in fragment: Fragment, at offset: Int) -> HwpTextPosition {
        let unit = unit(of: fragment)
        return HwpTextPosition(
            pageIndex: fragment.pageIndex,
            blockIndex: unit.blockIndex,
            unitIndex: unit.unitIndex,
            characterOffset: min(max(offset, 0), fragment.output.count)
        )
    }

    func unit(of fragment: Fragment) -> HwpTextUnit {
        geometry.units(forPage: fragment.pageIndex)[fragment.unitOrdinal]
    }

    /// 문단의 글자가 놓인 쪽의 범위 — 바뀐 문단만 다시 그리거나 캐럿 쪽으로 스크롤할 때 쓴다.
    package func pageRange(of path: HwpEditPath, nearPage: Int? = nil) -> ClosedRange<Int>? {
        guard let paragraphPath = paragraphPath(for: path),
              let fragments = laidOutParagraph(at: paragraphPath, near: nearPage)?.fragments,
              let first = fragments.first, let last = fragments.last
        else { return nil }
        return min(first.pageIndex, last.pageIndex) ... max(first.pageIndex, last.pageIndex)
    }

    /// 그려진 문단의 대응표.
    package func sourceMap(of path: HwpEditPath, nearPage: Int? = nil) -> HwpTextSourceMap? {
        paragraphPath(for: path).flatMap { laidOutParagraph(at: $0, near: nearPage)?.map }
    }
}

// MARK: - 문단 경로

package extension HwpEditorTextLocator {
    /// 조판의 경로(자식 서수) → 편집기의 경로(셀·셀 안 문단). 표가 아닌 컨테이너를 지나거나
    /// 모델에 없는 문단이면 nil.
    func editPath(for path: HwpParagraphPath) -> HwpEditPath? {
        var result = HwpEditPath(
            section: path.paragraph.sectionIndex, paragraph: path.paragraph.paragraphIndex
        )
        guard var paragraph = topLevelParagraph(section: result.section, index: result.paragraph)
        else { return nil }
        var host = HwpParagraphPath(paragraph: path.paragraph)
        for step in path.steps {
            guard let table = Self.table(in: paragraph, control: step.controlIndex) else {
                return nil
            }
            // 셀마다 첫 문단의 서수가 오름차순이라 `childIndex` 이하인 마지막 셀이 그 셀이다
            // (문단 없는 셀은 다음 셀과 값이 같아 저절로 지나친다).
            let offsets = cellOffsets(of: table, host: host, control: step.controlIndex)
            let cell = Self.lastIndex(in: offsets, notAfter: step.childIndex)
            guard let cell, table.cellArray.indices.contains(cell) else { return nil }
            let child = step.childIndex - offsets[cell]
            guard table.cellArray[cell].paragraphArray.indices.contains(child) else { return nil }
            paragraph = table.cellArray[cell].paragraphArray[child]
            result.steps.append(.init(control: step.controlIndex, cell: cell, paragraph: child))
            host = host.appending(controlIndex: step.controlIndex, childIndex: step.childIndex)
        }
        return result
    }

    /// 편집기의 경로 → 조판의 경로. 모델에 없는 문단이면 nil.
    func paragraphPath(for path: HwpEditPath) -> HwpParagraphPath? {
        guard var paragraph = topLevelParagraph(section: path.section, index: path.paragraph)
        else { return nil }
        var result = HwpParagraphPath(sectionIndex: path.section, paragraphIndex: path.paragraph)
        for step in path.steps {
            guard let table = Self.table(in: paragraph, control: step.control),
                  table.cellArray.indices.contains(step.cell),
                  table.cellArray[step.cell].paragraphArray.indices.contains(step.paragraph)
            else { return nil }
            let offsets = cellOffsets(of: table, host: result, control: step.control)
            paragraph = table.cellArray[step.cell].paragraphArray[step.paragraph]
            result = result.appending(
                controlIndex: step.control, childIndex: offsets[step.cell] + step.paragraph
            )
        }
        return result
    }

    func paragraph(at path: HwpEditPath) -> CoreHwp.HwpParagraph? {
        var paragraph = topLevelParagraph(section: path.section, index: path.paragraph)
        for step in path.steps {
            guard let table = paragraph.flatMap({ Self.table(in: $0, control: step.control) }),
                  table.cellArray.indices.contains(step.cell),
                  table.cellArray[step.cell].paragraphArray.indices.contains(step.paragraph)
            else { return nil }
            paragraph = table.cellArray[step.cell].paragraphArray[step.paragraph]
        }
        return paragraph
    }

    internal func topLevelParagraph(section: Int, index: Int) -> CoreHwp.HwpParagraph? {
        guard sections.indices.contains(section),
              sections[section].paragraph.indices.contains(index)
        else { return nil }
        return sections[section].paragraph[index]
    }

    internal static func table(
        in paragraph: CoreHwp.HwpParagraph, control: Int
    ) -> CoreHwp.HwpTable? {
        guard let controls = paragraph.ctrlHeaderArray, controls.indices.contains(control),
              case let .table(table) = controls[control]
        else { return nil }
        return table
    }

    private func cellOffsets(
        of table: CoreHwp.HwpTable, host: HwpParagraphPath, control: Int
    ) -> [Int] {
        let key = host.appending(controlIndex: control, childIndex: 0)
        if let cached = cellOffsets[key] {
            return cached
        }
        let offsets = HwpNumberingScope.tableCellOffsets(of: table)
        cellOffsets[key] = offsets
        return offsets
    }

    private static func lastIndex(in sorted: [Int], notAfter value: Int) -> Int? {
        var low = 0
        var high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] <= value {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low > 0 ? low - 1 : nil
    }
}

// MARK: - 쪽 색인

extension HwpEditorTextLocator {
    /// 쪽 하나에서 편집할 수 있는 단위의 색인.
    struct PageIndex {
        var ordinals: [HwpParagraphPath: [Int]] = [:]
        /// 이 쪽의 모든 글(편집할 수 없는 글까지)과 그 단위. 쪽이 글을 붙들고 있으므로 신원이 겹치지 않는다.
        var textOrdinals: [ObjectIdentifier: Int] = [:]
        /// 단위마다 줄이 제 자리 옆과 아래로 나가는 만큼 (`linesOutsideRect(ofUnit:page:at:)`). 물은 것만 있다.
        fileprivate var linesOutsideRect: [Int: CGSize] = [:]
        /// 이 쪽에 걸린 최상위 문단의 앞뒤 끝 — 문단이 놓인 쪽을 이진 탐색하는 열쇠
        var first: HwpParagraphKey?
        var last: HwpParagraphKey?
    }

    func pageIndex(_ page: Int) -> PageIndex {
        if let cached = pageIndexes[page] {
            return cached
        }
        var result = PageIndex()
        guard pages?.contains(page) != false else { return result }
        for (ordinal, unit) in geometry.units(forPage: page).enumerated() {
            result.textOrdinals[ObjectIdentifier(unit.attributedString)] = ordinal
            guard let path = unit.paragraphPath, !isClone(unit), editPath(for: path) != nil else {
                continue
            }
            result.ordinals[path, default: []].append(ordinal)
            let key = path.paragraph
            result.first = result.first.map { Self.precedes(key, $0) ? key : $0 } ?? key
            result.last = result.last.map { Self.precedes($0, key) ? key : $0 } ?? key
        }
        pageIndexes[page] = result
        return result
    }

    /// 단위의 줄이 제 자리 옆과 아래로 나가는 만큼. 저장된 높이로 놓인 본문 문단은 우리 줄이 더 많으면 아래로 나간다.
    /// 조판해야 알므로 단위마다 한 번만 재고, 글자가 점보다 아래에서 시작하는 단위는 재지 않는다.
    func linesOutsideRect(ofUnit ordinal: Int, page: Int, at point: CGPoint) -> CGSize {
        if let known = pageIndex(page).linesOutsideRect[ordinal] {
            return known
        }
        let unit = geometry.units(forPage: page)[ordinal]
        let rect = unit.rect
        guard HwpHitTester.textBounds(rect, of: unit.attributedString).minY <= point.y else { return .zero }
        let bounds = geometry.drawnLines(pageIndex: page, unitOrdinal: ordinal).reduce(rect) {
            $0.union($1.selectionRect)
        }
        let outside = CGSize(
            width: max(bounds.maxX - rect.maxX, rect.minX - bounds.minX), height: bounds.maxY - rect.maxY
        )
        pageIndexes[page]?.linesOutsideRect[ordinal] = outside
        return outside
    }

    private func editablePath(pageIndex page: Int, unitOrdinal: Int) -> HwpParagraphPath? {
        guard let path = geometry.units(forPage: page)[unitOrdinal].paragraphPath,
              pageIndex(page).ordinals[path]?.contains(unitOrdinal) == true
        else { return nil }
        return path
    }

    private func isClone(_ unit: HwpTextUnit) -> Bool {
        HwpSelectionGeometry.isRepeatedHeaderClone(unit.attributedString)
    }

    static func precedes(_ lhs: HwpParagraphKey, _ rhs: HwpParagraphKey) -> Bool {
        (lhs.sectionIndex, lhs.paragraphIndex) < (rhs.sectionIndex, rhs.paragraphIndex)
    }

    /// 문단이 놓인 쪽 하나. 힌트 쪽과 그 둘레를 먼저 보고(편집은 캐럿을 한두 쪽만 옮긴다), 없으면
    /// 쪽마다의 문단 범위로 이진 탐색한다.
    private func page(containing path: HwpParagraphPath, near hint: Int?) -> Int? {
        let count = geometry.document.pages.count
        let contains = { (page: Int) in
            page >= 0 && page < count && self.pageIndex(page).ordinals[path] != nil
        }
        if let hint {
            let center = min(max(hint, 0), count)
            for distance in 0 ... 2 {
                if let page = [center - distance, center + distance].first(where: contains) {
                    return page
                }
            }
        }
        let lower = firstPage(reaching: path.paragraph, count: count)
        var page = lower
        while page < count {
            if contains(page) {
                return page
            }
            if let first = pageIndex(page).first, Self.precedes(path.paragraph, first) {
                break
            }
            page += 1
        }
        // 뒤 쪽으로 밀린 떠 있는 표는 문단 순서와 쪽 순서가 어긋난다 — 가까운 쪽만 더 본다.
        let radius = 8
        return (max(0, lower - radius) ..< min(count, page + radius)).first(where: contains)
    }

    /// 마지막 문단이 `key`이거나 그 뒤인 첫 쪽. 글자가 없는 쪽은 뒤 쪽의 값을 빌린다.
    private func firstPage(reaching key: HwpParagraphKey, count: Int) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            var probe = middle
            while probe < high, pageIndex(probe).last == nil {
                probe += 1
            }
            if probe < high, let last = pageIndex(probe).last, Self.precedes(last, key) {
                low = probe + 1
            } else {
                high = middle
            }
        }
        return low
    }
}

// MARK: - 놓인 문단

extension HwpEditorTextLocator {
    /// 문단의 조각 하나 — 화면의 텍스트 단위와, 그것이 문단 조판 문자열에서 차지한 범위.
    struct Fragment: Hashable {
        let pageIndex: Int
        let unitOrdinal: Int
        let output: Range<Int>
    }

    /// 화면에 놓인 문단 하나.
    struct LaidOutParagraph {
        let path: HwpParagraphPath
        let editPath: HwpEditPath
        let map: HwpTextSourceMap
        /// 문서 순서 (비어 있지 않다)
        let fragments: [Fragment]

        /// `output` 자리를 담은 조각. 조각 사이에 그려지지 않은 글자가 있으면 가까운 조각이다.
        func fragment(containing output: Int, affinity: HwpCaretAffinity) -> Fragment? {
            let candidates = fragments.filter {
                $0.output.lowerBound <= output && output <= $0.output.upperBound
            }
            guard let first = candidates.first, let last = candidates.last else {
                return fragments.min {
                    Self.distance(output, to: $0.output) < Self.distance(output, to: $1.output)
                }
            }
            guard affinity == .upstream, !followsForcedBreak(output) else { return last }
            return first
        }

        private func followsForcedBreak(_ output: Int) -> Bool {
            let text = map.outputText as NSString
            guard output > 0, output <= text.length else { return false }
            return HwpLineAdvance.isParagraphSeparator(text.character(at: output - 1))
        }

        private static func distance(_ offset: Int, to range: Range<Int>) -> Int {
            max(range.lowerBound - offset, offset - range.upperBound, 0)
        }
    }

    func laidOutParagraph(at path: HwpParagraphPath, near hint: Int?) -> LaidOutParagraph? {
        if let cached = laidOutParagraphs[path] {
            return cached
        }
        guard let page = page(containing: path, near: hint), let editPath = editPath(for: path),
              let paragraph = paragraph(at: editPath)
        else { return nil }
        let units = drawnUnits(of: path, around: page)
        let map = HwpTextSourceMap(
            paragraph: paragraph, builder: builder,
            controlReplacements: Self.drawnReplacements(in: units.map(\.text)),
            // 번호 표는 문서 전체를 훑어 만든다 — 라벨이 그려진 문단에서만 찾는다.
            number: units.first.flatMap {
                HwpTextRunBuilder.numberingLabelLength(of: $0.text) > 0
                    ? numbering.number(at: path) : nil
            }
        )
        guard let fragments = Self.fragments(units, in: map) else { return nil }
        let result = LaidOutParagraph(
            path: path, editPath: editPath, map: map, fragments: fragments
        )
        laidOutParagraphs[path] = result
        return result
    }

    private struct DrawnUnit {
        let pageIndex: Int
        let unitOrdinal: Int
        let text: NSAttributedString
    }

    /// 문단의 단위 전부 (문서 순서). 이어진 쪽을 양쪽으로 넓히되, 그림만 있는 쪽 하나는 건너뛴다.
    private func drawnUnits(of path: HwpParagraphPath, around page: Int) -> [DrawnUnit] {
        func units(on page: Int) -> [DrawnUnit] {
            let units = geometry.units(forPage: page)
            return (pageIndex(page).ordinals[path] ?? []).map {
                DrawnUnit(
                    pageIndex: page, unitOrdinal: $0, text: units[$0].attributedString
                )
            }
        }
        func reaches(_ page: Int) -> Bool {
            // 본문 문단은 그 문단에 달린 표만 있는 쪽을 건너 이어질 수 있다.
            guard path.isTopLevel, let first = pageIndex(page).first,
                  let last = pageIndex(page).last else { return false }
            return !Self.precedes(path.paragraph, first) && !Self.precedes(last, path.paragraph)
        }
        func collect(_ pages: some Sequence<Int>) -> [[DrawnUnit]] {
            var result: [[DrawnUnit]] = []
            var missing = 0
            for page in pages {
                let found = units(on: page)
                missing = found.isEmpty && !reaches(page) ? missing + 1 : 0
                guard missing < 2 else { break }
                result.append(found)
            }
            return result
        }
        let before = collect((0 ..< page).reversed()).reversed().flatMap { $0 }
        let after = collect(page + 1 ..< max(geometry.document.pages.count, page + 1))
        return before + units(on: page) + after.flatMap { $0 }
    }

    /// 화면에 번호로 나온 제어 문자(각주 참조·쪽 번호)의 텍스트. 번호는 조판이 정하므로 모델에서
    /// 다시 셈하지 않고 그려진 것을 읽는다. 조각 경계에 걸친 번호는 이어 붙인다.
    private static func drawnReplacements(
        in texts: [NSAttributedString]
    ) -> [Int: HwpControlMarkerReplacement] {
        var drawn: [Int: String] = [:]
        for text in texts {
            text.enumerateAttribute(
                HwpAttributedStringKey.controlIndex, in: NSRange(location: 0, length: text.length)
            ) { value, range, _ in
                guard let ordinal = (value as? NSNumber)?.intValue else { return }
                let piece = text.attributedSubstring(from: range).string
                if piece != "\u{FFFC}" {
                    drawn[ordinal, default: ""] += piece
                }
            }
        }
        return drawn.mapValues { HwpControlMarkerReplacement(text: $0) }
    }

    /// 단위들이 문단 조판 문자열에서 차지한 범위. 어느 단위라도 제 글자를 못 찾으면 nil.
    ///
    /// 자리는 분할이 남긴 표식(`sourceFragmentStart`)이다. 쪽마다 번호를 새로 매기는 각주는
    /// 분할 뒤에 번호가 바뀌므로 그 앞 번호의 길이가 달라지면 표식이 그만큼 어긋난다 — 그때는 앞
    /// 조각의 끝을 쓰고 차이를 뒤 조각에 나른다.
    private static func fragments(
        _ units: [DrawnUnit], in map: HwpTextSourceMap
    ) -> [Fragment]? {
        let text = map.outputText as NSString
        var fragments: [Fragment] = []
        var shift = 0
        var followsNumber = false
        for unit in units {
            let length = unit.text.length
            let stamped = HwpParagraphLayout.sourceFragmentStart(of: unit.text)
            var candidates = [stamped + shift, fragments.last?.output.upperBound ?? 0]
            // 번호가 든 조각 다음이면 앞 조각의 끝이 먼저다 — 같은 글자가 이어지는 문단에서는 어긋난
            // 표식 자리의 글자도 똑같아 대조로는 가려지지 않는다.
            if followsNumber {
                candidates.reverse()
            }
            followsNumber = !drawnReplacements(in: [unit.text]).isEmpty
            guard let start = candidates.first(where: {
                $0 >= 0 && $0 + length <= text.length
                    && text.compare(
                        unit.text.string, options: .literal,
                        range: NSRange(location: $0, length: length)
                    ) == .orderedSame
            }) else { return nil }
            shift = start - stamped
            fragments.append(Fragment(
                pageIndex: unit.pageIndex, unitOrdinal: unit.unitOrdinal,
                output: start ..< start + length
            ))
        }
        return fragments.isEmpty ? nil : fragments
    }
}
