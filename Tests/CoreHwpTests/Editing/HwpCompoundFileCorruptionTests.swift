@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 손상·조작된 컨테이너는 중단이나 무한 순회 없이 typed error로 끝나야 한다.
final class HwpCompoundFileCorruptionTests: XCTestCase {
    private var data = Data()
    private var probe: CompoundFileProbe!

    override func setUpWithError() throws {
        // 큰 스트림과 mini 스트림이 함께 있어 두 사슬을 다 망가뜨릴 수 있다.
        data = try CompoundFileSamples.data("noori")
        probe = try XCTUnwrap(CompoundFileProbe(data))
    }

    private func expectInvalid(
        _ data: Data, _ reason: String, file: FileString = #filePath, line: UInt = #line
    ) {
        expect(file: file, line: line, try HwpCompoundFile(data: data)).to(throwError {
            guard case let HwpError.invalidOLEFile(actual) = $0 else {
                return fail("\($0)", file: file, line: line)
            }
            expect(file: file, line: line, actual).to(contain(reason))
        })
    }

    private func field(_ field: Int, of name: String) throws -> Int {
        try probe.entryOffset(XCTUnwrap(probe.entry(named: name), name)) + field
    }

    private func largeEntries() -> [Int] {
        (0 ..< probe.entryCount).filter { probe.kind($0) == 2 && probe.size($0) >= 4096 }
    }

    func testTruncatedFiles() {
        for count in [0, 1, 7, 8, 511] {
            expectInvalid(Data(data.prefix(count)), "signature is missing")
        }
        expectInvalid(Data(data.prefix(512)), "out of range")
        expectInvalid(data.dropLast(1), "Last sector")
        expectInvalid(data + [0], "Last sector")
        expectInvalid(Data(data.prefix(data.count / 1024 * 512)), "out of range")
    }

    /// 뒤 섹터를 하나씩 잃을 때, 열린다면 잃은 섹터가 아무 스트림의 것도 아니어야 한다.
    func testEverySectorAlignedTruncationOfASmallFile() throws {
        let small = try CompoundFileSamples.data(CompoundFileSamples.small)
        let expected = try CompoundFileSamples.streamsByOLEKit(small)
        for count in stride(from: 512, to: small.count, by: 512) {
            do {
                let file = try HwpCompoundFile(data: Data(small.prefix(count)))
                for (path, content) in expected {
                    expect(try file.streamData(at: path)) == content
                }
            } catch {
                expect(error).to(beAKindOf(HwpError.self))
            }
        }
    }

    func testHeaderFields() {
        for offset in [0, 7] {
            expectInvalid(data.settingBytes([0], at: offset), "signature is missing")
        }
        expectInvalid(data.settingBytes([5], at: 26), "version 3")
        expectInvalid(data.settingBytes([0xFF, 0xFE], at: 28), "version 3")
        expectInvalid(data.settingBytes([12], at: 30), "version 3")
        expectInvalid(data.settingBytes([7], at: 32), "version 3")
        expectInvalid(data.settingWord(0, at: 56), "version 3")
        expect(try HwpCompoundFile(data: self.data.settingBytes([4], at: 26))).to(throwError {
            guard case HwpEditError.unsupportedContent = $0 else {
                return fail("\($0)")
            }
        })
    }

    func testAllocationTableList() {
        let count = UInt32(probe.fatSectors.count)
        for wrong in [0, count - 1, count + 1, 109, 110, 0xFFFF_FFFF] {
            expect(try HwpCompoundFile(data: self.data.settingWord(wrong, at: 44)))
                .to(throwError(errorType: HwpError.self))
        }
        expectInvalid(data.settingWord(0x7FFF_FFFF, at: 76), "out of range")
        expectInvalid(data.settingWord(probe.word(76), at: 80), "used twice")
        // 개수 뒤의 칸에 번호가 남아 있으면 어느 쪽이 맞는지 알 수 없다.
        expectInvalid(data.settingWord(0, at: 76 + Int(count) * 4), "header count")
        // DIFAT 개수만 있고 사슬이 없는 헤더, 개수보다 긴 사슬
        expectInvalid(data.settingWord(1, at: 72), "out of range")
        expectInvalid(data.settingWord(0, at: 68), "longer than its header count")
    }

