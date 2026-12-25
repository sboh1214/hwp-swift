@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 실제 저장본을 다시 써도 잃는 것이 없는지 본다.
final class HwpCompoundFileRebuildTests: XCTestCase {
    /// 암호·배포용·DRM 문서까지 컨테이너는 같으므로 전 픽스처를 훑는다.
    func testRebuildingWithoutEditsKeepsEveryStreamOfEveryFixture() throws {
        let fixtures = try FixtureLoader.loadAll()
        expect(fixtures.count) >= 64
        var streamCount = 0
        for fixture in fixtures {
            let original = try Data(contentsOf: fixture.documentURL)
            let source = try HwpCompoundFile(data: original)
            let streams = try CompoundFileSamples.streamsByOLEKit(original)
            expect(Set(source.streamPaths)) == Set(streams.keys)
            streamCount += streams.count

            let rebuilt = try CompoundFileSamples.rebuild(original)
            // 원본의 빈 섹터가 사라질 수는 있어도 늘어날 이유는 없다.
            expect(rebuilt.count)
                .to(beLessThanOrEqualTo(original.count), description: fixture.manifest.id)
            let again = try HwpCompoundFile(data: rebuilt).replacing([:])
            expect(again == rebuilt).to(beTrue(), description: "\(fixture.manifest.id) 재저장")
        }
        expect(streamCount) >= 643
    }

    func testRebuiltFixturesParseToTheSameDocument() throws {
        for fixture in try FixtureLoader.loadAll() {
            let original = try Data(contentsOf: fixture.documentURL)
            let rebuilt = try HwpCompoundFile(data: original).replacing([:])
            let expected: HwpFile
            do {
                expected = try HwpFile(fromData: original)
            } catch {
                expect(try HwpFile(fromData: rebuilt)).to(throwError {
                    expect(String(describing: $0)) == String(describing: error)
                })
                continue
            }
            let isSame = try HwpFile(fromData: rebuilt) == expected
            expect(isSame).to(beTrue(), description: fixture.manifest.id)
        }
    }

    func testPathsFollowDirectoryOrder() throws {
        let file = try HwpCompoundFile(data: CompoundFileSamples.data("blank-win2020"))
        expect(file.streamPaths).to(contain([
            ["FileHeader"], ["DocInfo"], ["BodyText", "Section0"], ["\u{5}HwpSummaryInformation"],
        ]))
        expect(file.storagePaths).to(contain([["BodyText"], ["Scripts"], ["DocOptions"]]))
        expect(file.contains(storage: "BodyText")) == true
        expect(file.contains(storage: "ViewText")) == false
        // 스트림 이름과 저장소 안쪽 이름은 최상위 저장소가 아니다.
        expect(file.contains(storage: "DocInfo")) == false
        expect(file.contains(storage: "Section0")) == false

        let tracked = try HwpCompoundFile(data: CompoundFileSamples.data("track-changes-native"))
        expect(tracked.contains(storage: "ViewText")) == true
    }

    /// 저장소 안의 저장소. HWP에는 없지만, 있으면 최상위로 착각하지 않아야 한다.
    func testNestedStoragesAreNotTopLevel() throws {
        let original = try CompoundFileSamples.data(CompoundFileSamples.small)
        let probe = try XCTUnwrap(CompoundFileProbe(original))
        let outer = try XCTUnwrap(probe.entry(named: "BodyText"))
        let inner = try XCTUnwrap(probe.entry(named: "Scripts"))
        var nested = original.settingWord(UInt32(outer), at: probe.entryOffset(0) + 76)
            .settingWord(UInt32(inner), at: probe.entryOffset(outer) + 76)
        for entry in [outer, inner] {
            for link in [68, 72] {
                nested = nested.settingWord(0xFFFF_FFFF, at: probe.entryOffset(entry) + link)
            }
        }
        let file = try HwpCompoundFile(data: nested)
        expect(file.storagePaths).to(contain([["BodyText"], ["BodyText", "Scripts"]]))
        expect(file.contains(storage: "BodyText")) == true
        expect(file.contains(storage: "Scripts")) == false

        let path = ["BodyText", "Scripts", "DefaultJScript"]
        try CompoundFileSamples.rebuild(nested, changing: [path: Data([1, 2, 3])])
    }

