import Foundation

/// UTF-8 XML을 바이트 범위로 훑는 토크나이저.
///
/// 읽기 경로의 `HwpxXMLTreeParser`는 접두사·속성 순서·엔티티 철자·위치를 버리고,
/// `XMLParser`가 주는 열 번호는 문자 단위라 바이트 위치로 되돌릴 수 없다. 손대지 않은
/// 바이트를 그대로 되쓰려면 원본 위치가 필요해 따로 둔다. UTF-8 연속 바이트는 ASCII
/// 마크업 문자와 겹치지 않으므로 바이트 단위로 훑어도 글자를 가르지 않는다.
///
/// 토큰을 이으면 입력 전체가 빈틈없이 덮인다.
struct HwpxMarkupScanner {
    enum Kind: Sendable {
        case startTag, emptyTag, endTag
        case text, cdata
        case comment, instruction, byteOrderMark
    }

    /// 이름과 따옴표 안쪽 값의 바이트 범위. 이름에는 접두사가 들어 있다.
    struct Attribute: Sendable {
        var name: Range<Int>
        var value: Range<Int>
    }

    struct Token: Sendable {
        var kind: Kind
        var range: Range<Int>
        /// 태그가 아니면 비어 있다.
        var name: Range<Int>
        var attributes: [Attribute] = []
    }

    static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    let bytes: [UInt8]
    private(set) var position = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// 다음 토큰. 입력이 끝나면 nil이다.
    mutating func next() throws -> Token? {
        guard position < bytes.count else {
            return nil
        }
        let start = position
        if start == 0, bytes.starts(with: Self.byteOrderMark) {
            return finish(.byteOrderMark, from: start, at: 3)
        }
        guard bytes[start] == .lessThan else {
            return try scanText()
        }
        if matches("<!--", at: start) {
            return try finish(.comment, from: start, at: end(of: "-->", from: start + 4))
        }
        if matches("<![CDATA[", at: start) {
            return try finish(.cdata, from: start, at: end(of: "]]>", from: start + 9))
        }
        if matches("<?", at: start) {
            return try finish(.instruction, from: start, at: end(of: "?>", from: start + 2))
        }
        if matches("<!", at: start) {
            throw Self.malformed("markup declaration", at: start)
        }
        return try scanTag()
    }

    static func malformed(_ reason: String, at offset: Int) -> HwpEditError {
        .unsupportedContent("malformed XML at byte \(offset): \(reason)")
    }
}

private extension HwpxMarkupScanner {
    mutating func finish(_ kind: Kind, from start: Int, at end: Int) -> Token {
        position = end
        return Token(kind: kind, range: start ..< end, name: start ..< start)
    }

    func matches(_ literal: StaticString, at offset: Int) -> Bool {
        let count = literal.utf8CodeUnitCount
        guard count <= bytes.count - offset else {
            return false
        }
        return literal.withUTF8Buffer { buffer in
            for index in 0 ..< count where bytes[offset + index] != buffer[index] {
                return false
            }
            return true
        }
    }

    func end(of literal: StaticString, from offset: Int) throws -> Int {
        var index = offset
        while index < bytes.count {
            if matches(literal, at: index) {
                return index + literal.utf8CodeUnitCount
            }
            index += 1
        }
        throw Self.malformed("missing '\(literal)'", at: offset)
    }

    mutating func scanText() throws -> Token {
        let start = position
        var index = start
        while index < bytes.count, bytes[index] != .lessThan {
            let byte = bytes[index]
            guard byte >= 0x20 || byte.isMarkupSpace else {
                throw Self.malformed("control character", at: index)
            }
            if byte == .greaterThan, index - start >= 2,
               bytes[index - 1] == .closeBracket, bytes[index - 2] == .closeBracket
            {
                throw Self.malformed("']]>' in text", at: index)
            }
            index += 1
        }
        return finish(.text, from: start, at: index)
    }