    func testDIFATChain() throws {
        let large = try HwpCompoundFile(data: data)
            .replacing([["PrvText"]: Data(count: 18_000_000)])
        let largeProbe = try XCTUnwrap(CompoundFileProbe(large))
        expect(largeProbe.difatSectors.count) == 2
        let firstLink = (largeProbe.difatSectors[0] + 1) * 512 + 508
        let lastLink = (largeProbe.difatSectors[1] + 1) * 512 + 508
        let first = UInt32(largeProbe.difatSectors[0])
        expectInvalid(large.settingWord(first, at: firstLink), "used twice")
        expectInvalid(large.settingWord(0xFFFF_FFFE, at: firstLink), "out of range")
        expectInvalid(large.settingWord(first, at: lastLink), "longer than its header count")
        // 개수를 부풀려도 순환을 만나는 즉시 멈춘다.
        expectInvalid(
            large.settingWord(first, at: lastLink).settingWord(0xFFFF_FFFF, at: 72), "used twice"
        )
        expectInvalid(large.settingWord(1, at: 72), "longer than its header count")
    }

    func testDirectoryAndMiniTableChains() {
        expectInvalid(data.settingWord(0xFFFF_FFFE, at: 48), "single root")
        expectInvalid(data.settingWord(0xFFFF_FFFF, at: 48), "out of range")
        let first = probe.directorySectors[0]
        let link = probe.fatOffset(of: first)
        expectInvalid(data.settingWord(UInt32(first), at: link), "of directory is used twice")
        expectInvalid(
            data.settingWord(UInt32(probe.fatSectors[0]), at: link), "of directory is used twice"
        )
        expectInvalid(data.settingWord(probe.word(64) + 1, at: 64), "Mini FAT chain")
        expectInvalid(data.settingWord(0xFFFF_FFFE, at: 60), "Mini FAT chain")
        // 개수가 0이면 miniFAT가 없는 파일로 읽히고, 작은 스트림의 자리가 사라진다.
        expectInvalid(data.settingWord(0, at: 64), "has no FAT entry")
    }

    func testMiniStreamOfTheRoot() {
        let root = probe.entryOffset(0)
        expectInvalid(data.settingWord(0xFFFF_FFF0, at: root + 116), "out of range")
        expectInvalid(data.settingWord(0xFFFF_FFFF, at: root + 120), "mini stream is shorter")
        expectInvalid(data.settingWord(0, at: root + 120), "out of range")
        expectInvalid(data.settingWord(64, at: root + 120), "out of range")
    }

    func testStreamChains() throws {
        let entries = largeEntries()
        let start = probe.start(entries[0])
        let link = probe.fatOffset(of: Int(start))
        expectInvalid(data.settingWord(start, at: link), "used twice")
        expectInvalid(data.settingWord(0xFFFF_FFFE, at: link), "shorter than its size")
        expectInvalid(data.settingWord(0xFFFF_FFFF, at: link), "out of range")
        expectInvalid(data.settingWord(UInt32(probe.sectorCount), at: link), "out of range")
        expectInvalid(
            data.settingWord(start, at: probe.entryOffset(entries[1]) + 116), "used twice"
        )
        for size: UInt32 in [0x7FFF_FFFF, 0xFFFF_FFFF, UInt32(data.count)] {
            expectInvalid(
                data.settingWord(size, at: probe.entryOffset(entries[0]) + 120),
                "shorter than its size"
            )
        }

        let header = try field(116, of: "FileHeader")
        let miniStart = probe.word(header)
        let miniLink = probe.miniFATOffset(of: Int(miniStart))
        expectInvalid(data.settingWord(miniStart, at: miniLink), "used twice")
        expectInvalid(data.settingWord(0xFFFF_FFFE, at: miniLink), "shorter than its size")
        expectInvalid(data.settingWord(0xFFFF_FFFE, at: header), "shorter than its size")
        expectInvalid(try data.settingWord(miniStart, at: field(116, of: "_LinkDoc")), "used twice")
    }

