import Foundation

/// `hp:p` 바이트를 편집 표현으로 푼다.
///
/// 되쓸 수 없는 구조는 만나는 즉시 거부한다. 놓친 구조가 있어도 코덱이 되쓴 바이트를
/// 원본과 대조하므로 손상으로 이어지지 않는다.
struct HwpxParagraphReader {
    private let markup: HwpxMarkup
    private let charShapes: HwpxShapeReferences
    /// 문단 태그의 접두사 (콜론 포함). 되쓸 때 새 태그가 쓰는 접두사와 같다.
    private let prefix: [UInt8]
    private var runs: [HwpParagraphContent.Run] = []
    private var atoms: [HwpParagraphContent.Atom] = []
    private var textGroupOpenTags: [Int: Data] = [:]
    private var textGroupCount = 0

    static func content(
        of source: Data, bindings: [String: String],
        charShapes: HwpxShapeReferences, paraShapes: HwpxShapeReferences
    ) throws -> HwpParagraphContent {
        let markup = try HwpxMarkup([UInt8](source), bindings: bindings)
        guard let paragraph = markup.soleRoot, paragraph.isParagraph("p") else {
            throw HwpEditError.unsupportedContent("source is not a single hp:p element")
        }
        var reader = try HwpxParagraphReader(
            markup: markup, charShapes: charShapes,
            prefix: HwpxOpenTag(markup.data(paragraph.openTag)).prefix
        )
        return try reader.read(paragraph, paraShapes: paraShapes)
    }

    private mutating func read(
        _ paragraph: HwpxMarkupNode, paraShapes: HwpxShapeReferences
    ) throws -> HwpParagraphContent {
        try checkStructuralTag(paragraph, trackingAttribute: "paraTcId")
        var lineCache: Data?
        for child in paragraph.content {
            guard case let .element(node) = child else {
                throw HwpEditError.unsupportedContent("text or comment directly inside hp:p")
            }
            // 줄 캐시는 언제나 마지막에 되쓰므로 그 뒤에 구간이 오면 순서가 바뀐다.
            if node.isParagraph("run"), lineCache == nil {
                try readRun(node)
            } else if node.isParagraph("linesegarray"), lineCache == nil {
                lineCache = markup.data(node.range)
            } else {
                throw Self.unsupported(node, in: "hp:p")
            }
        }
        // 빈 표 칸을 구간 없이 저장하는 문서가 많다. 읽기 경로는 그런 문단을 0번 모양으로 읽는다.
        if runs.isEmpty {
            runs.append(HwpParagraphContent.Run(charShapeId: 0, openTag: nil, isImplied: true))
        }
        return try HwpParagraphContent(
            header: markup.data(paragraph.openTag),
            paraShapeId: paraShapes.offset(of: markup.attribute("paraPrIDRef", of: paragraph)),
            runs: runs,
            atoms: atoms,
            endRun: runs.count - 1,
            lineCache: lineCache,
            textGroupOpenTags: textGroupOpenTags
        )
    }

    private mutating func readRun(_ node: HwpxMarkupNode) throws {
        try checkStructuralTag(node, trackingAttribute: "charTcId")
        try runs.append(HwpParagraphContent.Run(
            charShapeId: charShapes.offset(of: markup.attribute("charPrIDRef", of: node)),
            openTag: markup.data(node.openTag)
        ))
        if node.content.isEmpty {
            atoms.append(marker(textGroup: nil))
        }
        for child in node.content {
            guard case let .element(element) = child else {
                throw HwpEditError.unsupportedContent("text or comment directly inside hp:run")
            }
            if element.isParagraph("t") {
                try readText(element)
            } else {
                try readControl(element)
            }
        }
    }

    /// 문단·구간·`hp:t`는 태그를 다른 문단으로 옮기거나 되풀이해 쓰므로, 자리에 매인
    /// 정보를 실은 태그는 받지 않는다.
    private func checkStructuralTag(
        _ node: HwpxMarkupNode, trackingAttribute: String?
    ) throws {
        guard !markup.declaresNamespace(node) else {
            throw HwpEditError.unsupportedContent("namespace declared on \(node.localName)")
        }
        if let trackingAttribute, HwpxTrackedChange.isReference(
            try markup.attribute(trackingAttribute, of: node)
        ) {
            throw HwpEditError.unsupportedContent("tracked change on \(node.localName)")
        }
    }

    private static func unsupported(_ node: HwpxMarkupNode, in parent: String) -> HwpEditError {
        .unsupportedContent("element '\(node.localName)' inside \(parent)")
    }
}

// MARK: 컨트롤

private extension HwpxParagraphReader {
    mutating func readControl(_ node: HwpxMarkupNode) throws {
        let target = try Self.controlTarget(of: node)
        guard let child = HwpxRunChild(target) else {
            throw Self.unsupported(target, in: "hp:run")
        }
        atoms.append(HwpParagraphContent.Atom(
            kind: child.kind, value: child.code, width: 8,
            source: .xml(markup.data(node.range)), run: runs.count - 1
        ))
    }

