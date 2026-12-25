@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 편집 표현 ↔ `hp:p` 바이트의 규칙.
final class HwpxParagraphCodecTests: XCTestCase {
    private typealias Support = HwpxEditingSupport

    private func content(_ xml: String) throws -> HwpParagraphContent {
        try Support.codec().content(of: Data(xml.utf8))
    }

    /// 고친 뒤의 바이트. 되쓴 바이트가 다시 풀리는지도 함께 본다.
    private func edited(
        _ xml: String, _ edit: (inout HwpParagraphContent) throws -> Void
    ) throws -> String {
        let codec = try Support.codec()
        var content = try codec.content(of: Data(xml.utf8))
        try edit(&content)
        let source = try codec.source(of: content)
        let reread = try codec.content(of: source)
        expect(reread.length) == content.length
        return Support.string(source)
    }

    // MARK: 풀기

    func testAtomsCarryWidthsAndSourceBytes() throws {
        let content = try content(Support.text(
            "a&amp;\u{1F600}<hp:tab width=\"4000\"/><hp:lineBreak/><hp:nbSpace/><hp:fwSpace/><hp:hyphen/>"
        ))
        expect(content.atoms.map(\.kind)) == [
            .text, .text, .text, .tab, .lineBreak, .symbol, .symbol, .symbol,
        ]
        expect(content.atoms.map(\.value)) == [0x61, 0x26, 0x1F600, 9, 10, 30, 31, 24]
        expect(content.atoms.map(\.width)) == [1, 1, 2, 8, 1, 1, 1, 1]
        expect(content.atoms[1].source) == .xml(Data("&amp;".utf8))
        expect(content.atoms[3].source) == .xml(Data("<hp:tab width=\"4000\"/>".utf8))
        expect(content.length) == 16
    }

    /// 한글은 하이픈을 `hypen`으로 쓰고 그 철자만 읽는다. 바른 철자로 적힌 것은 원본대로 둔다.
    func testHyphenKeepsItsSpelling() throws {
        let source = Support.text("가<hp:hypen/>나<hp:hyphen/>다")
        let content = try content(source)
        expect(content.atoms.map(\.value)) == [0xAC00, 24, 0xB098, 24, 0xB2E4]
        let edited = try edited(source) { content in
            content.atoms[3].source = .none
            try content.insert("라", at: 5)
        }
        expect(edited) == Support.text("가<hp:hypen/>나<hp:hypen/>다라")
    }

    func testRawLineEndingsAndTabsAreSingleCharacters() throws {
        let content = try content(Support.text("a\r\nb\nc\rd\te&#10;f&#9;g"))
        expect(content.atoms.map(\.value)) == [
            0x61, 10, 0x62, 10, 0x63, 10, 0x64, 9, 0x65, 10, 0x66, 9, 0x67,
        ]
        expect(content.length) == 13
    }

    /// 뼈대 태그 사이의 들여쓰기는 고친 문단에서만 빠진다. 글자 안 공백과 주석은 다르다.
    func testIndentationAroundRunsIsIgnored() throws {
        let cache = "<hp:linesegarray><hp:lineseg textpos=\"0\"/></hp:linesegarray>"
        let run = "<hp:run charPrIDRef=\"0\"><hp:t> 가 </hp:t></hp:run>"
        let indented = Support.paragraph("""
        \n  <hp:run charPrIDRef="0">\r\n\t<hp:t> 가 </hp:t>
          </hp:run>\n  \(cache)\n
        """) + "\n\n"
        let content = try content(indented)
        expect(content.atoms.map(\.value)) == [0x20, 0xAC00, 0x20]
        expect(try Support.string(Support.codec().source(of: content)))
            == Support.paragraph(run + cache)
        for stray in ["글자", "<!-- 주석 -->", "<![CDATA[ ]]>"] {
            for xml in [
                Support.paragraph(run) + stray,
                Support.paragraph(stray + run),
                Support.paragraph("<hp:run charPrIDRef=\"0\">\(stray)<hp:t/></hp:run>"),
            ] {
                expect { try self.content(xml) }.to(
                    throwError(errorType: HwpEditError.self), description: xml
                )
            }
        }
    }

