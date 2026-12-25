@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 적힌 버전과 레코드 길이가 어긋난 저장본.
///
/// 공개 문서는 필드마다 "몇 버전부터"라고 적지만, 실제 저장본의 길이는 그대로 따르지 않는다. 한글은
/// 이런 문서를 모두 연다.
final class RecordLengthVariantTests: XCTestCase {
    private typealias Variant = Hwp5VariantDocument

    private let recovering = HwpLoadOptions(recoverPartialContent: true)

    // MARK: DocInfo

    func testIdMappingsCountsFollowTheRecordLength() throws {
        let every = try Variant.docInfoPayload(.idMappings)
        expect(every.count) == 72
        func counts(_ length: Int, _ version: HwpVersion) throws -> [Int32?] {
            // 개수만 보면 되므로 하위 레코드가 없도록 모두 0으로 둔다.
            let mappings = try HwpIdMappings.load(HwpRecord(
                tagId: HwpDocInfoTag.idMappings.rawValue, level: 0, payload: Data(count: length)
            ), version)
            return [mappings.memoShapeCount, mappings.changeTraceCount,
                    mappings.changeTraceUserCount]
        }
        expect(try counts(72, HwpVersion(5, 0, 0, 4))) == [0, 0, 0]
        expect(try counts(64, HwpVersion(5, 0, 1, 7))) == [0, nil, nil]
        expect(try counts(60, HwpVersion(5, 0, 1, 7))) == [nil, nil, nil]
        expect(try counts(64, HwpVersion(5, 0, 5, 0))) == [0, nil, nil]
    }

    func testCharShapeOfAnOldVersionMayHaveEveryField() throws {
        let payload = try Variant.docInfoPayload(.charShape)
        expect(payload.count) == 74
        let expected = try HwpCharShape.load(payload, HwpVersion(5, 1, 1, 0))
        for version in [HwpVersion(5, 0, 0, 4), HwpVersion(5, 0, 2, 2)] {
            expect(try HwpCharShape.load(payload, version)) == expected
        }
        // 버전대로 짧은 레코드도 그대로 읽는다.
        let short = try HwpCharShape.load(payload.prefix(68), HwpVersion(5, 0, 1, 7))
        expect(short.borderFillId).to(beNil())
        expect(short.strikethroughColor).to(beNil())
    }

    func testParaShapeFieldsFollowTheRecordLength() throws {
        let payload = try Variant.docInfoPayload(.paraShape)
        expect(payload.count) == 58
        let expected = try HwpParaShape.load(payload, HwpVersion(5, 1, 1, 0))
        // 옛 버전을 적고 모두 담은 것 (54바이트, 뒤에 4바이트가 더 붙은 58바이트)
        for length in [54, 58] {
            let shape = try HwpParaShape.load(payload.prefix(length), HwpVersion(5, 0, 1, 5))
            expect(shape.property2) == expected.property2
            expect(shape.property3) == expected.property3
            expect(shape.lineSpacing2) == expected.lineSpacing2
        }
        // 새 버전을 적고 뒤의 둘이 없는 것
        let short = try HwpParaShape.load(payload.prefix(46), HwpVersion(5, 0, 2, 5))
        expect(short.property2) == expected.property2
        expect(short.property3).to(beNil())
        expect(short.lineSpacing2).to(beNil())
        let shortest = try HwpParaShape.load(payload.prefix(42), HwpVersion(5, 0, 1, 5))
        expect(shortest.property2).to(beNil())
    }

    func testNumberingPartsFollowTheRecordLength() throws {
        let payload = try Variant.docInfoPayload(.numbering)
        let base = Variant.numberingBaseLength(payload)
        let expected = try HwpNumbering.load(payload, HwpVersion(5, 1, 1, 0))
        expect(expected.extendedFormatArray?.count) == 3
        for version in [HwpVersion(5, 0, 1, 5), HwpVersion(5, 0, 3, 4)] {
            expect(try HwpNumbering.load(payload, version)) == expected
        }
        let withoutExtension = try HwpNumbering.load(
            payload.prefix(base + 28), HwpVersion(5, 1, 0, 0)
        )
        expect(withoutExtension.startingIndexArray) == expected.startingIndexArray
        expect(withoutExtension.extendedFormatArray).to(beNil())
        expect(withoutExtension.extendedStartingIndexArray).to(beNil())
        let shortest = try HwpNumbering.load(payload.prefix(base), HwpVersion(5, 0, 1, 5))
        expect(shortest.formatArray) == expected.formatArray
        expect(shortest.startingIndexArray).to(beNil())
    }

