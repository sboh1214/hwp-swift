@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 편집 → 저장 → 다시 열기.
final class HwpxDocumentSourceTests: XCTestCase {
    private typealias Support = HwpxEditingSupport

    private struct Saved {
        var data: Data
        var file: HwpFile
        var source: HwpxDocumentSource
    }

    /// 구역 하나의 문단 `index`를 `contents`가 만든 문단들로 바꿔 저장하고 다시 연다.
    ///
    /// 저장본에서 그 구역과 (모양을 더했으면) header 말고는 ZIP 레코드가 같은지,
    /// 나머지 문단의 바이트가 같은지까지 확인한다.
    private func save(
        _ data: Data, section: Int = 0, paragraph index: Int,
        shapes: HwpAppendedShapes = .init(), name: String = "",
        contents: (HwpParagraphContent, HwpxParagraphCodec) throws -> [HwpParagraphContent]
    ) throws -> Saved {
        let source = try Support.source(data)
        let codec = source.paragraphCodec(for: shapes)
        var edited = try source.section(at: section)
        let original = edited.paragraphs
        let content = try codec.content(of: original[index])
        let replacements = try contents(content, codec).map(codec.source(of:))
        edited.paragraphs.replaceSubrange(index ... index, with: replacements)
        let output = try source.fileData(sections: [section: edited], shapes: shapes)

        var changed: Set = [source.sectionNames[section]]
        if !shapes.isEmpty {
            changed.insert(source.headerName)
        }
        try expectOnly(changed, differBetween: data, and: output, name: name)

        let reopened = try Support.source(output)
        let paragraphs = try reopened.section(at: section).paragraphs
        expect(Array(paragraphs[..<index]) == Array(original[..<index]))
            .to(beTrue(), description: name)
        expect(Array(paragraphs[(index + replacements.count)...]) == Array(original[(index + 1)...]))
            .to(beTrue(), description: name)
        let file = try HwpFile(fromData: output, options: .viewer)
        expect(try reopened.readOnlyReason(for: file)).to(beNil(), description: name)
        // 편집기가 화면에 그린 모델은 저장본을 다시 연 모델과 같아야 한다.
        for (offset, bytes) in replacements.enumerated() {
            let position = index + offset
            let isLast = position == paragraphs.count - 1
            expect(try codec.model(of: bytes, isLast: isLast)
                == file.sectionArray[section].paragraph[position])
                .to(beTrue(), description: name)
        }
        return Saved(data: output, file: file, source: reopened)
    }

    private func expectOnly(
        _ changed: Set<String>, differBetween before: Data, and after: Data, name: String
    ) throws {
        let old = try RawZip(before).records
        let new = try RawZip(after).records
        expect(new.map(\.name)) == old.map(\.name)
        let differing = zip(old, new).filter { $0.localRecord != $1.localRecord }.map(\.0.name)
        expect(Set(differing)).to(equal(changed), description: name)
        // 나머지 레코드는 CRC까지 원본과 같은 바이트다.
        let contents = try Support.entries(of: after)
        for record in new where changed.contains(record.name) {
            expect(record.checksum).to(
                equal(ZipBuilder.crc32(of: contents[record.name] ?? Data())),
                description: "\(name) \(record.name)"
            )
        }
    }

    private func texts(_ file: HwpFile, section: Int = 0) -> [String] {
        file.sectionArray[section].paragraph.map(Support.text(of:))
    }

    // MARK: 저장

    func testSavingWithoutEditsReproducesEveryFixture() throws {
        for (id, data) in try Support.documents() {
            let source = try Support.source(data)
            expect(try source.fileData(sections: [:], shapes: .init()) == data)
                .to(beTrue(), description: id)
            // 고쳤다가 되돌린 구역도 바꾼 것이 아니다.
            let sections = try (0 ..< source.sectionCount).reduce(into: [:]) {
                $0[$1] = try source.section(at: $1)
            }
            expect(try source.fileData(sections: sections, shapes: .init()) == data)
                .to(beTrue(), description: id)
        }
    }