    func testEmptyRunsAndTextsBecomeMarkers() throws {
        let content = try content(Support.paragraph(
            "<hp:run charPrIDRef=\"0\"/><hp:run charPrIDRef=\"0\"><hp:t/></hp:run>"
        ))
        expect(content.atoms.map(\.kind)) == [.marker, .marker]
        expect(content.atoms.map(\.textGroup)) == [nil, 0]
        expect(content.length) == 0
        expect(content.endRun) == 1
    }

    /// 되쓴 바이트가 원본과 같은지는 `content(of:)`가 스스로 확인한다.
    func testUnusualSpellingsSurvive() {
        let paragraphs = [
            Support.paragraph(""), Support.paragraph("<hp:linesegarray/>"),
            Support.paragraph("<hp:run charPrIDRef=\"0\"></hp:run>"),
            Support.paragraph("<hp:run charPrIDRef=\"0\"><hp:t></hp:t></hp:run>"),
            Support.paragraph("<hp:run  charPrIDRef = '0' ><hp:t >x</hp:t></hp:run>"),
            Support.paragraph("<hp:run charPrIDRef=\"0\"><hp:t charStyleIDRef=\"3\">x</hp:t></hp:run>"),
            Support.paragraph("<hp:run charPrIDRef=\"0\"><hp:t charStyleIDRef=\"3\"/></hp:run>"),
            Support.paragraph("<hp:run charPrIDRef=\"0\"><hp:t>a</hp:t><hp:t/><hp:t>b</hp:t></hp:run>"),
            Support.text("&#65;&gt;&quot;'\"&apos;&#x1F600;"),
            Support.text("a<hp:markpenBegin color=\"#FF0000\"/>b<hp:markpenEnd/>c<hp:titleMark ignore=\"1\"/>"),
            "<hp:p><hp:run><hp:t>참조 없음</hp:t></hp:run></hp:p>",
        ]
        for paragraph in paragraphs {
            expect { try self.content(paragraph) }.notTo(throwError(), description: paragraph)
        }
    }

    func testUnsupportedStructuresAreRefused() {
        let object = "<hp:pic id=\"1\"/>"
        let run = { (inner: String) in Support.paragraph("<hp:run charPrIDRef=\"0\">\(inner)</hp:run>") }
        let paragraphs = [
            "", "<hp:p/>", run("글"), run("<hp:unknown/>"),
            Support.text("a") + Support.text("b"),
            Support.text("a<!-- c -->b"), Support.text("<![CDATA[x]]>"), Support.text("&#13;"),
            Support.text("가\u{FEFF}나"), Support.text("a&#xFEFF;b"),
            Support.text("<hp:insertBegin Id=\"1\"/>a<hp:insertEnd Id=\"1\"/>"),
            Support.text("<hp:deleteBegin Id=\"1\"/>"), Support.text("<hp:markpenBegin><hp:t/></hp:markpenBegin>"),
            Support.text("<hp:compose/>"), run("<x:t xmlns:x=\"urn:other\">a</x:t>"),
            run("<hp:ctrl/>"), run("<hp:ctrl><hp:bookmark name=\"a\"/><hp:bookmark name=\"b\"/></hp:ctrl>"),
            run("<hp:t xmlns:q=\"urn:q\">a</hp:t>"),
            Support.paragraph("<hp:run charPrIDRef=\"0\" charTcId=\"7\"><hp:t>a</hp:t></hp:run>"),
            "<hp:p paraTcId=\"7\"><hp:run><hp:t>a</hp:t></hp:run></hp:p>",
            Support.paragraph("<hp:switch><hp:default>\(run("x"))</hp:default></hp:switch>"),
            run("<hp:switch><hp:default>\(object)\(object)</hp:default></hp:switch>"),
            run("<hp:switch><hp:case hp:required-namespace=\"urn:x\">\(object)</hp:case></hp:switch>"),
            Support.paragraph("<hp:linesegarray/><hp:run charPrIDRef=\"0\"/>"),
            Support.paragraph("<hp:run charPrIDRef=\"0\"/><hp:linesegarray/><hp:linesegarray/>"),
            "<hp:p><hp:run><hp:t>닫지 않음</hp:t></hp:p>",
            // 닫는 태그의 공백은 편집 표현에 자리가 없어 되쓰면 사라진다.
            "<hp:p><hp:run><hp:t>a</hp:t></hp:run></hp:p >", run("<hp:t>a</hp:t >"),
        ]
        for paragraph in paragraphs {
            expect { try self.content(paragraph) }.to(
                throwError(errorType: HwpEditError.self), description: paragraph
            )
        }
    }

