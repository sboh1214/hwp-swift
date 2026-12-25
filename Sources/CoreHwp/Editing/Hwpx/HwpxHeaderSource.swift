import Foundation

/// `header.xml`의 원본 바이트와 글자·문단 모양 정의의 자리.
struct HwpxHeaderSource: Sendable {
    /// 정의 하나의 바이트와 `id` 값의 자리. 자리는 정의의 처음을 0으로 센다.
    struct Definition: Sendable {
        var bytes: ArraySlice<UInt8>
        var idRange: Range<Int>?
        var id: String

        /// `id`를 뺀 나머지 바이트가 같은가.
        func isSameDefinition(as other: Definition) -> Bool {
            guard let idRange, let otherRange = other.idRange,
                  idRange.lowerBound == otherRange.lowerBound,
                  bytes.count - idRange.count == other.bytes.count - otherRange.count
            else {
                return false
            }
            return bytes.prefix(idRange.lowerBound)
                .elementsEqual(other.bytes.prefix(otherRange.lowerBound))
                && bytes.dropFirst(idRange.upperBound)
                .elementsEqual(other.bytes.dropFirst(otherRange.upperBound))
        }
    }

    /// 정의 가족 하나 (`hh:charProperties`·`hh:paraProperties`).
    struct Family: Sendable {
        var definitions: [Definition] = []
        /// 새 정의를 끼울 자리 — 가족의 닫는 태그 앞
        var insertionOffset: Int?
        var itemCountRange: Range<Int>?
    }

    let bytes: [UInt8]
    let envelope: HwpxFragmentEnvelope
    let charShapes: Family
    let paraShapes: Family
    let hasTrackedChanges: Bool
    /// 스타일과 문단 번호가 가리키는 모양
    let referencedShapes: HwpxReferencedShapeIds

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        let markup = try HwpxMarkup(bytes, bindings: [:])
        let roots = markup.content.compactMap { piece -> HwpxMarkupNode? in
            if case let .element(node) = piece {
                return node
            }
            return nil
        }
        guard roots.count == 1, roots[0].isHead("head") else {
            throw HwpEditError.unsupportedContent("header root is not hh:head")
        }
        let root = roots[0]
        let bindings = try Self.declaredBindings(of: root, in: markup)
        envelope = try HwpxFragmentEnvelope(
            rootName: "head", namespace: HwpxNamespace.head, bindings: bindings
        )
        // 읽기 경로는 첫 `refList`와 그 안의 첫 가족만 쓴다.
        let families = root.children.first { $0.isHead("refList") }?.children ?? []
        charShapes = try Self.family(
            families.first { $0.isHead("charProperties") }, of: "charPr", in: markup
        )
        paraShapes = try Self.family(
            families.first { $0.isHead("paraProperties") }, of: "paraPr", in: markup
        )
        hasTrackedChanges = Self.containsTrackedChange(root)
        var referenced = HwpxReferencedShapeIds()
        try Self.collectReferences(root, in: markup, into: &referenced)
        referencedShapes = referenced
    }

    private static func collectReferences(
        _ node: HwpxMarkupNode, in markup: HwpxMarkup, into referenced: inout HwpxReferencedShapeIds
    ) throws {
        try referenced.collect { try markup.attribute($0, of: node) }
        for child in node.children {
            try collectReferences(child, in: markup, into: &referenced)
        }
    }

    private static func declaredBindings(
        of root: HwpxMarkupNode, in markup: HwpxMarkup
    ) throws -> [String: String] {
        var bindings: [String: String] = [:]
        for attribute in root.attributes {
            if let prefix = HwpxMarkup.declaredPrefix(attribute, in: markup.bytes) {
                bindings[prefix] = try HwpxMarkupText.attributeValue(
                    in: attribute.value, of: markup.bytes
                )
            }
        }
        return bindings
    }

    private static func family(
        _ node: HwpxMarkupNode?, of name: String, in markup: HwpxMarkup
    ) throws -> Family {
        var family = Family()
        guard let node else {
            return family
        }
        family.insertionOffset = node.isSelfClosing ? nil : node.contentEnd
        family.itemCountRange = HwpxMarkup.attributeRange(
            "itemCnt", in: node.attributes, of: markup.bytes
        )
        for child in node.children where child.isHead(name) {
            let idRange = HwpxMarkup.attributeRange("id", in: child.attributes, of: markup.bytes)
            try family.definitions.append(Definition(
                bytes: markup.bytes[child.range],
                idRange: idRange.map {
                    $0.lowerBound - child.range.lowerBound
                        ..< $0.upperBound - child.range.lowerBound
                },
                id: markup.attribute("id", of: child) ?? ""
            ))
        }
        return family
    }

    /// 변경 기록 항목이 있는가. `hh:trackchageConfig`는 추적을 켜지 않은 문서에도 있다.
    private static func containsTrackedChange(_ node: HwpxMarkupNode) -> Bool {
        node.children.contains { child in
            child.isHead("trackChange") || containsTrackedChange(child)
        }
    }

    /// 더한 모양을 끼운 `header.xml`. 정의 뒤에만 더하므로 원본의 오프셋은 움직이지 않는다.
    func data(appending shapes: HwpAppendedShapes) throws -> Data {
        var edits = HwpxByteEdits()
        for (family, added) in [
            (charShapes, shapes.charShapes), (paraShapes, shapes.paraShapes),
        ] where !added.isEmpty {
            guard let offset = family.insertionOffset else {
                throw HwpEditError.unsupportedContent("header has no family to append to")
            }
            edits.replace(offset ..< offset, with: added.flatMap { [UInt8]($0) })
            if let range = family.itemCountRange {
                let count = family.definitions.count + added.count
                edits.replace(range, with: Array(String(count).utf8))
            }
        }
        return Data(edits.applied(to: bytes))
    }
}

extension HwpxHeaderSource.Definition {
    /// 편집하며 만든 정의 (`HwpAppendedShapes`의 바이트).
    init(_ data: Data, envelope: HwpxFragmentEnvelope) throws {
        let markup = try HwpxMarkup([UInt8](data), bindings: envelope.bindings)
        guard let node = markup.soleRoot else {
            throw HwpEditError.unsupportedContent("shape definition is not a single element")
        }
        try self.init(
            bytes: markup.bytes[...],
            idRange: HwpxMarkup.attributeRange("id", in: node.attributes, of: markup.bytes),
            id: markup.attribute("id", of: node) ?? ""
        )
    }
}
