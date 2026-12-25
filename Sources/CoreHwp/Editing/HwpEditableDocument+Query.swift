import Foundation

/// 선택 구간의 글자 모양. 구간 안에서 값이 갈리면 nil이다.
package struct HwpCharFormat: Hashable, Sendable {
    package var isBold: Bool?
    package var isItalic: Bool?
    package var isUnderlined: Bool?
    package var isStruckThrough: Bool?
    /// 기준 크기 (1/100 pt)
    package var baseSize: Int32?
    package var textColor: HwpColor?

    init(_ shape: HwpCharShape) {
        isBold = shape.property.isBold
        isItalic = shape.property.isItalic
        // 밑줄 종류 `center`는 취소선만 켠 글자의 저장 형태라 밑줄이 아니라 취소선이다.
        let underline = shape.property.underlineType
        isUnderlined = underline == .under || underline == .above
        isStruckThrough = shape.property.strikethrough != 0 || underline == .center
        baseSize = shape.baseSize
        textColor = shape.faceColor
    }

    mutating func intersect(_ other: HwpCharFormat) {
        func common<Value: Equatable>(_ value: Value?, _ otherValue: Value?) -> Value? {
            value == otherValue ? value : nil
        }
        isBold = common(isBold, other.isBold)
        isItalic = common(isItalic, other.isItalic)
        isUnderlined = common(isUnderlined, other.isUnderlined)
        isStruckThrough = common(isStruckThrough, other.isStruckThrough)
        baseSize = common(baseSize, other.baseSize)
        textColor = common(textColor, other.textColor)
    }
}

/// 지우기 키 하나가 지울 대상.
package enum HwpEditDeletion: Hashable, Sendable {
    case range(HwpEditRange)
    /// 표·그림 같은 개체. 실수로 통째로 지우지 않게 먼저 선택만 한다.
    case object(HwpEditRange)
    case nothing
}