    /// 문단 둘을 하나로 읽으면 뒤 문단이 화면에서 사라진다.
    func testModelsComeFromExactlyOneParagraph() throws {
        let codec = try Support.codec()
        for source in ["", Support.text("a") + Support.text("b")] {
            expect { try codec.model(of: Data(source.utf8), isLast: true) }
                .to(throwError(errorType: HwpEditError.self), description: source)
        }
    }

    func testObjectsKeepTheirWrappers() throws {
        let bookmark = "<hp:ctrl><hp:bookmark name=\"자리\"/></hp:ctrl>"
        let content = try content(Support.paragraph(
            "<hp:run charPrIDRef=\"0\"><hp:t>앞</hp:t>\(bookmark)<hp:t>뒤</hp:t></hp:run>"
        ))
        expect(content.atoms.map(\.kind)) == [.text, .object, .text]
        expect(content.atoms[1].source) == .xml(Data(bookmark.utf8))
        expect(content.atoms[1].value) == 22
        expect(content.length) == 10
    }

    /// 매퍼가 자리를 주는 요소마다 우리 분류도 같은 자리를 세어야 한다. 어긋나면 뒤에 오는
    /// 표의 번호가 밀려 다른 표를 고친다.
    func testEveryMappedElementOccupiesTheSameSlot() throws {
        let codec = try Support.codec()
        let names = ["secPr", "colPr", "fieldBegin", "fieldEnd", "header", "footer", "footNote",
                     "endNote", "autoNum", "tbl", "pic", "ole", "pageNum", "t", "ctrl"]
            + HwpxControlMapper.objectFourCCs.keys + HwpxControlMapper.sectionAttachments.keys
            + HwpxSectionMarkMapper.marks.keys
        for name in names {
            for wrapped in ["<hp:\(name)/>", "<hp:ctrl><hp:\(name)/></hp:ctrl>"]
                where wrapped != "<hp:ctrl><hp:t/></hp:ctrl>" && wrapped != "<hp:ctrl><hp:ctrl/></hp:ctrl>"
            {
                let xml = Support.paragraph("<hp:run>\(wrapped)<hp:tbl/></hp:run>")
                let model = try codec.model(of: Data(xml.utf8), isLast: true)
                let markup = try HwpxMarkup(Array(xml.utf8), bindings: codec.envelope.bindings)
                let paragraph = try XCTUnwrap(markup.soleRoot)
                expect(HwpxRunChild.controlSlots(of: paragraph).count)
                    .to(equal(model.ctrlHeaderArray?.count), description: wrapped)
            }
        }
    }

    func testTablesAfterUnknownElementsCannotBeAddressed() throws {
        let codec = try Support.codec()
        let plain = Support.string(host(Support.text("a"), Support.text("b")))
        let xml = plain.replacingOccurrences(of: "<hp:tbl ", with: "<hp:unknown/><hp:tbl ")
        expect { try codec.cellParagraphs(in: Data(xml.utf8), control: 0, cell: 0) }
            .to(throwError(errorType: HwpEditError.self))
    }

    // MARK: 고치기

    func testInsertedTextIsEscapedAndControlsBecomeElements() throws {
        let result = try edited(Support.text("가나")) {
            try $0.insert("<a> & \"b\"\tc\u{2028}d\u{A0}e\u{1F600}\u{1}", at: 1)
        }
        expect(result) == Support.text(
            "가&lt;a&gt; &amp; \"b\"<hp:tab/>c<hp:lineBreak/>d<hp:nbSpace/>e\u{1F600}나"
        )
    }

    func testDecomposedHangulKeepsItsCodeUnits() throws {
        let text = "\u{1112}\u{1161}\u{11AB}"
        let result = try edited(Support.text("a")) { try $0.insert(text, at: 1) }
        expect(Array(result.utf8)) == Array(Support.text("a" + text).utf8)
    }

