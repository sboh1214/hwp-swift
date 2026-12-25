@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 다른 프로그램이 저장한 것 같은 `.hwpx`를 고쳐 저장한다.
final class HwpxVariantEditingTests: XCTestCase {
    private typealias Support = HwpxEditingSupport

    private func sectionText(_ document: HwpEditableDocument) throws -> String {
        try Support.string(EditableDocumentSupport.unwrapped(
            Support.entries(of: document.verifiedFileData())["Contents/section0.xml"]
        ))
    }

    private func at(_ paragraph: Int) -> HwpEditRange {
        HwpEditRange(caret: HwpEditPosition(
            path: HwpEditPath(section: 0, paragraph: paragraph), offset: 0
        ))
    }

    // MARK: 글자 구간이 없는 문단

    /// 빈 표 칸을 `hp:run` 없이 저장하는 문서가 있다. 글자가 들어올 때만 구간을 만든다.
    func testParagraphWithoutRuns() throws {
        let empty = Support.paragraph("")
        let data = Support.archive(section: Support.section(
            Support.firstParagraph + empty + Support.text("뒤")
        ))
        var document = try HwpEditableDocument(data: data)
        expect(document.readOnlyReason).to(beNil())
        expect(try document.verifiedFileData()) == data

        try document.replace(at(1), with: "가")
        expect(try self.sectionText(document)).to(contain(
            Support.paragraph("<hp:run charPrIDRef=\"0\"><hp:t>가</hp:t></hp:run>")
        ))
        try EditableDocumentSupport.checkSaved(document, "글자 넣기")
        while document.undo() != nil {}
        expect(try document.verifiedFileData()) == data

        // 정렬만 바꾸면 구간은 생기지 않는다.
        try document.applyAlignment(.center, in: at(1))
        expect(try self.sectionText(document)).to(contain("styleIDRef=\"0\"></hp:p>"))
        try EditableDocumentSupport.checkSaved(document, "정렬")
        // 빈 문단의 글자 모양은 문단 끝 문자의 모양이라 구간이 있어야 적을 수 있다.
        try document.applyCharShape(HwpCharShapeChange(isBold: true), in: at(1))
        expect(document.charFormat(in: self.at(1))?.isBold) == true
        try EditableDocumentSupport.checkSaved(document, "굵게")
        // 앞 문단과 합쳐도 앞 문단의 글자는 그대로다.
        try document.replace(HwpEditRange(
            start: HwpEditPosition(path: at(0).start.path, offset: 12), end: at(1).start
        ), with: "")
        expect(document.file.sectionArray[0].paragraph.count) == 2
        try EditableDocumentSupport.checkSaved(document, "합치기")
    }

    // MARK: 새 모양의 번호

    /// 정의가 없는 번호를 가리키는 문서에서 새 모양이 그 번호를 받으면 고치지 않은 곳이 바뀐다.
    func testNewShapesAvoidReferencedIdentifiers() throws {
        let header = HwpxArchiveFixture.headerXML.replacingOccurrences(
            of: "paraPrIDRef=\"0\" charPrIDRef=\"0\" nextStyleIDRef",
            with: "paraPrIDRef=\"1\" charPrIDRef=\"1\" nextStyleIDRef"
        )
        let other = "<hp:p id=\"0\" paraPrIDRef=\"2\" styleIDRef=\"0\">"
            + "<hp:run charPrIDRef=\"2\"><hp:t>고치지 않은 문단</hp:t></hp:run></hp:p>"
        var document = try HwpEditableDocument(data: Support.archive(
            section: Support.section(Support.firstParagraph + other), header: header
        ))
        let range = document.paragraphRange(at: at(0).start.path)
        try document.applyCharShape(HwpCharShapeChange(isBold: true), in: range)
        try document.applyAlignment(.center, in: range)
        try EditableDocumentSupport.checkSaved(document, "새 모양")

        let saved = try HwpFile(fromData: document.verifiedFileData())
        let untouched = saved.sectionArray[0].paragraph[1]
        expect(untouched.paraHeader.paraShapeId) == 0
        expect(untouched.paraCharShape.shapeId) == [0]
        expect(try self.sectionText(document)).to(contain("paraPrIDRef=\"3\""))
        expect(try self.sectionText(document)).to(contain("charPrIDRef=\"3\""))
    }

    // MARK: 스타일이 참조 범위를 넘는 문서

    /// 모델에 담지 못한 스타일이 있어도 편집할 수 있고, 저장본에는 그 스타일이 그대로 있다.
    func testMoreStylesThanTheModelCanRefer() throws {
        let styles = (0 ..< 300).map {
            "<hh:style id=\"\($0)\" type=\"PARA\" name=\"s\($0)\" engName=\"\" paraPrIDRef=\"0\" "
                + "charPrIDRef=\"0\" nextStyleIDRef=\"\($0)\"/>"
        }.joined()
        let header = HwpxArchiveFixture.headerXML.replacingOccurrences(
            of: #"<hh:styles itemCnt="1">.*</hh:styles>"#,
            with: "<hh:styles itemCnt=\"300\">\(styles)</hh:styles>", options: .regularExpression
        )
        let data = Support.archive(section: Support.section(
            Support.firstParagraph + "<hp:p id=\"0\" paraPrIDRef=\"0\" styleIDRef=\"299\">"
                + "<hp:run charPrIDRef=\"0\"><hp:t>글</hp:t></hp:run></hp:p>"
        ), header: header)
        expect { try HwpFile(fromData: data) }.to(throwError())

        let viewed = try HwpFile(fromData: data, options: .viewer)
        expect(viewed.docInfo.idMappings.styleArray.count) == 256
        expect(viewed.docInfo.idMappings.styleArray[255].nextId) == 255
        expect(viewed.sectionArray[0].paragraph[1].paraHeader.paraStyleId) == 0

        var document = try HwpEditableDocument(data: data)
        expect(document.readOnlyReason).to(beNil())
        try document.replace(at(1), with: "가")
        try document.applyCharShape(HwpCharShapeChange(isBold: true), in: at(1))
        let saved = try document.verifiedFileData()
        expect(try self.sectionText(document)).to(contain("styleIDRef=\"299\""))
        let savedHeader = try EditableDocumentSupport.unwrapped(
            Support.entries(of: saved)["Contents/header.xml"]
        )
        expect(Support.string(savedHeader)).to(contain("name=\"s299\""))
    }
}
