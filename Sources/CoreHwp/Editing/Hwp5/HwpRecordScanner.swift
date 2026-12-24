import Foundation

/// 압축을 푼 레코드 스트림 안의 레코드 하나의 위치.
///
/// `HwpRecord`는 트리를 만들면서 바이트 위치와 크기 형식을 버린다. 편집은 손대지 않은
/// 레코드를 원본 바이트째 옮기므로 위치가 있어야 한다. 범위는 모두 스트림 첫 바이트를 0으로
/// 센 값이라 `Data` 슬라이스의 `startIndex`와 무관하다.
struct HwpRecordFrame: Sendable, Equatable {
    var tag: UInt32
    var level: Int
    /// 확장 크기 4바이트가 있으면 그것까지
    var headerRange: Range<Int>
    var payloadRange: Range<Int>
    /// 크기를 따로 적은 레코드인가 (payload가 0xFFF 이상)
    var isExtended: Bool

    var range: Range<Int> {
        headerRange.lowerBound ..< payloadRange.upperBound
    }
}

/// 레코드 스트림의 틀(머리·크기·level)만 읽고 쓴다. payload의 뜻은 보지 않는다.
enum HwpRecordScanner {
    private static let extendedSizeMark = 0xFFF

    /// 레코드를 스트림 순서대로 나열한다.
    ///
    /// - Parameter isFragment: 스트림 전체가 아니라 문단 하나처럼 잘라 낸 조각인가.
    ///   조각은 첫 레코드의 level에서 시작하고, 그보다 얕은 레코드가 나오면 거부한다.
    static func scan(
        _ data: Data,
        isFragment: Bool = false,
        maxNestingDepth: Int = HwpReadLimits.default.maxNestingDepth
    ) throws -> [HwpRecordFrame] {
        try data.withUnsafeBytes { bytes in
            var frames: [HwpRecordFrame] = []
            var offset = 0
            while offset < bytes.count {
                let frame = try frame(in: bytes, at: offset)
                let deepest = frames.last.map { $0.level + 1 } ?? (isFragment ? frame.level : 0)
                let shallowest = isFragment ? frames.first?.level ?? frame.level : 0
                guard frame.level <= deepest, frame.level >= shallowest else {
                    throw HwpError.invalidRecordTree(
                        reason: "record level \(frame.level) has no parent"
                    )
                }
                guard frame.level < maxNestingDepth else {
                    throw HwpError.invalidRecordTree(
                        reason: "record level \(frame.level) exceeds max nesting depth "
                            + "\(maxNestingDepth)"
                    )
                }
                frames.append(frame)
                offset = frame.payloadRange.upperBound
            }
            return frames
        }
    }

    private static func frame(
        in bytes: UnsafeRawBufferPointer, at offset: Int
    ) throws -> HwpRecordFrame {
        func word(at position: Int) throws -> UInt32 {
            guard bytes.count - position >= 4 else {
                throw HwpError.truncatedData(expected: 4, actual: bytes.count - position)
            }
            return UInt32(littleEndian: bytes.loadUnaligned(
                fromByteOffset: position, as: UInt32.self
            ))
        }

        let header = try word(at: offset)
        var size = Int(header >> 20)
        var payloadStart = offset + 4
        let isExtended = size == extendedSizeMark
        if isExtended {
            size = try Int(word(at: payloadStart))
            payloadStart += 4
        }
        guard size <= bytes.count - payloadStart else {
            throw HwpError.truncatedData(expected: size, actual: bytes.count - payloadStart)
        }
        return HwpRecordFrame(
            tag: header & 0x3FF,
            level: Int((header >> 10) & 0x3FF),
            headerRange: offset ..< payloadStart,
            payloadRange: payloadStart ..< payloadStart + size,
            isExtended: isExtended
        )
    }

