import Foundation

/// HWPX의 ZIP을 바뀐 항목만 갈아 끼워 다시 쓴다.
///
/// 손대지 않은 항목은 local header부터 다음 항목 앞까지를 압축된 채로 복사한다. 시각·속성·
/// extra·data descriptor가 그대로 남고, 바꾼 것이 없으면 결과가 입력과 바이트까지 같다.
///
/// `HwpxArchive`가 받는 아카이브만 받는다 — 읽지 못할 파일을 쓰거나, 읽은 것과 다른
/// 항목을 고치지 않기 위해서다.
struct HwpxPackageWriter: Sendable {
    /// ZIP에서 Zip64 없이 적을 수 있는 상한. 최댓값 자체는 Zip64 표식이다.
    static let maximumByteCount: UInt64 = 0xFFFF_FFFF
    static let maximumEntryCount = 0xFFFF

    private static let mimetypeName = "mimetype"

    /// central directory 항목 하나. 이름은 `HwpxArchive`와 같은 규칙으로 읽는다.
    fileprivate struct Record {
        var name: String
        var directoryRange: Range<Int>
        var localOffset: Int
        /// local header와 이름·extra를 지난 자리
        var payloadOffset: Int
        var method: UInt16
        /// 다음 항목이나 central directory 앞까지. data descriptor와 채움 바이트를 포함한다.
        var region: Range<Int>
    }

    private let data: Data
    private let records: [Record]
    private let directoryRange: Range<Int>
    private let endRecordOffset: Int

    /// central directory 순서의 항목 이름. 중복이 있으면 되풀이된다.
    var entryNames: [String] {
        records.map(\.name)
    }

    init(data: Data, limits: HwpReadLimits = .default) throws {
        _ = try HwpxArchive(data: data, limits: limits)
        let data = data.startIndex == 0 ? data : Data(data)
        self.data = data

        let endRecordOffset = try Self.locateEndRecord(data)
        self.endRecordOffset = endRecordOffset
        let entryCount = Int(try data.readLittleEndianUInt16(at: endRecordOffset + 10))
        let size = Int(try data.readLittleEndianUInt32(at: endRecordOffset + 12))
        let start = Int(try data.readLittleEndianUInt32(at: endRecordOffset + 16))
        directoryRange = start ..< start + size

        var records: [Record] = []
        records.reserveCapacity(entryCount)
        var offset = start
        for _ in 0 ..< entryCount {
            let record = try Self.record(in: data, at: offset)
            records.append(record)
            offset = record.directoryRange.upperBound
        }
        // 항목마다 경계를 처음부터 찾으면 항목 수만 개짜리 파일을 여는 데 시간이 제곱으로 든다.
        let starts = Set(records.map(\.localOffset)).sorted()
        let followers = Array(starts.dropFirst()) + [start]
        let ends = Dictionary(uniqueKeysWithValues: zip(starts, followers))
        self.records = try records.map { record in
            guard let end = ends[record.localOffset], record.localOffset < end, end <= start
            else {
                throw HwpEditError.unsupportedContent("entry after the central directory")
            }
            return try Self.validated(record, end: end, in: data)
        }
    }
}

// MARK: 읽기

private extension HwpxPackageWriter {
    /// `HwpxArchive.locateEndOfCentralDirectory`와 같은 규칙으로 찾는다.
    static func locateEndRecord(_ data: Data) throws -> Int {
        var offset = data.count - 22
        while offset >= max(0, data.count - 22 - 0xFFFF) {
            if try data.readLittleEndianUInt32(at: offset) == 0x0605_4B50,
               Int(try data.readLittleEndianUInt16(at: offset + 20)) == data.count - 22 - offset
            {
                return offset
            }
            offset -= 1
        }
        throw HwpError.invalidArchive(reason: "end-of-central-directory record not found")
    }

    /// 항목의 경계는 `HwpxArchive`가 이미 검사했다.
    static func record(in data: Data, at offset: Int) throws -> Record {
        let nameLength = Int(try data.readLittleEndianUInt16(at: offset + 28))
        let extraLength = Int(try data.readLittleEndianUInt16(at: offset + 30))
        let commentLength = Int(try data.readLittleEndianUInt16(at: offset + 32))
        let nameStart = offset + 46
        let end = nameStart + nameLength + extraLength + commentLength
        guard end <= data.count else {
            throw HwpError.invalidArchive(reason: "truncated central directory")
        }
        let name = String(bytes: data[nameStart ..< nameStart + nameLength], encoding: .utf8)
        return Record(
            name: name ?? "",
            directoryRange: offset ..< end,
            localOffset: Int(try data.readLittleEndianUInt32(at: offset + 42)),
            payloadOffset: 0,
            method: try data.readLittleEndianUInt16(at: offset + 10),
            region: 0 ..< 0
        )
    }

