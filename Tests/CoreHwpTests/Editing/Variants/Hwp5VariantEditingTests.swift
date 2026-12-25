@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 한글 말고 다른 버전·프로그램이 저장한 것 같은 `.hwp`를 고쳐 저장한다.
final class Hwp5VariantEditingTests: XCTestCase {
    private typealias Variant = Hwp5VariantDocument
    private typealias Support = EditableDocumentSupport

    /// 편집 없는 저장이 원본과 같고, 고친 저장이 다시 열리고, 되돌리면 원본이 되는지 본다.
    private func checkEditing(_ data: Data, _ name: String) throws {
        var document = try HwpEditableDocument(data: data)
        expect(document.readOnlyReason).to(beNil(), description: name)
        let hasSameBytes = try Support.parts(of: document.verifiedFileData()) == Support.parts(
            of: data
        )
        expect(hasSameBytes).to(beTrue(), description: "\(name) 편집 없는 저장")

        let caret = HwpEditRange(caret: document.startPosition)
        try document.replace(caret, with: "가나\n다")
        try document.applyCharShape(
            HwpCharShapeChange(isBold: true, baseSize: 2000), in: document.paragraphRange(
                at: HwpEditPath(section: 0, paragraph: 1)
            )
        )
        try document.applyAlignment(.center, in: HwpEditRange(caret: document.startPosition))
        expect(document.file.sectionArray[0].paragraph[0].plainText) == "가나"
        // 저장하는 길에서 다시 열어 모델까지 견준다. 원본이 이미 어긴 규칙 말고 새로 어긴 것도 없어야 한다.
        let saved = try document.verifiedFileData()
        let added = try Self.brokenRules(saved).subtracting(Self.brokenRules(data))
        expect(added).to(beEmpty(), description: name)
        while document.undo() != nil {}
        let isRestored = try Support.parts(of: document.verifiedFileData()) == Support.parts(
            of: data
        )
        expect(isRestored).to(beTrue(), description: "\(name) 실행 취소")
    }

    private static func brokenRules(_ data: Data) throws -> Set<HwpDocumentIntegrity.Rule> {
        let parts = try Support.parts(of: data)
        return try Set(HwpDocumentIntegrity.violations(
            docInfo: Support.unwrapped(parts[["DocInfo"]]),
            sections: [Support.unwrapped(parts[["BodyText", "Section0"]])],
            version: HwpFile(fromData: data, options: .viewer).fileHeader.version
        ).map(\.rule))
    }

    // MARK: 레코드 길이

    /// 적힌 버전과 어긋난 길이로 만든 문서 하나
    private struct Lengths {
        var name: String
        var version: HwpVersion
        /// 앞에서부터 남길 바이트 수. 없는 태그는 그대로 둔다.
        var docInfo: [HwpDocInfoTag: Int] = [:]
        var paraHeader: Int

        func data() throws -> Data {
            try Variant(version: version, docInfo: { tag, payload in
                let length = HwpDocInfoTag(rawValue: tag).flatMap { docInfo[$0] }
                return payload.prefix(length ?? payload.count)
            }, section: { tag, payload in
                tag == HwpSectionTag.paraHeader.rawValue
                    ? (payload + Data([0, 0])).prefix(paraHeader) : payload
            }).data()
        }
    }

    /// 적힌 버전과 레코드 길이가 어긋나도 그 길이를 지키며 고친다.
    func testRecordLengthsThatDoNotMatchTheVersion() throws {
        let numbering = try Variant.docInfoPayload(.numbering)
        let base = Variant.numberingBaseLength(numbering)
        for lengths in [
            Lengths(
                name: "옛 버전에 모든 필드", version: HwpVersion(5, 0, 0, 4),
                docInfo: [.paraShape: 54], paraHeader: 24
            ),
            Lengths(
                name: "5.0.1.5의 58바이트 문단 모양", version: HwpVersion(5, 0, 1, 5),
                paraHeader: 22
            ),
            Lengths(
                name: "5.0.0.5의 26바이트 문단 머리", version: HwpVersion(5, 0, 0, 5),
                docInfo: [.idMappings: 60, .charShape: 68, .paraShape: 42, .numbering: base],
                paraHeader: 26
            ),
            Lengths(
                name: "새 버전에 빠진 필드", version: HwpVersion(5, 0, 5, 0),
                docInfo: [.idMappings: 64, .paraShape: 46, .numbering: base + 28], paraHeader: 22
            ),
        ] {
            let data = try lengths.data()
            expect { try HwpFile(fromData: data) }.toNot(throwError(), description: lengths.name)
            try checkEditing(data, lengths.name)
        }
    }

