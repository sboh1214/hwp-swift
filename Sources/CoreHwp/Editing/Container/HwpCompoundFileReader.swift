import Foundation

extension HwpCompoundFile {
    private static let signature = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])

    /// - Throws: 구조가 어긋나면 `HwpError.invalidOLEFile`, 4,096바이트 섹터를 쓰는 버전 4면
    ///   `HwpEditError.unsupportedContent`
    init(data input: Data) throws {
        let data = input.startIndex == 0 ? input : Data(input)
        try Self.validateHeader(of: data)

        let sectorCount = data.count / Self.sectorSize - 1
        var owners = SectorOwners(sectorCount: sectorCount)
        let sectorTable = try Self.sectorTable(of: data, owners: &owners)

        let directorySectors = try owners.claimChain(
            from: data.readLittleEndianUInt32(at: 48), in: sectorTable, for: "directory"
        )
        let directory = try HwpCompoundFileDirectory(
            raw: Self.contents(of: directorySectors, in: data)
        )

        let miniTableCount = try data.readLittleEndianUInt32(at: 64)
        let miniTableSectors = try miniTableCount == 0 ? [] : owners.claimChain(
            from: data.readLittleEndianUInt32(at: 60), in: sectorTable, for: "mini FAT"
        )
        guard Int(exactly: miniTableCount) == miniTableSectors.count else {
            throw HwpError.invalidOLEFile(reason: "Mini FAT chain does not match its header count")
        }
        let miniStreamSectors = try owners.claimChain(
            of: directory.entries[0], unit: Self.sectorSize, in: sectorTable, for: "mini stream"
        )
        // 마지막 mini 섹터가 스트림 크기에서 잘려 있어도 64바이트 단위로 읽을 수 있게 올린다.
        let miniSectorCount = directory.entries[0].size.sectors(of: Self.miniSectorSize)
        let miniStream = Self.contents(of: miniStreamSectors, in: data)
            .prefix(miniSectorCount * Self.miniSectorSize)
        let miniSectorTable = Self.words(in: Self.contents(of: miniTableSectors, in: data))

        var miniOwners = SectorOwners(sectorCount: miniSectorCount)
        for (index, entry) in directory.entries.enumerated() where entry.kind == .stream {
            if entry.size < Self.miniStreamCutoff {
                _ = try miniOwners.claimChain(
                    of: entry, unit: Self.miniSectorSize, in: miniSectorTable,
                    for: "stream entry \(index)"
                )
            } else {
                _ = try owners.claimChain(
                    of: entry, unit: Self.sectorSize, in: sectorTable,
                    for: "stream entry \(index)"
                )
            }
        }

        self.data = data
        self.sectorTable = sectorTable
        self.miniSectorTable = miniSectorTable
        self.miniStream = Data(miniStream)
        self.directory = directory
    }

    private static func validateHeader(of data: Data) throws {
        guard data.count >= sectorSize, data.prefix(signature.count) == signature else {
            throw HwpError.invalidOLEFile(reason: "Compound file signature is missing")
        }
        // 버전, 바이트 순서, 섹터 크기와 mini 섹터 크기의 2의 거듭제곱 지수
        let shape = try [26, 28, 30, 32].map { try data.readLittleEndianUInt16(at: $0) }
        guard shape[0] != 4 else {
            throw HwpEditError.unsupportedContent("4,096바이트 섹터를 쓰는 CFB 버전 4 컨테이너")
        }
        let cutoff = try data.readLittleEndianUInt32(at: 56)
        guard shape == [3, 0xFFFE, 9, 6], cutoff == UInt32(miniStreamCutoff) else {
            throw HwpError.invalidOLEFile(reason: "Compound file header is not a version 3 header")
        }
        guard data.count.isMultiple(of: sectorSize) else {
            throw HwpError.invalidOLEFile(reason: "Last sector is shorter than \(sectorSize) bytes")
        }
    }

    /// 헤더의 109칸과 DIFAT 사슬에서 FAT 섹터 번호를 모아 FAT를 잇는다.
    private static func sectorTable(
        of data: Data, owners: inout SectorOwners
    ) throws -> [UInt32] {
        var slots = words(in: data[76 ..< sectorSize])
        var next = try data.readLittleEndianUInt32(at: 68)
        for _ in try 0 ..< data.readLittleEndianUInt32(at: 72) {
            // 같은 섹터를 두 번 차지하면 던지므로, 개수 필드가 커도 섹터 수에서 멈춘다.
            let sector = try owners.claim(next, for: "DIFAT")
            var pointers = words(in: data[range(ofSector: sector)])
            next = pointers.popLast() ?? Mark.endOfChain
            slots.append(contentsOf: pointers)
        }
        guard next == Mark.endOfChain || next == Mark.free else {
            throw HwpError.invalidOLEFile(reason: "DIFAT chain is longer than its header count")
        }

        let tableSectorCount = try data.readLittleEndianUInt32(at: 44)
        guard let count = Int(exactly: tableSectorCount), count <= slots.count,
              slots[count...].allSatisfy({ $0 == Mark.free })
        else {
            throw HwpError.invalidOLEFile(reason: "FAT sector list does not match its header count")
        }
        let sectors = try slots[..<count].map { try owners.claim($0, for: "FAT") }
        return words(in: contents(of: sectors, in: data))
    }

    private static func range(ofSector index: Int) -> Range<Int> {
        (index + 1) * sectorSize ..< (index + 2) * sectorSize
    }

    private static func contents(of sectors: [Int], in data: Data) -> Data {
        var output = Data(capacity: sectors.count * sectorSize)
        for sector in sectors {
            output.append(data[range(ofSector: sector)])
        }
        return output
    }

    private static func words(in bytes: Data) -> [UInt32] {
        bytes.withUnsafeBytes { buffer in
            (0 ..< buffer.count / 4).map {
                UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))
            }
        }
    }
}