    func testInsertingTextIntoEveryFixture() throws {
        let inserted = "새 <글> & \"따옴표\"\t탭\u{2028}줄\u{A0}\u{1F600}\u{1112}\u{1161}\u{11AB}"
        let shown = "새 <글> & \"따옴표\"\t탭\n줄\u{1E}\u{1F600}\u{1112}\u{1161}\u{11AB}"
        for (id, data) in try Support.documents() {
            let file = try HwpFile(fromData: data, options: .viewer)
            let index = file.sectionArray[0].paragraph.count - 1
            let before = Support.text(of: file.sectionArray[0].paragraph[index])
            let saved = try save(data, paragraph: index, name: id) { content, _ in
                var content = content
                try content.insert(inserted, at: content.length)
                return [content]
            }
            let after = Support.text(of: saved.file.sectionArray[0].paragraph[index])
            // 유니코드 동치가 아니라 코드 단위로 비교한다 — 분해형을 합쳐 쓰면 안 된다.
            expect(Array(after.utf16)).to(equal(Array((before + shown).utf16)), description: id)
        }
    }

    func testSplittingAndJoiningParagraphs() throws {
        let data = try Support.document("CharShapeProperty")
        let original = try texts(HwpFile(fromData: data))
        let index = try XCTUnwrap(original.firstIndex { $0.count >= 4 && $0 != original[0] })
        let saved = try save(data, paragraph: index) { content, codec in
            let parts = try content.split(
                at: 2, tailHeader: codec.headerForSplit(from: content.header)
            )
            return [parts.head, parts.tail]
        }
        var expected = original
        expected.replaceSubrange(
            index ... index, with: [String(original[index].prefix(2)), String(original[index].dropFirst(2))]
        )
        expect(self.texts(saved.file)) == expected

        // 나눈 문단을 다시 이으면 글자와 모양이 처음과 같다.
        let codec = saved.source.paragraphCodec(for: .init())
        var section = try saved.source.section(at: 0)
        var head = try codec.content(of: section.paragraphs[index])
        try head.append(codec.content(of: section.paragraphs[index + 1]))
        section.paragraphs.replaceSubrange(index ... index + 1, with: [try codec.source(of: head)])
        let joined = try HwpFile(
            fromData: saved.source.fileData(sections: [0: section], shapes: .init())
        )
        expect(self.texts(joined)) == original
        let source = try HwpFile(fromData: data).sectionArray[0].paragraph[index]
        expect(joined.sectionArray[0].paragraph[index].paraCharShape) == source.paraCharShape
    }

    func testDeletingAParagraph() throws {
        let data = try Support.document("noori")
        let original = try texts(HwpFile(fromData: data))
        let source = try Support.source(data)
        var section = try source.section(at: 0)
        section.paragraphs.remove(at: 5)
        let file = try HwpFile(fromData: source.fileData(sections: [0: section], shapes: .init()))
        expect(self.texts(file)) == Array(original[..<5]) + Array(original[6...])
    }

    func testEditingOneOfSeveralSections() throws {
        let data = try Support.document("multi-section")
        let original = try HwpFile(fromData: data)
        expect(original.sectionArray.count) > 1
        let last = original.sectionArray.count - 1
        let saved = try save(data, section: last, paragraph: 0) { content, _ in
            var content = content
            try content.insert("끝 구역", at: content.length)
            return [content]
        }
        expect(self.texts(saved.file, section: 0)) == texts(original, section: 0)
        expect(self.texts(saved.file, section: last)[0]).to(endWith("끝 구역"))
    }

    func testEditingATableCell() throws {
        let data = try Support.document("wide-tables")
        let file = try HwpFile(fromData: data, options: .viewer)
        let (index, control) = try XCTUnwrap(file.sectionArray[0].paragraph.enumerated().lazy
            .compactMap { index, paragraph -> (Int, Int)? in
                let slot = paragraph.ctrlHeaderArray?.firstIndex { control in
                    if case .table = control {
                        return true
                    }
                    return false
                }
                return slot.map { (index, $0) }
            }.first)
        let source = try Support.source(data)
        let codec = source.paragraphCodec(for: .init())
        var section = try source.section(at: 0)
        let host = section.paragraphs[index]
        var cell = try codec.cellParagraphs(in: host, control: control, cell: 1)
        var content = try codec.content(of: cell[0])
        try content.insert("셀 <1>", at: 0)
        cell[0] = try codec.source(of: content)
        section.paragraphs[index] = try codec.replacingCellParagraphs(
            in: host, control: control, cell: 1, with: cell
        )
        let output = try source.fileData(sections: [0: section], shapes: .init())
        try expectOnly([source.sectionNames[0]], differBetween: data, and: output, name: "cell")

        func cells(_ file: HwpFile) -> [[String]] {
            guard case let .table(table)? = file.sectionArray[0].paragraph[index]
                .ctrlHeaderArray?[control]
            else {
                return []
            }
            return table.cellArray.map { $0.paragraphArray.map(Support.text(of:)) }
        }
        var expected = cells(file)
        expected[1][0] = "셀 <1>" + expected[1][0]
        expect(cells(try HwpFile(fromData: output))) == expected
    }