    /// DocInfo의 레코드 뒤에 옛 데이터 조각이 남은 문서. 보기와 편집은 조각을 건너뛰고, 저장은 남긴다.
    func testLeftoverBytesAfterDocInfoRecords() throws {
        let records = try Hwp5FixtureStreams.load("plain-text-minimal").docInfo
        // 0으로 채운 뒤 어긋난 자리에서 앞서 쓴 레코드 머리가 이어진다.
        let leftover = Data(count: 11) + Data([0x1E, 0x00, 0x40, 0x00]) + Data(count: 7)
        let stream = records + leftover
        let data = try Variant(
            streams: [["DocInfo"]: HwpCompressedStream.encode(stream)]
        ).data()
        expect { try HwpFile(fromData: data) }.to(throwError())
        let original = try HwpFile(
            fromData: CompoundFileSamples.data("plain-text-minimal"), options: .viewer
        )
        expect(try HwpFile(fromData: data, options: .viewer).docInfo) == original.docInfo
        try checkEditing(data, "DocInfo 뒤에 남은 조각")

        var document = try HwpEditableDocument(data: data)
        try document.applyAlignment(.center, in: HwpEditRange(caret: document.startPosition))
        let saved = try Support.parts(of: document.verifiedFileData())
        expect(saved[["DocInfo"]]?.suffix(leftover.count)) == leftover

        // 레코드로 끝까지 나뉘는 스트림과 조각이 아닌 데서 끊긴 스트림은 자르지 않는다.
        let zeros = records + Data(count: 8)
        expect(docInfoRecords(in: zeros)) == zeros
        expect(docInfoRecords(in: records.dropLast())) == records.dropLast()
    }

    /// 표의 레코드가 짧은 문서도 표를 읽고 셀까지 고친다.
    func testTablesWithShortRecords() throws {
        let fixture = "inline-table-actual-height"
        func tables(_ data: Data) throws -> [HwpTable] {
            try HwpFile(fromData: data).sectionArray[0].paragraph
                .flatMap { $0.ctrlHeaderArray ?? [] }.compactMap {
                    if case let .table(table) = $0 { table } else { nil }
                }
        }
        let expected = try tables(CompoundFileSamples.data(fixture))
        expect(expected.count) > 0
        let header = Variant(fixture: fixture, section: { tag, payload in
            tag == HwpSectionTag.ctrlHeader.rawValue && payload.prefix(4) == Data(" lbt".utf8)
                ? payload.prefix(40) + Data([0, 0]) : payload
        })
        let zones = Variant(fixture: fixture, section: { tag, payload in
            guard tag == HwpSectionTag.table.rawValue else { return payload }
            expect(payload.suffix(2)) == Data([0, 0])
            return payload.dropLast(2)
        })
        for (name, variant) in [
            ("쪽 나눔 방지 값이 없는 개체 머리", header), ("영역 정보가 없는 표", zones),
        ] {
            let data = try variant.data()
            let read = try tables(data)
            expect(read.map(\.cellArray)).to(equal(expected.map(\.cellArray)), description: name)
            expect(read.map(\.commonCtrlProperty.width))
                .to(equal(expected.map(\.commonCtrlProperty.width)), description: name)
            expect(read.map(\.tableProperty.borderFillId))
                .to(equal(expected.map(\.tableProperty.borderFillId)), description: name)
            try checkEditing(data, name)

            var document = try HwpEditableDocument(data: data)
            let cell = try XCTUnwrap(Support.paths(in: document).first { !$0.steps.isEmpty })
            try document.replace(HwpEditRange(caret: .init(path: cell, offset: 0)), with: "셀")
            expect(document.paragraph(at: cell)?.plainText).to(beginWith("셀"), description: name)
            _ = try document.verifiedFileData()
        }
    }

    /// 문단에 없는 컨트롤까지 켜 둔 마스크. 고친 문단에서만 바로잡힌다.
    func testControlMaskWithExtraBits() throws {
        let data = try Variant(section: { tag, payload in
            tag == HwpSectionTag.paraHeader.rawValue
                ? payload.settingBytes([payload[4], payload[5] | 0x08], at: 4) : payload
        }).data()
        try checkEditing(data, "컨트롤 마스크")
    }

    // MARK: 캐럿

