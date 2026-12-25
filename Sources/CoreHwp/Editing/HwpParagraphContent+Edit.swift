import Foundation

/// 문단 내용 편집. 두 포맷이 같은 규칙을 쓴다.
///
/// 어느 연산이든 줄 캐시를 버린다. 오프셋이 원자 한가운데(대리 쌍·8폭 제어 문자
/// 안)를 가리키면 `HwpEditError.invalidPosition`을 던진다.
extension HwpParagraphContent {
    /// 지우거나 나눌 때 남겨야 하는 것을 정하는 문맥.
    struct Protection: Sendable {
        /// 구역 첫 문단이면 단 정의도 지킨다 — 없어지면 그 구역의 단 구성이 사라진다.
        var keepsColumnDefinition: Bool

        static let none = Protection(keepsColumnDefinition: false)
        static let sectionStart = Protection(keepsColumnDefinition: true)
    }

    // MARK: 위치

    /// `offset`까지의 폭을 채우는 가장 앞선 원자 인덱스. 같은 자리의 폭 0 표식은
    /// 이 인덱스 **뒤**에 남는다.
    func atomIndex(at offset: Int) throws -> Int {
        var position = 0
        var index = 0
        while position < offset, index < atoms.count {
            position += atoms[index].width
            index += 1
        }
        guard position == offset else {
            throw HwpEditError.invalidPosition("offset \(offset) is not a character boundary")
        }
        return index
    }

    /// `index`에서 시작하는 폭 0 표식들을 지난 인덱스.
    private func indexAfterMarkers(from index: Int) -> Int {
        var end = index
        while end < atoms.count, atoms[end].width == 0 {
            end += 1
        }
        return end
    }

    /// 넣을 글자가 들어갈 자리 — 원자 인덱스, 물려받을 구간과 `hp:t` 묶음.
    private struct InsertionPoint {
        var atomIndex: Int
        var run: Int
        var textGroup: Int?
    }

    /// 왼쪽 글자의 모양을 물려받는다. 왼쪽이 글자가 아니면(문단 처음·제어 문자 뒤) 같은
    /// 자리의 빈 구간이나 오른쪽 글자의 구간을 쓴다 — 구역 정의가 든 구간에는 글자를 넣지
    /// 않는 한글의 저장 형태와 같다.
    private func insertionPoint(at offset: Int) throws -> InsertionPoint {
        let first = try atomIndex(at: offset)
        let last = indexAfterMarkers(from: first)
        if first > 0 {
            let left = atoms[first - 1]
            if !left.kind.isControl {
                return InsertionPoint(atomIndex: first, run: left.run, textGroup: left.textGroup)
            }
        }
        if last < atoms.count, !atoms[last].kind.isControl {
            let right = atoms[last]
            return InsertionPoint(atomIndex: last, run: right.run, textGroup: right.textGroup)
        }
        if last > first {
            // 같은 자리의 마지막 빈 구간 — 빈 문단이면 문단 끝 문자의 구간이다.
            let marker = atoms[last - 1]
            return InsertionPoint(atomIndex: last, run: marker.run, textGroup: marker.textGroup)
        }
        // 양쪽이 모두 제어 문자면 그 자리의 모양 — `HwpParagraph.inheritedShapeId`와 같은 규칙이다.
        return InsertionPoint(
            atomIndex: first, run: first < atoms.count ? atoms[first].run : endRun, textGroup: nil
        )
    }

    /// `offset`에 글자를 넣으면 물려받을 글자 모양.
    func charShapeIdForInsertion(at offset: Int) throws -> Int {
        try runs[insertionPoint(at: offset).run].charShapeId
    }

    // MARK: 넣기