    func testOutputBeyondTheReadLimitIsRefused() throws {
        let data = try Support.document("plain-text-minimal")
        let source = try HwpxDocumentSource(
            data: data, limits: HwpReadLimits(maxDecompressedStreamBytes: 40000)
        )
        let codec = source.paragraphCodec(for: .init())
        var section = try source.section(at: 0)
        var content = try codec.content(of: section.paragraphs[0])
        try content.insert(String(repeating: "가", count: 20000), at: content.length)
        section.paragraphs[0] = try codec.source(of: content)
        expect { try source.fileData(sections: [0: section], shapes: .init()) }
            .to(throwError { error in
                guard case .outputLimitExceeded? = error as? HwpEditError else {
                    return fail("unexpected \(error)")
                }
            })
    }

    // MARK: 항목 이름

    func testEntryNamesFollowTheManifestLikeTheReader() throws {
        let manifest = """
        <opf:package xmlns:opf="http://www.idpf.org/2007/opf/"><opf:manifest>\
        <opf:item id="header" href="Contents/header.xml" media-type="application/xml"/>\
        <opf:item id="s1" href="Contents/section1.xml" media-type="application/xml"/>\
        <opf:item id="s0" href="Contents/section0.xml" media-type="application/xml"/>\
        </opf:manifest><opf:spine><opf:itemref idref="header"/><opf:itemref idref="s1"/>\
        <opf:itemref idref="s0"/></opf:spine></opf:package>
        """
        func section(_ text: String) -> Data {
            Data(Support.section(Support.firstParagraph + Support.text(text)).utf8)
        }
        var builder = ZipBuilder()
        builder.entries = [
            .init(name: "mimetype", content: Data("application/hwp+zip".utf8), method: 0),
            .init(name: "version.xml", content: Data(HwpxArchiveFixture.versionXML.utf8)),
            .init(name: "Contents/header.xml", content: Data(HwpxArchiveFixture.headerXML.utf8)),
            .init(name: "Contents/section0.xml", content: section("영")),
            .init(name: "Contents/section1.xml", content: section("일")),
            .init(name: "Contents/section2.xml", content: section("목록에 없음")),
            .init(name: "Contents/content.hpf", content: Data(manifest.utf8)),
        ]
        let data = builder.build()
        let file = try HwpFile(fromData: data)
        let source = try Support.source(data)
        let codec = source.paragraphCodec(for: .init())
        expect(source.sectionNames) == [
            "Contents/section1.xml", "Contents/section0.xml", "Contents/section2.xml",
        ]
        expect(source.sectionCount) == file.sectionArray.count
        for index in 0 ..< source.sectionCount {
            let texts = try source.section(at: index).paragraphs.map {
                try Support.text(of: codec.model(of: $0, isLast: false))
            }
            expect(texts) == self.texts(file, section: index)
        }
    }

    // MARK: 읽기 전용

    private func reason(
        section: String, header: String = HwpxArchiveFixture.headerXML,
        extra: [ZipBuilder.Entry] = []
    ) throws -> HwpDocumentReadOnlyReason? {
        let data = Support.archive(section: section, header: header, extra: extra)
        let source = try Support.source(data)
        let file = try HwpFile(fromData: data, options: .viewer)
        let reason = try source.readOnlyReason(for: file)
        if reason != nil {
            // 읽기 전용 문서도 사본은 만들 수 있다.
            expect(try source.fileData(sections: [:], shapes: .init()) == data).to(beTrue())
        }
        return reason
    }

    func testOrdinaryDocumentsAreEditable() throws {
        expect(try self.reason(section: HwpxArchiveFixture.sectionXML)).to(beNil())
        // 변경 추적 설정만 있고 기록은 없는 문서 — 한글 저장본이 모두 이렇다.
        let header = HwpxArchiveFixture.headerXML.replacingOccurrences(
            of: "</hh:refList>",
            with: "</hh:refList><hh:trackchageConfig flags=\"56\"/>"
        )
        expect(try self.reason(section: HwpxArchiveFixture.sectionXML, header: header)).to(beNil())
        let zero = Support.section(
            Support.firstParagraph + "<hp:p paraTcId=\"0\"><hp:run charTcId=\"0\"/></hp:p>"
        )
        expect(try self.reason(section: zero)).to(beNil())
    }

