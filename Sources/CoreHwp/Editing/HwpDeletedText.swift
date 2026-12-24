import Foundation

/// 방금 지운 글자와 그 모양.
///
/// iOS 한글 자판은 자모를 하나 칠 때마다 앞 글자까지 골라 지우고 다시 넣는다 ("0ㄱ" → "0", "가").
/// 그대로 넣으면 모두 왼쪽 글자의 모양이 되므로, 되돌아온 글자에 원래 모양을 돌려준다.
package struct HwpDeletedText: Hashable, Sendable {
    /// 기억하는 길이. 자판이 고쳐 쓰는 것은 짧은 낱말이다.
    static let limit = 64

    /// 같은 모양으로 넣을 글 한 토막.
    package struct Piece: Hashable, Sendable {
        package var text: String
        package var shapeId: UInt32
    }

    private var units: ArraySlice<UInt16>
    private var shapeIds: ArraySlice<UInt32>

    init(units: [UInt16], shapeIds: [UInt32]) {
        self.units = units[...]
        self.shapeIds = shapeIds[...]
    }

    /// 다음에 넣는 글자가 이어받을 모양. 되돌릴 글자가 남지 않았으면 nil이다.
    package var nextShapeId: UInt32? {
        shapeIds.first
    }

    /// `text`를 지운 글자와 차례로 맞춰 모양별로 가른다. 지운 글자와 달라지면 그 자리 글자의
    /// 모양을 나머지가 모두 따르고, 지운 글자보다 길면 남는 글은 `rest`로 돌려준다.
    package mutating func match(_ text: String) -> (pieces: [Piece], rest: String) {
        var pieces: [Piece] = []
        var remaining = text.unicodeScalars[...]
        while let scalar = remaining.first, let shapeId = nextShapeId {
            let expected = units.prefix(scalar.utf16.count)
            let isSame = expected.elementsEqual(scalar.utf16)
            let taken = isSame ? remaining.prefix(1) : remaining
            if pieces.last?.shapeId == shapeId {
                pieces[pieces.count - 1].text += String(taken)
            } else {
                pieces.append(Piece(text: String(taken), shapeId: shapeId))
            }
            remaining = remaining.dropFirst(taken.count)
            units = isSame ? units.dropFirst(expected.count) : []
            shapeIds = isSame ? shapeIds.dropFirst(expected.count) : []
        }
        return (pieces, String(remaining))
    }
}

package extension HwpEditableDocument {
    /// 지우기 전에 부른다. 구간이 여러 문단에 걸치면 첫 문단에 든 몫만 본다.
    func deletedText(in range: HwpEditRange) -> HwpDeletedText? {
        guard let paragraph = paragraph(at: range.start.path) else {
            return nil
        }
        let end = range.end.path == range.start.path ? range.end.offset : Int.max
        var units: [UInt16] = []
        var shapeIds: [UInt32] = []
        for character in paragraph.editCharacters
            where character.offset >= range.start.offset && character.end <= end
        {
            switch character.kind {
            case .definition, .hidden: continue
            case .text, .lineBreak, .tab, .symbol, .object: break
            }
            guard units.count < HwpDeletedText.limit,
                  let shapeId = paragraph.shapeIds(in: character.offset ..< character.end).first
            else {
                break
            }
            // 글자가 아닌 것은 다시 들어올 수 없다. 자리만 채워 다른 글자로 보이게 한다.
            units.append(character.kind == .text ? character.value : 0xFFFC)
            shapeIds.append(shapeId)
        }
        return shapeIds.isEmpty ? nil : HwpDeletedText(units: units, shapeIds: shapeIds)
    }

    /// 모양 하나의 서식.
    func charFormat(ofShape id: UInt32) -> HwpCharFormat? {
        let shapes = file.docInfo.idMappings.charShapeArray
        return shapes.indices.contains(Int(id)) ? HwpCharFormat(shapes[Int(id)]) : nil
    }
}