    /// `text`를 글자 원자로 넣는다. 줄 바꿈은 문단을 나누는 쪽에서 처리하므로 여기 오지 않고,
    /// 탭과 강제 줄 나눔은 제어 문자로 바뀐다.
    ///
    /// - Parameter charShapeId: nil이면 주변 글자의 모양을 물려받는다.
    /// - Returns: 실제로 들어간 WCHAR 폭
    @discardableResult
    mutating func insert(_ text: String, at offset: Int, charShapeId: Int? = nil) throws -> Int {
        try requireBodyOffset(offset)
        lineCache = nil
        var point = try insertionPoint(at: offset)
        if let charShapeId, runs[point.run].charShapeId != charShapeId {
            runs.append(Run(charShapeId: charShapeId, openTag: nil, isOriginal: false))
            point.run = runs.count - 1
            point.textGroup = nil
        }
        let group = point.textGroup ?? nextTextGroup()
        let inserted = Self.atoms(for: text, run: point.run, textGroup: group)
        guard !inserted.isEmpty else {
            return 0
        }
        atoms.insert(contentsOf: inserted, at: point.atomIndex)
        let width = inserted.reduce(0) { $0 + $1.width }
        shiftRangeTags(at: offset, by: width)
        mergeEditedRuns()
        return width
    }

    private func nextTextGroup() -> Int {
        (atoms.compactMap(\.textGroup).max() ?? -1) + 1
    }

    /// 문자열 → 원자. XML과 레코드 스트림이 담을 수 없는 제어 문자는 버린다.
    static func atoms(for text: String, run: Int, textGroup: Int) -> [Atom] {
        text.unicodeScalars.compactMap { scalar in
            var atom = Atom(
                kind: .text, value: scalar.value, width: scalar.value > 0xFFFF ? 2 : 1,
                source: .none, run: run, textGroup: textGroup
            )
            switch scalar.value {
            case 0x09:
                atom.kind = .tab
                atom.width = 8
            case 0x0A, 0x0B, 0x0D, 0x2028, 0x2029:
                atom.kind = .lineBreak
                atom.value = 10
            case 0xA0:
                atom.kind = .symbol
                atom.value = 30
            case 0x00 ..< 0x20, 0x7F, 0xFEFF, 0xFFFC, 0xFFFE, 0xFFFF:
                return nil
            default:
                break
            }
            return atom
        }
    }

    // MARK: 지우기

    /// 범위를 지운다. 구역 정의와, 짝의 한쪽만 든 필드 경계는 남긴다.
    mutating func remove(_ range: Range<Int>, protection: Protection) throws {
        lineCache = nil
        guard !range.isEmpty else {
            return
        }
        let lower = try atomIndex(at: range.lowerBound)
        let upper = try atomIndex(at: range.upperBound)
        let kept = keptControls(in: lower ..< upper, protection: protection)

        var remaining = Array(atoms[..<lower])
        var groups: [Data] = []
        var groupIndex = 0
        var removedRanges: [Range<Int>] = []
        var position = range.lowerBound
        for (index, atom) in atoms.enumerated() {
            let isRemoved = index >= lower && index < upper && !kept.contains(index)
            if atom.ownsTrailingGroup {
                if !isRemoved, groupIndex < trailingGroups.count {
                    groups.append(trailingGroups[groupIndex])
                }
                groupIndex += 1
            }
            guard index >= lower, index < upper else {
                continue
            }
            if isRemoved {
                removedRanges.append(position ..< position + atom.width)
            } else {
                remaining.append(atom)
            }
            position += atom.width
        }
        try requireWholeGroups(kept: groups.count)
        trailingGroups = groups
        remaining += atoms[upper...]

        atoms = remaining
        for removed in removedRanges.reversed() {
            clipRangeTags(removing: removed)
        }
        mergeEditedRuns()
    }

    /// 단 정의를 모두 지우고 지운 폭을 돌려준다.
    mutating func removeColumnDefinitions() throws -> Int {
        let length = length
        while let index = atoms.firstIndex(where: { $0.kind == .columnDefinition }) {
            let start = atoms[..<index].reduce(0) { $0 + $1.width }
            try remove(start ..< start + atoms[index].width, protection: .none)
        }
        return length - self.length
    }

