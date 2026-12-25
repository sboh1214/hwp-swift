@testable import CoreHwp
import Foundation
import Nimble
import OLEKit
import XCTest

/// DocInfo와 압축 꼬리를 보는 검사기를 일부러 망가뜨린 입력으로 확인한다. 손상 하나에 규칙 하나만
/// 걸려야 검사기가 원인을 제대로 짚는 것이다.
final class Hwp5DocInfoIntegrityTests: XCTestCase {
    private func rules(_ damage: (inout [HwpRecordFrameBytes]) throws -> Void) throws
        -> Set<HwpDocumentIntegrity.Rule>
    {
        let streams = try Hwp5FixtureStreams.load("noori")
        var records = try HwpRecordScanner.scan(streams.docInfo).map {
            HwpRecordFrameBytes(
                tag: $0.tag, level: $0.level,
                payload: Hwp5Bytes.slice(streams.docInfo, $0.payloadRange)
            )
        }
        try damage(&records)
        let data = try records.reduce(into: Data()) {
            try HwpRecordScanner.append(
                tag: $1.tag, level: $1.level, payload: $1.payload, to: &$0
            )
        }
        return Set(HwpDocumentIntegrity.violations(
            docInfo: data, sections: streams.sections, version: streams.version
        ).map(\.rule))
    }

    private struct HwpRecordFrameBytes {
        var tag: UInt32
        var level: Int
        var payload: Data
    }

    func testDamagedDocInfoIsReported() throws {
        func last(_ tag: UInt32, _ records: [HwpRecordFrameBytes]) throws -> Int {
            try XCTUnwrap(records.lastIndex { $0.tag == tag })
        }
        expect(try self.rules { _ in }).to(beEmpty())
        // 레코드만 더하고 개수는 그대로
        expect(try self.rules { records in
            let index = try last(21, records)
            records.insert(records[index], at: index)
        }) == [.idMappingCount]
        // 개수만 올렸다
        for offset in [36, 52] {
            expect(try self.rules { records in
                let index = try last(17, records)
                records[index].payload[offset] += 1
            }) == [.idMappingCount]
        }
        // CHAR_SHAPE가 TAB_DEF·STYLE 뒤에 있다
        for tag in [UInt32(22), 26] {
            expect(try self.rules { records in
                let shape = try records.remove(at: last(21, records))
                try records.insert(shape, at: last(tag, records) + 1)
            }) == [.idMappingOrder]
        }
        // ID_MAPPINGS 밖에 있다
        expect(try self.rules { records in
            let index = try last(21, records)
            var shape = records.remove(at: index)
            shape.level = 0
            records.append(shape)
        }).to(contain(.idMappingOrder, .idMappingCount))
        for (tag, cut) in [(UInt32(21), 4), (25, 4), (17, 4)] {
            expect(try self.rules { records in
                try records[last(tag, records)].payload.removeLast(cut)
            }).to(contain(.docInfoLength))
        }
        // STYLE이 없는 모양을 가리킨다 (끝에서 6바이트가 문단 모양 번호)
        expect(try self.rules { records in
            let index = try last(26, records)
            let offset = records[index].payload.count - 6
            records[index].payload[offset + 1] = 0x7F
        }) == [.shapeReference]
        expect(try self.rules { $0[0].payload[0] += 1 }) == [.sectionCount]
        // 캐럿이 없는 문단·없는 글자를 가리킨다
        for offset in [18, 22] {
            expect(try self.rules { records in
                try Hwp5Bytes.patch(UInt32(0), at: 14, in: &records[0].payload)
                try Hwp5Bytes.patch(UInt32(60000), at: offset, in: &records[0].payload)
            }) == [.savedCaret]
        }
        expect(HwpDocumentIntegrity.violations(
            docInfo: Data([1, 2]), version: HwpVersion(5, 1, 1, 0), sectionCount: 1
        ).map(\.rule)) == [.recordTree]
    }

    /// ID_MAPPINGS에 적힌 개수 열여덟 개를 하나씩 어긋나게 한다.
    func testEveryDeclaredCountIsChecked() throws {
        for index in 0 ..< 18 {
            expect(try self.rules { records in
                let mappings = try XCTUnwrap(records.firstIndex { $0.tag == 17 })
                records[mappings].payload[index * 4] += 1
            }).to(equal([.idMappingCount]), description: "count \(index)")
        }
    }

