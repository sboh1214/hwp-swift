import Foundation

/// XML 문자 데이터의 해독과 이스케이프.
///
/// 해독 결과는 `XMLParser`가 넘기는 문자열과 같아야 한다 — 편집 오프셋은 해독한 글자로
/// 세고 되쓰기는 원본 바이트로 하므로, 한 글자라도 다르게 세면 엉뚱한 자리를 고친다.
enum HwpxMarkupText {
    /// 텍스트 구간의 스칼라를 원본 바이트 범위와 함께 차례로 넘긴다.
    ///
    /// CRLF와 홀로 온 CR은 LF 하나다 (XML 줄 끝 정규화). 문자 참조로 적은 CR은 그대로다.
    static func forEachScalar(
        in range: Range<Int>, of bytes: [UInt8],
        _ body: (_ scalar: UInt32, _ source: Range<Int>) throws -> Void
    ) throws {
        var index = range.lowerBound
        while index < range.upperBound {
            let start = index
            let byte = bytes[index]
            if byte == .ampersand {
                let scalar = try decodeReference(at: &index, end: range.upperBound, bytes: bytes)
                try body(scalar, start ..< index)
            } else if byte == 0x0D {
                index += 1
                if index < range.upperBound, bytes[index] == 0x0A {
                    index += 1
                }
                try body(0x0A, start ..< index)
            } else if byte < 0x80 {
                index += 1
                try body(UInt32(byte), start ..< index)
            } else {
                let scalar = try decodeMultibyte(at: &index, end: range.upperBound, bytes: bytes)
                try body(scalar, start ..< index)
            }
        }
    }

    /// 텍스트 구간을 해독한 문자열.
    static func text(in range: Range<Int>, of bytes: [UInt8]) throws -> String {
        var scalars = String.UnicodeScalarView()
        try forEachScalar(in: range, of: bytes) { value, _ in
            if let scalar = Unicode.Scalar(value) {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// 속성 값을 해독한 문자열. 날것의 공백 문자는 빈칸 하나로 정규화된다.
    static func attributeValue(in range: Range<Int>, of bytes: [UInt8]) throws -> String {
        guard bytes[range].contains(where: { $0 == .ampersand || $0 < 0x20 }) else {
            return String(decoding: bytes[range], as: UTF8.self)
        }
        var scalars = String.UnicodeScalarView()
        try forEachScalar(in: range, of: bytes) { value, source in
            let isRawSpace = value < 0x20 && bytes[source.lowerBound] != .ampersand
            if let scalar = Unicode.Scalar(isRawSpace ? 0x20 : value) {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// XML 1.0 `Char`. 이 밖의 문자가 하나라도 들어가면 파트 전체가 읽히지 않는다.
    static func isAllowed(_ value: UInt32) -> Bool {
        switch value {
        case 0x09, 0x0A, 0x0D, 0x20 ... 0xD7FF, 0xE000 ... 0xFFFD, 0x10000 ... 0x10FFFF:
            true
        default:
            false
        }
    }

    /// U+FEFF. `XMLParser`가 이웃 글자에 따라 말없이 버려(문자 참조로 적어도 같다) 저장한
    /// 문단이 화면의 문단보다 짧아진다.
    static let byteOrderMark: UInt32 = 0xFEFF

    /// 글자 하나를 `hp:t`에 쓸 바이트. 담을 수 없는 문자면 nil이다.
    ///
    /// `>`는 `]]>`가 우연히 만들어지지 않게 언제나 이스케이프한다.
    static func escaped(_ value: UInt32) -> [UInt8]? {
        switch value {
        case 0x26:
            return Array("&amp;".utf8)
        case 0x3C:
            return Array("&lt;".utf8)
        case 0x3E:
            return Array("&gt;".utf8)
        default:
            guard value >= 0x20, value != byteOrderMark, isAllowed(value),
                  let scalar = Unicode.Scalar(value)
            else {
                return nil
            }
            return Array(String(Character(scalar)).utf8)
        }
    }

    /// 속성 값에 쓸 바이트. 따옴표는 어느 쪽으로 둘러싸도 안전하게 둘 다 이스케이프한다.
    static func escapedAttribute(_ value: String) -> [UInt8] {
        value.utf8.flatMap { byte -> [UInt8] in
            switch byte {
            case .ampersand: Array("&amp;".utf8)
            case .lessThan: Array("&lt;".utf8)
            case .greaterThan: Array("&gt;".utf8)
            case .quote: Array("&quot;".utf8)
            case .apostrophe: Array("&apos;".utf8)
            default: [byte]
            }
        }
    }
}

private extension HwpxMarkupText {
    static func decodeReference(
        at index: inout Int, end: Int, bytes: [UInt8]
    ) throws -> UInt32 {
        let start = index
        var cursor = index + 1
        // 가장 긴 참조는 `&#x10FFFF;`지만 앞자리 0은 허용되므로 여유를 둔다.
        while cursor < end, bytes[cursor] != .semicolon, cursor - start < 32 {
            cursor += 1
        }
        guard cursor < end, bytes[cursor] == .semicolon else {
            throw HwpxMarkupScanner.malformed("unterminated reference", at: start)
        }
        index = cursor + 1
        let name = bytes[(start + 1) ..< cursor]
        guard let value = scalar(named: name), isAllowed(value) else {
            throw HwpxMarkupScanner.malformed("unknown reference", at: start)
        }
        return value
    }

    static func scalar(named name: ArraySlice<UInt8>) -> UInt32? {
        guard name.first == .numberSign else {
            switch String(decoding: name, as: UTF8.self) {
            case "amp": return 0x26
            case "lt": return 0x3C
            case "gt": return 0x3E
            case "quot": return 0x22
            case "apos": return 0x27
            default: return nil
            }
        }
        let digits = name.dropFirst()
        let isHexadecimal = digits.first == 0x78
        let body = String(decoding: isHexadecimal ? digits.dropFirst() : digits, as: UTF8.self)
        // `UInt32("+5")`는 성립하지만 XML 참조로는 틀린 꼴이다.
        guard body.first != "+", body.first != "-" else {
            return nil
        }
        return UInt32(body, radix: isHexadecimal ? 16 : 10)
    }

    static func decodeMultibyte(
        at index: inout Int, end: Int, bytes: [UInt8]
    ) throws -> UInt32 {
        let lead = bytes[index]
        let shape: (length: Int, bits: UInt8, minimum: UInt32)
        switch lead {
        case 0xC2 ... 0xDF: shape = (2, 0x1F, 0x80)
        case 0xE0 ... 0xEF: shape = (3, 0x0F, 0x800)
        case 0xF0 ... 0xF4: shape = (4, 0x07, 0x10000)
        default: throw HwpxMarkupScanner.malformed("invalid UTF-8", at: index)
        }
        guard shape.length <= end - index else {
            throw HwpxMarkupScanner.malformed("truncated UTF-8", at: index)
        }
        var value = UInt32(lead & shape.bits)
        for byte in bytes[(index + 1) ..< (index + shape.length)] {
            guard byte & 0xC0 == 0x80 else {
                throw HwpxMarkupScanner.malformed("invalid UTF-8", at: index)
            }
            value = value << 6 | UInt32(byte & 0x3F)
        }
        guard value >= shape.minimum, isAllowed(value) else {
            throw HwpxMarkupScanner.malformed("invalid character", at: index)
        }
        index += shape.length
        return value
    }
}
