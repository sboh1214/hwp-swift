import Foundation

package extension HwpEditableDocument {
    /// 단어 하나만큼 옮긴 자리. 앞으로 가면 단어의 끝, 뒤로 가면 단어의 처음에 선다.
    /// 문단 경계는 한 번에 하나씩만 넘는다.
    func position(byWordFrom position: HwpEditPosition, forward: Bool) -> HwpEditPosition? {
        guard let paragraph = paragraph(at: position.path) else {
            return nil
        }
        let words = paragraph.wordRanges
        let offset = forward
            ? words.first { $0.upperBound > position.offset }?.upperBound
            : words.last { $0.lowerBound < position.offset }?.lowerBound
        if let offset {
            return HwpEditPosition(path: position.path, offset: offset)
        }
        let stops = HwpCaretStops(paragraph)
        let edge = forward ? stops.last : stops.first
        if edge != position.offset {
            return HwpEditPosition(path: position.path, offset: edge)
        }
        return forward ? self.position(after: position) : self.position(before: position)
    }

    /// 자리에 걸친 단어. 단어 사이의 빈칸이면 그 빈칸 묶음이고, 빈 문단이면 캐럿이다.
    func wordRange(at position: HwpEditPosition) -> HwpEditRange {
        guard let paragraph = paragraph(at: position.path) else {
            return HwpEditRange(caret: position)
        }
        let words = paragraph.wordRanges
        let stops = HwpCaretStops(paragraph)
        // 단어 바로 뒤를 두 번 눌러도 그 단어를 고른다.
        let range = words.first { $0.contains(position.offset) }
            ?? words.first { $0.upperBound == position.offset }
            ?? {
                let lower = words.last { $0.upperBound <= position.offset }?.upperBound
                let upper = words.first { $0.lowerBound > position.offset }?.lowerBound
                return (lower ?? stops.first) ..< max(lower ?? stops.first, upper ?? stops.last)
            }()
        return HwpEditRange(
            start: HwpEditPosition(path: position.path, offset: range.lowerBound),
            end: HwpEditPosition(path: position.path, offset: range.upperBound)
        )
    }

    /// 문단 전체를 고른 구간.
    func paragraphRange(at path: HwpEditPath) -> HwpEditRange {
        HwpEditRange(
            start: HwpEditPosition(path: path, offset: startOffset(of: path)),
            end: HwpEditPosition(path: path, offset: endOffset(of: path))
        )
    }

    /// 다른 스냅숏으로 되돌아간다. 조합 중인 글자를 갈아 끼울 때 쓴다.
    ///
    /// 내용 번호는 계속 늘어나게 둔다 — 버린 내용의 번호를 다시 쓰면 그사이 저장한 문서를
    /// 고친 뒤에도 저장된 것으로 오인한다.
    mutating func restore(_ snapshot: HwpEditableDocument) {
        let next = max(nextState, snapshot.nextState)
        self = snapshot
        nextState = next
    }
}

extension HwpParagraph {
    /// 단어의 WCHAR 구간. 글자·숫자가 이어진 것을 한 단어로 보며, 탭·개체·문장 부호가 가른다.
    var wordRanges: [Range<Int>] {
        var ranges: [Range<Int>] = []
        var units: [UInt16] = []
        var start = 0
        func flush() {
            var offset = start
            var word: Int?
            for character in String(decoding: units, as: UTF16.self) {
                let isWord = character.isLetter || character.isNumber || character == "_"
                if isWord, word == nil {
                    word = offset
                } else if !isWord, let lower = word {
                    ranges.append(lower ..< offset)
                    word = nil
                }
                offset += character.utf16.count
            }
            if let lower = word {
                ranges.append(lower ..< offset)
            }
            units.removeAll(keepingCapacity: true)
        }
        for character in editCharacters {
            guard character.kind == .text else {
                flush()
                continue
            }
            if units.isEmpty {
                start = character.offset
            }
            units.append(character.value)
        }
        flush()
        return ranges
    }
}
