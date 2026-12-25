@testable import CoreHwp
import Foundation
import OLEKit

/// 픽스처의 압축을 푼 DocInfo·구역 스트림.
///
/// `HwpFile`을 거치지 않는다 — 편집 계층의 입력은 바이트이고, 1,030쪽 문서를 모델까지 만들면
/// 스위트가 느려진다.
struct Hwp5FixtureStreams {
    let id: String
    let version: HwpVersion
    let docInfo: Data
    let sections: [Data]
    /// 변경 추적 저장본의 표시용 본문
    let viewSections: [Data]

    static let slowFixture = "legacy-common-control-property"

    /// 읽을 수 있는 픽스처 전부. 암호·배포용·DRM 문서는 본문을 풀 수 없어 빠진다.
    static func all(includingSlow: Bool = true) throws -> [Hwp5FixtureStreams] {
        try FixtureLoader.loadAll().compactMap { fixture in
            let id = fixture.fixtureURL.lastPathComponent
            guard fixture.manifest.expectedError == nil, includingSlow || id != slowFixture else {
                return nil
            }
            return try load(id)
        }
    }

    static func load(_ id: String) throws -> Hwp5FixtureStreams {
        let url = FixtureLoader.root.appendingPathComponent(id)
            .appendingPathComponent("document.hwp")
        let ole = try OLEFile(url.path)
        let reader = try StreamReader(ole, StreamReader.rootStreams(from: ole.root.children))
        let header = try HwpFileHeader.load(reader.getDataFromStream(.fileHeader, false))
        let isCompressed = header.fileProperty.isCompressed
        return try Hwp5FixtureStreams(
            id: id,
            version: header.version,
            docInfo: reader.getDataFromStream(.docInfo, isCompressed),
            sections: reader.getDataFromStorage(.bodyText, isCompressed),
            viewSections: reader.getOptionalNamedDataFromStorage(.viewText, isCompressed)
                .sorted { $0.name < $1.name }.map(\.data)
        )
    }
}

/// 레코드 하나. 스트림을 이 배열로 풀어 고친 뒤 다시 이어 손상된 입력을 만든다.
struct Hwp5TestRecord: Equatable {
    var tag: HwpSectionTag
    var level: Int
    var payload: Data

    static func records(of stream: Data) throws -> [Hwp5TestRecord] {
        try HwpRecordScanner.scan(stream, isFragment: true).map { frame in
            guard let tag = HwpSectionTag(rawValue: frame.tag) else {
                throw HwpError.unidentifiedTag(tagId: frame.tag)
            }
            let start = stream.startIndex
            return Hwp5TestRecord(
                tag: tag, level: frame.level,
                payload: Data(stream[(start + frame.payloadRange.lowerBound)
                        ..< (start + frame.payloadRange.upperBound)])
            )
        }
    }

    static func stream(_ records: [Hwp5TestRecord]) -> Data {
        records.reduce(into: Data()) { stream, record in
            stream.append(SectionRecordBuilder.record(
                tagId: record.tag.rawValue, level: UInt32(record.level), payload: record.payload
            ))
        }
    }

    mutating func set(_ value: some FixedWidthInteger, at offset: Int) {
        let bytes = SectionRecordBuilder.littleEndian(value)
        payload.replaceSubrange(offset ..< offset + bytes.count, with: bytes)
    }

    func uint16(at offset: Int) -> UInt16 {
        UInt16(payload[offset]) | UInt16(payload[offset + 1]) << 8
    }

    func uint32(at offset: Int) -> UInt32 {
        UInt32(uint16(at: offset)) | UInt32(uint16(at: offset + 2)) << 16
    }
}

extension HwpParagraph {
    /// 제어 문자와 문단 끝을 뺀 본문 글자
    var plainText: String {
        let units = (paraText?.charArray ?? [])
            .filter { $0.type == .char && $0.value >= 32 }
            .map(\.value)
        return String(decoding: units, as: UTF16.self)
    }
}

extension HwpParagraphContent {
    var plainText: String {
        atoms.filter { $0.kind == .text }
            .compactMap { Unicode.Scalar($0.value) }
            .reduce(into: "") { $0.unicodeScalars.append($1) }
    }

    /// 글자 원자가 처음 나오는 WCHAR 위치
    var firstTextOffset: Int {
        atoms.prefix { $0.kind != .text }.reduce(0) { $0 + $1.width }
    }
}
