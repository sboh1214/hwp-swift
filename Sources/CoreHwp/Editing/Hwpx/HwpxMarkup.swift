import Foundation

/// 원본 바이트 범위를 기억하는 요소.
struct HwpxMarkupNode: Sendable {
    enum Content: Sendable {
        case element(HwpxMarkupNode)
        case other(HwpxMarkupScanner.Token)
    }

    var localName: String
    var namespaceURI: String
    /// 여는 태그부터 닫는 태그까지
    var range: Range<Int>
    var openTag: Range<Int>
    var attributes: [HwpxMarkupScanner.Attribute]
    var isSelfClosing: Bool
    /// `hp:case`가 요구하는 이름공간. 접두사 바인딩은 요소가 열린 때에만 알 수 있다.
    var requiredNamespace: String?
    var content: [Content] = []

    /// 닫는 태그가 시작하는 자리. 빈 태그면 요소의 끝이다.
    var contentEnd = 0

    var children: [HwpxMarkupNode] {
        content.compactMap { piece in
            if case let .element(node) = piece {
                return node
            }
            return nil
        }
    }

    func isParagraph(_ name: String) -> Bool {
        localName == name && namespaceURI == HwpxNamespace.paragraph
    }

    func isHead(_ name: String) -> Bool {
        localName == name && namespaceURI == HwpxNamespace.head
    }
}

/// XML 조각 하나의 바이트와 요소 트리.
struct HwpxMarkup: Sendable {
    let bytes: [UInt8]
    /// 최상위 조각 — 요소가 여럿이거나 사이에 다른 토큰이 있을 수 있다.
    let content: [HwpxMarkupNode.Content]

    /// - Parameter bindings: 조각을 감싸는 바깥 요소들의 접두사 선언
    init(_ bytes: [UInt8], bindings: [String: String]) throws {
        self.bytes = bytes
        var walker = HwpxMarkupWalker(bytes, bindings: bindings)
        var roots: [HwpxMarkupNode.Content] = []
        var stack: [HwpxMarkupNode] = []
        func append(_ piece: HwpxMarkupNode.Content) {
            if stack.isEmpty {
                roots.append(piece)
            } else {
                stack[stack.count - 1].content.append(piece)
            }
        }
        while let event = try walker.next() {
            switch event {
            case let .start(element):
                try stack.append(HwpxMarkupNode(
                    localName: element.localName,
                    namespaceURI: element.namespaceURI,
                    range: element.token.range,
                    openTag: element.token.range,
                    attributes: element.token.attributes,
                    isSelfClosing: element.token.kind == .emptyTag,
                    requiredNamespace: element.isParagraph("case")
                        ? Self.requiredNamespace(of: element, walker: walker) : nil
                ))
            case let .end(range):
                guard var node = stack.popLast() else {
                    continue
                }
                node.range = node.range.lowerBound ..< range.upperBound
                node.contentEnd = range.lowerBound
                append(.element(node))
            case let .content(token):
                append(.other(token))
            }
        }
        content = roots
    }

    /// 요소 하나와 그 앞뒤로 아무것도 없는 조각이면 그 요소.
    var soleRoot: HwpxMarkupNode? {
        guard content.count == 1, case let .element(node) = content[0] else {
            return nil
        }
        return node
    }

    func data(_ range: Range<Int>) -> Data {
        Data(bytes[range])
    }

    func attribute(_ name: String, of node: HwpxMarkupNode) throws -> String? {
        try Self.attribute(name, in: node.attributes, of: bytes)
    }

    /// 요소가 접두사를 선언하는가 — 다른 자리로 옮기면 뜻이 달라질 수 있는 태그다.
    func declaresNamespace(_ node: HwpxMarkupNode) -> Bool {
        node.attributes.contains { Self.declaredPrefix($0, in: bytes) != nil }
    }