    /// 짝이 확실하지 않은 묶음은 모두 남기거나 모두 버리는 편집만 받는다.
    private func requireWholeGroups(kept count: Int) throws {
        guard hasReliableGroupOrder || count == 0 || count == trailingGroups.count else {
            throw HwpEditError.unsupportedContent("cannot tell which memo belongs to which field")
        }
    }

    /// 지울 범위 안에서 남겨야 하는 제어 문자의 인덱스.
    private func keptControls(in indices: Range<Int>, protection: Protection) -> Set<Int> {
        var kept: Set<Int> = []
        var openFields: [Int] = []
        for index in indices {
            switch atoms[index].kind {
            case .sectionDefinition:
                kept.insert(index)
            case .columnDefinition where protection.keepsColumnDefinition:
                kept.insert(index)
            case .fieldBegin:
                openFields.append(index)
            case .fieldEnd:
                if openFields.popLast() == nil {
                    kept.insert(index)
                }
            case .rangeBegin, .rangeEnd, .point:
                // 폭 0 요소는 화면에 보이지 않아 사용자가 고른 것이 아니다.
                kept.insert(index)
            case .text, .lineBreak, .tab, .symbol, .columnDefinition, .object,
                 .inlineControl, .marker:
                break
            }
        }
        return kept.union(openFields)
    }

    // MARK: 나누기·합치기

    /// `offset`에서 둘로 나눈다. 앞쪽은 이 문단의 머리를 그대로 쓰고, 뒤쪽 머리는
    /// 호출자가 `HwpParagraphSourceCodec.headerForSplit`으로 만든 것을 준다.
    ///
    /// 필드(링크·메모) 한가운데는 나누지 않는다 — 시작과 끝이 다른 문단에 놓인다.
    func split(at offset: Int, tailHeader: Data) throws -> (head: Self, tail: Self) {
        try requireBodyOffset(offset)
        let index = try atomIndex(at: offset)
        let point = try insertionPoint(at: offset)
        var head = self
        var tail = self
        head.lineCache = nil
        tail.lineCache = nil
        tail.header = tailHeader

        head.atoms = Array(atoms[..<index])
        tail.atoms = Array(atoms[index...])
        // 한글은 구역 정의를 맨 앞에 두지만 글자 뒤에 둔 저장본도 있다. 그 앞에서 나누면 정의가
        // 둘째 문단으로 밀려 구역의 첫 문단이 정의를 잃는다.
        guard !tail.atoms.contains(where: { $0.kind == .sectionDefinition }) else {
            throw HwpEditError.invalidPosition("offset \(offset) is before the section definition")
        }
        guard !Self.isInsideField(head: head.atoms, tail: tail.atoms) else {
            throw HwpEditError.unsupportedContent("필드 안에서는 문단을 나눌 수 없습니다")
        }
        // 앞쪽 문단의 끝 문자는 나눈 자리의 모양을 받는다.
        if let last = head.atoms.last, !last.kind.isControl {
            head.endRun = last.run
        } else {
            head.endRun = point.run
        }
        if tail.length == 0 {
            // 문단 끝에서 나누면 이어 쓰는 글자가 같은 모양이도록 앞 문단의 모양을 물려준다.
            // 끝에 걸린 폭 0 표식은 앞 글자의 것이므로 앞 문단에 남긴다.
            head.atoms += tail.atoms.filter { $0.kind != .marker }
            tail.atoms = []
            tail.endRun = head.endRun
        }
        Self.balanceRanges(head: &head, tail: &tail)

        let headGroups = head.atoms.lazy.filter(\.ownsTrailingGroup).count
        try requireWholeGroups(kept: headGroups)
        head.trailingGroups = Array(trailingGroups.prefix(headGroups))
        tail.trailingGroups = Array(trailingGroups.dropFirst(headGroups))

        head.rangeTags = rangeTags.compactMap { $0.clipped(to: 0 ..< offset, shiftedBy: 0) }
        tail.rangeTags = rangeTags.compactMap {
            $0.clipped(to: offset ..< length + 1, shiftedBy: -offset)
        }
        return (head, tail)
    }