package extension HwpEditableDocument {
    // MARK: 문단

    /// 주소가 가리키는 문단 모델.
    func paragraph(at path: HwpEditPath) -> HwpParagraph? {
        guard file.sectionArray.indices.contains(path.section) else {
            return nil
        }
        var list = file.sectionArray[path.section].paragraph
        var index = path.paragraph
        for step in path.steps {
            guard list.indices.contains(index),
                  let cell = list[index].tableCell(control: step.control, cell: step.cell)
            else {
                return nil
            }
            list = cell.paragraphArray
            index = step.paragraph
        }
        return list.indices.contains(index) ? list[index] : nil
    }

    /// 문단이 든 목록(구역 본문 또는 셀)의 문단 수.
    func paragraphCount(inListOf path: HwpEditPath) -> Int {
        guard let step = path.steps.last else {
            return file.sectionArray.indices.contains(path.section)
                ? file.sectionArray[path.section].paragraph.count : 0
        }
        var host = path
        host.steps.removeLast()
        return paragraph(at: host)?
            .tableCell(control: step.control, cell: step.cell)?.paragraphArray.count ?? 0
    }

    /// 문단 끝 문자를 뺀 길이.
    func length(of path: HwpEditPath) -> Int {
        paragraph(at: path)?.editLength ?? 0
    }

    /// 문서에서 캐럿이 설 수 있는 첫 자리.
    var startPosition: HwpEditPosition {
        let path = HwpEditPath(section: 0, paragraph: 0)
        return HwpEditPosition(path: path, offset: startOffset(of: path))
    }

    /// 문서 본문의 마지막 자리.
    var endPosition: HwpEditPosition {
        let section = max(0, file.sectionArray.count - 1)
        let count = file.sectionArray.last?.paragraph.count ?? 1
        let path = HwpEditPath(section: section, paragraph: max(0, count - 1))
        return HwpEditPosition(path: path, offset: endOffset(of: path))
    }

    func startOffset(of path: HwpEditPath) -> Int {
        paragraph(at: path).map { HwpCaretStops($0).first } ?? 0
    }

    func endOffset(of path: HwpEditPath) -> Int {
        paragraph(at: path).map { HwpCaretStops($0).last } ?? 0
    }

    // MARK: 이동

    /// 캐럿이 설 수 있는 자리로 맞춘다. 없는 문단이면 nil.
    func validated(_ position: HwpEditPosition) -> HwpEditPosition? {
        guard let paragraph = paragraph(at: position.path) else {
            return nil
        }
        let stops = HwpCaretStops(paragraph)
        return HwpEditPosition(path: position.path, offset: stops.nearest(to: position.offset))
    }

    /// 한 글자 앞. 문단 처음이면 앞 문단의 끝이고, 셀 처음이면 앞 셀의 끝이다.
    func position(before position: HwpEditPosition) -> HwpEditPosition? {
        guard let paragraph = paragraph(at: position.path) else {
            return nil
        }
        if let offset = HwpCaretStops(paragraph).previous(before: position.offset) {
            return HwpEditPosition(path: position.path, offset: offset)
        }
        guard let path = path(adjacentTo: position.path, forward: false) else {
            return nil
        }
        return HwpEditPosition(path: path, offset: endOffset(of: path))
    }

    /// 한 글자 뒤.
    func position(after position: HwpEditPosition) -> HwpEditPosition? {
        guard let paragraph = paragraph(at: position.path) else {
            return nil
        }
        if let offset = HwpCaretStops(paragraph).next(after: position.offset) {
            return HwpEditPosition(path: position.path, offset: offset)
        }
        guard let path = path(adjacentTo: position.path, forward: true) else {
            return nil
        }
        return HwpEditPosition(path: path, offset: startOffset(of: path))
    }

    /// 앞이나 뒤에 이어지는 문단. 구역 경계를 넘고, 셀이면 이웃 셀로 간다.
    func path(adjacentTo path: HwpEditPath, forward: Bool) -> HwpEditPath? {
        let index = path.indexInList + (forward ? 1 : -1)
        if index >= 0, index < paragraphCount(inListOf: path) {
            return path.sibling(at: index)
        }
        guard let step = path.steps.last else {
            let section = path.section + (forward ? 1 : -1)
            guard file.sectionArray.indices.contains(section) else {
                return nil
            }
            let count = file.sectionArray[section].paragraph.count
            return count > 0
                ? HwpEditPath(section: section, paragraph: forward ? 0 : count - 1) : nil
        }
        var next = path
        var cell = step.cell + (forward ? 1 : -1)
        while cell >= 0 {
            next.steps[next.steps.count - 1] = HwpEditPath.Step(
                control: step.control, cell: cell, paragraph: 0
            )
            guard isExistingCell(next) else {
                return nil
            }
            let count = paragraphCount(inListOf: next)
            if count > 0, isEditableCell(next) {
                return next.sibling(at: forward ? 0 : count - 1)
            }
            cell += forward ? 1 : -1
        }
        return nil
    }

    private func isExistingCell(_ path: HwpEditPath) -> Bool {
        cell(containing: path) != nil
    }

    private func isEditableCell(_ path: HwpEditPath) -> Bool {
        cell(containing: path)?.header.cellProperty != nil
    }

    private func cell(containing path: HwpEditPath) -> HwpTableCell? {
        guard let step = path.steps.last else {
            return nil
        }
        var host = path
        host.steps.removeLast()
        return paragraph(at: host)?.tableCell(control: step.control, cell: step.cell)
    }

    /// 캐럿에서 지우기 키를 눌렀을 때 지울 대상.
    func deletion(from position: HwpEditPosition, forward: Bool) -> HwpEditDeletion {
        guard let paragraph = paragraph(at: position.path) else {
            return .nothing
        }
        let clusters = HwpCaretStops(paragraph).clusters
        let cluster = forward
            ? clusters.first { $0.range.lowerBound >= position.offset }
            : clusters.last { $0.range.upperBound <= position.offset }
        if let cluster {
            let range = HwpEditRange(
                start: HwpEditPosition(path: position.path, offset: cluster.range.lowerBound),
                end: HwpEditPosition(path: position.path, offset: cluster.range.upperBound)
            )
            return cluster.isObject ? .object(range) : .range(range)
        }
        // 문단 경계 — 같은 목록 안에서만 합친다. 구역과 셀의 경계는 지워지지 않는다.
        let index = position.path.indexInList + (forward ? 1 : -1)
        guard index >= 0, index < paragraphCount(inListOf: position.path) else {
            return .nothing
        }
        let other = position.path.sibling(at: index)
        return .range(forward
            ? HwpEditRange(
                start: HwpEditPosition(path: position.path, offset: length(of: position.path)),
                end: HwpEditPosition(path: other, offset: 0)
            )
            : HwpEditRange(
                start: HwpEditPosition(path: other, offset: length(of: other)),
                end: HwpEditPosition(path: position.path, offset: 0)
            ))
    }

    // MARK: 구간

    /// 두 자리를 문서 순서로 놓고, 서로 다른 목록이면 둘을 함께 품은 목록까지 끌어올린다.
    func range(from anchor: HwpEditPosition, to focus: HwpEditPosition) -> HwpEditRange {
        let depth = anchor.path.commonListDepth(with: focus.path)
        let starts = [anchor, focus].map { lifted($0, to: depth, toEnd: false) }
        // 한쪽이 표의 셀이고 다른 쪽이 그 표 바로 앞이면 시작은 같고 끝만 다르다.
        let ends = [anchor, focus].map { lifted($0, to: depth, toEnd: true) }
        return HwpEditRange(
            start: starts[1].precedes(starts[0]) ? starts[1] : starts[0],
            end: ends[0].precedes(ends[1]) ? ends[1] : ends[0]
        )
    }

    /// 셀 안 자리를 표를 품은 문단에서 그 표의 앞(또는 뒤) 자리로 바꾼다.
    internal func lifted(
        _ position: HwpEditPosition, to depth: Int, toEnd: Bool
    ) -> HwpEditPosition {
        guard position.path.steps.count > depth else {
            return position
        }
        var path = position.path
        let control = path.steps[depth].control
        path.steps.removeLast(path.steps.count - depth)
        let character = paragraph(at: path)?.editCharacters.first { $0.control == control }
        return HwpEditPosition(
            path: path, offset: (toEnd ? character?.end : character?.offset) ?? 0
        )
    }

    /// 구간의 평문. 문단은 줄 바꿈으로, 표의 칸은 탭으로 가른다.
    func plainText(in range: HwpEditRange) -> String {
        var lines: [String] = []
        forEachParagraph(in: range) { _, paragraph, offsets in
            lines.append(paragraph.plainText(in: offsets))
        }
        return lines.joined(separator: "\n")
    }

    /// 구간에 걸친 글자의 모양. 캐럿이면 거기에 글자를 넣을 때 물려받을 모양이다.
    func charFormat(in range: HwpEditRange) -> HwpCharFormat? {
        let shapes = file.docInfo.idMappings.charShapeArray
        var ids: Set<UInt32> = []
        if range.isEmpty {
            if let id = paragraph(at: range.start.path)?.inheritedShapeId(at: range.start.offset) {
                ids.insert(id)
            }
        } else {
            forEachParagraph(in: range) { path, paragraph, offsets in
                // 다음 문단의 처음에서 끝난 구간은 그 문단의 글자를 하나도 고르지 않았다.
                let isUntouched = offsets.isEmpty && path == range.end.path
                if !isUntouched || paragraph.editLength == 0 {
                    paragraph.forEachWithCells(in: offsets) { ids.formUnion($0.shapeIds(in: $1)) }
                }
            }
        }
        var result: HwpCharFormat?
        for id in ids where shapes.indices.contains(Int(id)) {
            let format = HwpCharFormat(shapes[Int(id)])
            if result == nil {
                result = format
            } else {
                result?.intersect(format)
            }
        }
        return result
    }

    /// 구간에 걸친 문단의 정렬. 갈리면 nil이다.
    func alignment(in range: HwpEditRange) -> HwpParagraphAlignment? {
        let shapes = file.docInfo.idMappings.paraShapeArray
        var ids: Set<Int> = []
        forEachParagraph(in: range) { _, paragraph, offsets in
            paragraph.forEachWithCells(in: offsets) { inner, _ in
                ids.insert(Int(inner.paraHeader.paraShapeId))
            }
        }
        let alignments = Set(ids.filter(shapes.indices.contains).map {
            (shapes[$0].property1 >> 2) & 0b111
        })
        return alignments.count == 1
            ? alignments.first.flatMap(HwpParagraphAlignment.init(rawValue:)) : nil
    }

    /// 구간에 걸친 문단을 차례로 방문한다. 셀 안으로는 들어가지 않는다.
    internal func forEachParagraph(
        in range: HwpEditRange,
        _ visit: (HwpEditPath, HwpParagraph, Range<Int>) -> Void
    ) {
        for segment in listSegments(of: range) {
            for index in segment.start.path.indexInList ... segment.end.path.indexInList {
                let path = segment.start.path.sibling(at: index)
                guard let paragraph = paragraph(at: path) else {
                    continue
                }
                let length = paragraph.editLength
                let lower = path == segment.start.path ? min(segment.start.offset, length) : 0
                let upper = path == segment.end.path ? min(segment.end.offset, length) : length
                visit(path, paragraph, lower ..< max(lower, upper))
            }
        }
    }

    /// 구간을 목록마다 나눈다. 구역이 여럿이면 구역마다 한 조각이다.
    internal func listSegments(of range: HwpEditRange) -> [HwpEditRange] {
        let start = range.start
        let end = range.end
        guard start.path.steps.isEmpty, end.path.steps.isEmpty,
              start.path.section < end.path.section
        else {
            return start.path.isInSameList(as: end.path)
                && start.path.indexInList <= end.path.indexInList ? [range] : []
        }
        return (start.path.section ... end.path.section).compactMap { section in
            let count = paragraphCount(inListOf: HwpEditPath(section: section, paragraph: 0))
            guard count > 0 else {
                return nil
            }
            let last = HwpEditPath(section: section, paragraph: count - 1)
            return HwpEditRange(
                start: section == start.path.section ? start : HwpEditPosition(
                    path: HwpEditPath(section: section, paragraph: 0), offset: 0
                ),
                end: section == end.path.section ? end : HwpEditPosition(
                    path: last, offset: length(of: last)
                )
            )
        }
    }
}