/// 섹터마다 주인을 하나만 허용하는 장부.
///
/// 이미 주인이 있는 섹터를 다시 만나면 던지므로 사슬의 순환과 섹터 공유가 한 규칙으로
/// 걸리고, 모든 사슬을 합친 길이가 섹터 수를 넘지 않는다.
private struct SectorOwners {
    private var isClaimed: [Bool]

    init(sectorCount: Int) {
        isClaimed = [Bool](repeating: false, count: sectorCount)
    }

    mutating func claim(_ sector: UInt32, for owner: String) throws -> Int {
        guard let index = Int(exactly: sector), index < isClaimed.count else {
            throw HwpError.invalidOLEFile(reason: "Sector \(sector) of \(owner) is out of range")
        }
        guard !isClaimed[index] else {
            throw HwpError.invalidOLEFile(reason: "Sector \(sector) of \(owner) is used twice")
        }
        isClaimed[index] = true
        return index
    }

    mutating func claimChain(
        from start: UInt32, in table: [UInt32], for owner: String
    ) throws -> [Int] {
        var sectors = [Int]()
        var next = start
        while next != HwpCompoundFile.Mark.endOfChain {
            let index = try claim(next, for: owner)
            guard index < table.count else {
                throw HwpError.invalidOLEFile(reason: "Sector \(next) of \(owner) has no FAT entry")
            }
            sectors.append(index)
            next = table[index]
        }
        return sectors
    }

    /// 스트림의 사슬 전체. 빈 스트림은 시작 번호에 뜻이 없어 따라가지 않는다.
    mutating func claimChain(
        of entry: HwpCompoundFileDirectory.Entry, unit: Int, in table: [UInt32], for owner: String
    ) throws -> [Int] {
        guard entry.size > 0 else {
            return []
        }
        let sectors = try claimChain(from: entry.start, in: table, for: owner)
        guard sectors.count >= entry.size.sectors(of: unit) else {
            throw HwpError.invalidOLEFile(reason: "Chain of \(owner) is shorter than its size")
        }
        return sectors
    }
}

extension Int {
    /// 이 바이트 수를 담는 데 드는 `unit`바이트 섹터의 수. `Int.max`에서도 넘치지 않는다.
    func sectors(of unit: Int) -> Int {
        self / unit + (isMultiple(of: unit) ? 0 : 1)
    }
}
