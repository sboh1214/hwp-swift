import Foundation

/// 저장에 쓰는 CFB(OLE compound file) 컨테이너.
///
/// OLEKit은 읽기 전용이고 시각·CLSID·트리 링크를 버리므로, 원본을 보존해 되쓰려면 디렉터리
/// 엔트리 원본 바이트까지 들고 있는 리더가 따로 필요하다. 편집은 스트림을 더하거나 빼지 않아
/// 엔트리 순서와 트리는 손대지 않고, 내용이 바뀐 스트림의 위치·크기만 다시 적는다.
///
/// 읽을 때 모든 스트림의 섹터 사슬을 끝까지 검사해 둔다. 사슬이 순환하거나 섹터를 둘이 나눠
/// 쓰는 파일을 다시 쓰면 원본의 어느 쪽이 맞는지 정할 수 없으므로 여는 단계에서 거부한다.
struct HwpCompoundFile: Sendable {
    static let sectorSize = 512
    static let miniSectorSize = 64
    /// 이보다 작은 스트림은 mini stream에, 크거나 같은 스트림은 자기 섹터에 놓인다.
    static let miniStreamCutoff = 4096
    /// 헤더에 직접 적는 FAT 섹터 번호의 수. 넘치면 DIFAT 섹터가 이어받는다.
    static let headerSlotCount = 109
    /// 버전 3 파일의 상한. 2 GiB 바로 앞 섹터는 range lock 자리라 쓰지 않는다.
    static let maximumFileSize = 0x7FFF_FE00

    /// 섹터 번호 자리에 오는 특수 값.
    enum Mark {
        static let difatSector: UInt32 = 0xFFFF_FFFC
        static let fatSector: UInt32 = 0xFFFF_FFFD
        static let endOfChain: UInt32 = 0xFFFF_FFFE
        static let free: UInt32 = 0xFFFF_FFFF
    }

    /// 파일 전체 (startIndex는 0)
    let data: Data
    /// FAT
    let sectorTable: [UInt32]
    /// miniFAT
    let miniSectorTable: [UInt32]
    /// 64바이트 배수로 올림한 mini stream
    let miniStream: Data
    let directory: HwpCompoundFileDirectory

    /// 디렉터리에 적힌 순서의 스트림 경로. 예: `[["DocInfo"], ["BodyText", "Section0"]]`
    var streamPaths: [[String]] {
        directory.streamPaths
    }

    /// 디렉터리에 적힌 순서의 저장소 경로. 루트는 빼고 센다.
    var storagePaths: [[String]] {
        directory.storagePaths
    }

    /// 최상위에 `name` 저장소가 있는지 (예: `ViewText`)
    func contains(storage name: String) -> Bool {
        storagePaths.contains([name])
    }

    /// 저장된 그대로의 스트림 바이트. 압축된 스트림은 압축된 채로 돌려준다.
    func streamData(at path: [String]) throws -> Data {
        guard let index = directory.streamIndexes[path] else {
            throw HwpError.invalidOLEFile(
                reason: "Stream '\(path.joined(separator: "/"))' does not exist"
            )
        }
        return try storedData(ofEntryAt: index)
    }

    /// `streams`에 든 스트림만 바꾼 새 파일 바이트.
    ///
    /// 바꿀 것이 없어도 컨테이너를 처음부터 다시 쓴다. 원본을 그대로 돌려주는 지름길을 두면
    /// 쓰기 결함이 편집한 저장본에서만 드러난다.
    ///
    /// - Parameter streams: 저장할 바이트 그대로다 — 압축 스트림은 꼬리까지 붙여서 넘긴다.
    func replacing(
        _ streams: [[String]: Data], maximumFileSize: Int = Self.maximumFileSize
    ) throws -> Data {
        var replacements = [Int: Data](minimumCapacity: streams.count)
        for (path, content) in streams {
            guard let index = directory.streamIndexes[path] else {
                throw HwpEditError.integrityViolation(
                    "컨테이너에 없는 스트림 '\(path.joined(separator: "/"))'"
                )
            }
            replacements[index] = content
        }
        let writer = HwpCompoundFileWriter(
            source: self, replacements: replacements, maximumFileSize: maximumFileSize
        )
        return try writer.fileData()
    }

    /// 엔트리 번호로 스트림을 읽는다. 트리에서 닿지 않아 경로가 없는 엔트리에도 쓴다.
    func storedData(ofEntryAt index: Int) throws -> Data {
        let entry = directory.entries[index]
        if entry.size < Self.miniStreamCutoff {
            return try Self.gather(
                from: entry, table: miniSectorTable, unit: Self.miniSectorSize,
                source: miniStream, origin: 0
            )
        }
        return try Self.gather(
            from: entry, table: sectorTable, unit: Self.sectorSize,
            source: data, origin: Self.sectorSize
        )
    }

    /// 사슬을 따라가며 `entry.size`바이트를 모은다. 매번 1바이트 이상 늘어 반드시 끝난다.
    private static func gather(
        from entry: HwpCompoundFileDirectory.Entry, table: [UInt32], unit: Int,
        source: Data, origin: Int
    ) throws -> Data {
        let limit = min(table.count, (source.count - origin) / unit)
        var output = Data()
        output.reserveCapacity(min(entry.size, source.count))
        var sector = entry.start
        while output.count < entry.size {
            guard let index = Int(exactly: sector), index < limit else {
                throw HwpError.invalidOLEFile(
                    reason: "Sector \(sector) is outside the container"
                )
            }
            let offset = origin + index * unit
            output.append(source[offset ..< offset + min(unit, entry.size - output.count)])
            sector = table[index]
        }
        return output
    }
}
