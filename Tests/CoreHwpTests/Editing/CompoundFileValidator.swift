import Foundation

/// 시험 전용 CFB 버전 3 판독기.
///
/// 프로덕션 리더·라이터와 상수도 나누지 않는다. 같은 코드로 읽으면 같은 착각이 양쪽에서
/// 맞아떨어져 통과한다. 바이트를 망가뜨리는 시험이 고칠 자리를 찾는 데도 쓴다.
struct CompoundFileProbe {
    static let endOfChain: UInt32 = 0xFFFF_FFFE
    static let free: UInt32 = 0xFFFF_FFFF

    let bytes: [UInt8]
    let sectorCount: Int
    let difatSectors: [Int]
    let fatSectors: [Int]
    /// FAT 섹터 번호를 적는 칸(헤더 109칸 + DIFAT)의 파일 오프셋
    let slotOffsets: [Int]
    let fat: [UInt32]
    let directorySectors: [Int]
    let miniFATSectors: [Int]

    /// 표를 읽을 수 없을 만큼 망가졌으면 nil이다.
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 1024 else { return nil }
        let sectorCount = bytes.count / 512 - 1

        var slotOffsets = (0 ..< 109).map { 76 + $0 * 4 }
        var difatSectors = [Int]()
        var next = Self.word(bytes, 68)
        for _ in 0 ..< min(Int(Self.word(bytes, 72)), sectorCount) {
            guard Int(next) < sectorCount else { return nil }
            difatSectors.append(Int(next))
            let base = (Int(next) + 1) * 512
            slotOffsets += (0 ..< 127).map { base + $0 * 4 }
            next = Self.word(bytes, base + 508)
        }

        var fatSectors = [Int]()
        var fat = [UInt32]()
        for offset in slotOffsets.prefix(Int(Self.word(bytes, 44))) {
            let sector = Int(Self.word(bytes, offset))
            guard sector < sectorCount else { return nil }
            fatSectors.append(sector)
            fat += (0 ..< 128).map { Self.word(bytes, (sector + 1) * 512 + $0 * 4) }
        }

        guard let directorySectors = Self.chain(from: Self.word(bytes, 48), in: fat),
              let miniFATSectors = Self.chain(from: Self.word(bytes, 60), in: fat),
              !directorySectors.isEmpty,
              (directorySectors + miniFATSectors).allSatisfy({ $0 < sectorCount })
        else { return nil }
        self.bytes = bytes
        self.sectorCount = sectorCount
        self.difatSectors = difatSectors
        self.fatSectors = fatSectors
        self.slotOffsets = slotOffsets
        self.fat = fat
        self.directorySectors = directorySectors
        self.miniFATSectors = miniFATSectors
    }

    var entryCount: Int {
        directorySectors.count * 4
    }

    var miniFAT: [UInt32] {
        (0 ..< miniFATSectors.count * 128).map { word(miniFATOffset(of: $0)) }
    }

    func word(_ offset: Int) -> UInt32 {
        Self.word(bytes, offset)
    }

    /// `end`를 만나 끝난 사슬. 순환하거나 표 밖으로 나가면 nil이다.
    static func chain(from start: UInt32, in table: [UInt32]) -> [Int]? {
        var sectors = [Int]()
        var next = start
        while next != endOfChain {
            guard Int(next) < table.count, sectors.count < table.count else { return nil }
            sectors.append(Int(next))
            next = table[Int(next)]
        }
        return sectors
    }

    // MARK: 파일 오프셋

    func entryOffset(_ entry: Int) -> Int {
        (directorySectors[entry / 4] + 1) * 512 + entry % 4 * 128
    }

    func fatOffset(of sector: Int) -> Int {
        (fatSectors[sector / 128] + 1) * 512 + sector % 128 * 4
    }

    func miniFATOffset(of miniSector: Int) -> Int {
        (miniFATSectors[miniSector / 128] + 1) * 512 + miniSector % 128 * 4
    }

    // MARK: 엔트리

    func entryBytes(_ entry: Int) -> ArraySlice<UInt8> {
        let offset = entryOffset(entry)
        return bytes[offset ..< offset + 128]
    }

    func kind(_ entry: Int) -> UInt8 {
        bytes[entryOffset(entry) + 66]
    }

    func start(_ entry: Int) -> UInt32 {
        word(entryOffset(entry) + 116)
    }

    func size(_ entry: Int) -> Int {
        Int(word(entryOffset(entry) + 120))
    }

    /// 이름이 `name`인 첫 엔트리 번호
    func entry(named name: String) -> Int? {
        let units = Array(name.utf16) + [0]
        let encoded: [UInt8] = units.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        return (0 ..< entryCount).first { entryBytes($0).starts(with: encoded) }
    }

    private static func word(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (0 ..< 4).reduce(0) { $0 | UInt32(bytes[offset + $1]) << UInt32($1 * 8) }
    }
}