    func testMisshapenAndNestedDefinitionsAreReported() throws {
        func last(_ tag: UInt32, _ records: [HwpRecordFrameBytes]) throws -> Int {
            try XCTUnwrap(records.lastIndex { $0.tag == tag })
        }
        // PARA_SHAPE 하나만 다른 저장본의 길이다 / 전부 버전에 없는 길이다
        expect(try self.rules { records in
            try records[last(25, records)].payload.append(Data(count: 4))
        }) == [.docInfoLength]
        expect(try self.rules { records in
            for index in records.indices where records[index].tag == 25 {
                records[index].payload.append(Data(count: 8))
            }
        }) == [.docInfoLength]
        expect(try self.rules { $0[0].payload.removeLast(4) }) == [.docInfoLength]
        // STYLE이 없는 글자 모양을 가리킨다 (끝에서 4바이트가 글자 모양 번호)
        expect(try self.rules { records in
            let index = try last(26, records)
            records[index].payload[records[index].payload.count - 3] = 0x7F
        }) == [.shapeReference]
        // 정의가 다른 정의의 자식이거나, ID_MAPPINGS가 아닌 레코드의 자손이다. 로더는 둘 다
        // 낯선 레코드로 넘겨 개수만으로는 드러나지 않는다.
        for parent in [UInt32(21), 32] {
            expect(try self.rules { records in
                var nested = try records[last(21, records)]
                nested.level = 2
                try records.insert(nested, at: last(parent, records) + 1)
            }) == [.idMappingOrder]
        }
        expect(try self.rules { records in
            records.append(HwpRecordFrameBytes(tag: 17, level: 0, payload: Data(count: 72)))
        }) == [.recordTree]
    }

    /// 캐럿이 설 수 있는 마지막 자리는 문단 끝 문자 앞이다.
    func testTheCaretMayStandBeforeTheParagraphEnd() throws {
        let section = try Hwp5FixtureStreams.load("noori").sections[0]
        let length = try section.readLittleEndianUInt32(at: 4) & 0x7FFF_FFFF
        for (position, isValid) in [(length - 1, true), (length, false)] {
            expect(try self.rules { records in
                for (offset, value) in [(14, 0), (18, 0), (22, position)] {
                    try Hwp5Bytes.patch(value, at: offset, in: &records[0].payload)
                }
            }) == (isValid ? [] : [.savedCaret])
        }
    }

    /// 더한 모양을 가리키는 본문은 개수를 올린 DocInfo와 함께일 때만 옳다.
    func testAppendedShapeIdsAreDanglingUntilAppended() throws {
        let streams = try Hwp5FixtureStreams.load("plain-text-minimal")
        let editor = try Hwp5DocInfoEditor(streams.docInfo, version: streams.version)
        let codec = Hwp5ParagraphCodec(version: streams.version)
        var shapes = HwpAppendedShapes()
        let bold = try editor.charShape(
            applying: HwpCharShapeChange(isBold: true), to: 0, model: HwpCharShape(),
            shapes: &shapes
        )
        var section = try HwpRecordScanner.section(of: streams.sections[0])
        var content = try codec.content(of: section.paragraphs[0])
        try content.setCharShapes(in: 16 ..< 18, includesEnd: false) { _ in bold.id }
        section.paragraphs[0] = try codec.source(of: content)

        func rules(_ docInfo: Data) -> [HwpDocumentIntegrity.Rule] {
            HwpDocumentIntegrity.violations(
                docInfo: docInfo, sections: [section.data], version: streams.version
            ).map(\.rule)
        }
        expect(rules(streams.docInfo)) == [.shapeReference]
        expect(try rules(editor.data(appending: shapes))).to(beEmpty())
    }

    /// 한글이 쓴 압축 스트림은 모두 이 꼬리로 끝난다.
    func testFixtureStreamTrailersAreValid() throws {
        for id in ["noori", "2007", "track-changes"] {
            let streams = try Hwp5FixtureStreams.load(id)
            let ole = try OLEFile(
                FixtureLoader.root.appendingPathComponent(id)
                    .appendingPathComponent("document.hwp").path
            )
            let reader = try StreamReader(ole, StreamReader.rootStreams(from: ole.root.children))
            let stored = try [reader.getDataFromStream(.docInfo, false)]
                + reader.getDataFromStorage(.bodyText, false)
            for (compressed, plain) in zip(stored, [streams.docInfo] + streams.sections) {
                expect(HwpDocumentIntegrity.trailerViolations(
                    compressed: compressed, uncompressed: plain, name: id
                )).to(beEmpty())
            }
        }
    }

    func testCompressedStreamTrailerIsChecked() throws {
        let body = Data("구역 바이트".utf8)
        var stream = try HwpDeflate.compress(body)
        stream.append(SectionRecordBuilder.littleEndian(HwpCRC32.checksum(body)))
        stream.append(SectionRecordBuilder.littleEndian(UInt32(body.count)))
        func rules(_ compressed: Data) -> [HwpDocumentIntegrity.Rule] {
            HwpDocumentIntegrity.trailerViolations(
                compressed: compressed, uncompressed: body, name: "Section0"
            ).map(\.rule)
        }
        expect(rules(stream)).to(beEmpty())
        expect(rules(stream.dropLast(8))) == [.streamTrailer]
        expect(rules(Data(stream.dropLast()) + [0xFF])) == [.streamTrailer]
        expect(rules(Data())) == [.streamTrailer]
    }
}