    /// 맨 앞 구역·단 정의의 폭 — 이보다 앞에는 글자를 넣거나 문단을 나눌 수 없다.
    var leadingDefinitionWidth: Int {
        var width = 0
        for atom in atoms where atom.width > 0 {
            guard atom.kind == .sectionDefinition || atom.kind == .columnDefinition else {
                break
            }
            width += atom.width
        }
        return width
    }

    private func requireBodyOffset(_ offset: Int) throws {
        guard offset >= leadingDefinitionWidth else {
            throw HwpEditError.invalidPosition("offset \(offset) is before the section definition")
        }
    }

    /// 앞쪽에서 열린 필드가 뒤쪽에서 닫히는가.
    private static func isInsideField(head: [Atom], tail: [Atom]) -> Bool {
        var open = 0
        for atom in head {
            if atom.kind == .fieldBegin {
                open += 1
            } else if atom.kind == .fieldEnd {
                open = max(0, open - 1)
            }
        }
        var nested = 0
        for atom in tail where open > 0 {
            if atom.kind == .fieldBegin {
                nested += 1
            } else if atom.kind == .fieldEnd {
                if nested == 0 {
                    return true
                }
                nested -= 1
            }
        }
        return false
    }

    /// 나눈 자리에 걸친 폭 0 구간(형광펜)을 앞에서 닫고 뒤에서 다시 연다.
    private static func balanceRanges(head: inout Self, tail: inout Self) {
        var open: [Atom] = []
        for atom in head.atoms {
            switch atom.kind {
            case .rangeBegin:
                open.append(atom)
            case .rangeEnd:
                _ = open.popLast()
            default:
                break
            }
        }
        guard !open.isEmpty else {
            return
        }
        for begin in open.reversed() {
            guard case let .rangeBegin(closing) = begin.kind else {
                continue
            }
            var end = begin
            end.kind = .rangeEnd
            end.source = .xml(closing)
            end.run = head.atoms.last?.run ?? begin.run
            end.textGroup = head.atoms.last?.textGroup ?? begin.textGroup
            head.atoms.append(end)
        }
        let first = tail.atoms.first
        let reopened = open.map { begin in
            var copy = begin
            copy.run = first?.run ?? tail.endRun
            copy.textGroup = first?.textGroup ?? begin.textGroup
            return copy
        }
        tail.atoms.insert(contentsOf: reopened, at: 0)
    }

    /// 뒤 문단을 이어 붙인다. 머리와 문단 모양은 이 문단의 것을 남긴다.
    mutating func append(_ other: Self) {
        lineCache = nil
        let base = length
        // 사이에 끼게 되는 빈 구간·빈 `hp:t`는 뜻이 없으므로 버린다.
        while atoms.last?.kind == .marker {
            atoms.removeLast()
        }
        let runOffset = runs.count
        let groupOffset = nextTextGroup()
        runs += other.runs
        atoms += other.atoms.map { atom in
            var moved = atom
            moved.run += runOffset
            moved.textGroup = atom.textGroup.map { $0 + groupOffset }
            return moved
        }
        for (group, tag) in other.textGroupOpenTags {
            textGroupOpenTags[group + groupOffset] = tag
        }
        endRun = other.endRun + runOffset
        trailingGroups += other.trailingGroups
        hasReliableGroupOrder = hasReliableGroupOrder && other.hasReliableGroupOrder
        rangeTags += other.rangeTags.map {
            RangeTag(start: $0.start + base, end: $0.end + base, tag: $0.tag)
        }
        mergeEditedRuns()
    }

    // MARK: 글자 모양

