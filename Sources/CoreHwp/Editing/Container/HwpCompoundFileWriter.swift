import Foundation

/// CFB 버전 3 파일을 처음부터 다시 쓴다.
///
/// 섹터 배치는 헤더, DIFAT, FAT, 디렉터리, miniFAT, mini stream, 큰 스트림(엔트리 순) 차례다.
/// 빈 섹터를 남기지 않으므로 결과는 원본보다 작아질 수 있다. 디렉터리에서는 스트림과 루트의
/// 시작 섹터·크기만 고치고 나머지 바이트는 그대로 둔다 — 이름이 바뀌지 않아 트리를 다시
/// 짤 이유가 없고, 저장 시각을 새로 적지 않아 같은 입력이면 결과도 같다.
struct HwpCompoundFileWriter {
    private typealias Mark = HwpCompoundFile.Mark

    let source: HwpCompoundFile
    /// 엔트리 번호 → 새 내용
    let replacements: [Int: Data]
    let maximumFileSize: Int

    func fileData() throws -> Data {
        var directory = source.directory.raw
        var mini = MiniStream()
        var largeStreams = [(entry: Int, size: Int)]()
        for (index, entry) in source.directory.entries.enumerated() where entry.kind == .stream {
            let size = replacements[index]?.count ?? entry.size
            if size >= HwpCompoundFile.miniStreamCutoff {
                largeStreams.append((index, size))
            } else if size > 0 {
                let start = try mini.append(content(ofEntryAt: index))
                Self.locate(index, start: start, size: size, in: &directory)
            } else {
                // 빈 스트림의 시작 번호는 뜻이 없지만 OLEKit은 `endOfChain`이면 열지 못한다.
                // 원래 비어 있던 스트림은 적힌 번호를 그대로 둔다.
                Self.locate(index, start: entry.size > 0 ? 0 : entry.start, size: 0, in: &directory)
            }
        }

        let layout = try makeLayout(
            directorySize: directory.count, mini: mini, largeStreams: largeStreams
        )
        var table = SectorTable(layout: layout)
        let directoryStart = table.appendChain(of: directory.count)
        let miniTableStart = table.appendChain(of: mini.table.count * 4)
        let miniStreamStart = table.appendChain(of: mini.content.count)
        Self.locate(0, start: miniStreamStart, size: mini.content.count, in: &directory)
        for stream in largeStreams {
            let start = table.appendChain(of: stream.size)
            Self.locate(stream.entry, start: start, size: stream.size, in: &directory)
        }

        var output = Data(capacity: layout.fileSize)
        try output.append(header(
            layout: layout, directoryStart: directoryStart, miniTableStart: miniTableStart,
            miniTableSectorCount: (mini.table.count * 4).sectors(of: HwpCompoundFile.sectorSize)
        ))
        output.append(words: layout.difatWords)
        output.append(words: table.words)
        output.padToSector(with: 0xFF)
        output.append(directory)
        output.append(words: mini.table)
        output.padToSector(with: 0xFF)
        output.append(mini.content)
        output.padToSector(with: 0)
        for stream in largeStreams {
            try output.append(content(ofEntryAt: stream.entry))
            output.padToSector(with: 0)
        }
        guard output.count == layout.fileSize else {
            throw HwpEditError.integrityViolation(
                "컨테이너 크기가 섹터 표와 다릅니다 (\(output.count) != \(layout.fileSize))"
            )
        }
        return output
    }

    private func content(ofEntryAt index: Int) throws -> Data {
        if let content = replacements[index] {
            return content
        }
        return try source.storedData(ofEntryAt: index)
    }

    private static func locate(_ entry: Int, start: UInt32, size: Int, in directory: inout Data) {
        let offset = entry * HwpCompoundFileDirectory.entrySize
        let range = HwpCompoundFileDirectory.locationRange
        var location = Data()
        location.append(words: [start, UInt32(truncatingIfNeeded: size), 0])
        directory.replaceSubrange(
            offset + range.lowerBound ..< offset + range.upperBound, with: location
        )
    }

    /// 전체 섹터 수를 정한다. 할당 표도 섹터를 차지해 서로를 늘리므로 더 늘지 않을 때까지 돈다.
    private func makeLayout(
        directorySize: Int, mini: MiniStream, largeStreams: [(entry: Int, size: Int)]
    ) throws -> Layout {
        let maximumSectorCount = maximumFileSize / HwpCompoundFile.sectorSize - 1
        var payload = 0
        // 더할 때마다 한도와 비교해, 합이 Int를 넘칠 만큼 커지기 전에 멈춘다.
        for size in [directorySize, mini.table.count * 4, mini.content.count]
            + largeStreams.map(\.size)
        {
            payload += size.sectors(of: HwpCompoundFile.sectorSize)
            try checkLimit(payload, maximum: maximumSectorCount)
        }

        var layout = Layout(payload: payload, tableSectorCount: 0, difatSectorCount: 0)
        while true {
            let tableSectorCount = layout.sectorCount.sectors(of: Layout.wordsPerSector)
            let overflow = max(0, tableSectorCount - HwpCompoundFile.headerSlotCount)
            let next = Layout(
                payload: payload, tableSectorCount: tableSectorCount,
                difatSectorCount: overflow.sectors(of: Layout.slotsPerDIFATSector)
            )
            if next == layout {
                break
            }
            layout = next
        }
        try checkLimit(layout.sectorCount, maximum: maximumSectorCount)
        return layout
    }

