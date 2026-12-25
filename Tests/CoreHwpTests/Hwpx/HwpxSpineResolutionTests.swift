@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// spine 해석 — 본문 구역만 구역으로 읽는다. 한글이 저장한 문서 일부는 spine에
/// 문서 스크립트(`Scripts/*.js`)를 구역과 나란히 싣는다.
///
/// 헤더 제외와 관례 폴백은 `HwpxHeaderResolutionTests`, 종단 경로의 나머지는
/// `HwpxFileTests`가 맡는다.
final class HwpxSpineResolutionTests: XCTestCase {
    /// 한글이 쓰는 그대로 — 세미콜론 앞 공백과 `charset` 매개변수까지 옮겼다.
    private static let scriptMediaType = "application/x-javascript ;charset=utf-16"

    private let sectionItem = "<opf:item id=\"section0\" href=\"Contents/section0.xml\" "
        + "media-type=\"application/xml\"/>"

    /// 공용 manifest에 한글이 싣는 스크립트 두 항목을 더한다.
    private var manifestWithScripts: String {
        HwpxArchiveFixture.manifestXML
            .replacingOccurrences(
                of: sectionItem,
                with: sectionItem
                    + "<opf:item id=\"headersc\" href=\"Scripts/headerScripts.js\" "
                    + "media-type=\"\(Self.scriptMediaType)\"/>"
                    + "<opf:item id=\"sourcesc\" href=\"Scripts/sourceScripts.js\" "
                    + "media-type=\"\(Self.scriptMediaType)\"/>"
            )
            .replacingOccurrences(
                of: "<opf:itemref idref=\"section0\"/>",
                with: "<opf:itemref idref=\"section0\"/>"
                    + "<opf:itemref idref=\"headersc\"/>"
                    + "<opf:itemref idref=\"sourcesc\" linear=\"yes\"/>"
            )
    }

    private func archive(manifest: String, sectionEntry: String) throws -> Data {
        // 스크립트 본문은 BOM 없는 UTF-16LE다 — XML로 읽으면 반드시 실패한다.
        let script = try XCTUnwrap(
            "var Documents = XHwpDocuments;".data(using: .utf16LittleEndian)
        )
        var builder = ZipBuilder()
        builder.entries = [
            .init(name: "mimetype", content: Data("application/hwp+zip".utf8), method: 0),
            .init(
                name: "version.xml", content: Data(HwpxArchiveFixture.versionXML.utf8), method: 8
            ),
            .init(name: "Contents/content.hpf", content: Data(manifest.utf8), method: 8),
            .init(
                name: "Contents/header.xml",
                content: Data(HwpxArchiveFixture.headerXML.utf8),
                method: 8
            ),
            .init(
                name: sectionEntry, content: Data(HwpxArchiveFixture.sectionXML.utf8), method: 8
            ),
            .init(name: "Scripts/headerScripts.js", content: script, method: 8),
            .init(name: "Scripts/sourceScripts.js", content: script, method: 8),
        ]
        return builder.build()
    }

    /// 구역으로 읽으면 기본 옵션은 문서 전체가 실패하고, `.viewer`는 손상 구역
    /// placeholder 두 개가 문서 끝에 빈 쪽으로 붙는다.
    func testScriptsInTheSpineAreNotSectionsInEitherMode() throws {
        let data = try archive(
            manifest: manifestWithScripts, sectionEntry: "Contents/section0.xml"
        )

        for options in [HwpLoadOptions.default, .viewer] {
            let hwp = try HwpFile(fromData: data, options: options)

            expect(hwp.sectionArray.count) == 1
            expect(hwp.sectionArray.compactMap(\.parseFailure)).to(beEmpty())
            expect(hwp.docInfo.documentProperties.sectionSize) == 1
            expect(hwp.sectionArray[0].paragraph[0].paraText?.wcharCount) == 24
        }
    }

    /// 스크립트를 이름 관례(`Contents/section{N}.xml`)로 거르지 않는다는 짝 —
    /// 관례 밖 경로의 구역은 스크립트와 함께 있어도 살아남아야 한다.
    func testSectionOutsideTheConventionSurvivesNextToScripts() throws {
        let manifest = manifestWithScripts.replacingOccurrences(
            of: "href=\"Contents/section0.xml\"", with: "href=\"Body/main.xml\""
        )
        let data = try archive(manifest: manifest, sectionEntry: "Body/main.xml")

        for options in [HwpLoadOptions.default, .viewer] {
            let hwp = try HwpFile(fromData: data, options: options)

            expect(hwp.sectionArray.count) == 1
            expect(hwp.sectionArray.compactMap(\.parseFailure)).to(beEmpty())
            expect(hwp.sectionArray[0].paragraph[0].paraText?.wcharCount) == 24
        }
    }

    /// 거르는 기준은 "XML이 아니라고 **선언한** 항목"이다 — 형식을 적지 않았거나
    /// 표기가 다른 XML 형식을 거르면 유효한 구역이 조용히 사라진다.
    func testOnlyItemsDeclaredAsNonXMLAreExcluded() throws {
        func sectionHrefs(mediaTypeAttribute: String) throws -> [String] {
            let manifest = HwpxArchiveFixture.manifestXML.replacingOccurrences(
                of: sectionItem,
                with: "<opf:item id=\"section0\" href=\"Body/main\"\(mediaTypeAttribute)/>"
            )
            return try HwpxManifest.parse(
                Data(manifest.utf8), entry: HwpxContainer.EntryName.manifest
            ).sectionHrefs
        }

        for mediaType in [
            "application/xml", "text/xml", "application/xml ;charset=utf-8",
            "Application/XML", "application/hwpml-section+xml", "",
        ] {
            expect(try sectionHrefs(mediaTypeAttribute: " media-type=\"\(mediaType)\""))
                .to(equal(["Body/main"]), description: mediaType)
        }
        expect(try sectionHrefs(mediaTypeAttribute: "")) == ["Body/main"]

        for mediaType in [Self.scriptMediaType, "text/javascript"] {
            expect(try sectionHrefs(mediaTypeAttribute: " media-type=\"\(mediaType)\""))
                .to(beEmpty(), description: mediaType)
        }
    }
}
