import Foundation

/// 문단 레코드 → 편집 표현.
extension Hwp5ParagraphCodec {
    func content(of source: Data) throws -> HwpParagraphContent {
        let records = try records(of: source)
        guard records.end == records.frames.count else {
            throw HwpEditError.unsupportedContent("records outside the paragraph")
        }
        let children = try Hwp5ParagraphChildren(records)
        let content: HwpParagraphContent
        do {
            content = try makeContent(records, children)
        } catch let error as HwpError {
            throw HwpEditError.unsupportedContent(String(describing: error))
        }
        // 해석하며 놓친 것이 하나라도 있으면 여기서 걸린다. 손상된 채 저장하느니 편집을 막는다.
        guard try Self.isSameSource(self.source(of: content), as: source) else {
            throw HwpEditError.unsupportedContent("paragraph records cannot be written back as is")
        }
        return content
    }

    /// 컨트롤 마스크 말고는 같은 바이트인가.
    ///
    /// 문단에 없는 컨트롤까지 마스크에 켜 둔 저장본이 있고, 한글은 연다. 마스크는 글자에서 다시
    /// 세는 값이라 고친 문단에서는 바로잡힌다.
    private static func isSameSource(_ rewritten: Data, as source: Data) -> Bool {
        let mask = 4 + Hwp5ParaHeaderLayout.controlMask
        let rest = mask + MemoryLayout<UInt32>.size
        return rewritten.count == source.count
            && rewritten.prefix(mask) == source.prefix(mask)
            && rewritten.dropFirst(rest) == source.dropFirst(rest)
    }

    private func makeContent(
        _ records: Hwp5ParagraphRecords, _ children: Hwp5ParagraphChildren
    ) throws -> HwpParagraphContent {
        typealias Layout = Hwp5ParaHeaderLayout
        let header = records.payload(of: 0)
        guard Layout.sizes.contains(header.count) else {
            throw HwpEditError.unsupportedContent("PARA_HEADER has \(header.count) bytes")
        }
        let units = try children.text.map { child in
            try Self.textUnits(of: records.payload(of: child))
        } ?? []

        var atoms = try Hwp5AtomReader(units: units, records: records).atoms(children.controls)
        let shapes = Hwp5Bytes.words(of: records.payload(of: children.charShape))
        let (runs, endRun) = try Self.assignRuns(from: shapes, to: &atoms)
        try Self.assignTrailingGroups(count: children.memoGroups.count, to: &atoms)

        return try HwpParagraphContent(
            header: header,
            paraShapeId: Int(header.readLittleEndianUInt16(at: Layout.paraShapeId)),
            runs: runs,
            atoms: atoms,
            endRun: endRun,
            rangeTags: children.rangeTag.map {
                try Self.rangeTags(of: records.payload(of: $0), length: units.count + 1)
            } ?? [],
            lineCache: children.lineSeg.map { records.payload(of: $0) },
            trailingGroups: children.memoGroups.map { records.bytes(of: $0) },
            hasReliableGroupOrder: children.memoGroups.count < 2,
            level: records.level
        )
    }

    /// 문단 끝 문자를 뺀 WCHAR 열. 끝 문자는 마지막에 정확히 하나 있어야 한다.
    private static func textUnits(of payload: Data) throws -> [UInt16] {
        guard payload.count.isMultiple(of: 2) else {
            throw HwpEditError.unsupportedContent("PARA_TEXT has an odd byte count")
        }
        var units = Hwp5Bytes.units(of: payload)
        guard units.popLast() == Hwp5ControlCode.paragraphEnd else {
            throw HwpEditError.unsupportedContent("PARA_TEXT does not end with a paragraph break")
        }
        return units
    }