/// 다시 쓴 CFB를 원본과 맞대어 구조를 검사한다.
///
/// 원본만 따로 검사하지는 않는다. 형제 순서가 어긋난 디렉터리나 빈 섹터처럼 실제 저장본에
/// 있는 어긋남은 잘못이 아니라 보존 대상이라, 디렉터리는 원본과 같은지만 본다.
final class CompoundFileValidator {
    enum Kind {
        case unreadable, header, allocationTable, chain, sharedSector, orphanSector
        case miniStream, directory, slack
    }

    struct Violation: Equatable, CustomStringConvertible {
        let kind: Kind
        let detail: String

        var description: String {
            "\(kind): \(detail)"
        }
    }

    private let probe: CompoundFileProbe
    private let original: CompoundFileProbe
    private var useCounts: [Int]
    private var violations = [Violation]()

    static func violations(in rebuilt: Data, original: Data) -> [Violation] {
        guard rebuilt.count.isMultiple(of: 512) else {
            return [Violation(kind: .header, detail: "길이가 512의 배수가 아님")]
        }
        guard let probe = CompoundFileProbe(rebuilt),
              let originalProbe = CompoundFileProbe(original)
        else {
            return [Violation(kind: .unreadable, detail: "표를 따라갈 수 없음")]
        }
        let validator = CompoundFileValidator(probe: probe, original: originalProbe)
        validator.checkHeader()
        validator.checkAllocationTables()
        validator.checkDirectory()
        validator.checkStreams()
        validator.checkOwnership()
        return validator.violations
    }

    private init(probe: CompoundFileProbe, original: CompoundFileProbe) {
        self.probe = probe
        self.original = original
        useCounts = [Int](repeating: 0, count: probe.sectorCount)
    }

    private func check(
        _ condition: Bool, _ kind: Kind, _ detail: @autoclosure () -> String
    ) {
        if !condition {
            violations.append(Violation(kind: kind, detail: detail()))
        }
    }

    private func use(_ sectors: [Int], _ owner: String) {
        for sector in sectors {
            check(sector < probe.sectorCount, .chain, "\(owner): 섹터 \(sector)가 파일 밖")
            if sector < probe.sectorCount {
                useCounts[sector] += 1
            }
        }
    }

    private func checkHeader() {
        check(probe.bytes[0 ..< 40] == original.bytes[0 ..< 40], .header, "앞 40바이트가 원본과 다름")
        check(probe.bytes[52 ..< 56] == original.bytes[52 ..< 56], .header, "트랜잭션 번호가 다름")
        let shape = [26, 28, 30, 32].map { probe.word($0) & 0xFFFF }
        check(shape == [3, 0xFFFE, 9, 6], .header, "버전·바이트 순서·섹터 크기 \(shape)")
        check(probe.word(40) == 0, .header, "버전 3의 디렉터리 섹터 수는 0이어야 함")
        check(probe.word(56) == 4096, .header, "mini stream 경계 \(probe.word(56))")
        check(
            Int(probe.word(64)) == probe.miniFATSectors.count, .header,
            "miniFAT 섹터 수 \(probe.word(64)) != 사슬 \(probe.miniFATSectors.count)"
        )
    }

    /// FAT와 DIFAT의 개수가 꼭 맞고, 자기 자신이 차지한 섹터에 표시를 남겼는지 본다.
    private func checkAllocationTables() {
        let fatCount = Int(probe.word(44))
        check(
            fatCount == (probe.sectorCount + 127) / 128, .allocationTable,
            "섹터 \(probe.sectorCount)개에 FAT 섹터 \(fatCount)개"
        )
        let difatCount = fatCount <= 109 ? 0 : (fatCount - 109 + 126) / 127
        check(
            Int(probe.word(72)) == difatCount && probe.difatSectors.count == difatCount,
            .allocationTable, "FAT 섹터 \(fatCount)개에 DIFAT 섹터 \(probe.word(72))개"
        )
        let lastDIFATLink = probe.difatSectors.last.map { probe.word(($0 + 1) * 512 + 508) }
        check(
            (lastDIFATLink ?? probe.word(68)) == CompoundFileProbe.endOfChain,
            .allocationTable, "DIFAT 사슬이 끝 표시로 끝나지 않음"
        )
        check(
            probe.slotOffsets.dropFirst(fatCount)
                .allSatisfy { probe.word($0) == CompoundFileProbe.free },
            .allocationTable, "쓰지 않는 DIFAT 칸이 비어 있지 않음"
        )
        check(
            probe.fatSectors.allSatisfy { probe.fat[$0] == 0xFFFF_FFFD }
                && probe.fat.filter { $0 == 0xFFFF_FFFD }.count == fatCount,
            .allocationTable, "FAT 섹터 표시"
        )
        check(
            probe.difatSectors.allSatisfy { probe.fat[$0] == 0xFFFF_FFFC }
                && probe.fat.filter { $0 == 0xFFFF_FFFC }.count == difatCount,
            .allocationTable, "DIFAT 섹터 표시"
        )
        check(
            probe.fat.dropFirst(probe.sectorCount).allSatisfy { $0 == CompoundFileProbe.free },
            .allocationTable, "파일 밖 FAT 칸이 비어 있지 않음"
        )
        use(probe.difatSectors, "DIFAT")
        use(probe.fatSectors, "FAT")
        use(probe.directorySectors, "디렉터리")
        use(probe.miniFATSectors, "miniFAT")
    }