    mutating func scanTag() throws -> Token {
        let start = position
        let isEnd = start + 1 < bytes.count && bytes[start + 1] == .slash
        var index = start + (isEnd ? 2 : 1)
        let name = try scanName(at: &index)
        var attributes: [Attribute] = []
        while true {
            let hadSpace = skipSpaces(at: &index)
            guard index < bytes.count else {
                throw Self.malformed("unterminated tag", at: start)
            }
            if bytes[index] == .greaterThan {
                index += 1
                break
            }
            if bytes[index] == .slash {
                guard !isEnd, index + 1 < bytes.count, bytes[index + 1] == .greaterThan else {
                    throw Self.malformed("unexpected '/'", at: index)
                }
                index += 2
                position = index
                try checkDuplicates(in: attributes)
                return Token(
                    kind: .emptyTag, range: start ..< index, name: name, attributes: attributes
                )
            }
            guard hadSpace, !isEnd else {
                throw Self.malformed("unexpected character in tag", at: index)
            }
            try attributes.append(scanAttribute(at: &index))
        }
        position = index
        try checkDuplicates(in: attributes)
        return Token(
            kind: isEnd ? .endTag : .startTag, range: start ..< index,
            name: name, attributes: attributes
        )
    }

    /// 보통 태그는 서로 비교하는 편이 빠르지만, 속성이 많으면 시간이 제곱으로 들어 집합을 쓴다.
    func checkDuplicates(in attributes: [Attribute]) throws {
        var duplicate: Attribute?
        if attributes.count <= 16 {
            for (index, attribute) in attributes.enumerated() where duplicate == nil {
                let isRepeated = attributes[..<index].contains {
                    bytes[$0.name].elementsEqual(bytes[attribute.name])
                }
                duplicate = isRepeated ? attribute : nil
            }
        } else {
            var names: Set<ArraySlice<UInt8>> = []
            duplicate = attributes.first { !names.insert(bytes[$0.name]).inserted }
        }
        if let duplicate {
            throw Self.malformed("duplicate attribute", at: duplicate.name.lowerBound)
        }
    }

    func scanName(at index: inout Int) throws -> Range<Int> {
        let start = index
        while index < bytes.count {
            let byte = bytes[index]
            if byte.isMarkupSpace || byte == .greaterThan || byte == .slash || byte == .equals {
                break
            }
            // 이름에 올 수 없는 바이트를 이름에 넣으면 뒤의 태그 경계를 잘못 읽는다.
            guard byte > 0x20, byte != .lessThan, byte != .ampersand,
                  byte != .quote, byte != .apostrophe
            else {
                throw Self.malformed("invalid name", at: index)
            }
            index += 1
        }
        guard start < index, !bytes[start].isInvalidNameStart else {
            throw Self.malformed("invalid name", at: start)
        }
        return start ..< index
    }

    func scanAttribute(at index: inout Int) throws -> Attribute {
        let name = try scanName(at: &index)
        _ = skipSpaces(at: &index)
        guard index < bytes.count, bytes[index] == .equals else {
            throw Self.malformed("attribute without value", at: name.lowerBound)
        }
        index += 1
        _ = skipSpaces(at: &index)
        guard index < bytes.count, bytes[index] == .quote || bytes[index] == .apostrophe else {
            throw Self.malformed("unquoted attribute value", at: name.lowerBound)
        }
        let quote = bytes[index]
        index += 1
        let start = index
        while index < bytes.count, bytes[index] != quote {
            guard bytes[index] != .lessThan,
                  bytes[index] >= 0x20 || bytes[index].isMarkupSpace
            else {
                throw Self.malformed("invalid character in attribute value", at: index)
            }
            index += 1
        }
        guard index < bytes.count else {
            throw Self.malformed("unterminated attribute value", at: start)
        }
        let value = start ..< index
        index += 1
        return Attribute(name: name, value: value)
    }

    func skipSpaces(at index: inout Int) -> Bool {
        let start = index
        while index < bytes.count, bytes[index].isMarkupSpace {
            index += 1
        }
        return index > start
    }
}

extension UInt8 {
    static let lessThan: UInt8 = 0x3C
    static let greaterThan: UInt8 = 0x3E
    static let slash: UInt8 = 0x2F
    static let equals: UInt8 = 0x3D
    static let quote: UInt8 = 0x22
    static let apostrophe: UInt8 = 0x27
    static let ampersand: UInt8 = 0x26
    static let semicolon: UInt8 = 0x3B
    static let closeBracket: UInt8 = 0x5D
    static let colon: UInt8 = 0x3A
    static let numberSign: UInt8 = 0x23

    /// XML의 공백 넷 (space·tab·LF·CR).
    var isMarkupSpace: Bool {
        self == 0x20 || self == 0x09 || self == 0x0A || self == 0x0D
    }

    /// 숫자·`-`·`.`은 이름 가운데에만 올 수 있다.
    var isInvalidNameStart: Bool {
        (0x30 ... 0x39).contains(self) || self == 0x2D || self == 0x2E
    }
}