    /// PARA_CHAR_SHAPE 항목마다 구간 하나를 만들고 원자에 나눠 준다.
    ///
    /// 앞 항목과 모양이 같은 항목(5.0.2.2 저장본에 있다)은 `openTag`에 빈 값을 적어 둔다. 되쓸
    /// 때 원본의 경계와, 두 문단을 합쳐 생긴 같은 모양의 이음매를 가리는 유일한 단서다.
    private static func assignRuns(
        from words: [UInt32], to atoms: inout [HwpParagraphContent.Atom]
    ) throws -> (runs: [HwpParagraphContent.Run], endRun: Int) {
        guard words.count >= 2, words[0] == 0 else {
            throw HwpEditError.unsupportedContent("PARA_CHAR_SHAPE does not start at 0")
        }
        let runs = stride(from: 1, to: words.count, by: 2).map { index in
            let isRedundant = index > 1 && words[index] == words[index - 2]
            return HwpParagraphContent.Run(
                charShapeId: Int(words[index]), openTag: isRedundant ? Data() : nil
            )
        }
        var run = 0
        var position = 0
        // 다음 구간의 시작이 지금 자리면 넘어간다. 원자 안쪽을 가리키면 되쓸 수 없다.
        func advance() throws {
            guard run + 1 < runs.count else {
                return
            }
            let next = Int(words[(run + 1) * 2])
            if next == position {
                run += 1
            } else if next < position {
                throw HwpEditError.unsupportedContent("char shape starts inside a character")
            }
        }
        for index in atoms.indices {
            if index > 0 {
                try advance()
            }
            atoms[index].run = run
            position += atoms[index].width
        }
        if !atoms.isEmpty {
            try advance()
        }
        guard run == runs.count - 1 else {
            throw HwpEditError.unsupportedContent("char shape starts past the paragraph end")
        }
        return (runs, run)
    }

    /// 메모 필드와 메모 묶음은 순서로 짝짓는다. 개수가 다르면 어느 것이 남는 메모인지 모른다.
    private static func assignTrailingGroups(
        count: Int, to atoms: inout [HwpParagraphContent.Atom]
    ) throws {
        let owners = atoms.indices.filter { index in
            guard atoms[index].kind == .fieldBegin,
                  case let .extended(payload, _) = atoms[index].source
            else {
                return false
            }
            return Hwp5Bytes.words(of: payload).first == Hwp5ControlId.memoField
        }
        guard owners.count == count else {
            throw HwpEditError.unsupportedContent(
                "\(owners.count) memo fields but \(count) memo lists"
            )
        }
        for index in owners {
            atoms[index].ownsTrailingGroup = true
        }
    }

    private static func rangeTags(
        of payload: Data, length: Int
    ) throws -> [HwpParagraphContent.RangeTag] {
        let words = Hwp5Bytes.words(of: payload)
        return try stride(from: 0, to: words.count - 2, by: 3).map { index in
            let tag = HwpParagraphContent.RangeTag(
                start: Int(words[index]), end: Int(words[index + 1]), tag: words[index + 2]
            )
            guard tag.start <= tag.end, tag.end <= length else {
                throw HwpEditError.unsupportedContent("range tag is outside the paragraph")
            }
            return tag
        }
    }
}

/// 문단 직속 자식의 역할. 한글이 쓰는 순서
/// `TEXT? CHAR_SHAPE LINE_SEG? RANGE_TAG? CTRL_HEADER* (메모 묶음)*`만 받는다.
struct Hwp5ParagraphChildren {
    var text: Int?
    var charShape: Int
    var lineSeg: Int?
    var rangeTag: Int?
    /// CTRL_HEADER 서브트리의 프레임 구간
    var controls: [Range<Int>] = []
    /// MEMO_LIST부터 그 메모의 마지막 문단까지의 프레임 구간
    var memoGroups: [Range<Int>] = []