    /// 속성 선택자의 해석은 `HwpxXMLTreeParser`와 같다 — 접두사 없는 이름이 먼저고,
    /// 접두사가 있으면 paragraph 이름공간에 묶인 것만 이름 순으로 첫 번째를 쓴다.
    private static func requiredNamespace(
        of element: HwpxMarkupWalker.Element, walker: HwpxMarkupWalker
    ) throws -> String? {
        if let value = try walker.attribute("required-namespace", of: element) {
            return value
        }
        let candidates = element.token.attributes
            .filter { splitName($0.name, in: walker.bytes).localName == "required-namespace" }
            .sorted { walker.bytes[$0.name].lexicographicallyPrecedes(walker.bytes[$1.name]) }
        for candidate in candidates {
            let prefix = splitName(candidate.name, in: walker.bytes).prefix
            if walker.namespaceURI(ofPrefix: prefix) == HwpxNamespace.paragraph {
                return try HwpxMarkupText.attributeValue(in: candidate.value, of: walker.bytes)
            }
        }
        return nil
    }
}

extension HwpxMarkup {
    static func splitName(
        _ range: Range<Int>, in bytes: [UInt8]
    ) -> (prefix: String, localName: String) {
        guard let separator = bytes[range].firstIndex(of: .colon) else {
            return ("", String(decoding: bytes[range], as: UTF8.self))
        }
        return (
            String(decoding: bytes[range.lowerBound ..< separator], as: UTF8.self),
            String(decoding: bytes[(separator + 1) ..< range.upperBound], as: UTF8.self)
        )
    }

    /// `xmlns`·`xmlns:x` 속성이 선언하는 접두사.
    static func declaredPrefix(
        _ attribute: HwpxMarkupScanner.Attribute, in bytes: [UInt8]
    ) -> String? {
        let name = bytes[attribute.name]
        guard name.starts(with: "xmlns".utf8) else {
            return nil
        }
        if name.count == 5 {
            return ""
        }
        // 이름이 빠진 `xmlns:`를 빈 접두사로 읽으면 기본 이름공간이 바뀐다.
        guard name.count > 6, name[name.startIndex + 5] == .colon else {
            return nil
        }
        return String(decoding: name.dropFirst(6), as: UTF8.self)
    }

    static func attributeRange(
        _ name: String, in attributes: [HwpxMarkupScanner.Attribute], of bytes: [UInt8]
    ) -> Range<Int>? {
        attributes.first { bytes[$0.name].elementsEqual(name.utf8) }?.value
    }

    static func attribute(
        _ name: String, in attributes: [HwpxMarkupScanner.Attribute], of bytes: [UInt8]
    ) throws -> String? {
        try attributeRange(name, in: attributes, of: bytes).map {
            try HwpxMarkupText.attributeValue(in: $0, of: bytes)
        }
    }
}

extension HwpxMarkup {
    /// 요소의 자식과, 그 자식이 `hp:switch`의 고른 분기에서 왔는지.
    struct ResolvedChild {
        var node: HwpxMarkupNode
        var isConditional: Bool
    }

    /// `HwpxXMLNode.resolvingSwitches`와 같은 규칙으로 조건 분기를 편 자식 요소들.
    static func resolvedChildren(of node: HwpxMarkupNode) -> [ResolvedChild] {
        node.children.flatMap { child -> [ResolvedChild] in
            guard child.isParagraph("switch") else {
                return [ResolvedChild(node: child, isConditional: false)]
            }
            return branch(of: child).map { ResolvedChild(node: $0, isConditional: true) }
        }
    }

    private static func branch(of switchNode: HwpxMarkupNode) -> [HwpxMarkupNode] {
        for candidate in switchNode.children where candidate.isParagraph("case") {
            if HwpxNamespace.supportedSwitchNamespaces
                .contains(candidate.requiredNamespace ?? "")
            {
                return candidate.children
            }
        }
        return switchNode.children.first { $0.isParagraph("default") }?.children ?? []
    }
}
