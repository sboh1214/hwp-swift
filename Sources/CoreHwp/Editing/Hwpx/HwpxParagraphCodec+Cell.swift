import Foundation

/// 표 셀 안 문단의 원본 바이트.
extension HwpxParagraphCodec {
    func cellParagraphs(in host: Data, control: Int, cell: Int) throws -> [Data] {
        let list = try cellList(in: host, control: control, cell: cell)
        let starts = list.paragraphs.map(\.lowerBound)
        return list.paragraphs.indices.map { index in
            // 구역과 같은 규칙으로, 다음 문단 앞까지의 바이트는 앞 문단에 붙는다.
            let end = index + 1 < starts.count
                ? starts[index + 1] : list.paragraphs[index].upperBound
            return list.markup.data(starts[index] ..< end)
        }
    }

    func replacingCellParagraphs(
        in host: Data, control: Int, cell: Int, with paragraphs: [Data]
    ) throws -> Data {
        // 문단 없는 셀은 한글이 만들지 않는다.
        guard !paragraphs.isEmpty else {
            throw HwpEditError.integrityViolation("table cell without paragraphs")
        }
        let list = try cellList(in: host, control: control, cell: cell)
        var edits = HwpxByteEdits()
        edits.replace(list.replaceable, with: paragraphs.flatMap { [UInt8]($0) })
        return Data(edits.applied(to: list.markup.bytes))
    }

    private struct CellList {
        var markup: HwpxMarkup
        var paragraphs: [Range<Int>]
        /// 첫 문단의 처음부터 마지막 문단의 끝까지. 문단이 없으면 목록의 끝이다.
        var replaceable: Range<Int>
    }

    private func cellList(in host: Data, control: Int, cell: Int) throws -> CellList {
        let markup = try HwpxMarkup([UInt8](host), bindings: envelope.bindings)
        let paragraphs = markup.content.compactMap { piece -> HwpxMarkupNode? in
            guard case let .element(node) = piece, node.isParagraph("p") else {
                return nil
            }
            return node
        }
        guard paragraphs.count == 1 else {
            throw HwpEditError.unsupportedContent("source holds \(paragraphs.count) paragraphs")
        }
        let slots = HwpxRunChild.controlSlots(of: paragraphs[0])
        guard slots.indices.contains(control), slots[control].node.isParagraph("tbl") else {
            throw HwpEditError.invalidPosition("control \(control) is not a table")
        }
        guard !slots[control].isConditional else {
            throw HwpEditError.unsupportedContent("table inside hp:switch")
        }
        let cells = try Self.unconditionalChildren(of: slots[control].node, named: "tr")
            .flatMap { try Self.unconditionalChildren(of: $0, named: "tc") }
        guard cells.indices.contains(cell) else {
            throw HwpEditError.invalidPosition("cell \(cell) is out of range")
        }
        guard let list = try Self.unconditionalChildren(of: cells[cell], named: "subList").first,
              !list.isSelfClosing
        else {
            throw HwpEditError.unsupportedContent("table cell without hp:subList")
        }
        let ranges = try Self.unconditionalChildren(of: list, named: "p").map(\.range)
        let start = ranges.first?.lowerBound ?? list.contentEnd
        let end = ranges.last?.upperBound ?? list.contentEnd
        return CellList(markup: markup, paragraphs: ranges, replaceable: start ..< end)
    }

    /// 조건 분기를 거치지 않은 자식. 표 구조가 분기에 걸려 있으면 고르지 않은 쪽에 옛
    /// 내용이 남아 프로그램마다 다른 표를 보게 되므로 거부한다.
    private static func unconditionalChildren(
        of node: HwpxMarkupNode, named name: String
    ) throws -> [HwpxMarkupNode] {
        let isWrapped = node.children.contains { child in
            child.isParagraph("switch") && child.children.contains { branch in
                branch.children.contains { $0.isParagraph(name) }
            }
        }
        guard !isWrapped else {
            throw HwpEditError.unsupportedContent("hp:switch around \(name)")
        }
        return node.children.filter { $0.isParagraph(name) }
    }
}