    func testTrackedChangesAreReadOnly() throws {
        let bodies = [
            Support.text("<hp:insertBegin Id=\"1\"/>a<hp:insertEnd Id=\"1\"/>"),
            Support.text("<hp:deleteBegin Id=\"1\"/>a<hp:deleteEnd Id=\"1\"/>"),
            "<hp:p paraTcId=\"3\"><hp:run/></hp:p>",
            "<hp:p><hp:run charTcId=\"3\"><hp:t>a</hp:t></hp:run></hp:p>",
        ]
        for body in bodies {
            expect(try self.reason(section: Support.section(Support.firstParagraph + body)))
                .to(equal(.containsTrackedChanges), description: body)
        }
        // 다른 이유와 겹치면 사용자가 풀 수 있는 이 이유를 알린다.
        expect(try self.reason(
            section: Support.section(Support.firstParagraph + bodies[0]),
            extra: [.init(name: "META-INF/signatures.xml", content: Data("<a/>".utf8))]
        )) == .containsTrackedChanges
        let header = HwpxArchiveFixture.headerXML.replacingOccurrences(
            of: "</hh:refList>",
            with: "<hh:trackChanges itemCnt=\"1\"><hh:trackChange id=\"1\"/></hh:trackChanges></hh:refList>"
        )
        expect(try self.reason(section: HwpxArchiveFixture.sectionXML, header: header))
            == .containsTrackedChanges
    }

    private func expectUnsupported(
        _ reason: HwpDocumentReadOnlyReason?, line: UInt = #line
    ) {
        guard case .unsupportedStructure? = reason else {
            return fail("expected unsupportedStructure, got \(String(describing: reason))", line: line)
        }
    }

    func testStructuresThatCannotBeRewrittenAreReadOnly() throws {
        let section = HwpxArchiveFixture.sectionXML
        // 이름공간 없는 루트는 읽히지만 새 태그에 쓸 접두사가 없다.
        let bare = Support.section(Support.firstParagraph)
            .replacingOccurrences(of: "<h[a-z]:", with: "<", options: .regularExpression)
            .replacingOccurrences(of: "</h[a-z]:", with: "</", options: .regularExpression)
            .replacingOccurrences(of: " xmlns:[a-z]+=\"[^\"]*\"", with: "", options: .regularExpression)
        try expectUnsupported(reason(section: bare))
        try expectUnsupported(reason(
            section: section, extra: [.init(name: "META-INF/signatures.xml", content: Data("<a/>".utf8))]
        ))
        try expectUnsupported(reason(
            section: section, extra: [.init(name: "Contents/section0.xml", content: Data(section.utf8))]
        ))
        // 선언은 다른 인코딩인데 내용이 ASCII뿐이라 읽기 경로는 받는 파트.
        // 선언 안에 공백이 많아 인코딩 이름이 뒤로 밀려도 놓치지 않는다.
        for spaces in [1, 300] {
            let declaration = "<?xml version=\"1.0\"" + String(repeating: " ", count: spaces)
                + "encoding=\"EUC-KR\"?>"
            let body = Support.firstParagraph.replacingOccurrences(of: "첫 문단", with: "a")
            try expectUnsupported(reason(section: declaration + Support.section(body)))
        }
    }

    /// 문단 코덱은 구역을 가리지 않으므로 접두사의 뜻이 구역마다 다르면 고칠 수 없다.
    func testPrefixesBoundDifferentlyAcrossSectionsAreReadOnly() throws {
        let first = Support.section(Support.firstParagraph)
        let second = first.replacingOccurrences(of: "2011/core", with: "2016/core")
        for (section, isEditable) in [(first, true), (second, false)] {
            let data = Support.archive(
                section: first, extra: [.init(name: "Contents/section1.xml", content: Data(section.utf8))]
            )
            let file = try HwpFile(fromData: data, options: .viewer)
            expect(file.sectionArray.count) == 2
            let reason = try Support.source(data).readOnlyReason(for: file)
            if isEditable {
                expect(reason).to(beNil())
            } else {
                expectUnsupported(reason)
            }
        }
    }

