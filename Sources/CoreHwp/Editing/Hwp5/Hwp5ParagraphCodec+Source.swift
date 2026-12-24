import Foundation

/// 편집 표현 → 문단 레코드.
extension Hwp5ParagraphCodec {
    func source(of content: HwpParagraphContent) throws -> Data {
        var body = Hwp5ParagraphBody()
        for atom in content.atoms {
            try body.append(atom, runs: content.runs, level: content.level)
        }
        try body.startRun(content.endRun, runs: content.runs)
        body.finishText()
        guard content.trailingGroups.count == content.atoms.lazy.filter(\.ownsTrailingGroup).count
        else {
            throw HwpEditError.unsupportedContent("memo fields and memo lists do not match")
        }
        let rangeTags = try Self.rangeTagPayload(content.rangeTags, length: body.units.count)
        let header = try header(of: content, body: body)

        let level = content.level
        var output = Data(capacity: body.units.count * 2 + body.controls.count + 128)
        func append(_ tag: HwpSectionTag, _ payload: Data, at level: Int) throws {
            try HwpRecordScanner.append(
                tag: tag.rawValue, level: level, payload: payload, to: &output
            )
        }
        try append(.paraHeader, header, at: level)
        // 글자가 하나도 없는 문단은 한글이 PARA_TEXT를 쓰지 않는다.
        if body.units.count > 1 {
            try append(.paraText, Hwp5Bytes.data(of: body.units), at: level + 1)
        }
        try append(.paraCharShape, body.charShapes, at: level + 1)
        if let lineCache = content.lineCache {
            try append(.paraLineSeg, lineCache, at: level + 1)
        }
        if !rangeTags.isEmpty {
            try append(.paraRangeTag, rangeTags, at: level + 1)
        }
        output.append(body.controls)
        for group in content.trailingGroups {
            try Self.validateRecord(group, tag: .memoList, level: level + 1)
            output.append(group)
        }
        return output
    }

    /// 원본 머리에서 파생 값만 다시 쓴다. 나누기 종류·스타일·고유 번호는 그대로 둔다.
    private func header(
        of content: HwpParagraphContent, body: Hwp5ParagraphBody
    ) throws -> Data {
        typealias Layout = Hwp5ParaHeaderLayout
        guard content.header.count == Layout.size(for: version) else {
            throw HwpEditError.unsupportedContent("PARA_HEADER has \(content.header.count) bytes")
        }
        let lineCache = content.lineCache ?? Data()
        guard lineCache.count.isMultiple(of: Self.lineSegSize) else {
            throw HwpEditError.unsupportedContent("PARA_LINE_SEG has \(lineCache.count) bytes")
        }
        guard let charCount = UInt32(exactly: body.units.count),
              charCount < Layout.lastParagraphBit
        else {
            throw HwpEditError.outputLimitExceeded("paragraph has \(body.units.count) characters")
        }

        var header = Data(content.header)
        let last = try header.readLittleEndianUInt32(at: Layout.charCount)
            & Layout.lastParagraphBit
        try Hwp5Bytes.patch(charCount | last, at: Layout.charCount, in: &header)
        try Hwp5Bytes.patch(body.controlMask, at: Layout.controlMask, in: &header)
        for (value, offset) in [
            (content.paraShapeId, Layout.paraShapeId),
            (body.charShapes.count / 8, Layout.charShapeCount),
            (content.rangeTags.count, Layout.rangeTagCount),
            (lineCache.count / Self.lineSegSize, Layout.lineSegCount),
        ] {
            guard let field = UInt16(exactly: value) else {
                throw HwpEditError.outputLimitExceeded("PARA_HEADER field at \(offset): \(value)")
            }
            try Hwp5Bytes.patch(field, at: offset, in: &header)
        }
        return header
    }

    /// PARA_LINE_SEG 항목 하나의 크기
    private static let lineSegSize = 36

    private static func rangeTagPayload(
        _ tags: [HwpParagraphContent.RangeTag], length: Int
    ) throws -> Data {
        var payload = Data(capacity: tags.count * 12)
        for tag in tags {
            guard tag.start >= 0, tag.start <= tag.end, tag.end <= length,
                  let start = UInt32(exactly: tag.start), let end = UInt32(exactly: tag.end)
            else {
                throw HwpEditError.unsupportedContent("range tag is outside the paragraph")
            }
            Hwp5Bytes.append(start, to: &payload)
            Hwp5Bytes.append(end, to: &payload)
            Hwp5Bytes.append(tag.tag, to: &payload)
        }
        return payload
    }

    /// 원본 바이트째 옮기는 레코드가 이 문단의 자식 자리에 맞는가. 다른 깊이에서 온 것을 그대로
    /// 이으면 트리가 어긋나므로 거부한다.
    fileprivate static func validateRecord(
        _ record: Data, tag: HwpSectionTag, level: Int
    ) throws {
        let header = try record.readLittleEndianUInt32(at: 0)
        guard header & 0x3FF == tag.rawValue, Int((header >> 10) & 0x3FF) == level else {
            throw HwpEditError.unsupportedContent("\(tag) record is not at level \(level)")
        }
    }
}

