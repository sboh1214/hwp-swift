@testable import CoreHwp
import Foundation

/// 픽스처의 버전과 레코드를 바꿔 만든, 다른 프로그램이 저장한 것 같은 `.hwp`.
///
/// 공개된 예시 문서 수천 개에서 만난 꼴을 재현한다. 그 문서들은 저장소에 넣지 않는다.
struct Hwp5VariantDocument {
    typealias Transform = (_ tag: UInt32, _ payload: Data) -> Data

    var fixture = "plain-text-minimal"
    var version: HwpVersion?
    var docInfo: Transform = { $1 }
    var section: Transform = { $1 }
    /// 스트림째 바꿀 것. 압축은 하지 않는다.
    var streams: [[String]: Data] = [:]

    func data() throws -> Data {
        let original = try CompoundFileSamples.data(fixture)
        let stored = try CompoundFileSamples.streamsByOLEKit(original)
        var changes = streams
        for (path, transform) in [
            (["DocInfo"], docInfo), (["BodyText", "Section0"], section),
        ] where changes[path] == nil {
            let plain = try HwpInflate.decompress(
                EditableDocumentSupport.unwrapped(stored[path]), limit: 1 << 30
            )
            changes[path] = try HwpCompressedStream.encode(Self.rewrite(plain, transform))
        }
        if let version {
            changes[["FileHeader"]] = try EditableDocumentSupport.unwrapped(stored[["FileHeader"]])
                .settingBytes([version.revision, version.build, version.minor, version.major].map {
                    UInt8($0)
                }, at: 32)
        }
        return try HwpCompoundFile(data: original).replacing(changes)
    }

    static func rewrite(_ stream: Data, _ transform: Transform) throws -> Data {
        try HwpRecordScanner.scan(stream).reduce(into: Data()) { output, frame in
            let payload = Data(stream.dropFirst(frame.payloadRange.lowerBound)
                .prefix(frame.payloadRange.count))
            try output.append(HwpRecordScanner.encode(
                tag: frame.tag, level: frame.level, payload: transform(frame.tag, payload)
            ))
        }
    }

    /// 픽스처 DocInfo에서 그 태그의 첫 레코드
    static func docInfoPayload(
        _ tag: HwpDocInfoTag, in fixture: String = "plain-text-minimal"
    ) throws -> Data {
        var found: Data?
        _ = try rewrite(Hwp5FixtureStreams.load(fixture).docInfo) {
            if $0 == tag.rawValue, found == nil {
                found = $1
            }
            return $1
        }
        return try EditableDocumentSupport.unwrapped(found)
    }

    /// NUMBERING payload에서 일곱 수준의 형식과 시작 번호(2바이트)까지의 길이
    static func numberingBaseLength(_ payload: Data) -> Int {
        (0 ..< 7).reduce(0) { offset, _ in
            let units = Int(payload[offset + 12]) | Int(payload[offset + 13]) << 8
            return offset + 14 + units * 2
        } + 2
    }
}