    /// 마지막 mini 섹터가 꽉 차지 않은 루트 크기는 64의 배수로 올려 읽고 쓴다.
    func testRootSizeThatIsNotAMultipleOfTheMiniSector() throws {
        let original = try CompoundFileSamples.data(CompoundFileSamples.small)
        let probe = try XCTUnwrap(CompoundFileProbe(original))
        let lastSector = probe.size(0) / 64 - 1
        let isPartlyUsed = (1 ..< probe.entryCount).contains { entry in
            guard probe.kind(entry) == 2, (1 ..< 4096).contains(probe.size(entry)),
                  let chain = CompoundFileProbe.chain(from: probe.start(entry), in: probe.miniFAT)
            else { return false }
            return chain.last == lastSector && probe.size(entry) % 64 != 0
        }
        expect(isPartlyUsed).to(beTrue(), description: "픽스처가 이 경우를 만들지 못함")
        let shortened = original.settingWord(
            UInt32(probe.size(0) - 1), at: probe.entryOffset(0) + 120
        )
        let rebuilt = try CompoundFileSamples.rebuild(shortened)
        expect(try rebuilt == HwpCompoundFile(data: original).replacing([:])) == true
    }

    /// 빈 스트림의 시작 번호는 뜻이 없으므로 원본에 적힌 값을 바꾸지 않는다.
    func testStreamsThatWereAlreadyEmptyKeepTheirStart() throws {
        let emptied = try HwpCompoundFile(
            data: CompoundFileSamples.data(CompoundFileSamples.small)
        ).replacing([["PrvText"]: Data()])
        let probe = try XCTUnwrap(CompoundFileProbe(emptied))
        let entry = try XCTUnwrap(probe.entry(named: "PrvText"))
        expect(probe.start(entry)) == 0
        for start: UInt32 in [0xFFFF_FFFE, 0xFFFF_FFFF, 7] {
            let original = emptied.settingWord(start, at: probe.entryOffset(entry) + 116)
            let rebuilt = try HwpCompoundFile(data: original).replacing([:])
            expect(CompoundFileValidator.violations(in: rebuilt, original: original))
                .to(beEmpty())
            expect(CompoundFileProbe(rebuilt)?.start(entry)) == start
        }
    }

    func testReplacingOneStreamLeavesTheOthersAlone() throws {
        let original = try CompoundFileSamples.data("noori")
        try CompoundFileSamples.rebuild(original, changing: [
            ["BodyText", "Section0"]: CompoundFileSamples.noise(30001),
            ["DocInfo"]: CompoundFileSamples.noise(77, seed: 2),
        ])
    }

    func testUnknownPathsAreRejected() throws {
        let file = try HwpCompoundFile(data: CompoundFileSamples.data(CompoundFileSamples.small))
        for path in [["Section0"], ["BodyText"], ["BodyText", "Section1"], []] {
            expect(try file.streamData(at: path)).to(throwError(errorType: HwpError.self))
            expect(try file.replacing([path: Data([1])]))
                .to(throwError(errorType: HwpEditError.self))
        }
    }

    func testInputSlicesWithANonZeroStartIndexAreAccepted() throws {
        let original = try CompoundFileSamples.data(CompoundFileSamples.small)
        let slice = (Data([1, 2, 3]) + original).dropFirst(3)
        let expected = try HwpCompoundFile(data: original).replacing([:])
        expect(try HwpCompoundFile(data: slice).replacing([:]) == expected) == true

        let content = Data([9, 9, 9, 1, 2, 3]).dropFirst(3)
        let edited = try HwpCompoundFile(data: original).replacing([["DocInfo"]: content])
        expect(try HwpCompoundFile(data: edited).streamData(at: ["DocInfo"])) == Data([1, 2, 3])
    }
}