/// 원자를 차례로 받아 PARA_TEXT·PARA_CHAR_SHAPE·CTRL_HEADER 묶음을 함께 쌓는다. 셋을 한 번에
/// 만들어야 위치와 순번이 어긋날 수 없다.
private struct Hwp5ParagraphBody {
    var units: [UInt16] = []
    var controlMask: UInt32 = 0
    var charShapes = Data()
    var controls = Data()
    private var lastRun: Int?

    /// 지금 자리부터 `run`의 글자 모양을 쓴다.
    ///
    /// 모양이 같은 이웃은 한 구간으로 잇는다. 원본이 그렇게 나눠 적은 경계(`openTag`가 nil이
    /// 아니다)만 남긴다 — 문단을 합친 이음매는 구간 번호만으로 원본의 경계와 구별되지 않는다.
    mutating func startRun(_ run: Int, runs: [HwpParagraphContent.Run]) throws {
        guard runs.indices.contains(run),
              let shape = UInt32(exactly: runs[run].charShapeId),
              let position = UInt32(exactly: units.count)
        else {
            throw HwpEditError.unsupportedContent("invalid char shape run \(run)")
        }
        guard run != lastRun else {
            return
        }
        if let lastRun, runs[lastRun].charShapeId == runs[run].charShapeId {
            let isOriginalBoundary = run == lastRun + 1 && runs[run].openTag != nil
                && runs[lastRun].isOriginal && runs[run].isOriginal
            guard isOriginalBoundary else {
                self.lastRun = run
                return
            }
        }
        lastRun = run
        Hwp5Bytes.append(position, to: &charShapes)
        Hwp5Bytes.append(shape, to: &charShapes)
    }

    mutating func append(
        _ atom: HwpParagraphContent.Atom, runs: [HwpParagraphContent.Run], level: Int
    ) throws {
        guard atom.kind != .marker else {
            return
        }
        try startRun(atom.run, runs: runs)
        let start = units.count
        switch atom.kind {
        case .text:
            try appendText(atom.value)
        case .lineBreak, .symbol:
            try appendSymbol(atom.value)
        case .tab, .fieldEnd, .inlineControl:
            try appendInline(atom)
        case .sectionDefinition, .columnDefinition, .fieldBegin, .object:
            try appendExtended(atom, level: level)
        case .marker, .rangeBegin, .rangeEnd, .point:
            throw HwpEditError.unsupportedContent("HWP has no zero-width element")
        }
        // 폭이 다르면 편집 연산이 센 오프셋이 저장된 위치와 어긋난다.
        guard units.count - start == atom.width else {
            throw HwpEditError.unsupportedContent("character \(atom.value) has a wrong width")
        }
    }

    mutating func finishText() {
        units.append(Hwp5ControlCode.paragraphEnd)
    }

    private mutating func appendText(_ value: UInt32) throws {
        if let unit = UInt16(exactly: value), unit >= 32 {
            units.append(unit)
        } else if let scalar = Unicode.Scalar(value), value > 0xFFFF {
            units.append(contentsOf: Character(scalar).utf16)
        } else {
            throw HwpEditError.unsupportedContent("character \(value) cannot be stored")
        }
    }

    private mutating func appendSymbol(_ value: UInt32) throws {
        guard let unit = UInt16(exactly: value), unit < 32,
              Hwp5ControlCode.form(of: unit) == .character
        else {
            throw HwpEditError.unsupportedContent("character \(value) is not a symbol")
        }
        controlMask |= 1 << value
        units.append(unit)
    }

    private mutating func appendInline(_ atom: HwpParagraphContent.Atom) throws {
        switch atom.source {
        case let .inline(payload):
            try appendControl(atom.value, payload: payload, form: .inline)
        case .none where atom.kind == .tab:
            try appendControl(atom.value, payload: Self.tabPayload, form: .inline)
        case .none, .xml, .extended:
            throw HwpEditError.unsupportedContent("control \(atom.value) has no HWP payload")
        }
    }

    private mutating func appendExtended(
        _ atom: HwpParagraphContent.Atom, level: Int
    ) throws {
        guard case let .extended(payload, record) = atom.source else {
            throw HwpEditError.unsupportedContent("control \(atom.value) has no HWP record")
        }
        try Hwp5ParagraphCodec.validateRecord(record, tag: .ctrlHeader, level: level + 1)
        try appendControl(atom.value, payload: payload, form: .extended)
        controls.append(record)
    }

    private mutating func appendControl(
        _ value: UInt32, payload: Data, form: Hwp5ControlCode.Form
    ) throws {
        let words = Hwp5Bytes.units(of: payload)
        guard let unit = UInt16(exactly: value), Hwp5ControlCode.form(of: unit) == form,
              payload.count == (Hwp5ControlCode.width - 1) * 2, words.last == unit
        else {
            throw HwpEditError.unsupportedContent("control \(value) has a malformed payload")
        }
        controlMask |= 1 << value
        units.append(unit)
        units.append(contentsOf: words)
    }

    /// 새 탭. 폭은 한글이 줄을 다시 짤 때 고쳐 쓰는 캐시라 기본 탭 간격(40pt)을 적고, 채움선
    /// 0·종류 1은 한글이 직접 입력한 탭에 쓰는 값이다 (`legacy-common-control-property` 실측).
    private static let tabPayload = Data(
        [0xA0, 0x0F, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, UInt8(Hwp5ControlCode.tab), 0]
    )
}