extension HwpEditPath {
    /// 두 문단을 함께 품은 가장 깊은 목록의 깊이. 0이면 본문이다.
    func commonListDepth(with other: HwpEditPath) -> Int {
        guard section == other.section, paragraph == other.paragraph else {
            return 0
        }
        var depth = 0
        for (step, otherStep) in zip(steps, other.steps) {
            guard step.control == otherStep.control, step.cell == otherStep.cell else {
                return depth
            }
            depth += 1
            guard step.paragraph == otherStep.paragraph else {
                return depth
            }
        }
        return depth
    }
}

extension HwpEditPosition {
    /// 같은 목록에 있는 두 자리의 앞뒤 (본문은 구역까지 본다).
    func precedes(_ other: HwpEditPosition) -> Bool {
        (path.section, path.indexInList, offset)
            < (other.path.section, other.path.indexInList, other.offset)
    }
}

extension HwpParagraph {
    /// `control`번째 컨트롤이 표이면 그 셀.
    func tableCell(control: Int, cell: Int) -> HwpTableCell? {
        guard let controls = ctrlHeaderArray, controls.indices.contains(control),
              case let .table(table) = controls[control], table.cellArray.indices.contains(cell)
        else {
            return nil
        }
        return table.cellArray[cell]
    }

    /// 구간에 든 표와 그 컨트롤 순번.
    func tables(in offsets: Range<Int>) -> [(control: Int, table: HwpTable)] {
        // 글자를 펼치는 것은 비싸다. 문단 대부분은 표가 없으므로 먼저 거른다.
        guard !offsets.isEmpty, let controls = ctrlHeaderArray, controls.contains(where: {
            if case .table = $0 { true } else { false }
        }) else {
            return []
        }
        return editCharacters.compactMap { character in
            guard let control = character.control, offsets.contains(character.offset),
                  controls.indices.contains(control), case let .table(table) = controls[control]
            else {
                return nil
            }
            return (control, table)
        }
    }