    func testBulletMayEndEarly() throws {
        let payload = try Variant.docInfoPayload(.bullet, in: "noori")
        let expected = try HwpBullet.load(payload)
        let shortest = try HwpBullet.load(payload.prefix(14))
        expect(shortest.char) == expected.char
        expect(shortest.imageId) == 0
        expect(shortest.checkChar) == ""

        // 체크 글머리표 문자 없이 한 바이트만 남은 것은 잘린 것과 가릴 수 없다.
        let shortened = payload.prefix(23)
        expect { try HwpBullet.load(shortened) }.to(throwError())
        let recovered = try HwpBullet.load(shortened, options: recovering)
        expect(recovered.char) == expected.char
        expect(recovered.checkChar) == ""
        expect(recovered.checkCharRawPayload) == Data()
        expect(recovered.undocumentedTrailing.count) == 1
    }

    // MARK: 문단 머리

    func testParaHeaderFieldsFollowTheRecordLength() throws {
        let streams = try Hwp5FixtureStreams.load("plain-text-minimal")
        var payload = Data()
        _ = try Variant.rewrite(streams.sections[0]) {
            if $0 == HwpSectionTag.paraHeader.rawValue {
                payload = $1
            }
            return $1
        }
        expect(payload.count) == 24
        let expected = try HwpParaHeader.load(payload, HwpVersion(5, 1, 1, 0))
        expect(expected.isTraceChange) == 0
        for (length, version) in [
            (22, HwpVersion(5, 0, 2, 2)), (22, HwpVersion(5, 1, 0, 1)),
            (24, HwpVersion(5, 0, 3, 0)), (26, HwpVersion(5, 0, 0, 5)),
        ] {
            let header = try HwpParaHeader.load(
                (payload + Data([1, 2])).prefix(length), version
            )
            expect(header.paraShapeId) == expected.paraShapeId
            expect(header.isTraceChange).to(length == 24 ? equal(0) : beNil())
        }
        // 버전으로도 길이로도 설명되지 않는 것은 여전히 거부한다.
        expect { try HwpParaHeader.load(payload + Data([1, 2]), HwpVersion(5, 1, 1, 0)) }
            .to(throwError())
        expect { try HwpParaHeader.load(payload.prefix(23), HwpVersion(5, 0, 2, 2)) }
            .to(throwError())
    }

    // MARK: 부분 복구 모드에서만 받는 것

    func testUnknownEmphasisIsReadAsNoneWhenRecovering() throws {
        let raw = UInt32(7) << 21 | 0b11
        expect { try HwpCharShapeProperty.load(raw) }.to(throwError())
        expect { try HwpCharShapeProperty.load(raw, recovering: false) }.to(throwError())
        let property = try HwpCharShapeProperty.load(raw, recovering: true)
        expect(property.emphasisType) == HwpEmphasisType.none
        expect(property.isBold) == true
        expect(property.isItalic) == true
        expect(property.rawValue) == raw

        let known = UInt32(2) << 21
        expect(try HwpCharShapeProperty.load(known, recovering: true))
            == (try HwpCharShapeProperty.load(known))
    }

    /// 문서에 담은 그림을 연결(LINK)로 적어 경로가 없는 것.
    func testLinkedPictureWithoutPathsWhenRecovering() throws {
        let payload = Data([0x00, 0x00, 0x01, 0x00, 0x03, 0x00]) + Data("p\0n\0g\0".utf8)
        expect { try HwpBinData.load(payload) }.to(throwError())
        let picture = try HwpBinData.load(payload, options: recovering)
        expect(picture.property.type) == .link
        expect(picture.absolutePath).to(beNil())
        expect(picture.absolutePathRawPayload).to(beNil())
        expect(picture.relativePath).to(beNil())
        expect(picture.relativePathRawPayload).to(beNil())
        expect(picture.rawPayload) == payload
    }

    /// 이름이 짝 잃은 대리 코드에서 잘린 것.
    func testBrokenNamesWhenRecovering() throws {
        let payload = try Variant.docInfoPayload(.faceName)
        let broken = payload.settingBytes([0x00, 0xD8], at: 3)
        expect { try HwpFaceName.load(broken) }.to(throwError())
        let face = try HwpFaceName.load(broken, options: recovering)
        let name = try EditableDocumentSupport.unwrapped(HwpFaceName.load(payload).faceName)
        expect(face.faceName) == "\u{FFFD}" + name.dropFirst()

        let preview = Data([0x00, 0xAC, 0x3D, 0xD8])
        expect { try HwpPreviewText.load(preview) }.to(throwError())
        expect(try HwpPreviewText.load(preview, options: self.recovering).text) == "가\u{FFFD}"
        // 한 바이트가 모자라도 앞 글자는 읽는다.
        expect(try HwpPreviewText.load(preview.prefix(3), options: self.recovering).text) == "가"
        expect(try HwpPreviewText.load(Data([0]), options: self.recovering).text) == ""
    }
}