    /// 쓴 글자가 읽기 경로에서 하나라도 사라지면 뒤의 편집이 모두 밀린다.
    func testEveryStorableCharacterIsReadBack() throws {
        let codec = try Support.codec()
        let scalars = (UInt32(0x20) ... 0xFFFF).filter { $0 != 0xFEFF }.compactMap(Unicode.Scalar.init)
        var content = try codec.content(of: Data(Support.text("ab").utf8))
        try content.insert(String(String.UnicodeScalarView(scalars)), at: 1)
        let bytes = try codec.source(of: content)
        expect(try codec.content(of: bytes).length) == content.length

        // `XMLParser`가 버리는 문자는 넣을 때 빼고, 그래도 들어온 것은 조용히 잃는 대신 거부한다.
        for offset in 0 ... 2 {
            var content = try codec.content(of: Data(Support.text("ab").utf8))
            try content.insert("\u{FEFF}", at: offset)
            expect(content.length) == 2
        }
        for index in 0 ... 1 {
            var content = try codec.content(of: Data(Support.text("ab").utf8))
            content.atoms[index].value = 0xFEFF
            content.atoms[index].source = .none
            expect { try codec.source(of: content) }.to(throwError(errorType: HwpEditError.self))
        }
    }

    func testInsertingIntoEmptyParagraphs() throws {
        for run in ["<hp:run charPrIDRef=\"0\"/>", "<hp:run charPrIDRef=\"0\"></hp:run>",
                    "<hp:run charPrIDRef=\"0\"><hp:t/></hp:run>",
                    "<hp:run charPrIDRef=\"0\"><hp:t></hp:t></hp:run>"]
        {
            let result = try edited(Support.paragraph(run)) { try $0.insert("글", at: 0) }
            expect(result).to(equal(Support.text("글")), description: run)
        }
    }

    func testRemovingEverythingLeavesOneRun() throws {
        let result = try edited(Support.text("가나")) { try $0.remove(0 ..< 2, protection: .none) }
        expect(result) == Support.paragraph("<hp:run charPrIDRef=\"0\"/>")
    }

    func testEditingDropsLineCacheOnlyThere() throws {
        let cache = "<hp:linesegarray><hp:lineseg textpos=\"0\"/></hp:linesegarray>"
        let run = "<hp:run charPrIDRef=\"0\"><hp:t>가</hp:t></hp:run>"
        let result = try edited(Support.paragraph(run + cache)) { try $0.insert("나", at: 1) }
        expect(result) == Support.text("가나")
    }

    func testSplitCarriesMarkpenAcrossBothParagraphs() throws {
        let codec = try Support.codec()
        let xml = Support.text("a<hp:markpenBegin color=\"#FF0000\"/>bc<hp:markpenEnd/>d")
        let content = try codec.content(of: Data(xml.utf8))
        let parts = try content.split(at: 2, tailHeader: codec.headerForSplit(from: content.header))
        expect(Support.string(try codec.source(of: parts.head)))
            == Support.text("a<hp:markpenBegin color=\"#FF0000\"/>b<hp:markpenEnd/>")
        expect(Support.string(try codec.source(of: parts.tail)))
            == Support.text("<hp:markpenBegin color=\"#FF0000\"/>c<hp:markpenEnd/>d")
    }

    func testSplitAndAppendRoundTrip() throws {
        let codec = try Support.codec()
        let content = try codec.content(of: Data(Support.text("가나다").utf8))
        var parts = try content.split(at: 1, tailHeader: codec.headerForSplit(from: content.header))
        expect(Support.string(try codec.source(of: parts.head))) == Support.text("가")
        expect(Support.string(try codec.source(of: parts.tail))) == Support.text("나다")
        parts.head.append(parts.tail)
        let joined = try codec.source(of: parts.head)
        expect(Support.text(of: try codec.model(of: joined, isLast: true))) == "가나다"
    }

    func testSplitAtTheEndKeepsOneEmptyRun() throws {
        let codec = try Support.codec()
        let content = try codec.content(of: Data(Support.text("가").utf8))
        let parts = try content.split(at: 1, tailHeader: codec.headerForSplit(from: content.header))
        expect(Support.string(try codec.source(of: parts.tail)))
            == Support.paragraph("<hp:run charPrIDRef=\"0\"/>")
    }

    func testHeaderForSplitClearsBreaksAndIdentity() throws {
        let codec = try Support.codec()
        let header = Data("<hp:p id=\"77\" paraPrIDRef=\"0\" pageBreak=\"1\" columnBreak=\"1\" merged=\"0\">".utf8)
        expect(Support.string(try codec.headerForSplit(from: header)))
            == "<hp:p id=\"0\" paraPrIDRef=\"0\" pageBreak=\"0\" columnBreak=\"0\" merged=\"0\">"
        let bare = Data("<hp:p>".utf8)
        expect(try codec.headerForSplit(from: bare)) == bare
    }