    init(_ records: Hwp5ParagraphRecords) throws {
        var remaining = records.children[...]

        func popLeaf(_ tag: HwpSectionTag) throws -> Int? {
            guard let first = remaining.first, records.tag(of: first) == tag.rawValue else {
                return nil
            }
            guard first.count == 1 else {
                throw HwpEditError.unsupportedContent("\(tag) record has children")
            }
            remaining.removeFirst()
            return first.lowerBound
        }

        text = try popLeaf(.paraText)
        guard let charShape = try popLeaf(.paraCharShape) else {
            throw HwpEditError.unsupportedContent("PARA_CHAR_SHAPE is missing or out of order")
        }
        self.charShape = charShape
        lineSeg = try popLeaf(.paraLineSeg)
        rangeTag = try popLeaf(.paraRangeTag)
        while let first = remaining.first,
              records.tag(of: first) == HwpSectionTag.ctrlHeader.rawValue
        {
            controls.append(first)
            remaining.removeFirst()
        }
        while let first = remaining.first,
              records.tag(of: first) == HwpSectionTag.memoList.rawValue
        {
            remaining.removeFirst()
            let paragraphs = try Self.popList(&remaining, records)
            memoGroups.append(first.lowerBound ..< paragraphs)
        }
        if let first = remaining.first {
            throw HwpEditError.unsupportedContent(
                "unexpected paragraph child tag \(records.tag(of: first))"
            )
        }
    }

    /// LIST_HEADER와 그것이 적은 수만큼의 문단을 꺼내고 끝 프레임을 돌려준다.
    private static func popList(
        _ remaining: inout ArraySlice<Range<Int>>, _ records: Hwp5ParagraphRecords
    ) throws -> Int {
        guard let list = remaining.popFirst(),
              records.tag(of: list) == HwpSectionTag.listHeader.rawValue
        else {
            throw HwpEditError.unsupportedContent("memo list has no LIST_HEADER")
        }
        var end = list.upperBound
        var count = 0
        while let paragraph = remaining.first,
              records.tag(of: paragraph) == HwpSectionTag.paraHeader.rawValue
        {
            remaining.removeFirst()
            end = paragraph.upperBound
            count += 1
        }
        let words = Hwp5Bytes.units(of: records.payload(of: list.lowerBound))
        guard count > 0, words.first.map(Int.init) == count else {
            throw HwpEditError.unsupportedContent("memo list paragraph count mismatch")
        }
        return end
    }
}

/// WCHAR 열 → 원자. extended 제어 문자에는 같은 순번의 CTRL_HEADER 서브트리를 붙인다.
private struct Hwp5AtomReader {
    let units: [UInt16]
    let records: Hwp5ParagraphRecords

    private typealias Atom = HwpParagraphContent.Atom

    func atoms(_ controls: [Range<Int>]) throws -> [HwpParagraphContent.Atom] {
        var atoms: [Atom] = []
        atoms.reserveCapacity(units.count)
        var remaining = controls[...]
        var index = 0
        while index < units.count {
            let atom = switch Hwp5ControlCode.form(of: units[index]) {
            case .character:
                character(at: index)
            case .inline:
                try inline(at: index)
            case .extended:
                try extended(at: index, controls: &remaining)
            case .unreadable:
                throw HwpEditError.unsupportedContent(
                    "character code \(units[index]) in the middle of the text"
                )
            }
            atoms.append(atom)
            index += atom.width
        }
        guard remaining.isEmpty else {
            throw HwpEditError.unsupportedContent(
                "\(remaining.count) CTRL_HEADER records have no control character"
            )
        }
        return atoms
    }

    private func character(at index: Int) -> Atom {
        let unit = units[index]
        var atom = Atom(kind: .text, value: UInt32(unit), width: 1, source: .none, run: 0)
        if unit == Hwp5ControlCode.lineBreak {
            atom.kind = .lineBreak
        } else if unit < 32 {
            atom.kind = .symbol
        } else if UTF16.isLeadSurrogate(unit), index + 1 < units.count,
                  UTF16.isTrailSurrogate(units[index + 1])
        {
            let high = UInt32(unit & 0x3FF) << 10
            atom.value = 0x10000 + high + UInt32(units[index + 1] & 0x3FF)
            atom.width = 2
        }
        return atom
    }

