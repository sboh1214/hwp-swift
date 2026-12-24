import Foundation

/// CFB 디렉터리 스트림. 128바이트 엔트리 배열과, 트리를 따라가 얻은 경로를 함께 든다.
struct HwpCompoundFileDirectory: Sendable {
    static let entrySize = 128
    /// 시작 섹터와 크기가 놓이는 자리. 되쓸 때 바꾸는 바이트는 엔트리에서 여기뿐이다.
    static let locationRange = 116 ..< 128
    /// 저장소 중첩 상한. HWP는 한 단계만 쓴다. 상한이 없으면 한 줄로 이어진 저장소가 경로
    /// 배열을 엔트리 수의 제곱만큼 키운다.
    static let maximumDepth = 32
    private static let noEntry: UInt32 = 0xFFFF_FFFF

    enum Kind: UInt8 {
        case unused = 0
        case storage = 1
        case stream = 2
        case root = 5
    }

    struct Entry {
        let kind: Kind
        let start: UInt32
        /// 버전 3에서는 상위 4바이트에 쓰레기가 올 수 있어 하위 4바이트만 읽는다.
        let size: Int
        let left: UInt32
        let right: UInt32
        let child: UInt32
    }

    /// 쓰지 않는 엔트리까지 포함한 원본 바이트
    let raw: Data
    let entries: [Entry]
    let streamIndexes: [[String]: Int]
    let streamPaths: [[String]]
    let storagePaths: [[String]]

    init(raw: Data) throws {
        var entries = [Entry]()
        entries.reserveCapacity(raw.count / Self.entrySize)
        for offset in stride(from: 0, to: raw.count, by: Self.entrySize) {
            try entries.append(Self.entry(in: raw, at: offset))
        }
        // 루트의 형제 링크와 이름은 아래 순회가 지나지 않는다. OLEKit은 둘 다 읽으므로 어긋난
        // 채 두면 다시 쓴 파일을 열다가 중단된다.
        guard let root = entries.first, root.kind == .root,
              root.left == Self.noEntry, root.right == Self.noEntry,
              !entries.dropFirst().contains(where: { $0.kind == .root })
        else {
            throw HwpError.invalidOLEFile(
                reason: "Directory does not start with a single root without siblings"
            )
        }
        _ = try Self.name(in: raw, at: 0)

        let paths = try Self.paths(of: entries, raw: raw)
        var streamIndexes = [[String]: Int]()
        var streamPaths = [[String]]()
        var storagePaths = [[String]]()
        for (index, path) in paths.enumerated() {
            guard let path else { continue }
            if entries[index].kind == .stream {
                streamIndexes[path] = index
                streamPaths.append(path)
            } else {
                storagePaths.append(path)
            }
        }
        self.raw = raw
        self.entries = entries
        self.streamIndexes = streamIndexes
        self.streamPaths = streamPaths
        self.storagePaths = storagePaths
    }

    private static func entry(in raw: Data, at offset: Int) throws -> Entry {
        let kindValue = try raw.readUInt8(at: offset + 66)
        guard let kind = Kind(rawValue: kindValue) else {
            throw HwpError.invalidOLEFile(reason: "Directory entry has type \(kindValue)")
        }
        return try Entry(
            kind: kind,
            start: raw.readLittleEndianUInt32(at: offset + 116),
            // 32비트 Int에 담기지 않는 크기는 어차피 파일보다 크다.
            size: Int(exactly: raw.readLittleEndianUInt32(at: offset + 120)) ?? Int.max,
            left: raw.readLittleEndianUInt32(at: offset + 68),
            right: raw.readLittleEndianUInt32(at: offset + 72),
            child: raw.readLittleEndianUInt32(at: offset + 76)
        )
    }

    /// 엔트리 번호별 경로. 루트와, 트리에서 닿지 않는 엔트리는 nil이다.
    ///
    /// 형제 순서와 red-black 색은 검사하지 않는다. 실제 저장본에도 어긋난 것이 있고, 되쓸 때
    /// 링크를 그대로 복사하므로 전체를 훑어 찾으면 충분하다.
    private static func paths(of entries: [Entry], raw: Data) throws -> [[String]?] {
        var paths = [[String]?](repeating: nil, count: entries.count)
        var isVisited = [Bool](repeating: false, count: entries.count)
        var seen = Set<[String]>()
        var pending = [(link: entries[0].child, parent: [String]())]
        isVisited[0] = true

        while let (link, parent) = pending.popLast() {
            guard link != noEntry else { continue }
            guard let index = Int(exactly: link), index < entries.count, !isVisited[index] else {
                throw HwpError.invalidOLEFile(
                    reason: "Directory link \(link) is out of range or visited twice"
                )
            }
            isVisited[index] = true
            let entry = entries[index]
            // 스트림은 자식을 가질 수 없고, 쓰지 않는 엔트리는 트리에 있을 수 없다.
            guard entry.kind == .storage || (entry.kind == .stream && entry.child == noEntry) else {
                throw HwpError.invalidOLEFile(
                    reason: "Directory entry \(index) cannot be a child entry"
                )
            }
            let path = try parent + [name(in: raw, at: index * entrySize)]
            guard seen.insert(path).inserted, path.count <= maximumDepth else {
                throw HwpError.invalidOLEFile(
                    reason: "Directory entry \(index) has a duplicate name or is nested too deeply"
                )
            }
            pending.append((entry.child, path))
            pending.append((entry.left, parent))
            pending.append((entry.right, parent))
            paths[index] = path
        }
        return paths
    }

    private static func name(in raw: Data, at offset: Int) throws -> String {
        let byteCount = try Int(raw.readLittleEndianUInt16(at: offset + 64))
        guard (2 ... 64).contains(byteCount), byteCount.isMultiple(of: 2) else {
            throw HwpError.invalidOLEFile(reason: "Directory entry name has \(byteCount) bytes")
        }
        let units = try stride(from: 0, to: byteCount, by: 2).map {
            try raw.readLittleEndianUInt16(at: offset + $0)
        }
        let name = String(decoding: units.dropLast(), as: UTF16.self)
        // 짝 없는 서로게이트는 디코더가 U+FFFD로 바꾸므로 다시 풀어 비교해야 드러난다.
        guard units.firstIndex(of: 0) == units.count - 1, name.utf16.elementsEqual(units.dropLast())
        else {
            throw HwpError.invalidOLEFile(reason: "Directory entry name is not valid UTF-16")
        }
        return name
    }
}
