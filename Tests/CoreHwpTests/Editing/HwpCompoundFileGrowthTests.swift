@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 스트림 크기가 바뀌어 놓이는 자리와 할당 표의 크기가 달라지는 경계.
final class HwpCompoundFileGrowthTests: XCTestCase {
    private let section = ["BodyText", "Section0"]
    private let script = ["Scripts", "DefaultJScript"]

    /// 64의 배수는 mini 섹터, 512의 배수는 섹터, 4,096은 두 저장 방식의 경계다.
    func testStreamsCrossSectorAndMiniStreamBoundaries() throws {
        let original = try CompoundFileSamples.data(CompoundFileSamples.small)
        let untouched = try HwpCompoundFile(data: original).replacing([:])
        for size in [0, 1, 63, 64, 65, 511, 512, 513, 4095, 4096, 4097, 4608, 4609] {
            let content = CompoundFileSamples.noise(size)
            let edited = try CompoundFileSamples.rebuild(original, changing: [section: content])
            // 원래 내용으로 되돌리면 편집하지 않은 저장본과 바이트까지 같다.
            let source = try HwpCompoundFile(data: original)
            let restored = try HwpCompoundFile(data: edited)
                .replacing([section: source.streamData(at: section)])
            expect(restored == untouched).to(beTrue(), description: "\(size)")
        }
    }

    /// 두 스트림이 서로 반대로 경계를 넘어도 mini stream과 큰 스트림의 순서가 섞이지 않는다.
    func testSeveralStreamsCrossTheBoundaryTogether() throws {
        let original = try CompoundFileSamples.data("noori")
        let grown = try CompoundFileSamples.rebuild(original, changing: [
            section: CompoundFileSamples.noise(100),
            ["PrvText"]: CompoundFileSamples.noise(9000, seed: 2),
            ["FileHeader"]: CompoundFileSamples.noise(4096, seed: 3),
            ["DocInfo"]: Data(),
        ])
        try CompoundFileSamples.rebuild(grown, changing: [
            section: CompoundFileSamples.noise(50000),
            ["PrvText"]: CompoundFileSamples.noise(10, seed: 2),
            ["DocInfo"]: CompoundFileSamples.noise(4095, seed: 4),
        ])
    }

    /// mini stream에 남는 것이 없으면 루트와 miniFAT가 함께 빈다. OLEKit은 이런 파일을 열지
    /// 못하지만 형식으로는 맞고, 우리 리더는 다시 읽어야 한다.
    func testFileWithoutAnyMiniStream() throws {
        let original = try CompoundFileSamples.data(CompoundFileSamples.small)
        let source = try HwpCompoundFile(data: original)
        let changes = Dictionary(uniqueKeysWithValues: source.streamPaths.enumerated().map {
            ($1, CompoundFileSamples.noise(4096 + $0, seed: UInt32($0)))
        })
        let rebuilt = try source.replacing(changes)
        expect(CompoundFileValidator.violations(in: rebuilt, original: original)).to(beEmpty())
        let reopened = try HwpCompoundFile(data: rebuilt)
        expect(reopened.miniStream).to(beEmpty())
        for (path, content) in changes {
            expect(try reopened.streamData(at: path) == content) == true
        }
        // 다시 작아지면 mini stream이 새로 생긴다.
        let shrunk = try reopened.replacing([script: CompoundFileSamples.noise(65)])
        expect(CompoundFileValidator.violations(in: shrunk, original: original)).to(beEmpty())
        expect(try CompoundFileSamples.streamsByOLEKit(shrunk)[self.script])
            == CompoundFileSamples.noise(65)
    }

    /// 한 섹터씩 키우며 FAT 섹터가 1개에서 2개로 느는 지점을 지난다.
    func testAllocationTableGrowsWithTheFile() throws {
        let original = try CompoundFileSamples.data(CompoundFileSamples.small)
        var tableSizes = Set<Int>()
        for sectors in 70 ... 130 {
            let rebuilt = try CompoundFileSamples.rebuild(
                original, changing: [script: CompoundFileSamples.noise(sectors * 512)]
            )
            try tableSizes.insert(tableSectorCounts(of: rebuilt).fat)
        }
        expect(tableSizes) == [1, 2]
    }

    /// 헤더의 109칸이 꽉 차는 지점과, DIFAT 섹터가 하나 더 필요해지는 지점.
    func testDIFATStartsAndGrowsAtItsExactBoundaries() throws {
        let original = try CompoundFileSamples.data(CompoundFileSamples.small)
        for (fatCount, difatCount) in [(109, 0), (236, 1), (363, 2)] {
            // 할당 표가 꽉 차도록 전체 섹터 수를 맞춘 뒤 한 섹터를 더한다.
            let capacity = fatCount * 128
            let probe = try HwpCompoundFile(data: original)
                .replacing([script: Data(count: (capacity - 2000) * 512)])
            let tables = try tableSectorCounts(of: probe)
            let payload = sectorCount(of: probe) - tables.fat - tables.difat
            let missing = capacity - fatCount - difatCount - payload
            let size = (capacity - 2000 + missing) * 512

            let full = try CompoundFileSamples.rebuild(
                original, changing: [script: CompoundFileSamples.noise(size)]
            )
            expect(self.sectorCount(of: full)) == capacity
            let fullCounts = try tableSectorCounts(of: full)
            expect([fullCounts.fat, fullCounts.difat]) == [fatCount, difatCount]

            let overflowing = try CompoundFileSamples.rebuild(
                original, changing: [script: CompoundFileSamples.noise(size + 1)]
            )
            let counts = try tableSectorCounts(of: overflowing)
            expect([counts.fat, counts.difat]) == [fatCount + 1, difatCount + 1]
        }
    }

    /// DIFAT가 필요한 크기의 파일도 문서로 열리고, 다시 줄이면 원래 배치로 돌아온다.
    func testDocumentLargerThanTheHeaderSlotsStillParses() throws {
        let original = try CompoundFileSamples.data(CompoundFileSamples.small)
        let source = try HwpCompoundFile(data: original)
        let large = try source.replacing([script: CompoundFileSamples.noise(8_000_000)])
        expect(try self.tableSectorCounts(of: large).difat) == 1
        let isSame = try HwpFile(fromData: large).sectionArray
            == HwpFile(fromData: original).sectionArray
        expect(isSame) == true

        let shrunk = try HwpCompoundFile(data: large)
            .replacing([script: source.streamData(at: script)])
        expect(try shrunk == source.replacing([:])) == true
    }

    func testOutputLimitIsCheckedBeforeWriting() throws {
        let source = try HwpCompoundFile(
            data: CompoundFileSamples.data(CompoundFileSamples.small)
        )
        let size = try source.replacing([:]).count
        expect(try source.replacing([:], maximumFileSize: size).count) == size
        for (changes, limit) in [([:], size - 1), ([script: Data(count: 100_000)], size)] {
            expect(try source.replacing(changes, maximumFileSize: limit)).to(throwError {
                guard case HwpEditError.outputLimitExceeded = $0 else {
                    return fail("\($0)")
                }
            })
        }
    }

    private func sectorCount(of data: Data) -> Int {
        data.count / 512 - 1
    }

    private func tableSectorCounts(of data: Data) throws -> (fat: Int, difat: Int) {
        let probe = try XCTUnwrap(CompoundFileProbe(data))
        return (probe.fatSectors.count, probe.difatSectors.count)
    }
}
