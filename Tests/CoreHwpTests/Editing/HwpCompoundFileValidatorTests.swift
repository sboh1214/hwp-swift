@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 검사기가 실제로 결함을 잡는지 본다. 이 시험이 없으면 언제나 빈 목록을 돌려주는 검사기도
/// 나머지 시험을 전부 통과시킨다.
final class HwpCompoundFileValidatorTests: XCTestCase {
    private typealias Kind = CompoundFileValidator.Kind

    private var original = Data()
    private var rebuilt = Data()
    private var probe: CompoundFileProbe!

    override func setUpWithError() throws {
        original = try CompoundFileSamples.data("noori")
        rebuilt = try HwpCompoundFile(data: original).replacing([:])
        probe = try XCTUnwrap(CompoundFileProbe(rebuilt))
        expect(CompoundFileValidator.violations(in: self.rebuilt, original: self.original))
            .to(beEmpty())
    }

    private func expectViolation(
        _ kind: Kind, in data: Data, original: Data? = nil,
        file: FileString = #filePath, line: UInt = #line
    ) {
        let violations = CompoundFileValidator.violations(
            in: data, original: original ?? self.original
        )
        expect(file: file, line: line, violations.map(\.kind)).to(contain(kind))
    }

    func testBrokenHeaderFields() {
        expectViolation(.header, in: rebuilt.settingBytes([0x3F], at: 24))
        expectViolation(.header, in: rebuilt.settingWord(1, at: 40))
        expectViolation(.header, in: rebuilt.settingWord(1, at: 52))
        expectViolation(.header, in: rebuilt.settingWord(8192, at: 56))
        expectViolation(.header, in: rebuilt.settingWord(probe.word(64) + 1, at: 64))
        expectViolation(.header, in: rebuilt.dropLast(1))
    }

    func testBrokenAllocationMarks() throws {
        let fatMark = probe.fatOffset(of: probe.fatSectors[0])
        expectViolation(.allocationTable, in: rebuilt.settingWord(0xFFFF_FFFE, at: fatMark))
        expectViolation(.allocationTable, in: rebuilt.settingWord(0xFFFF_FFFC, at: fatMark))
        let unusedSlot = 76 + probe.fatSectors.count * 4
        expectViolation(.allocationTable, in: rebuilt.settingWord(0, at: unusedSlot))
        let beyondFile = probe.fatOffset(of: probe.sectorCount)
        expectViolation(.allocationTable, in: rebuilt.settingWord(0xFFFF_FFFE, at: beyondFile))

        // DIFAT 표시와 끝 번호는 큰 파일에만 있다.
        let large = try HwpCompoundFile(data: original)
            .replacing([["PrvText"]: Data(count: 8_000_000)])
        let largeProbe = try XCTUnwrap(CompoundFileProbe(large))
        let difat = try XCTUnwrap(largeProbe.difatSectors.first)
        let difatMark = largeProbe.fatOffset(of: difat)
        expectViolation(.allocationTable, in: large.settingWord(0xFFFF_FFFD, at: difatMark))
        let difatEnd = (difat + 1) * 512 + 508
        expectViolation(.allocationTable, in: large.settingWord(0xFFFF_FFFF, at: difatEnd))
    }

    func testWrongRootSize() {
        let rootSize = probe.entryOffset(0) + 120
        // 모자라면 마지막 mini 섹터가 밖으로 나가고, 남으면 주인 없는 mini 섹터가 생긴다.
        for (delta, kind) in [
            (-64, Kind.miniStream), (1, .miniStream), (64, .orphanSector), (512, .chain),
        ] {
            let size = UInt32(probe.size(0) + delta)
            expectViolation(kind, in: rebuilt.settingWord(size, at: rootSize))
        }
    }