    func testAdoptingStyleOfAnotherParagraph() throws {
        let codec = try Support.codec()
        let styled = Data("<hp:p id=\"1\" styleIDRef=\"4\">".utf8)
        let plain = Data("<hp:p id=\"2\">".utf8)
        expect(Support.string(try codec.header(plain, adoptingStyleOf: styled)))
            == "<hp:p id=\"2\" styleIDRef=\"4\">"
        expect(Support.string(try codec.header(styled, adoptingStyleOf: plain))) == "<hp:p id=\"1\">"
    }

    func testRemovingLineCacheKeepsTrailingBytesAndNestedCaches() throws {
        let codec = try Support.codec()
        let cache = "<hp:linesegarray><hp:lineseg/></hp:linesegarray>"
        let nested = "<hp:run><hp:tbl><hp:tr><hp:tc><hp:subList>"
            + Support.paragraph("<hp:run/>" + cache)
            + "</hp:subList></hp:tc></hp:tr></hp:tbl></hp:run>"
        // 되쓸 수 없는 문단(뒤에 주석이 붙음)에서도 캐시는 지울 수 있어야 한다.
        let xml = Support.paragraph(nested + cache) + "<!-- 끝 -->"
        expect(Support.string(try codec.removingLineCache(from: Data(xml.utf8))))
            == Support.paragraph(nested) + "<!-- 끝 -->"
    }

    /// `hp:`가 아닌 접두사를 쓰는 문서에서도 새 태그가 같은 이름공간에 속해야 한다.
    func testNewElementsUseTheDocumentsPrefix() throws {
        let section = Support.section(Support.firstParagraph + Support.text("가"))
            .replacingOccurrences(of: "hp:", with: "para:")
            .replacingOccurrences(of: ":hp=", with: ":para=")
        let source = try Support.source(Support.archive(section: section))
        let codec = source.paragraphCodec(for: .init())
        var content = try codec.content(of: source.section(at: 0).paragraphs[1])
        try content.insert("\t나", at: 1)
        expect(Support.string(try codec.source(of: content)))
            .to(contain("<para:t>가<para:tab/>나</para:t>"))

        // 모양이 다른 글자는 새 구간과 새 `hp:t`를 만든다.
        let header = HwpxArchiveFixture.headerXML.replacingOccurrences(
            of: "</hh:charProperties>", with: "<hh:charPr id=\"1\"/></hh:charProperties>"
        )
        let shaped = try Support.source(Support.archive(section: section, header: header))
            .paragraphCodec(for: .init())
        content = try shaped.content(of: source.section(at: 0).paragraphs[1])
        try content.insert("나", at: 1, charShapeId: 1)
        expect(Support.string(try shaped.source(of: content)))
            .to(contain("<para:run charPrIDRef=\"1\"><para:t>나</para:t></para:run>"))
    }

    func testDefaultNamespaceDocumentsHaveNoPrefix() throws {
        let paragraph = "xmlns=\"http://www.hancom.co.kr/hwpml/2011/paragraph\""
        let section = Support.section(Support.firstParagraph)
            .replacingOccurrences(of: "<hp:", with: "<")
            .replacingOccurrences(of: "</hp:", with: "</")
            .replacingOccurrences(of: "<hs:sec ", with: "<hs:sec \(paragraph) ")
        let source = try Support.source(Support.archive(section: section))
        let codec = source.paragraphCodec(for: .init())
        var content = try codec.content(of: source.section(at: 0).paragraphs[0])
        try content.insert("\t", at: content.length)
        expect(Support.string(try codec.source(of: content))).to(contain("<t>첫 문단<tab/></t>"))
    }

    /// 깨진 입력은 어디가 깨졌든 typed error로 끝나야 한다. 풀린다면 그대로 되써져야 한다.
    func testDamagedParagraphsNeverTrap() throws {
        let codec = try Support.codec()
        let source = [UInt8](host(
            Support.text("가&amp;<hp:tab/>\u{1F600}"), Support.text("<hp:markpenBegin/>b<hp:markpenEnd/>")
        ))
        let replacements: [UInt8] = [0x00, 0x20, 0x22, 0x26, 0x2F, 0x3C, 0x3E, 0x80, 0xFF]
        for offset in source.indices {
            var damaged = source
            damaged[offset] = replacements[offset % replacements.count]
            for bytes in [Data(damaged), Data(source[..<offset])] {
                do {
                    let content = try codec.content(of: bytes)
                    expect(try codec.source(of: content)) == bytes
                    _ = try codec.removingLineCache(from: bytes)
                    _ = try codec.cellParagraphs(in: bytes, control: 0, cell: 1)
                } catch {
                    expect(error is HwpEditError).to(beTrue(), description: "\(offset): \(error)")
                }
            }
        }
    }