    /// 이 문단과, 구간에 든 표의 셀 문단을 차례로 방문한다.
    func forEachWithCells(
        in offsets: Range<Int>, _ visit: (HwpParagraph, Range<Int>) -> Void
    ) {
        visit(self, offsets)
        for (_, table) in tables(in: offsets) {
            for cell in table.cellArray where cell.header.cellProperty != nil {
                for paragraph in cell.paragraphArray {
                    paragraph.forEachWithCells(in: 0 ..< paragraph.editLength, visit)
                }
            }
        }
    }

    func shapeIds(in offsets: Range<Int>) -> Set<UInt32> {
        let starts = paraCharShape.startingIndex.map(Int.init)
        var ids: Set<UInt32> = []
        for (index, id) in paraCharShape.shapeId.enumerated() where starts.indices.contains(index) {
            let end = index + 1 < starts.count ? starts[index + 1] : Int.max
            // 빈 문단은 문단 끝 문자의 모양을 본다.
            if starts[index] < max(offsets.upperBound, offsets.lowerBound + 1),
               end > offsets.lowerBound
            {
                ids.insert(id)
            }
        }
        return ids
    }

    /// `offset`에 글자를 넣으면 물려받을 모양 — `HwpParagraphContent`의 규칙과 같다.
    func inheritedShapeId(at offset: Int) -> UInt32? {
        let characters = editCharacters
        let isText: (HwpEditCharacter) -> Bool = {
            switch $0.kind {
            case .text, .lineBreak, .tab, .symbol: true
            case .definition, .hidden, .object: false
            }
        }
        if let left = characters.last(where: { $0.end <= offset }), left.end == offset, isText(left) {
            return shapeIds(in: left.offset ..< left.end).first
        }
        return shapeIds(in: offset ..< offset + 1).first
    }

