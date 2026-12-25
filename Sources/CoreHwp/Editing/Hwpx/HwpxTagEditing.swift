import Foundation

/// 바이트 구간 치환 목록. 고치지 않은 바이트는 그대로 남는다.
struct HwpxByteEdits {
    private var edits: [(range: Range<Int>, replacement: [UInt8])] = []

    var isEmpty: Bool {
        edits.isEmpty
    }

    mutating func replace(_ range: Range<Int>, with replacement: [UInt8]) {
        edits.append((range, replacement))
    }

    /// 같은 자리의 삽입은 더한 순서를 지킨다. 구간은 서로 겹치지 않아야 한다.
    func applied(to bytes: [UInt8]) -> [UInt8] {
        let ordered = edits.enumerated().sorted {
            ($0.element.range.lowerBound, $0.offset) < ($1.element.range.lowerBound, $1.offset)
        }
        var output: [UInt8] = []
        output.reserveCapacity(edits.reduce(bytes.count) { $0 + $1.replacement.count })
        var position = 0
        for (_, edit) in ordered where edit.range.lowerBound >= position {
            output += bytes[position ..< edit.range.lowerBound]
            output += edit.replacement
            position = edit.range.upperBound
        }
        output += bytes[position...]
        return output
    }
}

/// 여는 태그 하나. 속성 하나만 고쳐 쓰고 나머지 바이트는 건드리지 않는다.
struct HwpxOpenTag {
    private(set) var bytes: [UInt8]
    private var token: HwpxMarkupScanner.Token

    init(_ data: Data) throws {
        try self.init([UInt8](data))
    }

    init(_ bytes: [UInt8]) throws {
        var scanner = HwpxMarkupScanner(bytes)
        guard let token = try scanner.next(), token.range.count == bytes.count,
              token.kind == .startTag || token.kind == .emptyTag
        else {
            throw HwpxMarkupScanner.malformed("expected a single start tag", at: 0)
        }
        self.bytes = bytes
        self.token = token
    }

    var data: Data {
        Data(bytes)
    }

    var isSelfClosing: Bool {
        token.kind == .emptyTag
    }

    /// 접두사를 포함한 이름.
    var name: [UInt8] {
        Array(bytes[token.name])
    }

    /// 콜론을 포함한 접두사. 없으면 비어 있다.
    var prefix: [UInt8] {
        guard let separator = bytes[token.name].firstIndex(of: .colon) else {
            return []
        }
        return Array(bytes[token.name.lowerBound ... separator])
    }

    func attribute(_ name: String) throws -> String? {
        try HwpxMarkup.attribute(name, in: token.attributes, of: bytes)
    }

    func attributeRange(_ name: String) -> Range<Int>? {
        HwpxMarkup.attributeRange(name, in: token.attributes, of: bytes)
    }

    /// 속성 값을 바꾼다. 없는 속성은 마지막 속성 뒤에 더한다.
    mutating func setAttribute(_ name: String, to value: String) throws {
        let escaped = HwpxMarkupText.escapedAttribute(value)
        var edits = HwpxByteEdits()
        if let range = attributeRange(name) {
            edits.replace(range, with: escaped)
        } else {
            // 값 뒤의 따옴표 하나까지가 마지막 속성이다.
            let end = token.attributes.last.map { $0.value.upperBound + 1 }
                ?? token.name.upperBound
            edits.replace(
                end ..< end, with: Array(" \(name)=\"".utf8) + escaped + Array("\"".utf8)
            )
        }
        self = try HwpxOpenTag(edits.applied(to: bytes))
    }

    /// 속성을 앞의 공백과 함께 지운다.
    mutating func removeAttribute(_ name: String) throws {
        guard let attribute = token.attributes.first(where: {
            bytes[$0.name].elementsEqual(name.utf8)
        }) else {
            return
        }
        var start = attribute.name.lowerBound
        while start > token.name.upperBound, bytes[start - 1].isMarkupSpace {
            start -= 1
        }
        var edits = HwpxByteEdits()
        edits.replace(start ..< attribute.value.upperBound + 1, with: [])
        self = try HwpxOpenTag(edits.applied(to: bytes))
    }

    /// 내용을 담을 수 있는 꼴 (`<x>`).
    var opening: [UInt8] {
        isSelfClosing ? .joining(Array(bytes.dropLast(2)), [.greaterThan]) : bytes
    }

    /// 내용이 없는 꼴 (`<x/>`).
    var selfClosing: [UInt8] {
        isSelfClosing ? bytes : .joining(Array(bytes.dropLast()), [.slash, .greaterThan])
    }

    var closing: [UInt8] {
        .joining([.lessThan, .slash], Array(name), [.greaterThan])
    }
}

extension [UInt8] {
    /// 태그 조각을 잇는다. 리터럴이 섞인 `+` 사슬은 옛 컴파일러가 타입을 제때 풀지 못한다.
    static func joining(_ parts: [UInt8]...) -> [UInt8] {
        parts.reduce(into: []) { $0 += $1 }
    }
}

/// 조각을 읽기 경로의 파서에 넣으려고 감싸는 루트 태그.
///
/// 문단이나 모양 정의 하나만 떼면 접두사 선언이 빠져 파싱되지 않는다. 원본 루트의 선언을
/// 그대로 실은 태그로 감싸면 파일 전체를 읽을 때와 같은 노드가 나온다.
struct HwpxFragmentEnvelope: Sendable {
    let bindings: [String: String]
    private let open: Data
    private let close: Data

    /// - Parameter namespace: 루트 요소의 이름공간. `bindings`에 접두사가 있어야 한다.
    init(rootName: String, namespace: String, bindings: [String: String]) throws {
        let prefixes = bindings.filter { $0.value == namespace }.keys.sorted()
        guard let prefix = prefixes.first else {
            throw HwpEditError.unsupportedContent("no prefix is bound to \(namespace)")
        }
        self.bindings = bindings
        let name = prefix.isEmpty ? rootName : "\(prefix):\(rootName)"
        var open = Array("<\(name)".utf8)
        for (declared, uri) in bindings.sorted(by: { $0.key < $1.key }) {
            open += Array(declared.isEmpty ? " xmlns=\"".utf8 : " xmlns:\(declared)=\"".utf8)
            open += HwpxMarkupText.escapedAttribute(uri)
            open.append(.quote)
        }
        open.append(.greaterThan)
        self.open = Data(open)
        close = Data("</\(name)>".utf8)
    }

    /// 감싼 조각의 최상위 요소들. `hp:switch`는 이미 풀려 있다.
    func parse(_ fragment: Data, entry: String) throws -> [HwpxXMLNode] {
        var wrapped = Data(capacity: open.count + fragment.count + close.count)
        wrapped.append(open)
        wrapped.append(fragment)
        wrapped.append(close)
        return try HwpxXMLTreeParser.parse(wrapped, entry: entry).childElements
    }
}