    private func checkLimit(_ sectorCount: Int, maximum: Int) throws {
        guard sectorCount <= maximum else {
            throw HwpEditError.outputLimitExceeded("CFB 컨테이너 \(maximumFileSize)바이트")
        }
    }

    /// 서명·버전·트랜잭션 번호는 원본에서 옮기고 표의 위치만 새로 적는다.
    private func header(
        layout: Layout, directoryStart: UInt32, miniTableStart: UInt32, miniTableSectorCount: Int
    ) throws -> Data {
        var header = source.data.prefix(40)
        header.append(words: [0, UInt32(layout.tableSectorCount), directoryStart])
        header.append(source.data[52 ..< 56])
        header.append(words: [
            UInt32(HwpCompoundFile.miniStreamCutoff),
            miniTableStart,
            UInt32(miniTableSectorCount),
            layout.difatSectorCount == 0 ? Mark.endOfChain : 0,
            UInt32(layout.difatSectorCount),
        ])
        header.append(words: layout.headerSlots)
        return header
    }
}

/// 섹터 수로 정해지는 할당 표의 배치.
private struct Layout: Equatable {
    static let wordsPerSector = HwpCompoundFile.sectorSize / 4
    /// 마지막 칸은 다음 DIFAT 섹터 번호다.
    static let slotsPerDIFATSector = wordsPerSector - 1

    /// 할당 표를 뺀 섹터 수
    let payload: Int
    let tableSectorCount: Int
    let difatSectorCount: Int

    var sectorCount: Int {
        payload + tableSectorCount + difatSectorCount
    }

    var fileSize: Int {
        (sectorCount + 1) * HwpCompoundFile.sectorSize
    }

    /// 헤더의 109칸. 남는 칸은 빈 섹터 표시다.
    var headerSlots: [UInt32] {
        slots(from: 0, count: HwpCompoundFile.headerSlotCount)
    }

    var difatWords: [UInt32] {
        var words: [UInt32] = []
        for index in 0 ..< difatSectorCount {
            let first = HwpCompoundFile.headerSlotCount + index * Self.slotsPerDIFATSector
            words += slots(from: first, count: Self.slotsPerDIFATSector)
            let isLast = index + 1 == difatSectorCount
            words.append(isLast ? HwpCompoundFile.Mark.endOfChain : UInt32(index + 1))
        }
        return words
    }

    /// FAT 섹터는 DIFAT 바로 뒤에 이어지므로 번호가 순서에서 나온다.
    private func slots(from first: Int, count: Int) -> [UInt32] {
        (first ..< first + count).map {
            $0 < tableSectorCount ? UInt32(difatSectorCount + $0) : HwpCompoundFile.Mark.free
        }
    }
}

/// 파일 앞에서부터 차례로 채우는 FAT. 모든 사슬이 연속한 섹터로 이어진다.
private struct SectorTable {
    private(set) var words: [UInt32]

    init(layout: Layout) {
        words = [UInt32](
            repeating: HwpCompoundFile.Mark.difatSector, count: layout.difatSectorCount
        )
        words += [UInt32](
            repeating: HwpCompoundFile.Mark.fatSector, count: layout.tableSectorCount
        )
    }

    /// `size`바이트를 담는 사슬을 붙이고 첫 섹터 번호를 돌려준다. 비어 있으면 `endOfChain`이다.
    mutating func appendChain(of size: Int) -> UInt32 {
        words.appendChain(count: size.sectors(of: HwpCompoundFile.sectorSize))
    }
}

/// 4,096바이트보다 작은 스트림을 모은 mini stream과 miniFAT.
private struct MiniStream {
    private(set) var content = Data()
    private(set) var table = [UInt32]()

    mutating func append(_ stream: Data) -> UInt32 {
        let count = stream.count.sectors(of: HwpCompoundFile.miniSectorSize)
        content.append(stream)
        content.append(Data(count: count * HwpCompoundFile.miniSectorSize - stream.count))
        return table.appendChain(count: count)
    }
}

private extension [UInt32] {
    mutating func appendChain(count length: Int) -> UInt32 {
        guard length > 0 else {
            return HwpCompoundFile.Mark.endOfChain
        }
        let start = count
        append(contentsOf: (start + 1 ..< start + length).map { UInt32($0) })
        append(HwpCompoundFile.Mark.endOfChain)
        return UInt32(start)
    }
}

private extension Data {
    mutating func append(words: [UInt32]) {
        words.map(\.littleEndian).withUnsafeBytes { append(contentsOf: $0) }
    }

    /// 파일 헤더도 한 섹터 크기라 전체 길이로 섹터 경계를 잴 수 있다.
    mutating func padToSector(with byte: UInt8) {
        let remainder = count % HwpCompoundFile.sectorSize
        if remainder > 0 {
            append(Data(repeating: byte, count: HwpCompoundFile.sectorSize - remainder))
        }
    }
}
