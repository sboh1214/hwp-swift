@testable import CoreHwp
import Foundation

/// 편집 테스트가 함께 쓰는 HWPX 재료.
enum HwpxEditingSupport {
    /// 열 수 있는 픽스처 전부의 id와 바이트.
    static func documents() throws -> [(id: String, data: Data)] {
        try HwpxFixtureLoader.loadAll().map { fixture in
            try (fixture.manifest.id, Data(contentsOf: fixture.documentURL))
        }
    }

    static func document(_ id: String) throws -> Data {
        try Data(contentsOf: hwpxURL(#file, id))
    }

    static func source(_ data: Data) throws -> HwpxDocumentSource {
        try HwpxDocumentSource(data: data, limits: .default)
    }

    /// 항목 이름 → 푼 내용.
    static func entries(of data: Data) throws -> [String: Data] {
        let archive = try HwpxArchive(data: data)
        var budget = HwpxByteBudget(limits: .default)
        return try archive.entriesByName.keys.reduce(into: [:]) { result, name in
            result[name] = try archive.entryData(named: name, limits: .default, budget: &budget)
        }
    }

    /// `HwpxArchiveFixture`의 구역 본문만 바꾼 문서.
    static func archive(
        section: String, header: String = HwpxArchiveFixture.headerXML,
        extra: [ZipBuilder.Entry] = []
    ) -> Data {
        var builder = ZipBuilder()
        builder.entries = [
            ZipBuilder.Entry(
                name: "mimetype", content: Data("application/hwp+zip".utf8), method: 0
            ),
            ZipBuilder.Entry(name: "version.xml", content: Data(HwpxArchiveFixture.versionXML.utf8)),
            ZipBuilder.Entry(name: "Contents/header.xml", content: Data(header.utf8)),
            ZipBuilder.Entry(name: "Contents/section0.xml", content: Data(section.utf8)),
            ZipBuilder.Entry(
                name: "Contents/content.hpf", content: Data(HwpxArchiveFixture.manifestXML.utf8)
            ),
        ] + extra
        return builder.build()
    }

    /// 문단들을 구역 루트로 감싼다.
    static func section(_ paragraphs: String) -> String {
        "<hs:sec xmlns:hs=\"http://www.hancom.co.kr/hwpml/2011/section\""
            + " xmlns:hp=\"http://www.hancom.co.kr/hwpml/2011/paragraph\""
            + " xmlns:hc=\"http://www.hancom.co.kr/hwpml/2011/core\">\(paragraphs)</hs:sec>"
    }

    /// 구역 정의가 있는 첫 문단.
    static let firstParagraph = """
    <hp:p id="1" paraPrIDRef="0" styleIDRef="0"><hp:run charPrIDRef="0">\
    <hp:secPr id="" spaceColumns="1134"><hp:pagePr width="59528" height="84186"/></hp:secPr>\
    </hp:run><hp:run charPrIDRef="0"><hp:t>첫 문단</hp:t></hp:run></hp:p>
    """

    static func paragraph(_ runs: String) -> String {
        "<hp:p id=\"0\" paraPrIDRef=\"0\" styleIDRef=\"0\">\(runs)</hp:p>"
    }

    /// 글자 하나짜리 `hp:run` 안의 `hp:t` 내용으로 만든 문단.
    static func text(_ content: String) -> String {
        paragraph("<hp:run charPrIDRef=\"0\"><hp:t>\(content)</hp:t></hp:run>")
    }

    /// 합성 구역의 문단 코덱. 문단 바이트만 다루는 테스트에 쓴다.
    static func codec() throws -> HwpxParagraphCodec {
        try source(archive(section: section(firstParagraph))).paragraphCodec(for: .init())
    }

    static func string(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    /// 모델 문단의 보이는 글자. 탭은 `\t`, 줄 바꿈은 `\n`으로 적는다.
    static func text(of paragraph: HwpParagraph) -> String {
        var units: [UInt16] = []
        for char in paragraph.paraText?.charArray ?? [] {
            switch char.type {
            case .char where char.value != 13: units.append(char.value)
            case .inline where char.value == 9: units.append(9)
            default: continue
            }
        }
        return String(decoding: units, as: UTF16.self)
    }
}