    // MARK: 셀

    private let table = """
    <hp:run charPrIDRef="0"><hp:tbl id="1" rowCnt="1" colCnt="2"><hp:tr>\
    <hp:tc><hp:subList id="">%A</hp:subList><hp:cellAddr colAddr="0" rowAddr="0"/>\
    <hp:cellSpan colSpan="1" rowSpan="1"/></hp:tc>\
    <hp:tc><hp:subList id="">%B</hp:subList><hp:cellAddr colAddr="1" rowAddr="0"/>\
    <hp:cellSpan colSpan="1" rowSpan="1"/></hp:tc></hp:tr></hp:tbl></hp:run>
    """

    private func host(_ first: String, _ second: String) -> Data {
        Data(Support.paragraph(
            table.replacingOccurrences(of: "%A", with: first)
                .replacingOccurrences(of: "%B", with: second)
        ).utf8)
    }

    func testCellParagraphsAreSpliceable() throws {
        let codec = try Support.codec()
        let source = host(Support.text("a"), Support.text("b") + " \n" + Support.text("c"))
        let cell = try codec.cellParagraphs(in: source, control: 0, cell: 1)
        expect(cell.map(Support.string)) == [Support.text("b") + " \n", Support.text("c")]
        let replaced = try codec.replacingCellParagraphs(
            in: source, control: 0, cell: 1, with: [Data(Support.text("새").utf8)]
        )
        expect(replaced) == host(Support.text("a"), Support.text("새"))
        let model = try codec.model(of: replaced, isLast: true)
        guard case let .table(table)? = model.ctrlHeaderArray?.first else {
            return fail("expected a table")
        }
        expect(table.cellArray.map { $0.paragraphArray.map(Support.text(of:)) }) == [["a"], ["새"]]
    }

    func testCellAddressesOutsideTheTableThrow() throws {
        let codec = try Support.codec()
        let source = host(Support.text("a"), Support.text("b"))
        expect { try codec.cellParagraphs(in: source, control: 1, cell: 0) }
            .to(throwError(errorType: HwpEditError.self))
        expect { try codec.cellParagraphs(in: source, control: 0, cell: 2) }
            .to(throwError(errorType: HwpEditError.self))
        expect { try codec.cellParagraphs(in: source, control: -1, cell: 0) }
            .to(throwError(errorType: HwpEditError.self))
        expect { try codec.replacingCellParagraphs(in: source, control: 0, cell: 0, with: []) }
            .to(throwError(errorType: HwpEditError.self))
    }

    func testTablesInsideSwitchAreNotEditable() throws {
        let codec = try Support.codec()
        let plain = Support.string(host(Support.text("a"), Support.text("b")))
        expect { try codec.cellParagraphs(in: Data(plain.utf8), control: 0, cell: 0) }
            .notTo(throwError())
        // 표와 셀 사이 어느 단계가 분기에 걸려도 고르지 않은 쪽에 옛 내용이 남는다.
        let steps = [
            ("<hp:run charPrIDRef=\"0\"><hp:tbl ", "</hp:tbl></hp:run>"), ("<hp:tbl ", "</hp:tbl>"),
            ("<hp:tr>", "</hp:tr>"), ("<hp:tc>", "</hp:tc>"),
            ("<hp:subList id=\"\">", "</hp:subList>"),
            (Support.text("a"), ""),
        ]
        for (open, close) in steps {
            expect(plain).to(contain(open))
            let wrapped = close.isEmpty
                ? plain.replacingOccurrences(
                    of: open, with: "<hp:switch><hp:default>\(open)</hp:default></hp:switch>"
                )
                : plain.replacingOccurrences(of: open, with: "<hp:switch><hp:default>" + open)
                .replacingOccurrences(of: close, with: close + "</hp:default></hp:switch>")
            expect { try codec.cellParagraphs(in: Data(wrapped.utf8), control: 0, cell: 0) }
                .to(throwError(errorType: HwpEditError.self), description: open)
        }
    }
}
