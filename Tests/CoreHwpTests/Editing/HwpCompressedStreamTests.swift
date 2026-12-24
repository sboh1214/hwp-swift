@testable import CoreHwp
import Foundation
import Nimble
import XCTest

final class HwpCompressedStreamTests: XCTestCase {
    private struct Sample {
        let id: String
        let path: [String]
        let stored: Data
        let plain: Data
    }

    /// 압축되어 저장된 것으로 확인한 스트림 전부.
    ///
    /// 압축을 풀어 보고 고르면 꼬리가 깨진 스트림도 조용히 빠지므로, 압축하지 않는 것을
    /// 이름으로 뺀다: 암호 문서(AES), 배포용 문서의 `Scripts`·`ViewText`(암호화),
    /// `BinData` 픽스처의 그림(원본 저장)과 언제나 평문인 스트림.
    private func compressedStreams() throws -> [Sample] {
        let compressed = Set([
            "DocInfo", "BodyText", "ViewText", "BinData", "Scripts", "DocHistory",
        ])
        return try FixtureLoader.loadAll().flatMap { fixture -> [Sample] in
            let id = fixture.manifest.id
            let folder = fixture.fixtureURL.lastPathComponent.precomposedStringWithCanonicalMapping
            if folder.hasPrefix("문서암호설정") {
                return []
            }
            let file = try HwpCompoundFile(data: Data(contentsOf: fixture.documentURL))
            return try file.streamPaths.compactMap { path in
                guard let first = path.first, compressed.contains(first),
                      !(folder == "배포용문서" && ["Scripts", "ViewText"].contains(first)),
                      !(folder == "BinData" && first == "BinData")
                else { return nil }
                let stored = try file.streamData(at: path)
                return try Sample(
                    id: id, path: path, stored: stored,
                    plain: HwpInflate.decompress(stored, limit: 1 << 28)
                )
            }
        }
    }

    func testEveryCompressedFixtureStreamHasAValidTailAndReencodes() throws {
        let samples = try compressedStreams()
        let counts = Dictionary(grouping: samples) { $0.path[0] }.mapValues(\.count)
        expect(counts["DocInfo"]) >= 62
        expect(counts["BodyText"]) >= 114
        expect(counts["ViewText"]) >= 2
        expect(counts["Scripts"]) >= 122
        expect(counts["BinData"]) >= 11
        expect(counts["DocHistory"]) >= 2

        for sample in samples {
            let label = "\(sample.id) \(sample.path.joined(separator: "/"))"
            expect(HwpCompressedStream.hasValidTail(sample.stored, plain: sample.plain))
                .to(beTrue(), description: label)
            let encoded = try HwpCompressedStream.encode(sample.plain)
            expect(HwpCompressedStream.hasValidTail(encoded, plain: sample.plain))
                .to(beTrue(), description: label)
            let decoded = try HwpInflate.decompress(encoded, limit: sample.plain.count + 1)
            expect(decoded == sample.plain).to(beTrue(), description: label)
        }
    }

    #if canImport(Darwin)
        /// 한글 5.0.3 이후가 쓴 스트림은 다시 압축해도 바이트까지 같다.
        ///
        /// 배포판의 zlib은 구현이 다를 수 있어 Apple 플랫폼에서만 본다.
        func testReencodingReproducesHancomBytes() throws {
            for fixture in ["blank-win2020", "blank-mac2014vp", "multi-section", "noori"] {
                let file = try HwpCompoundFile(data: CompoundFileSamples.data(fixture))
                for path in [["DocInfo"], ["BodyText", "Section0"]] {
                    let stored = try file.streamData(at: path)
                    let plain = try HwpInflate.decompress(stored, limit: 1 << 26)
                    let isSame = try HwpCompressedStream.encode(plain) == stored
                    expect(isSame).to(beTrue(), description: "\(fixture) \(path)")
                }
            }
        }
    #endif

    func testTailIsTheChecksumAndLengthInLittleEndian() throws {
        let plain = Data("123456789".utf8)
        let encoded = try HwpCompressedStream.encode(plain)
        expect(Array(encoded.suffix(8))) == [0x26, 0x39, 0xF4, 0xCB, 9, 0, 0, 0]
        let empty = try HwpCompressedStream.encode(Data())
        expect(Array(empty.suffix(8))) == [UInt8](repeating: 0, count: 8)
        expect(HwpCompressedStream.hasValidTail(empty, plain: Data())) == true
    }

    func testBrokenTailsAreDetected() throws {
        let plain = CompoundFileSamples.noise(5000)
        let encoded = try HwpCompressedStream.encode(plain)
        for index in encoded.indices.suffix(8) {
            var broken = encoded
            broken[index] ^= 1
            expect(HwpCompressedStream.hasValidTail(broken, plain: plain)) == false
        }
        expect(HwpCompressedStream.hasValidTail(encoded.dropLast(8), plain: plain)) == false
        expect(HwpCompressedStream.hasValidTail(encoded + [0], plain: plain)) == false
        expect(HwpCompressedStream.hasValidTail(encoded, plain: plain.dropLast())) == false
        // 압축 본문 없이 꼬리만 있는 스트림
        expect(HwpCompressedStream.hasValidTail(Data(count: 8), plain: Data())) == false
        expect(HwpCompressedStream.hasValidTail(Data(), plain: Data())) == false
        // 슬라이스로 들어와도 같은 판정이어야 한다.
        let slice = (Data([1, 2]) + encoded).dropFirst(2)
        expect(HwpCompressedStream.hasValidTail(slice, plain: plain)) == true
    }
}