    /// `hp:ctrl`·`hp:switch` 포장 안의 컨트롤 하나. 포장까지가 원자의 바이트다 —
    /// 안쪽 요소만 지우면 빈 포장이 남는다.
    static func controlTarget(of node: HwpxMarkupNode) throws -> HwpxMarkupNode {
        var node = node
        if node.isParagraph("switch") {
            let wrapper = HwpxMarkupNode(
                localName: "run", namespaceURI: node.namespaceURI, range: node.range,
                openTag: node.openTag, attributes: [], isSelfClosing: false,
                content: [.element(node)]
            )
            let branch = HwpxMarkup.resolvedChildren(of: wrapper)
            guard branch.count == 1 else {
                throw HwpEditError.unsupportedContent("hp:switch with \(branch.count) objects")
            }
            node = branch[0].node
        }
        guard node.isParagraph("ctrl") else {
            return node
        }
        let children = node.children
        guard children.count == 1 else {
            throw HwpEditError.unsupportedContent("hp:ctrl with \(children.count) controls")
        }
        return children[0]
    }
}

// MARK: 글자

private extension HwpxParagraphReader {
    func marker(textGroup: Int?) -> HwpParagraphContent.Atom {
        HwpParagraphContent.Atom(
            kind: .marker, value: 0, width: 0, source: .none,
            run: runs.count - 1, textGroup: textGroup
        )
    }

    mutating func readText(_ node: HwpxMarkupNode) throws {
        try checkStructuralTag(node, trackingAttribute: nil)
        let group = textGroupCount
        textGroupCount += 1
        // 저장하지 않은 묶음은 글자가 있으면 `<hp:t>`, 없으면 `<hp:t/>`로 되쓴다.
        let name = node.content.isEmpty ? "t/>" : "t>"
        let plain: [UInt8] = .joining([.lessThan], prefix, Array(name.utf8))
        if !markup.bytes[node.openTag].elementsEqual(plain) {
            textGroupOpenTags[group] = markup.data(node.openTag)
        }
        if node.content.isEmpty {
            atoms.append(marker(textGroup: group))
        }
        for piece in node.content {
            switch piece {
            case let .element(element):
                try readInlineElement(element, group: group)
            case let .other(token):
                guard token.kind == .text else {
                    throw HwpEditError.unsupportedContent("CDATA or comment inside hp:t")
                }
                try readCharacters(token.range, group: group)
            }
        }
    }

    mutating func readCharacters(_ range: Range<Int>, group: Int) throws {
        let run = runs.count - 1
        try HwpxMarkupText.forEachScalar(in: range, of: markup.bytes) { scalar, source in
            var atom = HwpParagraphContent.Atom(
                kind: .text, value: scalar, width: scalar > 0xFFFF ? 2 : 1,
                source: .xml(markup.data(source)), run: run, textGroup: group
            )
            switch scalar {
            case 0x0A:
                atom.kind = .lineBreak
            case 0x09:
                // 날것의 탭 문자는 `hp:tab`과 달리 폭 1이다.
                atom.kind = .symbol
            case 0x0D:
                // 모델에서 문단 끝 문자와 구별되지 않는다.
                throw HwpEditError.unsupportedContent("carriage return inside hp:t")
            case HwpxMarkupText.byteOrderMark:
                // 지금은 읽히더라도 이웃 글자를 고치면 사라질 수 있다.
                throw HwpEditError.unsupportedContent("byte order mark inside hp:t")
            default:
                break
            }
            atoms.append(atom)
        }
    }

    mutating func readInlineElement(_ node: HwpxMarkupNode, group: Int) throws {
        // 매퍼는 인라인 요소를 잎으로 읽으므로 자식이 있으면 위치를 믿지 않는다.
        guard node.namespaceURI == HwpxNamespace.paragraph, node.children.isEmpty else {
            throw Self.unsupported(node, in: "hp:t")
        }
        let kind: HwpParagraphContent.Atom.Kind
        var value: UInt32 = 0
        var width = 1
        switch node.localName {
        case "tab":
            (kind, value, width) = (.tab, 9, 8)
        case "lineBreak":
            (kind, value) = (.lineBreak, 10)
        case "hypen", "hyphen":
            (kind, value) = (.symbol, 24)
        case "nbSpace":
            (kind, value) = (.symbol, 30)
        case "fwSpace":
            (kind, value) = (.symbol, 31)
        case "markpenBegin":
            let closing: [UInt8] = .joining([.lessThan], prefix, Array("markpenEnd/>".utf8))
            (kind, width) = (.rangeBegin(closing: Data(closing)), 0)
        case "markpenEnd":
            (kind, width) = (.rangeEnd, 0)
        case "titleMark":
            (kind, width) = (.point, 0)
        default:
            throw Self.unsupported(node, in: "hp:t")
        }
        atoms.append(HwpParagraphContent.Atom(
            kind: kind, value: value, width: width,
            source: .xml(markup.data(node.range)), run: runs.count - 1, textGroup: group
        ))
    }
}

/// 변경 추적 표시 판정. `hh:trackchageConfig`는 모든 한글 저장본에 있어 근거가 못 된다.
enum HwpxTrackedChange {
    private static let marks: Set<String> = [
        "insertBegin", "insertEnd", "deleteBegin", "deleteEnd",
    ]

    static func isMark(_ element: HwpxMarkupWalker.Element) -> Bool {
        element.namespaceURI == HwpxNamespace.paragraph && marks.contains(element.localName)
    }

    /// `paraTcId`·`charTcId` 값이 변경 기록을 가리키는가. 0과 최댓값은 "없음"이다.
    static func isReference(_ value: String?) -> Bool {
        guard let value, !value.isEmpty else {
            return false
        }
        return UInt32(value).map { $0 != 0 && $0 != .max } ?? true
    }
}