    func testUTF16SectionsAreReadOnly() throws {
        var builder = ZipBuilder()
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-16\"?>" + Support.section(Support.firstParagraph)
        let encoded = try Data([0xFF, 0xFE]) + XCTUnwrap(xml.data(using: .utf16LittleEndian))
        builder.entries = [
            .init(name: "mimetype", content: Data("application/hwp+zip".utf8), method: 0),
            .init(name: "version.xml", content: Data(HwpxArchiveFixture.versionXML.utf8)),
            .init(name: "Contents/header.xml", content: Data(HwpxArchiveFixture.headerXML.utf8)),
            .init(name: "Contents/section0.xml", content: encoded),
            .init(name: "Contents/content.hpf", content: Data(HwpxArchiveFixture.manifestXML.utf8)),
        ]
        let data = builder.build()
        let source = try Support.source(data)
        try expectUnsupported(source.readOnlyReason(for: HwpFile(fromData: data, options: .viewer)))
    }

    func testSectionsReferencedTwiceAreReadOnly() throws {
        let manifest = HwpxArchiveFixture.manifestXML.replacingOccurrences(
            of: "<opf:itemref idref=\"section0\"/>",
            with: "<opf:itemref idref=\"section0\"/><opf:itemref idref=\"again\"/>"
        ).replacingOccurrences(
            of: "</opf:manifest>",
            with: "<opf:item id=\"again\" href=\"Contents/section0.xml\" "
                + "media-type=\"application/xml\"/></opf:manifest>"
        )
        var builder = ZipBuilder()
        builder.entries = [
            .init(name: "mimetype", content: Data("application/hwp+zip".utf8), method: 0),
            .init(name: "version.xml", content: Data(HwpxArchiveFixture.versionXML.utf8)),
            .init(name: "Contents/header.xml", content: Data(HwpxArchiveFixture.headerXML.utf8)),
            .init(name: "Contents/section0.xml", content: Data(HwpxArchiveFixture.sectionXML.utf8)),
            .init(name: "Contents/content.hpf", content: Data(manifest.utf8)),
        ]
        let data = builder.build()
        let source = try Support.source(data)
        let file = try HwpFile(fromData: data, options: .viewer)
        expect(file.sectionArray.count) == 2
        try expectUnsupported(source.readOnlyReason(for: file))
    }

    func testRecoveredAndMismatchedModelsAreReadOnly() throws {
        let data = Support.archive(section: HwpxArchiveFixture.sectionXML)
        let source = try Support.source(data)
        let other = try HwpFile(fromData: Support.archive(
            section: Support.section(Support.firstParagraph + Support.text("둘째"))
        ))
        try expectUnsupported(source.readOnlyReason(for: other))
        // 닫지 않은 구역은 복구 모드에서만 열린다.
        let broken = Support.archive(section: "<hs:sec>")
        let recovered = try HwpFile(fromData: broken, options: .viewer)
        expect(try Support.source(broken).readOnlyReason(for: recovered)) == .recoveredFromDamage
    }

    /// 문단 경계나 구역 정의를 잃은 구역은 저장하지 않는다 — 다시 열리지 않는 파일이 된다.
    func testBrokenSectionsAreNotSaved() throws {
        let data = Support.archive(section: Support.section(
            Support.firstParagraph + Support.text("둘째")
        ))
        let source = try Support.source(data)
        let original = try source.section(at: 0)
        let broken: [[Data]] = [
            [], [original.paragraphs[1]], [original.paragraphs[0], Data("<hp:p>".utf8)],
            [original.paragraphs[0] + original.paragraphs[1] + original.paragraphs[1]],
        ]
        for paragraphs in broken {
            var section = original
            section.paragraphs = paragraphs
            expect { try source.fileData(sections: [0: section], shapes: .init()) }
                .to(throwError(errorType: HwpEditError.self), description: "\(paragraphs.count)")
        }
    }

    func testReadOnlyDocumentsRefuseChanges() throws {
        let data = Support.archive(section: Support.section(
            Support.firstParagraph + Support.text("<hp:insertBegin Id=\"1\"/>a")
        ))
        let source = try Support.source(data)
        var section = try source.section(at: 0)
        section.paragraphs.removeLast()
        expect { try source.fileData(sections: [0: section], shapes: .init()) }
            .to(throwError(HwpEditError.readOnly(.containsTrackedChanges)))
        var shapes = HwpAppendedShapes()
        shapes.charShapes = [Data("<hh:charPr id=\"1\"/>".utf8)]
        expect { try source.fileData(sections: [:], shapes: shapes) }
            .to(throwError(HwpEditError.readOnly(.containsTrackedChanges)))
    }
}