    func testDirectoryLinks() throws {
        let storage = try field(0, of: "BodyText")
        let bodyText = try UInt32(XCTUnwrap(probe.entry(named: "BodyText")))
        for (offset, value) in [
            (storage + 68, bodyText), // 자기 자신이 왼쪽 형제
            (storage + 72, bodyText),
            (storage + 76, bodyText), // 자기 자신이 자식
            (storage + 76, 0), // 자식이 루트
            (storage + 76, probe.word(probe.entryOffset(0) + 76)),
            (probe.entryOffset(0) + 76, UInt32(probe.entryCount)),
            (storage + 76, 0xFFFF_FFFE),
        ] {
            expectInvalid(data.settingWord(value, at: offset), "out of range or visited twice")
        }
        // 루트에는 형제가 있을 수 없다. OLEKit은 이 링크를 따라가다 중단되므로 여기서 막는다.
        for offset in [68, 72] {
            for value in [0, 1, UInt32(probe.entryCount)] {
                expectInvalid(
                    data.settingWord(value, at: probe.entryOffset(0) + offset),
                    "single root without siblings"
                )
            }
        }
        let section = try field(76, of: "Section0")
        let unused = try UInt32(XCTUnwrap((0 ..< probe.entryCount).first { probe.kind($0) == 0 }))
        expectInvalid(data.settingWord(unused, at: section), "cannot be a child")
        expectInvalid(data.settingWord(unused, at: storage + 76), "cannot be a child")
        // 저장소의 자식을 떼어 스트림에 달면 스트림 아래 스트림이 생긴다.
        let moved = try data.settingWord(0xFFFF_FFFF, at: storage + 76)
            .settingWord(probe.word(storage + 76), at: field(76, of: "FileHeader"))
        expectInvalid(moved, "cannot be a child")
    }

    func testDirectoryEntryTypesAndNames() throws {
        let section = try field(0, of: "Section0")
        expectInvalid(data.settingBytes([5], at: section + 66), "single root")
        expectInvalid(data.settingBytes([3], at: section + 66), "type 3")
        expectInvalid(data.settingBytes([2], at: probe.entryOffset(0) + 66), "single root")
        // 루트의 이름은 경로에 쓰이지 않지만 OLEKit은 길이 0에서 중단된다.
        for entry in [section, probe.entryOffset(0)] {
            for count: UInt8 in [0, 1, 17, 66, 255] {
                expectInvalid(data.settingBytes([count], at: entry + 64), "name has")
            }
        }
        // 끝 0이 없는 길이, 중간의 0, 짝 없는 서로게이트
        expectInvalid(data.settingBytes([16], at: section + 64), "not valid UTF-16")
        expectInvalid(data.settingBytes([0, 0], at: section + 4), "not valid UTF-16")
        expectInvalid(data.settingBytes([0x00, 0xD8], at: section + 4), "not valid UTF-16")
        // 같은 저장소 안의 같은 이름은 어느 스트림을 고칠지 정할 수 없다.
        let script = try field(0, of: "JScriptVersion")
        let sibling = try field(0, of: "DefaultJScript")
        let duplicated = data
            .settingBytes(Array(data[sibling ..< sibling + 66]), at: script)
        expectInvalid(duplicated, "duplicate name")
    }

    /// 재귀로 따라가면 스택이 넘칠 깊이의 트리.
    func testDeepDirectoryTreesDoNotRecurse() throws {
        func directory(count: Int, linkAt linkOffset: Int) -> Data {
            var raw = Data(count: count * 128)
            for index in 0 ..< count {
                let base = index * 128
                let name: [UInt8] = String(index).utf8.flatMap { [$0, 0] }
                raw.replaceSubrange(base ..< base + name.count, with: name)
                raw[base + 64] = UInt8(name.count + 2)
                raw[base + 66] = index == 0 ? 5 : 1
                raw.replaceSubrange(base + 68 ..< base + 80, with: Data(repeating: 0xFF, count: 12))
                if index + 1 < count {
                    let link = index == 0 ? 76 : linkOffset
                    let next = withUnsafeBytes(of: UInt32(index + 1).littleEndian) { Data($0) }
                    raw.replaceSubrange(base + link ..< base + link + 4, with: next)
                }
            }
            return raw
        }
        for link in [68, 72] {
            let siblings = try HwpCompoundFileDirectory(raw: directory(count: 40000, linkAt: link))
            expect(siblings.storagePaths.count) == 39999
        }
        let deepest = try HwpCompoundFileDirectory(raw: directory(count: 33, linkAt: 76))
        expect(deepest.storagePaths.last).to(haveCount(32))
        expect(try HwpCompoundFileDirectory(raw: directory(count: 40000, linkAt: 76)))
            .to(throwError(errorType: HwpError.self))
    }

