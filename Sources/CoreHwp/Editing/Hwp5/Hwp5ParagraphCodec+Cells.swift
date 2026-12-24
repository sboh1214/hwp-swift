import Foundation

/// 표 셀 안 문단을 꺼내고 바꾼다.
extension Hwp5ParagraphCodec {
    func cellParagraphs(in host: Data, control: Int, cell: Int) throws -> [Data] {
        let records = try records(of: host)
        return try locateCell(in: records, control: control, cell: cell)
            .paragraphs.map { records.bytes(of: $0) }
    }

    /// 마지막 문단 표시는 바꾸지 않는다. 문단 수가 바뀌었으면 호출자가 `markingLast`로 맞춘
    /// 문단을 넘긴다 — 여기서 몰래 고치면 호출자가 들고 있는 모델과 갈린다.
    func replacingCellParagraphs(
        in host: Data, control: Int, cell: Int, with paragraphs: [Data]
    ) throws -> Data {
        let records = try records(of: host)
        let location = try locateCell(in: records, control: control, cell: cell)
        guard !paragraphs.isEmpty, let count = UInt16(exactly: paragraphs.count) else {
            throw HwpEditError.outputLimitExceeded("cell has \(paragraphs.count) paragraphs")
        }
        for paragraph in paragraphs {
            let inserted = try self.records(of: paragraph)
            guard inserted.level == location.level, inserted.end == inserted.frames.count else {
                throw HwpEditError.unsupportedContent("paragraph is not at the cell's level")
            }
        }
        var list = records.payload(of: location.list)
        try Hwp5Bytes.patch(count, at: 0, in: &list)

        let listRange = records.frames[location.list].range
        var output = Data(capacity: host.count + 256)
        output.append(Hwp5Bytes.slice(host, 0 ..< listRange.lowerBound))
        try HwpRecordScanner.append(
            tag: HwpSectionTag.listHeader.rawValue, level: location.level, payload: list,
            to: &output
        )
        for paragraph in paragraphs {
            output.append(paragraph)
        }
        let end = location.paragraphs.last.map { records.byteRange(of: $0).upperBound }
            ?? listRange.upperBound
        output.append(Hwp5Bytes.slice(host, end ..< host.count))
        return output
    }

    private struct CellLocation {
        /// LIST_HEADER 프레임
        var list: Int
        /// 셀 문단마다 서브트리의 프레임 구간
        var paragraphs: [Range<Int>]
        /// LIST_HEADER와 셀 문단의 level
        var level: Int
    }

    /// `HwpTable.cellArray`와 같은 번호로 셀을 찾는다. 로더는 TABLE 앞의 LIST_HEADER(캡션)도
    /// `cellArray`에 넣으므로 번호는 함께 세되, 셀이 아니므로 고치게 두지 않는다.
    private func locateCell(
        in records: Hwp5ParagraphRecords, control: Int, cell: Int
    ) throws -> CellLocation {
        let controls = records.children.filter {
            records.tag(of: $0) == HwpSectionTag.ctrlHeader.rawValue
        }
        guard controls.indices.contains(control) else {
            throw HwpEditError.invalidPosition("control \(control) of \(controls.count)")
        }
        let header = controls[control].lowerBound
        guard Hwp5Bytes.words(of: records.payload(of: header)).first
            == HwpCommonCtrlId.table.rawValue
        else {
            throw HwpEditError.invalidPosition("control \(control) is not a table")
        }

        let children = HwpRecordScanner.children(of: header, in: records.frames)
        let table = children.firstIndex { records.tag(of: $0) == HwpSectionTag.table.rawValue }
        let lists = children.indices.filter {
            records.tag(of: children[$0]) == HwpSectionTag.listHeader.rawValue
        }
        guard let table else {
            throw HwpEditError.unsupportedContent("table control has no TABLE record")
        }
        guard lists.indices.contains(cell) else {
            throw HwpEditError.invalidPosition("cell \(cell) of \(lists.count)")
        }
        let list = lists[cell]
        let payload = records.payload(of: children[list].lowerBound)
        guard list > table, payload.count >= Self.minimumCellHeaderSize else {
            throw HwpEditError.unsupportedContent("cell \(cell) is a caption, not a table cell")
        }
        guard children[list].count == 1 else {
            throw HwpEditError.unsupportedContent("cell \(cell) header has child records")
        }
        let paragraphs = children[(list + 1)...].prefix {
            records.tag(of: $0) == HwpSectionTag.paraHeader.rawValue
        }
        guard try Int(payload.readLittleEndianUInt16(at: 0)) == paragraphs.count else {
            throw HwpEditError.unsupportedContent("cell \(cell) paragraph count mismatch")
        }
        return CellLocation(
            list: children[list].lowerBound, paragraphs: Array(paragraphs),
            level: records.frames[children[list].lowerBound].level
        )
    }

    /// 목록 머리 8바이트 + 셀 속성 26바이트. 이보다 짧으면 로더도 셀 속성을 만들지 못한다
    /// (`HwpTableCell.header.cellProperty == nil`).
    private static let minimumCellHeaderSize = 34
}