    /// 처음부터 문서 밖을 가리키던 캐럿은 고쳐도 그대로 둔다.
    func testCaretOutsideTheDocumentIsKept() throws {
        let data = try Variant(docInfo: { tag, payload in
            tag == HwpDocInfoTag.documentProperties.rawValue
                ? payload.settingWord(900, at: 18) : payload
        }).data()
        var document = try HwpEditableDocument(data: data)
        try document.replace(HwpEditRange(caret: document.startPosition), with: "가")
        let saved = try HwpFile(fromData: document.verifiedFileData())
        expect(saved.docInfo.documentProperties.caratLocation.paragraphId) == 900
    }

    // MARK: 본문이 아닌 스트림

    /// 한글은 빈 미리보기를 시작 섹터가 없는 0바이트 스트림으로 쓴다.
    func testEmptyPreviewText() throws {
        var data = try Variant(streams: [["PrvText"]: Data()]).data()
        // 한글은 빈 스트림의 시작 번호를 "사슬 끝"으로 적는다. 디렉터리 항목은 128바이트이고 번호는
        // 그 116번째 바이트부터다.
        let name = Data("PrvText".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        let entry = try XCTUnwrap(data.range(of: name)?.lowerBound)
        expect((entry - data.startIndex) % 128) == 0
        data.replaceSubrange(entry + 116 ..< entry + 120, with: [0xFE, 0xFF, 0xFF, 0xFF])
        expect(try HwpFile(fromData: data).previewText.text) == ""
        try checkEditing(data, "빈 미리보기")
    }

    /// 보여 주기만 하는 글자가 깨졌을 뿐이면 고칠 수 있고, 깨진 바이트도 그대로 저장된다.
    func testBrokenDisplayTextDoesNotStopEditing() throws {
        let preview = Data([0x00, 0xAC, 0x3D, 0xD8])
        let data = try Variant(docInfo: { tag, payload in
            tag == HwpDocInfoTag.style.rawValue
                ? payload.settingBytes([0x00, 0xD8], at: 2) : payload
        }, streams: [["PrvText"]: preview]).data()
        expect { try HwpFile(fromData: data) }.to(throwError())
        try checkEditing(data, "깨진 이름과 미리보기")

        var document = try HwpEditableDocument(data: data)
        try document.replace(HwpEditRange(caret: document.startPosition), with: "가")
        let saved = try CompoundFileSamples.streamsByOLEKit(document.verifiedFileData())
        expect(saved[["PrvText"]]) == preview
    }

    /// 버린 문단이 있으면 미리보기까지 깨진 문서도 읽기 전용이다.
    func testDroppedParagraphStaysReadOnly() throws {
        var paragraph = 0
        let data = try Variant(fixture: "outline-numbering", section: { tag, payload in
            guard tag == HwpSectionTag.paraHeader.rawValue else {
                return payload
            }
            paragraph += 1
            return paragraph == 3 ? payload.prefix(10) : payload
        }, streams: [["PrvText"]: Data([0x3D, 0xD8])]).data()
        let document = try HwpEditableDocument(data: data)
        expect(document.readOnlyReason) == .recoveredFromDamage
    }

    /// 압축했다고 적고 그림 파일을 그대로 넣은 것.
    func testPictureStoredWithoutCompression() throws {
        let stored = try CompoundFileSamples.streamsByOLEKit(CompoundFileSamples.data("CCL"))
        let path = try Support.unwrapped(stored.keys.first { $0.first == "BinData" })
        let picture = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + CompoundFileSamples
            .noise(500)
        let file = try HwpFile(
            fromData: Variant(fixture: "CCL", streams: [path: picture]).data()
        )
        expect(file.binaryDataArray.map(\.data)) == [picture]

        // 그림도 압축도 아닌 것은 여전히 손상이다.
        let garbage = try Variant(
            fixture: "CCL", streams: [path: Data(repeating: 0xFF, count: 500)]
        ).data()
        expect { try HwpFile(fromData: garbage) }.to(throwError())
    }
}

private extension EditableDocumentSupport {
    /// 압축을 푼 스트림. 부분 복구로만 열리는 문서도 다룬다.
    static func parts(of data: Data) throws -> [[String]: Data] {
        try CompoundFileSamples.streamsByOLEKit(data).reduce(into: [:]) { parts, stream in
            let isBody = stream.key.first == "BodyText" || stream.key == ["DocInfo"]
            parts[stream.key] = try isBody
                ? HwpInflate.decompress(stream.value, limit: 1 << 30) : stream.value
        }
    }
}
