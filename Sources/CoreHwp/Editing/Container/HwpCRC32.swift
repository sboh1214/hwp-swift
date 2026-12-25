import Foundation

/// CRC-32 (IEEE 802.3, 반사 다항식 0xEDB88320).
///
/// ZIP 항목 헤더와 HWP 압축 스트림 끝의 8바이트 꼬리가 같은 값을 쓴다.
enum HwpCRC32 {
    private static let table: [UInt32] = (0 ..< 256).map { index in
        (0 ..< 8).reduce(UInt32(index)) { value, _ in
            value & 1 == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1
        }
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        table.withUnsafeBufferPointer { table in
            for region in data.regions {
                region.withUnsafeBytes { bytes in
                    for byte in bytes {
                        crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
                    }
                }
            }
        }
        return ~crc
    }
}
