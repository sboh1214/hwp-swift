@testable import CoreHwp
import Foundation
import Nimble
import XCTest

final class HwpDeflateTests: XCTestCase {
    func testCRC32MatchesPublishedVectors() {
        expect(HwpCRC32.checksum(Data("123456789".utf8))) == 0xCBF4_3926
        expect(HwpCRC32.checksum(Data())) == 0
        // 0이 아닌 startIndex를 가진 슬라이스도 같은 값이어야 한다.
        expect(HwpCRC32.checksum(Data("xx123456789".utf8).dropFirst(2))) == 0xCBF4_3926
    }

    /// 플러시 간격(4,096)과 출력 버퍼(16,384)의 양쪽 경계를 함께 지난다.
    func testCompressedDataInflatesBackAcrossChunkBoundaries() throws {
        for count in [0, 1, 4095, 4096, 4097, 8192, 16384, 40000, 200_000] {
            var state: UInt32 = 0x1234_5678
            let noisy = Data((0 ..< count).map { _ in
                state = state &* 1_664_525 &+ 1_013_904_223
                return UInt8(truncatingIfNeeded: state >> 24)
            })
            let repetitive = Data((0 ..< count).map { UInt8($0 % 7) })
            for input in [noisy, repetitive] {
                let compressed = try HwpDeflate.compress(input)
                expect(compressed.isEmpty) == false
                expect(try HwpInflate.decompress(compressed, limit: count + 1)) == input
            }
        }
    }

    func testCompressingASliceUsesOnlyTheSlice() throws {
        let slice = Data("앞쪽 본문 뒤쪽".utf8).dropFirst(7)
        let compressed = try HwpDeflate.compress(slice)
        expect(try HwpInflate.decompress(compressed, limit: 1024)) == Data(slice)
    }
}
