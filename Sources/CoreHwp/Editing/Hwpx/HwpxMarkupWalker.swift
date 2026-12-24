import Foundation

/// 토큰에 이름공간과 중첩을 입혀 요소 사건으로 바꾼다.
///
/// 요소 판정은 읽기 경로(`HwpxXMLNode.isNamed(_:in:)`)와 같은 (URI, local name)이다 —
/// 접두사는 문서마다 다를 수 있어 문자열로 비교하지 않는다.
struct HwpxMarkupWalker {
    struct Element: Sendable {
        var localName: String
        var namespaceURI: String
        var token: HwpxMarkupScanner.Token

        func isParagraph(_ name: String) -> Bool {
            localName == name && namespaceURI == HwpxNamespace.paragraph
        }
    }

    enum Event {
        /// 빈 태그도 `start`와 `end`를 차례로 낸다. 이때 `end`의 범위는 비어 있다.
        case start(Element)
        case end(Range<Int>)
        case content(HwpxMarkupScanner.Token)
    }

    private struct OpenElement {
        var name: Range<Int>
        var declaredPrefixes: [String]
    }

    private var scanner: HwpxMarkupScanner
    private var openElements: [OpenElement] = []
    private var bindings: [String: [String]]
    private var pendingEnd: Range<Int>?

    var bytes: [UInt8] {
        scanner.bytes
    }

    /// 지금 열려 있는 요소 수. `start`를 받은 직후에는 그 요소까지 센다.
    var depth: Int {
        openElements.count
    }

    /// - Parameter bindings: 조각을 감싸는 바깥 요소들의 접두사 선언
    init(_ bytes: [UInt8], bindings: [String: String] = [:]) {
        scanner = HwpxMarkupScanner(bytes)
        self.bindings = bindings.mapValues { [$0] }
        self.bindings["xml"] = ["http://www.w3.org/XML/1998/namespace"]
    }

    mutating func next() throws -> Event? {
        if let range = pendingEnd {
            pendingEnd = nil
            closeElement()
            return .end(range)
        }
        guard let token = try scanner.next() else {
            guard openElements.isEmpty else {
                throw HwpxMarkupScanner.malformed("unclosed element", at: scanner.position)
            }
            return nil
        }
        switch token.kind {
        case .startTag, .emptyTag:
            let element = try open(token)
            if token.kind == .emptyTag {
                pendingEnd = token.range.upperBound ..< token.range.upperBound
            }
            return .start(element)
        case .endTag:
            guard let current = openElements.last,
                  bytes[current.name].elementsEqual(bytes[token.name])
            else {
                throw HwpxMarkupScanner.malformed("mismatched end tag", at: token.range.lowerBound)
            }
            closeElement()
            return .end(token.range)
        case .text, .cdata, .comment, .instruction, .byteOrderMark:
            return .content(token)
        }
    }

    /// 접두사가 지금 가리키는 URI. 기본 이름공간의 접두사는 빈 문자열이다.
    func namespaceURI(ofPrefix prefix: String) -> String? {
        bindings[prefix]?.last
    }

    /// 지금 유효한 접두사 선언 (`xml` 제외).
    var currentBindings: [String: String] {
        bindings.compactMapValues(\.last).filter { $0.key != "xml" }
    }

    /// 접두사가 없는 속성의 해독한 값.
    func attribute(_ name: String, of element: Element) throws -> String? {
        try HwpxMarkup.attribute(name, in: element.token.attributes, of: bytes)
    }

    private mutating func open(_ token: HwpxMarkupScanner.Token) throws -> Element {
        guard openElements.count < HwpxXMLTreeParser.maximumElementDepth else {
            throw HwpxMarkupScanner.malformed(
                "element depth exceeds \(HwpxXMLTreeParser.maximumElementDepth)",
                at: token.range.lowerBound
            )
        }
        var declared: [String] = []
        for attribute in token.attributes {
            guard let prefix = HwpxMarkup.declaredPrefix(attribute, in: bytes) else {
                continue
            }
            let uri = try HwpxMarkupText.attributeValue(in: attribute.value, of: bytes)
            // 접두사 선언은 취소할 수 없다(XML 1.0). 읽기 경로는 이런 선언을 무시한다.
            guard prefix.isEmpty || !uri.isEmpty else {
                throw HwpxMarkupScanner.malformed(
                    "prefix '\(prefix)' without namespace", at: attribute.name.lowerBound
                )
            }
            bindings[prefix, default: []].append(uri)
            declared.append(prefix)
        }
        openElements.append(OpenElement(name: token.name, declaredPrefixes: declared))

        // `XMLParser`는 이름공간 규칙에 어긋난 이름(`p:1a`·`p::a`·`:a`)을 나누지 않고 통째로
        // 읽는다. 같은 요소를 다르게 부르게 되므로 받지 않는다.
        let name = bytes[token.name]
        if let colon = name.firstIndex(of: .colon) {
            let local = name[(colon + 1)...]
            guard colon > name.startIndex, let first = local.first, !first.isInvalidNameStart,
                  !local.contains(.colon)
            else {
                throw HwpxMarkupScanner.malformed("invalid prefix", at: name.startIndex)
            }
        }
        let (prefix, localName) = HwpxMarkup.splitName(token.name, in: bytes)
        guard let uri = namespaceURI(ofPrefix: prefix) else {
            guard prefix.isEmpty else {
                throw HwpxMarkupScanner.malformed(
                    "unbound prefix '\(prefix)'", at: token.range.lowerBound
                )
            }
            return Element(localName: localName, namespaceURI: "", token: token)
        }
        return Element(localName: localName, namespaceURI: uri, token: token)
    }

    private mutating func closeElement() {
        guard let closed = openElements.popLast() else {
            return
        }
        for prefix in closed.declaredPrefixes {
            _ = bindings[prefix]?.popLast()
        }
    }
}