    /// 항목의 바이트가 제 구간 안에 다 들어 있는지 확인한다. 구간을 넘거나 겹치는 항목은
    /// 앞 항목의 크기가 바뀌면 깨지므로 처음부터 거부한다.
    static func validated(_ record: Record, end: Int, in data: Data) throws -> Record {
        let start = record.localOffset
        guard end - start >= 30,
              try data.readLittleEndianUInt32(at: start) == 0x0403_4B50
        else {
            throw HwpEditError.unsupportedContent("entry '\(record.name)' has no local header")
        }
        let nameLength = Int(try data.readLittleEndianUInt16(at: start + 26))
        let extraLength = Int(try data.readLittleEndianUInt16(at: start + 28))
        let compressedSize = Int(
            try data.readLittleEndianUInt32(at: record.directoryRange.lowerBound + 20)
        )
        guard end - start - 30 >= nameLength + extraLength,
              end - start - 30 - nameLength - extraLength >= compressedSize
        else {
            throw HwpEditError.unsupportedContent("entry '\(record.name)' overlaps another entry")
        }
        var record = record
        record.payloadOffset = start + 30 + nameLength + extraLength
        record.region = start ..< end
        return record
    }
}

// MARK: 쓰기

extension HwpxPackageWriter {
    /// 이름이 가리키는 항목의 내용을 바꾼 아카이브.
    ///
    /// - Parameters:
    ///   - changes: 항목 이름 → 압축하지 않은 새 내용. 이름이 겹치면 읽기 경로가 쓰는 첫
    ///     항목을 바꾼다.
    ///   - maximumByteCount: 결과 크기의 상한 (배타적)
    func data(
        replacing changes: [String: Data],
        maximumByteCount: UInt64 = HwpxPackageWriter.maximumByteCount
    ) throws -> Data {
        guard records.count < Self.maximumEntryCount else {
            throw HwpEditError.outputLimitExceeded("\(records.count) entries")
        }
        var replacements: [Int: Payload] = [:]
        for (name, content) in changes {
            guard let index = records.firstIndex(where: { $0.name == name }) else {
                throw HwpEditError.unsupportedContent("no archive entry named '\(name)'")
            }
            replacements[index] = try Payload(content, method: records[index].method)
        }
        // 규격에 어긋난 mimetype도 바꾼 것이 없으면 둔다 — 그대로 저장한 파일은 원본이다.
        let movedMimetype = replacements.isEmpty ? nil : misplacedMimetypeIndex
        if let movedMimetype {
            replacements[movedMimetype] = try Payload(
                Data(HwpxContainer.expectedMimetype.utf8), method: 0
            )
        }
        for index in replacements.keys {
            let isShared = records.indices.contains {
                $0 != index && records[$0].localOffset == records[index].localOffset
            }
            guard !isShared else {
                throw HwpEditError.unsupportedContent(
                    "entry '\(records[index].name)' shares its data with another entry"
                )
            }
        }

        var output = Data(capacity: data.count)
        let offsets = appendEntries(
            to: &output, replacements: replacements, movedMimetype: movedMimetype
        )
        try appendDirectory(
            to: &output, offsets: offsets,
            replacements: replacements, movedMimetype: movedMimetype
        )
        guard UInt64(output.count) < maximumByteCount else {
            throw HwpEditError.outputLimitExceeded("\(output.count) bytes")
        }
        return output
    }

    fileprivate struct Payload {
        var bytes: Data
        var checksum: UInt32
        var compressedSize: UInt32
        var uncompressedSize: UInt32

        init(_ content: Data, method: UInt16) throws {
            switch method {
            case 0:
                bytes = content
            case 8:
                do {
                    bytes = try HwpDeflate.compress(content)
                } catch {
                    throw HwpEditError.integrityViolation(String(describing: error))
                }
            default:
                throw HwpEditError.unsupportedContent("compression method \(method)")
            }
            checksum = HwpCRC32.checksum(content)
            compressedSize = try HwpxPackageWriter.sizeField(bytes.count)
            uncompressedSize = try HwpxPackageWriter.sizeField(content.count)
        }
    }

    private static func sizeField(_ value: Int) throws -> UInt32 {
        guard let field = UInt32(exactly: value), field != .max else {
            throw HwpEditError.outputLimitExceeded("\(value) bytes in one field")
        }
        return field
    }