    private func inline(at index: Int) throws -> Atom {
        let kind: Atom.Kind = switch units[index] {
        case Hwp5ControlCode.fieldEnd:
            .fieldEnd
        case Hwp5ControlCode.tab:
            .tab
        default:
            .inlineControl
        }
        return try Atom(
            kind: kind, value: UInt32(units[index]), width: Hwp5ControlCode.width,
            source: .inline(payload: payload(at: index)), run: 0
        )
    }

    private func extended(
        at index: Int, controls: inout ArraySlice<Range<Int>>
    ) throws -> Atom {
        let payload = try payload(at: index)
        guard let control = controls.popFirst() else {
            throw HwpEditError.unsupportedContent("control character has no CTRL_HEADER record")
        }
        let id = Hwp5Bytes.words(of: payload).first
        let recordId = Hwp5Bytes.words(of: records.payload(of: control.lowerBound)).first
        guard let id, let recordId, Hwp5ControlId.matches(character: id, record: recordId) else {
            throw HwpEditError.unsupportedContent(
                "control character and CTRL_HEADER have different ids"
            )
        }
        return Atom(
            kind: Self.kind(code: units[index], id: id), value: UInt32(units[index]),
            width: Hwp5ControlCode.width,
            source: .extended(payload: payload, record: records.bytes(of: control)), run: 0
        )
    }

    private static func kind(code: UInt16, id: UInt32) -> Atom.Kind {
        switch code {
        case Hwp5ControlCode.definition where id == HwpOtherCtrlId.section.rawValue:
            .sectionDefinition
        case Hwp5ControlCode.definition where id == HwpOtherCtrlId.column.rawValue:
            .columnDefinition
        case Hwp5ControlCode.fieldBegin:
            .fieldBegin
        default:
            .object
        }
    }

    /// 제어 문자 뒤 14바이트. 마지막 WCHAR가 같은 코드여야 한다.
    private func payload(at index: Int) throws -> Data {
        let end = index + Hwp5ControlCode.width
        guard end <= units.count, units[end - 1] == units[index] else {
            throw HwpEditError.unsupportedContent("control character is cut off")
        }
        return Hwp5Bytes.data(of: Array(units[index + 1 ..< end]))
    }
}

/// PARA_TEXT의 32 미만 코드.
enum Hwp5ControlCode {
    static let definition: UInt16 = 2
    static let fieldBegin: UInt16 = 3
    static let fieldEnd: UInt16 = 4
    static let tab: UInt16 = 9
    static let lineBreak: UInt16 = 10
    static let paragraphEnd: UInt16 = 13

    /// inline·extended 제어 문자의 WCHAR 폭
    static let width = 8

    enum Form {
        /// WCHAR 하나
        case character
        /// 8 WCHAR, 레코드 없음
        case inline
        /// 8 WCHAR + CTRL_HEADER 레코드
        case extended
        /// 본문 가운데 오면 폭을 확정할 수 없는 코드 (0·1·문단 끝)
        case unreadable
    }

    /// `HwpParaText`의 폭 규칙과 같다.
    static func form(of unit: UInt16) -> Form {
        switch unit {
        case 0, 1, 13:
            .unreadable
        case 4 ... 9, 19 ... 20:
            .inline
        case 2 ... 3, 11 ... 12, 14 ... 18, 21 ... 23:
            .extended
        default:
            .character
        }
    }
}

enum Hwp5ControlId {
    /// 메모 필드의 제어 문자 id (`%%me`)
    static let memoField = HwpFieldCtrlId.memo.rawValue

    /// 메모 필드만 문자와 레코드의 id가 다르다 — 한글이 레코드에는 `%unk`를 적는다.
    static func matches(character: UInt32, record: UInt32) -> Bool {
        character == record
            || character == memoField && record == HwpFieldCtrlId.unknown.rawValue
    }
}