    /// 레코드 하나를 `output` 끝에 쓴다. payload가 0xFFF 이상이면 크기를 따로 적는다.
    static func append(
        tag: UInt32, level: Int, payload: Data, to output: inout Data
    ) throws {
        guard tag <= 0x3FF, (0 ... 0x3FF).contains(level),
              let size = UInt32(exactly: payload.count)
        else {
            throw HwpEditError.outputLimitExceeded(
                "record tag \(tag) level \(level) with \(payload.count) bytes"
            )
        }
        let isExtended = payload.count >= extendedSizeMark
        let field = isExtended ? UInt32(extendedSizeMark) : size
        Hwp5Bytes.append(tag | UInt32(level) << 10 | field << 20, to: &output)
        if isExtended {
            Hwp5Bytes.append(size, to: &output)
        }
        output.append(payload)
    }

    static func encode(tag: UInt32, level: Int, payload: Data) throws -> Data {
        var output = Data(capacity: payload.count + 8)
        try append(tag: tag, level: level, payload: payload, to: &output)
        return output
    }

    // MARK: 자식

    /// `index` 레코드의 직속 자식마다 그 서브트리가 차지하는 인덱스 구간.
    static func children(of index: Int, in frames: [HwpRecordFrame]) -> [Range<Int>] {
        let childLevel = frames[index].level + 1
        var starts: [Int] = []
        var end = index + 1
        while end < frames.count, frames[end].level >= childLevel {
            if frames[end].level == childLevel {
                starts.append(end)
            }
            end += 1
        }
        return starts.indices.map { position in
            let next = position + 1 < starts.count ? starts[position + 1] : end
            return starts[position] ..< next
        }
    }

    // MARK: 구역

    /// 구역을 최상위 문단마다 나눈다.
    ///
    /// 문단이 아닌 최상위 레코드는 어느 문단의 것인지 알 수 없지만 버리면 안 되므로 앞 문단의
    /// 바이트에 붙인다 — 코덱이 그 문단의 편집을 거부해 자리와 내용이 그대로 남는다.
    static func section(
        of data: Data, maxNestingDepth: Int = HwpReadLimits.default.maxNestingDepth
    ) throws -> HwpSectionSource {
        let starts = try scan(data, maxNestingDepth: maxNestingDepth)
            .filter { $0.level == 0 && $0.tag == HwpSectionTag.paraHeader.rawValue }
            .map(\.headerRange.lowerBound)
        let paragraphs = starts.indices.map { index in
            let end = index + 1 < starts.count ? starts[index + 1] : data.count
            return Hwp5Bytes.slice(data, starts[index] ..< end)
        }
        let prefix = Hwp5Bytes.slice(data, 0 ..< (starts.first ?? data.count))
        return HwpSectionSource(prefix: prefix, paragraphs: paragraphs, suffix: Data())
    }
}

/// 리틀 엔디언 바이트 조각 다루기. 위치는 언제나 `Data`의 첫 바이트가 0이다.
enum Hwp5Bytes {
    static func append(_ value: some FixedWidthInteger, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    /// `offset`의 값을 덮어쓴다. 범위를 벗어나면 던진다.
    static func patch<T: FixedWidthInteger>(
        _ value: T, at offset: Int, in data: inout Data
    ) throws {
        let size = MemoryLayout<T>.size
        guard offset >= 0, offset <= data.count - size else {
            throw HwpError.truncatedData(expected: offset + size, actual: data.count)
        }
        let start = data.startIndex + offset
        withUnsafeBytes(of: value.littleEndian) {
            data.replaceSubrange(start ..< start + size, with: $0)
        }
    }

    /// `startIndex`가 0인 사본.
    static func slice(_ data: Data, _ range: Range<Int>) -> Data {
        let start = data.startIndex
        return data.subdata(in: start + range.lowerBound ..< start + range.upperBound)
    }

    static func units(of payload: Data) -> [UInt16] {
        var units = [UInt16](repeating: 0, count: payload.count / 2)
        units.withUnsafeMutableBytes { $0.copyBytes(from: payload.prefix($0.count)) }
        return units.map(UInt16.init(littleEndian:))
    }

    static func words(of payload: Data) -> [UInt32] {
        var words = [UInt32](repeating: 0, count: payload.count / 4)
        words.withUnsafeMutableBytes { $0.copyBytes(from: payload.prefix($0.count)) }
        return words.map(UInt32.init(littleEndian:))
    }

    static func data(of units: [UInt16]) -> Data {
        units.map(\.littleEndian).withUnsafeBytes { Data($0) }
    }
}