    /// 스트림과 루트는 시작 섹터·크기(116...) 앞까지, 나머지는 128바이트가 다 같아야 한다.
    private func checkDirectory() {
        guard probe.entryCount == original.entryCount else {
            check(false, .directory, "엔트리 \(original.entryCount) -> \(probe.entryCount)")
            return
        }
        for entry in 0 ..< probe.entryCount {
            let hasLocation = [2, 5].contains(original.kind(entry))
            let count = hasLocation ? 116 : 128
            check(
                probe.entryBytes(entry).prefix(count)
                    .elementsEqual(original.entryBytes(entry).prefix(count)),
                .directory, "엔트리 \(entry)가 원본과 다름"
            )
            check(
                !hasLocation || probe.word(probe.entryOffset(entry) + 124) == 0,
                .directory, "엔트리 \(entry)의 크기 상위 4바이트"
            )
        }
    }

    private func checkStreams() {
        let miniFAT = probe.miniFAT
        let miniStreamSize = probe.size(0)
        let miniSectorCount = miniStreamSize / 64
        check(miniStreamSize.isMultiple(of: 64), .miniStream, "루트 크기 \(miniStreamSize)")
        let miniStreamSectors = useChain(
            from: probe.start(0), size: miniStreamSize, "mini stream"
        )
        check(
            probe.miniFATSectors.count == (miniSectorCount + 127) / 128, .miniStream,
            "mini 섹터 \(miniSectorCount)개에 miniFAT 섹터 \(probe.miniFATSectors.count)개"
        )

        var miniUseCounts = [Int](repeating: 0, count: max(miniFAT.count, miniSectorCount))
        for entry in 0 ..< probe.entryCount where probe.kind(entry) == 2 && probe.size(entry) > 0 {
            let size = probe.size(entry)
            guard size < 4096 else {
                useChain(from: probe.start(entry), size: size, "엔트리 \(entry)")
                continue
            }
            guard let chain = CompoundFileProbe.chain(from: probe.start(entry), in: miniFAT) else {
                check(false, .chain, "엔트리 \(entry): mini 사슬이 끝나지 않음")
                continue
            }
            check(
                chain.count == (size + 63) / 64, .chain,
                "엔트리 \(entry): 크기 \(size)에 mini 섹터 \(chain.count)개"
            )
            chain.forEach { miniUseCounts[$0] += 1 }
            if let last = chain.last, last / 8 < miniStreamSectors.count {
                let offset = (miniStreamSectors[last / 8] + 1) * 512 + last % 8 * 64
                checkSlack(from: offset, used: size, unit: 64, "엔트리 \(entry)")
            }
        }
        check(miniUseCounts.allSatisfy { $0 <= 1 }, .sharedSector, "mini 섹터 공유")
        check(
            miniUseCounts.prefix(miniSectorCount).allSatisfy { $0 > 0 }, .orphanSector,
            "주인 없는 mini 섹터"
        )
        check(
            miniUseCounts.dropFirst(miniSectorCount).allSatisfy { $0 == 0 }
                && miniFAT.dropFirst(miniSectorCount)
                .allSatisfy { $0 == CompoundFileProbe.free },
            .miniStream, "루트 크기 밖의 miniFAT 칸을 씀"
        )
    }

    @discardableResult
    private func useChain(from start: UInt32, size: Int, _ owner: String) -> [Int] {
        guard let chain = CompoundFileProbe.chain(from: start, in: probe.fat) else {
            check(false, .chain, "\(owner): 사슬이 끝나지 않음")
            return []
        }
        check(
            chain.count == (size + 511) / 512, .chain,
            "\(owner): 크기 \(size)에 섹터 \(chain.count)개"
        )
        use(chain, owner)
        if let last = chain.last {
            checkSlack(from: (last + 1) * 512, used: size, unit: 512, owner)
        }
        return chain
    }

    /// 마지막 섹터의 남는 자리는 0이어야 한다. 다른 바이트가 남으면 지운 내용이 샐 수 있다.
    private func checkSlack(from offset: Int, used size: Int, unit: Int, _ owner: String) {
        guard size % unit > 0, offset + unit <= probe.bytes.count else { return }
        check(
            probe.bytes[offset + size % unit ..< offset + unit].allSatisfy { $0 == 0 },
            .slack, "\(owner): 끝에 남는 자리가 0이 아님"
        )
    }

    private func checkOwnership() {
        for (sector, count) in useCounts.enumerated() where count != 1 {
            check(false, count == 0 ? .orphanSector : .sharedSector, "섹터 \(sector) 사용 \(count)회")
        }
    }
}