    /// 트리에서 닿지 않는 스트림도 잃지 않는다. 경로가 없어 편집 대상은 아니다.
    func testUnreachableStreamsSurvive() throws {
        let detached = try data.settingWord(0xFFFF_FFFF, at: field(76, of: "Scripts"))
        let source = try HwpCompoundFile(data: detached)
        expect(source.streamPaths).toNot(contain([["Scripts", "DefaultJScript"]]))
        let rebuilt = try source.replacing([:])
        expect(CompoundFileValidator.violations(in: rebuilt, original: detached)).to(beEmpty())
        let index = try XCTUnwrap(probe.entry(named: "DefaultJScript"))
        expect(try HwpCompoundFile(data: rebuilt).storedData(ofEntryAt: index))
            == (try HwpCompoundFile(data: data).streamData(at: ["Scripts", "DefaultJScript"]))
    }

    /// 우리 리더가 놓친 어긋남을 OLEKit이 만나면 오류가 아니라 프로세스가 중단된다.
    ///
    /// - Returns: OLEKit이 열었는지. 색처럼 우리가 보지 않는 필드 때문에 거부하는 것은 원본도
    ///   마찬가지라 실패로 치지 않는다.
    private func opensInOLEKit(_ rebuilt: Data, as source: HwpCompoundFile) throws -> Bool {
        guard let streams = try? CompoundFileSamples.streamsByOLEKit(rebuilt) else {
            return false
        }
        let isSame = try source.streamPaths.allSatisfy {
            try streams[$0] == source.streamData(at: $0)
        }
        expect(isSame) == true
        return true
    }

    /// 표와 디렉터리의 값을 무작위로 바꾼다. 거부하거나, 열었다면 온전히 되써야 한다.
    func testRandomMutationsEitherThrowOrRebuildCleanly() throws {
        let small = try CompoundFileSamples.data(CompoundFileSamples.small)
        let smallProbe = try XCTUnwrap(CompoundFileProbe(small))
        let tableSectors = smallProbe.fatSectors + smallProbe.directorySectors
            + smallProbe.miniFATSectors
        var targets = Array(stride(from: 24, to: 88, by: 4))
        for sector in tableSectors {
            let start = (sector + 1) * 512
            targets += Array(stride(from: start, to: start + 512, by: 4))
        }
        let limit = UInt32(smallProbe.sectorCount)
        var state: UInt32 = 7
        func random(_ bound: Int) -> Int {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Int(state >> 8) % bound
        }

        var openedCount = 0
        var countByOLEKit = 0
        for _ in 0 ..< 3000 {
            var mutated = small
            for _ in 0 ... random(2) {
                let special: [UInt32] = [
                    0, 1, limit - 1, limit, 0x7FFF_FFFF, 0xFFFF_FFFC, 0xFFFF_FFFE, 0xFFFF_FFFF,
                    UInt32(random(Int(limit))), UInt32(random(1 << 24)),
                ]
                mutated = mutated.settingWord(
                    special[random(special.count)], at: targets[random(targets.count)]
                )
            }
            do {
                let source = try HwpCompoundFile(data: mutated)
                openedCount += 1
                let rebuilt = try source.replacing([:])
                expect(CompoundFileValidator.violations(in: rebuilt, original: mutated))
                    .to(beEmpty())
                let reopened = try HwpCompoundFile(data: rebuilt)
                let isSame = try source.streamPaths.allSatisfy {
                    try reopened.streamData(at: $0) == source.streamData(at: $0)
                }
                expect(isSame) == true
                if try opensInOLEKit(rebuilt, as: source) {
                    countByOLEKit += 1
                }
            } catch {
                expect(error is HwpError || error is HwpEditError)
                    .to(beTrue(), description: "\(error)")
            }
        }
        // 한쪽으로만 끝나면 나머지 경로를 시험하지 않은 것이다.
        expect(openedCount).to(beGreaterThan(300))
        expect(openedCount).to(beLessThan(2700))
        expect(countByOLEKit).to(beGreaterThan(300))
    }
}