    /// OCF는 mimetype이 맨 앞의 압축하지 않은 항목이기를 요구한다. 어긋나면 그 인덱스.
    private var misplacedMimetypeIndex: Int? {
        guard let index = records.firstIndex(where: { $0.name == Self.mimetypeName }) else {
            return nil
        }
        let record = records[index]
        let isConforming = index == 0 && record.localOffset == 0 && record.method == 0
            && record.payloadOffset == 30 + Self.mimetypeName.utf8.count
        return isConforming ? nil : index
    }

    /// 항목들을 원래 자리 순서대로 쓰고, 옛 local offset → 새 offset을 돌려준다.
    private func appendEntries(
        to output: inout Data, replacements: [Int: Payload], movedMimetype: Int?
    ) -> [Int: Int] {
        var offsets: [Int: Int] = [:]
        if let movedMimetype, let payload = replacements[movedMimetype] {
            offsets[records[movedMimetype].localOffset] = 0
            appendEntry(movedMimetype, payload: payload, dropsExtra: true, to: &output)
        }
        let ordered = records.indices.sorted { records[$0].localOffset < records[$1].localOffset }
        // 첫 항목 앞의 바이트는 어느 항목도 가리키지 않지만 그대로 둔다.
        if let first = ordered.first {
            output.append(data[..<records[first].localOffset])
        } else {
            output.append(data[..<directoryRange.lowerBound])
        }
        for index in ordered where offsets[records[index].localOffset] == nil {
            offsets[records[index].localOffset] = output.count
            if let payload = replacements[index] {
                appendEntry(index, payload: payload, dropsExtra: false, to: &output)
            } else {
                output.append(data[records[index].region])
            }
        }
        return offsets
    }

    private func appendEntry(
        _ index: Int, payload: Payload, dropsExtra: Bool, to output: inout Data
    ) {
        let record = records[index]
        var header = [UInt8](data[record.localOffset ..< record.payloadOffset])
        if dropsExtra {
            header = Array(header.prefix(30)) + Self.mimetypeName.utf8
            header.write(UInt16(Self.mimetypeName.utf8.count), at: 26)
            header.write(UInt16(0), at: 28)
        }
        header.writeEntryFields(of: payload, flagsAt: 6, method: dropsExtra ? 0 : record.method)
        output.append(contentsOf: header)
        output.append(payload.bytes)
    }

    private func appendDirectory(
        to output: inout Data, offsets: [Int: Int],
        replacements: [Int: Payload], movedMimetype: Int?
    ) throws {
        let start = output.count
        var order = Array(records.indices)
        if let movedMimetype {
            order.removeAll { $0 == movedMimetype }
            order.insert(movedMimetype, at: 0)
        }
        for index in order {
            let record = records[index]
            var entry = [UInt8](data[record.directoryRange])
            if let payload = replacements[index] {
                entry.writeEntryFields(
                    of: payload, flagsAt: 8, method: index == movedMimetype ? 0 : record.method
                )
            }
            try entry.write(Self.sizeField(offsets[record.localOffset] ?? 0), at: 42)
            output.append(contentsOf: entry)
        }
        let size = output.count - start
        // central directory 뒤에 덧붙은 바이트(서명 등)도 원본대로 남긴다.
        output.append(data[directoryRange.upperBound ..< endRecordOffset])
        var end = [UInt8](data[endRecordOffset...])
        try end.write(Self.sizeField(size), at: 12)
        try end.write(Self.sizeField(start), at: 16)
        output.append(contentsOf: end)
    }
}

private extension [UInt8] {
    mutating func write(_ value: some FixedWidthInteger, at offset: Int) {
        for index in 0 ..< value.bitWidth / 8 where indices.contains(offset + index) {
            self[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
        }
    }

    /// 플래그부터 비압축 크기까지는 local header와 central directory의 배열이 같다.
    mutating func writeEntryFields(
        of payload: HwpxPackageWriter.Payload, flagsAt offset: Int, method: UInt16
    ) {
        // bit 1-2는 옛 압축 수준이고 bit 3은 data descriptor다. 크기와 CRC를 header에
        // 적으므로 descriptor를 쓰지 않는다.
        if indices.contains(offset) {
            self[offset] &= ~0x0E
        }
        write(method, at: offset + 2)
        write(payload.checksum, at: offset + 8)
        write(payload.compressedSize, at: offset + 12)
        write(payload.uncompressedSize, at: offset + 16)
    }
}
