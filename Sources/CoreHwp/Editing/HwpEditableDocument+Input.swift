import Foundation

/// 입력기가 보는 문서.
///
/// 운영체제의 입력기는 글을 UTF-16 자리로 가리킨다. 엔진의 오프셋을 그대로 쓰되, 폭이 8인
/// 제어 문자는 같은 수의 채움 문자로 펼쳐 글자 수와 자리가 언제나 맞게 한다. 문단 사이는
/// 줄 바꿈 하나로 센다.
package extension HwpEditableDocument {
    /// 캐럿이 든 목록의 처음과 끝. 셀이면 그 셀, 본문이면 문서 전체다.
    func inputBounds(around path: HwpEditPath) -> HwpEditRange {
        guard !path.steps.isEmpty else {
            return HwpEditRange(start: startPosition, end: endPosition)
        }
        let first = path.sibling(at: 0)
        let last = path.sibling(at: max(0, paragraphCount(inListOf: path) - 1))
        return HwpEditRange(
            start: HwpEditPosition(path: first, offset: startOffset(of: first)),
            end: HwpEditPosition(path: last, offset: endOffset(of: last))
        )
    }

    /// 두 자리의 문서 순서 (앞이면 음수). 서로 다른 목록이면 함께 품은 목록에서 견준다.
    func order(of position: HwpEditPosition, relativeTo other: HwpEditPosition) -> Int {
        let depth = position.path.commonListDepth(with: other.path)
        let lhs = lifted(position, to: depth, toEnd: false)
        let rhs = lifted(other, to: depth, toEnd: false)
        guard lhs == rhs else {
            return lhs.precedes(rhs) ? -1 : 1
        }
        // 같은 표의 두 셀이거나, 한쪽이 그 표의 바로 앞이다.
        let cells = [position, other].map { position in
            position.path.steps.indices.contains(depth) ? position.path.steps[depth].cell : -1
        }
        return cells[0] - cells[1]
    }

    /// `start`에서 `end`까지의 글자 수. `end`가 앞이면 음수다.
    func inputDistance(from start: HwpEditPosition, to end: HwpEditPosition) -> Int {
        if start.path == end.path {
            return end.offset - start.offset
        }
        let range = range(from: start, to: end)
        var distance = -1
        for segment in listSegments(of: range) {
            for index in segment.start.path.indexInList ... segment.end.path.indexInList {
                let path = segment.start.path.sibling(at: index)
                let lower = path == segment.start.path ? segment.start.offset : 0
                let upper = path == segment.end.path ? segment.end.offset : length(of: path)
                distance += upper - lower + 1
            }
        }
        return order(of: start, relativeTo: end) > 0 ? -distance : distance
    }

    /// `position`에서 `distance`만큼 떨어진 자리. 목록 밖이면 nil이고, 글자 가운데면 가던
    /// 쪽으로 더 간다.
    func position(from position: HwpEditPosition, inputDistance distance: Int) -> HwpEditPosition? {
        var path = position.path
        var offset = position.offset + distance
        while offset < 0 || offset > length(of: path) {
            let forward = offset > 0
            guard let next = self.path(adjacentTo: path, forward: forward),
                  next.steps.count == path.steps.count,
                  next.steps.isEmpty || next.isInSameList(as: path)
            else {
                return nil
            }
            offset += forward ? -(length(of: path) + 1) : length(of: next) + 1
            path = next
        }
        guard let paragraph = paragraph(at: path) else {
            return nil
        }
        let stops = HwpCaretStops(paragraph)
        let stop = distance > 0
            ? stops.offsets.first { $0 >= offset } ?? stops.last : stops.nearest(to: offset)
        return HwpEditPosition(path: path, offset: stop)
    }

    /// 구간의 글. 길이가 `inputDistance(from:to:)`와 언제나 같다.
    func inputText(in range: HwpEditRange) -> String {
        var units: [UInt16] = []
        var isFirst = true
        forEachParagraph(in: range) { _, paragraph, offsets in
            if !isFirst {
                units.append(0x0A)
            }
            isFirst = false
            let start = units.count
            units += Array(repeating: 0xFFFC, count: offsets.count)
            for character in paragraph.editCharacters where offsets.contains(character.offset) {
                switch character.kind {
                case .text: units[start + character.offset - offsets.lowerBound] = character.value
                case .lineBreak: units[start + character.offset - offsets.lowerBound] = 0x0A
                case .tab: units[start + character.offset - offsets.lowerBound] = 0x09
                case .symbol, .definition, .hidden, .object: break
                }
            }
        }
        return String(decoding: units, as: UTF16.self)
    }
}
