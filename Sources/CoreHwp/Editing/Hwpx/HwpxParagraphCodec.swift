import Foundation

/// HWPX 문단 바이트의 해독·되쓰기.
struct HwpxParagraphCodec: HwpParagraphSourceCodec {
    /// 구역 루트의 접두사 선언을 실은 포장.
    let envelope: HwpxFragmentEnvelope
    /// 더한 모양까지 등록된 문맥. 파일을 다시 열 때와 같은 참조가 나온다.
    let context: HwpxMappingContext
    let charShapes: HwpxShapeReferences
    let paraShapes: HwpxShapeReferences

    func content(of source: Data) throws -> HwpParagraphContent {
        let source = try removingIndentation(from: source)
        let content = try HwpxParagraphReader.content(
            of: source, bindings: envelope.bindings,
            charShapes: charShapes, paraShapes: paraShapes
        )
        guard try self.source(of: content) == source else {
            throw HwpEditError.unsupportedContent("paragraph cannot be rewritten byte for byte")
        }
        let model: HwpParagraph
        do {
            model = try self.model(of: source, isLast: false)
        } catch let error as HwpError {
            throw HwpEditError.unsupportedContent(String(describing: error))
        }
        try Self.verify(content, matches: model)
        return content
    }

    func source(of content: HwpParagraphContent) throws -> Data {
        try HwpxParagraphWriter.source(
            of: content, charShapes: charShapes, paraShapes: paraShapes
        )
    }

    func model(of source: Data, isLast: Bool) throws -> HwpParagraph {
        let paragraphs = try envelope.parse(source, entry: context.entry)
            .filter { $0.isNamed("p", in: HwpxNamespace.paragraph) }
        guard paragraphs.count == 1 else {
            throw HwpEditError.unsupportedContent("source holds \(paragraphs.count) paragraphs")
        }
        return try HwpxParagraphMapper.map(paragraphs[0], context: context, isLastInList: isLast)
    }

    func removingLineCache(from source: Data) throws -> Data {
        let markup = try HwpxMarkup([UInt8](source), bindings: envelope.bindings)
        var edits = HwpxByteEdits()
        for case let .element(paragraph) in markup.content where paragraph.isParagraph("p") {
            for child in paragraph.children where child.isParagraph("linesegarray") {
                edits.replace(child.range, with: [])
            }
        }
        return edits.isEmpty ? source : Data(edits.applied(to: markup.bytes))
    }

    /// 문단 뼈대의 태그 사이에 넣은 들여쓰기를 뺀다.
    ///
    /// 한글은 들여 쓰지 않지만 다른 도구가 다시 쓴 파일에는 있다. 뜻이 없는 공백이라 고친
    /// 문단에서만 사라진다. `hp:t` 안의 공백은 글자이므로 건드리지 않는다.
    private func removingIndentation(from source: Data) throws -> Data {
        let markup = try HwpxMarkup([UInt8](source), bindings: envelope.bindings)
        var edits = HwpxByteEdits()
        func removeSpace(in content: [HwpxMarkupNode.Content]) {
            for case let .other(token) in content
                where token.kind == .text && markup.bytes[token.range].allSatisfy(\.isMarkupSpace)
            {
                edits.replace(token.range, with: [])
            }
        }
        removeSpace(in: markup.content)
        for case let .element(paragraph) in markup.content where paragraph.isParagraph("p") {
            removeSpace(in: paragraph.content)
            for run in paragraph.children where run.isParagraph("run") {
                removeSpace(in: run.content)
            }
        }
        return edits.isEmpty ? source : Data(edits.applied(to: markup.bytes))
    }

    /// 마지막 문단인지는 위치로 정해져 바이트에 적히지 않는다.
    func markingLast(_: Bool, in source: Data) -> Data {
        source
    }

    func headerForSplit(from header: Data) throws -> Data {
        var tag = try HwpxOpenTag(header)
        // 실물의 `id`는 거의 전부 0이고 고유하지 않다 — 새 번호를 지어내지 않는다.
        for name in ["id", "pageBreak", "columnBreak"] where tag.attributeRange(name) != nil {
            try tag.setAttribute(name, to: "0")
        }
        return tag.data
    }

    func headerForColumnDefinition(from header: Data) -> Data {
        header
    }

    func header(_ header: Data, adoptingStyleOf other: Data) throws -> Data {
        var tag = try HwpxOpenTag(header)
        if let style = try HwpxOpenTag(other).attribute("styleIDRef") {
            try tag.setAttribute("styleIDRef", to: style)
        } else {
            try tag.removeAttribute("styleIDRef")
        }
        return tag.data
    }

    /// 되쓴 바이트가 같아도 글자를 잘못 세면 편집 오프셋이 밀린다 — 글자 하나하나를
    /// 모델의 WCHAR 스트림과 맞춰 본다.
    private static func verify(
        _ content: HwpParagraphContent, matches model: HwpParagraph
    ) throws {
        let mismatch = HwpEditError.unsupportedContent("paragraph disagrees with its model")
        var slotCount = 0
        var expected: [HwpChar] = []
        expected.reserveCapacity(content.atoms.count + 1)
        for atom in content.atoms where atom.width > 0 {
            if atom.occupiesControlSlot {
                slotCount += 1
            }
            guard atom.kind == .text else {
                let type: HwpCharType = atom.occupiesControlSlot
                    ? .extended : atom.width == 8 ? .inline : .char
                expected.append(HwpChar(type: type, value: WCHAR(clamping: atom.value)))
                continue
            }
            guard let scalar = Unicode.Scalar(atom.value) else {
                throw mismatch
            }
            for unit in UTF16.encode(scalar) ?? .init() {
                expected.append(HwpChar(type: .char, value: unit))
            }
        }
        expected.append(HwpChar(type: .char, value: 13))
        guard content.length + 1 == Int(model.paraHeader.charCount),
              slotCount == model.ctrlHeaderArray?.count ?? 0,
              expected == model.paraText?.charArray ?? [],
              content.paraShapeId == Int(model.paraHeader.paraShapeId)
        else {
            throw mismatch
        }
    }
}
