import Foundation

/// HWP 5.0 문단 레코드 묶음(PARA_HEADER와 자손)의 코덱.
///
/// 글자 모양·문단 모양 번호는 DocInfo 배열의 순번 그대로라 더한 모양 표를 알 필요가 없다.
/// 번호가 범위 안인지는 저장 직전 `HwpDocumentIntegrity`가 검사한다.
struct Hwp5ParagraphCodec: HwpParagraphSourceCodec {
    let version: HwpVersion
    /// 앱이 문서를 여는 `.viewer`와 같되 복구는 끈다 — 우리가 쓴 바이트를 못 읽는다면 빈
    /// 문단으로 덮을 일이 아니라 편집이 실패해야 할 일이다.
    let options: HwpLoadOptions

    init(version: HwpVersion, readLimits: HwpReadLimits = .default) {
        self.version = version
        options = HwpLoadOptions(
            readLimits: readLimits, preserveRawPayload: false, recoverPartialContent: false
        )
    }

    func records(of source: Data) throws -> Hwp5ParagraphRecords {
        try Hwp5ParagraphRecords(
            source, maxNestingDepth: options.readLimits.maxNestingDepth
        )
    }

    // MARK: 모델

    /// 셀 안 문단은 level이 0이 아니므로 그 깊이만큼 빈 조상을 앞에 세워 읽는다. level을 당겨
    /// 쓰면 해석하지 못한 레코드(`HwpUnknownRecord.level`)가 다시 연 문서와 달라진다.
    func model(of source: Data, isLast: Bool) throws -> HwpParagraph {
        let marked = try markingLast(isLast, in: source)
        let level = try records(of: marked).level
        var stream = Data()
        for depth in 0 ..< level {
            try HwpRecordScanner.append(tag: 0, level: depth, payload: Data(), to: &stream)
        }
        stream.append(marked)
        var record = try parseTreeRecord(data: stream, options: options)
        for _ in 0 ... level {
            guard let child = record.children.first else {
                throw HwpError.recordDoesNotExist(tag: HwpSectionTag.paraHeader.rawValue)
            }
            record = child
        }
        return try HwpParagraph.load(record, version)
    }

    // MARK: 머리

    func markingLast(_ isLast: Bool, in source: Data) throws -> Data {
        let records = try records(of: source)
        var header = records.payload(of: 0)
        let word = try header.readLittleEndianUInt32(at: Hwp5ParaHeaderLayout.charCount)
        let bit = Hwp5ParaHeaderLayout.lastParagraphBit
        let marked = isLast ? word | bit : word & ~bit
        guard marked != word else {
            return source
        }
        try Hwp5Bytes.patch(marked, at: Hwp5ParaHeaderLayout.charCount, in: &header)
        return replacing(records.frames[0].payloadRange, of: source, with: header)
    }

    func headerForSplit(from header: Data) throws -> Data {
        typealias Layout = Hwp5ParaHeaderLayout
        var tail = Data(header)
        let word = try tail.readLittleEndianUInt32(at: Layout.charCount)
        try Hwp5Bytes.patch(word & ~Layout.lastParagraphBit, at: Layout.charCount, in: &tail)
        try Hwp5Bytes.patch(UInt8(0), at: Layout.columnType, in: &tail)
        try Hwp5Bytes.patch(UInt32(0), at: Layout.paraId, in: &tail)
        return tail
    }

    func headerForColumnDefinition(from header: Data) throws -> Data {
        var marked = Data(header)
        let flags = try marked.readUInt8(at: Hwp5ParaHeaderLayout.columnType)
        try Hwp5Bytes.patch(
            flags | Hwp5ParaHeaderLayout.columnDefinitionBit,
            at: Hwp5ParaHeaderLayout.columnType, in: &marked
        )
        return marked
    }

    func header(_ header: Data, adoptingStyleOf other: Data) throws -> Data {
        var adopted = Data(header)
        let style = try other.readUInt8(at: Hwp5ParaHeaderLayout.paraStyleId)
        try Hwp5Bytes.patch(style, at: Hwp5ParaHeaderLayout.paraStyleId, in: &adopted)
        return adopted
    }

    // MARK: 줄 캐시

    /// 직속 PARA_LINE_SEG만 지운다. 셀 안 문단의 캐시는 그 문단의 자식이라 남는다.
    func removingLineCache(from source: Data) throws -> Data {
        let records = try records(of: source)
        let headerRange = records.frames[0].range
        var header = records.payload(of: 0)
        try Hwp5Bytes.patch(UInt16(0), at: Hwp5ParaHeaderLayout.lineSegCount, in: &header)

        var output = Data(capacity: source.count)
        try HwpRecordScanner.append(
            tag: records.frames[0].tag, level: records.level, payload: header, to: &output
        )
        var copied = headerRange.upperBound
        for child in records.children
            where records.tag(of: child) == HwpSectionTag.paraLineSeg.rawValue
        {
            let removed = records.byteRange(of: child)
            output.append(Hwp5Bytes.slice(source, copied ..< removed.lowerBound))
            copied = removed.upperBound
        }
        output.append(Hwp5Bytes.slice(source, copied ..< source.count))
        return output
    }

    /// 같은 길이로만 바꾼다 — 레코드 머리의 크기를 다시 쓰지 않는다.
    private func replacing(_ range: Range<Int>, of source: Data, with bytes: Data) -> Data {
        var output = Data(source)
        let start = output.startIndex
        output.replaceSubrange(
            start + range.lowerBound ..< start + range.upperBound, with: bytes
        )
        return output
    }
}
