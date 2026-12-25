import Foundation

/**
 미리보기 텍스트

 PrvText 스트림에는 미리보기 텍스트가 유니코드 문자열로 저장된다.
 */
public struct HwpPreviewText: HwpFromData {
    public let text: String
    public let rawPayload: Data

    public init() {
        text = "\r\n"
        rawPayload = Data([0x0D, 0x00, 0x0A, 0x00])
    }

    public init(rawPayload: Data) throws {
        text = try Self.decodeText(from: rawPayload)
        self.rawPayload = rawPayload
    }

    // MARK: loader contract exemption - PrvText stream is preserved as raw UTF-16 payload

    init(_ reader: inout DataReader) throws {
        let payload = try reader.readToEnd()
        text = reader.options.recoverPartialContent
            ? Self.decodeDamagedText(from: payload) : try Self.decodeText(from: payload)
        rawPayload = reader.options.preservedPayload(payload)
    }

    /// 미리보기 때문에 본문까지 못 열면 안 되므로, 풀리지 않는 글자만 U+FFFD로 바꾼다. 한글이 정해진
    /// 길이에서 자르며 대리 코드 한 쌍을 갈라 놓은 저장본이 실제로 있다.
    private static func decodeDamagedText(from rawPayload: Data) -> String {
        let bytes = Array(rawPayload)
        return String(decoding: stride(from: 0, to: bytes.count - 1, by: 2).map {
            WCHAR(bytes[$0]) | WCHAR(bytes[$0 + 1]) << 8
        }, as: UTF16.self)
    }

    private static func decodeText(from rawPayload: Data) throws -> String {
        guard rawPayload.count.isMultiple(of: MemoryLayout<WCHAR>.size) else {
            throw HwpError.invalidDataForString(data: rawPayload, name: "PreviewText")
        }
        let characters: [WCHAR]
        do {
            characters = try rawPayload.littleEndianWCHARArray
        } catch {
            throw HwpError.invalidDataForString(data: rawPayload, name: "PreviewText")
        }
        do {
            return try characters.string
        } catch {
            throw HwpError.invalidDataForString(data: rawPayload, name: "PreviewText")
        }
    }
}

private extension Data {
    var littleEndianWCHARArray: [WCHAR] {
        get throws {
            try stride(from: 0, to: count, by: MemoryLayout<WCHAR>.size).map { offset in
                try readLittleEndianUInt16(at: offset)
            }
        }
    }
}
