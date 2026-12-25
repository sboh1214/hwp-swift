import Foundation

/// 편집 표현을 `hp:p` 바이트로 되쓴다.
///
/// 원본에서 온 태그와 원자는 바이트 그대로 쓰고, 편집으로 생긴 것만 새로 만든다. 새
/// 태그의 접두사는 문단 태그에서 가져온다 — 문서가 `hp:`가 아닌 접두사를 쓸 수 있다.
struct HwpxParagraphWriter {
    private typealias Atom = HwpParagraphContent.Atom

    private let content: HwpParagraphContent
    private let charShapes: HwpxShapeReferences
    private let prefix: [UInt8]
    private var output: [UInt8] = []

    static func source(
        of content: HwpParagraphContent,
        charShapes: HwpxShapeReferences, paraShapes: HwpxShapeReferences
    ) throws -> Data {
        var header = try HwpxOpenTag(content.header)
        guard !header.isSelfClosing else {
            throw HwpEditError.unsupportedContent("self-closing paragraph")
        }
        if try paraShapes.offset(of: header.attribute("paraPrIDRef")) != content.paraShapeId {
            try header.setAttribute("paraPrIDRef", to: paraShapes.id(at: content.paraShapeId))
        }
        var writer = HwpxParagraphWriter(
            content: content, charShapes: charShapes, prefix: header.prefix
        )
        writer.output = header.bytes
        try writer.writeRuns()
        writer.output += content.lineCache ?? Data()
        writer.output += header.closing
        return Data(writer.output)
    }

    private mutating func writeRuns() throws {
        let atoms = content.atoms
        var index = 0
        while index < atoms.count {
            let run = atoms[index].run
            let end = atoms[index...].firstIndex { $0.run != run } ?? atoms.count
            try writeRun(run, atoms: atoms[index ..< end])
            index = end
        }
        guard !atoms.isEmpty || !content.runs[content.endRun].isImplied else {
            return
        }
        // 마지막 구간의 모양이 문단 끝 문자의 모양이다. 다르면 빈 구간으로 남긴다.
        if atoms.last?.run != content.endRun {
            try writeRun(content.endRun, atoms: [])
        }
    }

    private mutating func writeRun(
        _ run: Int, atoms: ArraySlice<HwpParagraphContent.Atom>
    ) throws {
        let tag = try openTag(ofRun: run)
        let start = output.count
        output += tag.opening
        let contentStart = output.count
        try writeAtoms(atoms)
        if output.count > contentStart {
            output += tag.closing
            return
        }
        // 표식이 있으면 원본의 빈 구간이라 적힌 꼴을 지키고, 없으면 빈 태그로 쓴다.
        output.removeSubrange(start...)
        output += atoms.isEmpty || tag.isSelfClosing ? tag.selfClosing : tag.bytes + tag.closing
    }

    private func openTag(ofRun index: Int) throws -> HwpxOpenTag {
        guard content.runs.indices.contains(index) else {
            throw HwpEditError.unsupportedContent("run \(index) out of range")
        }
        let run = content.runs[index]
        var tag = try run.openTag.map { try HwpxOpenTag($0) }
            ?? HwpxOpenTag(.joining([.lessThan], prefix, Array("run>".utf8)))
        let reference = try tag.attribute("charPrIDRef")
        if run.openTag == nil || charShapes.offset(of: reference) != run.charShapeId {
            try tag.setAttribute("charPrIDRef", to: charShapes.id(at: run.charShapeId))
        }
        return tag
    }

    private mutating func writeAtoms(_ atoms: ArraySlice<HwpParagraphContent.Atom>) throws {
        var index = atoms.startIndex
        while index < atoms.endIndex {
            let atom = atoms[index]
            if atom.kind.isControl {
                output += try sourceBytes(of: atom)
                index += 1
                continue
            }
            // 빈 구간 표식은 글자가 들어온 뒤에는 뜻이 없다.
            guard atom.kind != .marker || atom.textGroup != nil else {
                index += 1
                continue
            }
            let end = atoms[index...].firstIndex {
                $0.kind.isControl || $0.textGroup != atom.textGroup
            } ?? atoms.endIndex
            try writeText(atoms[index ..< end], group: atom.textGroup)
            index = end
        }
    }

    /// 한 `hp:t`로 이어지는 원자들.
    private mutating func writeText(
        _ atoms: ArraySlice<HwpParagraphContent.Atom>, group: Int?
    ) throws {
        let tag = try group.flatMap { content.textGroupOpenTags[$0] }
            .map { try HwpxOpenTag($0) }
            ?? HwpxOpenTag(.joining([.lessThan], prefix, Array("t/>".utf8)))
        guard atoms.contains(where: { $0.kind != .marker }) else {
            output += tag.isSelfClosing ? tag.bytes : tag.bytes + tag.closing
            return
        }
        output += tag.opening
        for atom in atoms where atom.kind != .marker {
            output += try sourceBytes(of: atom)
        }
        output += tag.closing
    }

    private func sourceBytes(of atom: HwpParagraphContent.Atom) throws -> [UInt8] {
        switch atom.source {
        case let .xml(data):
            return [UInt8](data)
        case .inline, .extended:
            throw HwpEditError.unsupportedContent("HWP control in an HWPX paragraph")
        case .none:
            break
        }
        let element: String
        switch (atom.kind, atom.value) {
        case (.text, _):
            guard let escaped = HwpxMarkupText.escaped(atom.value) else {
                throw HwpEditError.unsupportedContent("character \(atom.value) cannot be stored")
            }
            return escaped
        case (.tab, _):
            element = "tab"
        case (.lineBreak, _):
            element = "lineBreak"
        case (.symbol, 24):
            // 한글이 쓰고 읽는 철자다.
            element = "hypen"
        case (.symbol, 30):
            element = "nbSpace"
        case (.symbol, 31):
            element = "fwSpace"
        default:
            throw HwpEditError.unsupportedContent("control \(atom.value) without source bytes")
        }
        return .joining([.lessThan], prefix, Array(element.utf8), [.slash, .greaterThan])
    }
}
