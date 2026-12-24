import Foundation

/// HWP 압축 스트림: raw DEFLATE 뒤에 8바이트 꼬리(푼 내용의 CRC-32와 길이, 각각 LE)가 붙는다.
///
/// 이 라이브러리의 파서는 마지막 블록 뒤를 읽지 않아 꼬리가 틀려도 문서가 열린다. 그래서 꼬리
/// 검사를 파서에 기대지 않고 여기 따로 둔다.
enum HwpCompressedStream {
    private static let tailSize = 8

    static func encode(_ plain: Data) throws -> Data {
        guard let tail = Self.tail(for: plain) else {
            throw HwpEditError.outputLimitExceeded("압축 스트림 원본 4 GiB")
        }
        return try HwpDeflate.compress(plain) + tail
    }

    /// `stored`의 끝 8바이트가 `plain`의 꼬리와 같은지.
    static func hasValidTail(_ stored: Data, plain: Data) -> Bool {
        // 빈 내용도 DEFLATE 블록 하나는 있어야 하므로 꼬리만 있는 스트림은 틀린 것이다.
        stored.count > tailSize && stored.suffix(tailSize) == tail(for: plain)
    }

    private static func tail(for plain: Data) -> Data? {
        guard let count = UInt32(exactly: plain.count) else {
            return nil
        }
        let words = [HwpCRC32.checksum(plain).littleEndian, count.littleEndian]
        return words.withUnsafeBytes { Data($0) }
    }
}