    func testSharedAndOrphanedSectors() throws {
        let large = (0 ..< probe.entryCount).filter {
            probe.kind($0) == 2 && probe.size($0) >= 4096
        }
        let shared = rebuilt.settingWord(
            probe.start(large[0]), at: probe.entryOffset(large[1]) + 116
        )
        expectViolation(.sharedSector, in: shared)
        expectViolation(.orphanSector, in: shared)

        let header = try XCTUnwrap(probe.entry(named: "FileHeader"))
        let preview = try XCTUnwrap(probe.entry(named: "_LinkDoc"))
        let sharedMini = rebuilt.settingWord(
            probe.start(header), at: probe.entryOffset(preview) + 116
        )
        expectViolation(.sharedSector, in: sharedMini)
        expectViolation(.orphanSector, in: sharedMini)
        expectViolation(.orphanSector, in: rebuilt + Data(count: 512))
    }

    func testWrongChainEnds() throws {
        let entry = try XCTUnwrap((0 ..< probe.entryCount).first {
            probe.kind($0) == 2 && probe.size($0) >= 4096
        })
        let start = Int(probe.start(entry))
        let last = start + (probe.size(entry) + 511) / 512 - 1
        // 끝 표시 대신 빈 섹터·다음 스트림·자기 처음을 가리키거나, 하나 일찍 끝난다.
        for value in [0xFFFF_FFFF, UInt32(last + 1), UInt32(start)] {
            expectViolation(.chain, in: rebuilt.settingWord(value, at: probe.fatOffset(of: last)))
        }
        let early = rebuilt.settingWord(0xFFFF_FFFE, at: probe.fatOffset(of: last - 1))
        expectViolation(.chain, in: early)
        expectViolation(.orphanSector, in: early)

        let header = try XCTUnwrap(probe.entry(named: "FileHeader"))
        let miniStart = Int(probe.start(header))
        for value in [0xFFFF_FFFF, UInt32(miniStart), 0xFFFF_FFFE] {
            expectViolation(
                .chain, in: rebuilt.settingWord(value, at: probe.miniFATOffset(of: miniStart))
            )
        }
    }

    func testGarbageBehindStreamEnds() throws {
        let large = try XCTUnwrap((0 ..< probe.entryCount).first {
            probe.kind($0) == 2 && probe.size($0) >= 4096 && probe.size($0) % 512 != 0
        })
        // 라이터는 사슬을 연속한 섹터로 쓰므로 시작 자리에서 바로 잰다.
        let largeEnd = (Int(probe.start(large)) + 1) * 512 + probe.size(large)
        expectViolation(.slack, in: rebuilt.settingBytes([1], at: largeEnd))

        let small = try XCTUnwrap(probe.entry(named: "_LinkDoc"))
        expect(self.probe.size(small) % 64) != 0
        let smallEnd = (Int(probe.start(0)) + 1) * 512 + Int(probe.start(small)) * 64
            + probe.size(small)
        expectViolation(.slack, in: rebuilt.settingBytes([1], at: smallEnd))
    }

    func testDirectoryChanges() throws {
        let entry = try XCTUnwrap((1 ..< probe.entryCount).first {
            let offset = probe.entryOffset($0)
            return probe.word(offset + 68) != probe.word(offset + 72)
        })
        let offset = probe.entryOffset(entry)
        let swapped = rebuilt
            .settingWord(probe.word(offset + 72), at: offset + 68)
            .settingWord(probe.word(offset + 68), at: offset + 72)
        expectViolation(.directory, in: swapped)

        // 색, CLSID, 상태 비트, 수정 시각, 저장소의 시작 섹터
        let storage = try probe.entryOffset(XCTUnwrap(probe.entry(named: "BodyText")))
        for field in [67, 80, 96, 108, 116] {
            let value = rebuilt[storage + field] ^ 1
            expectViolation(.directory, in: rebuilt.settingBytes([value], at: storage + field))
        }
        // 두 엔트리의 자리바꿈은 트리가 온전해도 순서가 달라진 것이다.
        let first = probe.entryOffset(1)
        let second = probe.entryOffset(2)
        let reordered = rebuilt
            .settingBytes(Array(probe.entryBytes(2)), at: first)
            .settingBytes(Array(probe.entryBytes(1)), at: second)
        expectViolation(.directory, in: reordered)
    }

    func testUnreadableOutput() {
        expectViolation(.unreadable, in: Data(rebuilt.prefix(512)))
        expectViolation(.unreadable, in: rebuilt.settingWord(0x00FF_FFFF, at: 48))
    }
}