    /// 범위에 걸친 글자 모양을 `transform`으로 바꾼다.
    ///
    /// - Parameter includesEnd: 문단 끝 문자의 모양도 바꾸는가 (문단 끝을 넘는 선택·빈 문단)
    mutating func setCharShapes(
        in range: Range<Int>,
        includesEnd: Bool,
        transform: (Int) throws -> Int
    ) throws {
        lineCache = nil
        let lower = try atomIndex(at: range.lowerBound)
        let upper = try includesEnd ? atoms.count : atomIndex(at: range.upperBound)
        var replacements: [Int: Int] = [:]
        for index in lower ..< max(lower, upper) {
            atoms[index].run = try replacementRun(
                for: atoms[index].run, cache: &replacements, transform: transform
            )
        }
        if includesEnd {
            endRun = try replacementRun(for: endRun, cache: &replacements, transform: transform)
        }
        mergeEditedRuns()
    }

    private mutating func replacementRun(
        for run: Int,
        cache: inout [Int: Int],
        transform: (Int) throws -> Int
    ) throws -> Int {
        if let cached = cache[run] {
            return cached
        }
        let original = runs[run]
        let shape = try transform(original.charShapeId)
        guard shape != original.charShapeId else {
            cache[run] = run
            return run
        }
        runs.append(Run(charShapeId: shape, openTag: original.openTag, isOriginal: false))
        cache[run] = runs.count - 1
        return runs.count - 1
    }

    /// 편집으로 생긴 구간을 모양이 같은 앞 구간에 합친다. 원본끼리의 경계는 그대로 둔다.
    private mutating func mergeEditedRuns() {
        for index in atoms.indices.dropFirst() {
            let previous = atoms[index - 1].run
            let current = atoms[index].run
            guard previous != current,
                  runs[previous].charShapeId == runs[current].charShapeId,
                  !runs[previous].isOriginal || !runs[current].isOriginal
            else {
                continue
            }
            let merged = runs[previous].isOriginal ? previous : current
            var back = index - 1
            while back >= 0, atoms[back].run == previous {
                atoms[back].run = merged
                back -= 1
            }
            var forward = index
            while forward < atoms.count, atoms[forward].run == current {
                atoms[forward].run = merged
                forward += 1
            }
            if endRun == previous || endRun == current, forward == atoms.count {
                endRun = merged
            }
        }
        if let last = atoms.last?.run, last != endRun,
           runs[last].charShapeId == runs[endRun].charShapeId,
           !runs[last].isOriginal || !runs[endRun].isOriginal
        {
            endRun = last
        }
    }

    // MARK: 구간 표식

    private mutating func shiftRangeTags(at offset: Int, by width: Int) {
        for index in rangeTags.indices {
            // 빈 범위는 두 끝이 함께 움직인다. 시작만 밀리면 끝보다 뒤로 간다.
            let isEmpty = rangeTags[index].start == rangeTags[index].end
            if rangeTags[index].start >= offset {
                rangeTags[index].start += width
            }
            if rangeTags[index].end > offset || isEmpty && rangeTags[index].end == offset {
                rangeTags[index].end += width
            }
        }
    }

    private mutating func clipRangeTags(removing removed: Range<Int>) {
        func moved(_ position: Int) -> Int {
            if position <= removed.lowerBound {
                return position
            }
            return max(removed.lowerBound, position - removed.count)
        }
        rangeTags = rangeTags.compactMap { tag in
            let clipped = RangeTag(start: moved(tag.start), end: moved(tag.end), tag: tag.tag)
            return clipped.start < clipped.end ? clipped : nil
        }
    }
}

private extension HwpParagraphContent.RangeTag {
    func clipped(to range: Range<Int>, shiftedBy shift: Int) -> Self? {
        let lower = max(start, range.lowerBound)
        let upper = min(end, range.upperBound)
        guard lower < upper else {
            return nil
        }
        return Self(start: lower + shift, end: upper + shift, tag: tag)
    }
}

extension HwpParagraphContent.Atom.Kind {
    /// 글자 흐름이 아닌 제어 문자인가.
    var isControl: Bool {
        switch self {
        case .sectionDefinition, .columnDefinition, .fieldBegin, .fieldEnd, .object, .inlineControl:
            true
        case .text, .lineBreak, .tab, .symbol, .marker, .rangeBegin, .rangeEnd, .point:
            false
        }
    }
}
