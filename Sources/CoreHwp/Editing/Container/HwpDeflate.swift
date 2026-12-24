import Foundation
#if canImport(zlib)
    import zlib
#else
    import CHwpZlib
#endif

/// raw DEFLATE(zlib 헤더 없음) 압축. `HwpInflate`의 짝이다.
///
/// 전 플랫폼이 zlib을 쓴다 — Apple `Compression`의 인코더는 압축 수준과 플러시 지점을
/// 고를 수 없다. 한글 5.0.3 이후 저장본은 입력 4,096바이트마다 `Z_FULL_FLUSH`를 넣은
/// 레벨 9 스트림이라 같은 설정을 쓴다. 플러시는 형식의 요구가 아니라 저장 관행이지만,
/// 맞춰 두면 손댄 스트림도 한글이 쓴 것과 같은 모양이 된다. 디코더는 어느 쪽이든 읽는다.
enum HwpDeflate {
    enum Failure: Error, Equatable {
        case encoderFailed(status: Int32)
    }

    /// 한글이 플러시를 넣는 입력 간격.
    private static let flushInterval = 4096

    static func compress(_ data: Data) throws -> Data {
        var stream = z_stream()
        let status = deflateInit2_(
            &stream, Z_BEST_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            throw Failure.encoderFailed(status: status)
        }
        defer { deflateEnd(&stream) }

        var input = [UInt8](data)
        var output = Data(capacity: data.count / 2 + 64)
        var buffer = [UInt8](repeating: 0, count: 16384)
        var offset = 0
        repeat {
            let count = min(flushInterval, input.count - offset)
            let isLast = offset + count == input.count
            try input.withUnsafeMutableBufferPointer { source in
                stream.next_in = source.baseAddress.map { $0 + offset }
                stream.avail_in = UInt32(count)
                try drain(
                    &stream, flush: isLast ? Z_FINISH : Z_FULL_FLUSH,
                    buffer: &buffer, into: &output
                )
            }
            offset += count
        } while offset < input.count
        return output
    }

    /// 한 번의 flush 요청을 출력이 다 나올 때까지 되풀이한다.
    private static func drain(
        _ stream: inout z_stream, flush: Int32, buffer: inout [UInt8], into output: inout Data
    ) throws {
        while true {
            let capacity = buffer.count
            var status = Z_OK
            var produced = 0
            buffer.withUnsafeMutableBufferPointer { target in
                stream.next_out = target.baseAddress
                stream.avail_out = UInt32(capacity)
                status = deflate(&stream, flush)
                produced = capacity - Int(stream.avail_out)
            }
            output.append(contentsOf: buffer[..<produced])
            if status == Z_STREAM_END {
                return
            }
            guard status == Z_OK || status == Z_BUF_ERROR else {
                throw Failure.encoderFailed(status: status)
            }
            if flush != Z_FINISH, stream.avail_out > 0 {
                return
            }
            guard produced > 0 else {
                throw Failure.encoderFailed(status: status)
            }
        }
    }
}