    func plainText(in offsets: Range<Int>) -> String {
        var units: [UInt16] = []
        for character in editCharacters
            where character.offset >= offsets.lowerBound && character.end <= offsets.upperBound
        {
            switch character.kind {
            case .text: units.append(character.value)
            case .lineBreak: units.append(0x0A)
            case .tab: units.append(0x09)
            case .symbol: units.append(character.value == 24 ? 0xAD : 0x20)
            case .object: units += objectText(at: character.control).utf16
            case .definition, .hidden: break
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func plainText(of paragraphs: [HwpParagraph]) -> String {
        paragraphs.map { $0.plainText(in: 0 ..< $0.editLength) }.joined(separator: " ")
    }

    /// 표는 행을 줄 바꿈, 칸을 탭으로 잇고 캡션을 놓이는 쪽에 한 줄로 붙인다. 그 밖의 개체는
    /// 평문이 없다.
    private func objectText(at control: Int?) -> String {
        guard let control, let controls = ctrlHeaderArray, controls.indices.contains(control),
              case let .table(table) = controls[control]
        else {
            return ""
        }
        var text = ""
        var previousRow: UInt16?
        for cell in table.cellArray {
            let row = cell.header.cellProperty?.rowAddress
            if let previousRow {
                text += row == previousRow ? "\t" : "\n"
            }
            previousRow = row ?? 0
            text += Self.plainText(of: cell.paragraphArray)
        }
        guard let caption = table.caption else {
            return text
        }
        // 자동 번호는 캡션에서도 글자가 아니다 — 본문의 자동 번호처럼 빠진다.
        let hasText = caption.paragraphArray.contains {
            !$0.plainText(in: 0 ..< $0.editLength).isEmpty
        }
        let line = hasText ? Self.plainText(of: caption.paragraphArray) : ""
        let parts = switch caption.header.captionProperty.direction {
        case .left, .top: [line, text]
        case .right, .bottom: [text, line]
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
