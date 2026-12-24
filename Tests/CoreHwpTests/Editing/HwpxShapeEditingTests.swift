@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// `header.xml`에 더하는 글자·문단 모양.
final class HwpxShapeEditingTests: XCTestCase {
    private typealias Support = HwpxEditingSupport

    private struct Fixture {
        var data: Data
        var file: HwpFile
        var source: HwpxDocumentSource

        init(_ data: Data) throws {
            self.data = data
            file = try HwpFile(fromData: data, options: .viewer)
            source = try Support.source(data)
        }

        var charShapes: [HwpCharShape] {
            file.docInfo.idMappings.charShapeArray
        }

        var paraShapes: [HwpParaShape] {
            file.docInfo.idMappings.paraShapeArray
        }
    }

    /// `charPr` 하나만 다른 합성 문서.
    private func fixture(charPr: String, paraPr: String? = nil) throws -> Fixture {
        var header = HwpxArchiveFixture.headerXML.replacingOccurrences(
            of: "<hh:charPr id=\"0\" height=\"1000\" textColor=\"#000000\"/>", with: charPr
        )
        if let paraPr {
            header = header.replacingOccurrences(
                of: "<hh:paraPr id=\"0\"><hh:align horizontal=\"JUSTIFY\"/></hh:paraPr>",
                with: paraPr
            )
        }
        return try Fixture(Support.archive(section: HwpxArchiveFixture.sectionXML, header: header))
    }

    /// 0번 모양에 바꿈을 적용해 더해진 정의. 더하지 않았으면 nil.
    private func added(
        _ change: HwpCharShapeChange, to charPr: String
    ) throws -> String? {
        let fixture = try fixture(charPr: charPr)
        var shapes = HwpAppendedShapes()
        let result = try fixture.source.charShape(
            applying: change, to: 0, model: fixture.charShapes[0], shapes: &shapes
        )
        expect(result.id) == shapes.charShapes.count
        return shapes.charShapes.first.map(Support.string)
    }

    // MARK: 저장까지

    func testCharShapeChangesSurviveSavingInEveryFixture() throws {
        let change = HwpCharShapeChange(
            isBold: true, isItalic: true, isUnderlined: true, isStruckThrough: true,
            baseSize: 2350, textColor: HwpColor(18, 52, 86)
        )
        for (id, data) in try Support.documents() {
            let fixture = try Fixture(data)
            var shapes = HwpAppendedShapes()
            let base = fixture.charShapes.count
            let result = try fixture.source.charShape(
                applying: change, to: 0, model: fixture.charShapes[0], shapes: &shapes
            )
            expect(result.id).to(equal(base), description: id)

            let codec = fixture.source.paragraphCodec(for: shapes)
            var section = try fixture.source.section(at: 0)
            let index = section.paragraphs.count - 1
            var content = try codec.content(of: section.paragraphs[index])
            try content.insert("새 모양", at: content.length, charShapeId: result.id)
            section.paragraphs[index] = try codec.source(of: content)
            let saved = try Fixture(fixture.source.fileData(sections: [0: section], shapes: shapes))

            expect(Array(saved.charShapes[..<base]) == fixture.charShapes)
                .to(beTrue(), description: id)
            expect(saved.charShapes.count).to(equal(base + 1), description: id)
            let shape = try XCTUnwrap(saved.charShapes.last)
            expect(shape == result.model).to(beTrue(), description: id)
            expect(shape.property.isBold && shape.property.isItalic).to(beTrue(), description: id)
            expect(shape.property.underlineType).notTo(equal(HwpUnderlineType.none), description: id)
            expect(shape.property.strikethrough).notTo(equal(0), description: id)
            expect(shape.baseSize) == 2350
            expect(shape.faceColor) == HwpColor(18, 52, 86)
            // 바꾸지 않은 것은 그대로다.
            expect(shape.faceId) == fixture.charShapes[0].faceId
            expect(saved.paraShapes == fixture.paraShapes).to(beTrue(), description: id)
            let paragraph = saved.file.sectionArray[0].paragraph[index]
            expect(paragraph.paraCharShape.shapeId).to(contain(UInt32(base)), description: id)

            // 더한 정의와 개수 말고는 header가 그대로다.
            let before = try Support.entries(of: data)[fixture.source.headerName] ?? Data()
            let after = try Support.entries(of: saved.data)[saved.source.headerName] ?? Data()
            let restored = Support.string(after)
                .replacingOccurrences(of: Support.string(shapes.charShapes[0]), with: "")
                .replacingOccurrences(
                    of: "<hh:charProperties itemCnt=\"\(base + 1)\"",
                    with: "<hh:charProperties itemCnt=\"\(base)\""
                )
            expect(restored == Support.string(before)).to(beTrue(), description: id)
        }
    }

    func testParagraphAlignmentsSurviveSaving() throws {
        let fixture = try Fixture(Support.document("noori"))
        let base = fixture.paraShapes.count
        for alignment in HwpParagraphAlignment.allCases {
            var shapes = HwpAppendedShapes()
            let result = try fixture.source.paraShape(
                applying: alignment, to: 0, model: fixture.paraShapes[0], shapes: &shapes
            )
            expect(result.model.property1 >> 2 & 7) == alignment.rawValue
            let codec = fixture.source.paragraphCodec(for: shapes)
            var section = try fixture.source.section(at: 0)
            var content = try codec.content(of: section.paragraphs[2])
            content.paraShapeId = result.id
            section.paragraphs[2] = try codec.source(of: content)
            let saved = try Fixture(fixture.source.fileData(sections: [0: section], shapes: shapes))
            let paragraph = saved.file.sectionArray[0].paragraph[2]
            expect(Int(paragraph.paraHeader.paraShapeId)) == result.id
            expect(saved.paraShapes[result.id] == result.model).to(beTrue())
            expect(saved.paraShapes.count) == base + shapes.paraShapes.count
            // 여백·줄 간격은 `hp:switch`의 두 표현이 모두 남아야 한다.
            for definition in shapes.paraShapes.map(Support.string) {
                expect(definition.components(separatedBy: "<hh:margin>").count) == 3
            }
        }
    }

    // MARK: 정의 고치기

    func testMissingChildrenAreInsertedInSchemaOrder() throws {
        let change = HwpCharShapeChange(
            isBold: true, isItalic: true, isUnderlined: true, isStruckThrough: true
        )
        expect(try self.added(change, to: "<hh:charPr id=\"0\" height=\"1000\"/>")) == """
        <hh:charPr id="1" height="1000"><hh:italic/><hh:bold/>\
        <hh:underline type="BOTTOM" shape="SOLID" color="#000000"/>\
        <hh:strikeout shape="SOLID" color="#000000"/></hh:charPr>
        """
        let partial = "<hh:charPr id=\"0\"><hh:offset hangul=\"0\"/><hh:outline type=\"NONE\"/></hh:charPr>"
        expect(try self.added(change, to: partial)) == """
        <hh:charPr id="1"><hh:offset hangul="0"/><hh:italic/><hh:bold/>\
        <hh:underline type="BOTTOM" shape="SOLID" color="#000000"/>\
        <hh:strikeout shape="SOLID" color="#000000"/><hh:outline type="NONE"/></hh:charPr>
        """
    }

    func testTurningOffRemovesOnlyTheFlag() throws {
        let charPr = "<hh:charPr id=\"0\"><hh:italic/><hh:bold/>"
            + "<hh:underline type=\"TOP\" shape=\"DASH\" color=\"#FF0000\"/>"
            + "<hh:strikeout shape=\"DOUBLE_SLIM\" color=\"#00FF00\"/></hh:charPr>"
        expect(try self.added(HwpCharShapeChange(isBold: false), to: charPr))
            == charPr.replacingOccurrences(of: "id=\"0\"", with: "id=\"1\"")
            .replacingOccurrences(of: "<hh:bold/>", with: "")
        expect(try self.added(
            HwpCharShapeChange(isUnderlined: false, isStruckThrough: false), to: charPr
        )) == charPr.replacingOccurrences(of: "id=\"0\"", with: "id=\"1\"")
            .replacingOccurrences(of: "TOP", with: "NONE")
            .replacingOccurrences(of: "DOUBLE_SLIM", with: "NONE")
        // 하나라도 남으면 꺼지지 않는다.
        let repeated = "<hh:charPr id=\"0\"><hh:bold/><hh:underline type=\"NONE\"/><hh:bold/></hh:charPr>"
        expect(try self.added(HwpCharShapeChange(isBold: false), to: repeated))
            == "<hh:charPr id=\"1\"><hh:underline type=\"NONE\"/></hh:charPr>"
    }

    /// 밑줄 종류 `CENTER`는 취소선이다. 이 꼴을 벗어날 때 모양과 색은 취소선에 남는다.
    func testCenterUnderlineIsAStrikethrough() throws {
        func charPr(_ id: Int, underline: String, strikeout: String) -> String {
            "<hh:charPr id=\"\(id)\"><hh:underline \(underline)/><hh:strikeout \(strikeout)/></hh:charPr>"
        }
        let none = "shape=\"NONE\" color=\"#00FFFF\""
        let center = charPr(
            0, underline: "type=\"CENTER\" shape=\"DASH_DOT\" color=\"#FF00FF\"", strikeout: none
        )
        func underline(_ type: String) -> String {
            "type=\"\(type)\" shape=\"SOLID\" color=\"#000000\""
        }
        let struck = "shape=\"DASH_DOT\" color=\"#FF00FF\""
        for (isUnderlined, isStruck, expected) in [
            (true, nil, (underline("BOTTOM"), struck)),
            (true, true, (underline("BOTTOM"), struck)),
            (true, false, (underline("BOTTOM"), none)),
            (nil, false, (underline("NONE"), none)),
            (false, false, (underline("NONE"), none)),
        ] as [(Bool?, Bool?, (String, String))] {
            let change = HwpCharShapeChange(isUnderlined: isUnderlined, isStruckThrough: isStruck)
            expect(try self.added(change, to: center))
                == charPr(1, underline: expected.0, strikeout: expected.1)
        }
        for (isUnderlined, isStruck) in [(false, true), (false, nil), (nil, true)] as [(Bool?, Bool?)] {
            let change = HwpCharShapeChange(isUnderlined: isUnderlined, isStruckThrough: isStruck)
            expect(try self.added(change, to: center)).to(beNil())
        }
        // 취소선 요소가 없는 저장본
        let bare = "<hh:charPr id=\"0\"><hh:underline type=\"CENTER\" color=\"#FF0000\"/></hh:charPr>"
        expect(try self.added(HwpCharShapeChange(isUnderlined: true), to: bare)) == "<hh:charPr id=\"1\">"
            + "<hh:underline type=\"BOTTOM\" color=\"#000000\" shape=\"SOLID\"/>"
            + "<hh:strikeout shape=\"SOLID\" color=\"#FF0000\"/></hh:charPr>"
    }

    func testChangesAlreadyInEffectAddNothing() throws {
        let charPr = "<hh:charPr id=\"0\" height=\"1000\" textColor=\"#ff00aa\"><hh:bold/>"
            + "<hh:underline type=\"TOP\" shape=\"DASH\" color=\"#FF0000\"/>"
            + "<hh:strikeout shape=\"3D\" color=\"#000000\"/></hh:charPr>"
        let change = HwpCharShapeChange(
            isBold: true, isItalic: false, isUnderlined: true, isStruckThrough: true,
            baseSize: 1000, textColor: HwpColor(255, 0, 170)
        )
        expect(try self.added(change, to: charPr)).to(beNil())
    }

    func testEqualDefinitionsAreReused() throws {
        let fixture = try fixture(charPr: "<hh:charPr id=\"7\"><hh:bold/></hh:charPr>"
            + "<hh:charPr id=\"3\"></hh:charPr>")
        var shapes = HwpAppendedShapes()
        // 원본에 있던 정의
        let plain = try fixture.source.charShape(
            applying: HwpCharShapeChange(isBold: false), to: 0,
            model: fixture.charShapes[0], shapes: &shapes
        )
        expect(plain.id) == 1
        expect(shapes.isEmpty).to(beTrue())
        // 이번 편집에서 더한 정의
        let first = try fixture.source.charShape(
            applying: HwpCharShapeChange(baseSize: 900), to: 0,
            model: fixture.charShapes[0], shapes: &shapes
        )
        let second = try fixture.source.charShape(
            applying: HwpCharShapeChange(baseSize: 900), to: 0,
            model: fixture.charShapes[0], shapes: &shapes
        )
        expect([first.id, second.id]) == [2, 2]
        expect(shapes.charShapes.map(Support.string))
            == ["<hh:charPr id=\"8\" height=\"900\"><hh:bold/></hh:charPr>"]
        // 더한 모양을 바탕으로 또 바꿀 수 있다.
        let third = try fixture.source.charShape(
            applying: HwpCharShapeChange(isItalic: true), to: 2, model: second.model, shapes: &shapes
        )
        expect(third.id) == 3
        expect(third.model.baseSize) == 900
        expect(third.model.property.isBold && third.model.property.isItalic).to(beTrue())
        expect(Support.string(shapes.charShapes[1])).to(contain("id=\"9\""))
    }

    /// 개수가 틀리면 개수만큼만 읽는 프로그램에서 더한 모양이 빠진다.
    func testItemCountsFollowTheAddedDefinitions() throws {
        let fixture = try fixture(charPr: "<hh:charPr id=\"0\"/>")
        var shapes = HwpAppendedShapes()
        for size in [Int32(900), 800] {
            _ = try fixture.source.charShape(
                applying: HwpCharShapeChange(baseSize: size), to: 0,
                model: fixture.charShapes[0], shapes: &shapes
            )
        }
        _ = try fixture.source.paraShape(
            applying: .center, to: 0, model: fixture.paraShapes[0], shapes: &shapes
        )
        let saved = try fixture.source.fileData(sections: [:], shapes: shapes)
        let header = try Support.string(XCTUnwrap(Support.entries(of: saved)["Contents/header.xml"]))
        expect(header).to(contain("<hh:charProperties itemCnt=\"3\"><hh:charPr id=\"0\"/>"))
        expect(header).to(contain("<hh:paraProperties itemCnt=\"2\"><hh:paraPr id=\"0\">"))
        expect(header).to(contain("<hh:styles itemCnt=\"1\">"))
    }

    /// 같은 id가 둘이면 참조는 앞의 정의로 읽힌다. 뒤의 정의는 내용이 같아도 쓸 수 없다.
    func testDefinitionsHiddenByADuplicateIdAreNotReused() throws {
        let fixture = try fixture(charPr: "<hh:charPr id=\"0\"></hh:charPr>"
            + "<hh:charPr id=\"1\"><hh:italic/></hh:charPr><hh:charPr id=\"1\"><hh:bold/></hh:charPr>")
        var shapes = HwpAppendedShapes()
        let bold = try fixture.source.charShape(
            applying: HwpCharShapeChange(isBold: true), to: 0,
            model: fixture.charShapes[0], shapes: &shapes
        )
        expect(bold.id) == 3
        expect(shapes.charShapes.map(Support.string))
            == ["<hh:charPr id=\"2\"><hh:bold/></hh:charPr>"]
        let codec = fixture.source.paragraphCodec(for: shapes)
        var content = try codec.content(of: Data(Support.text("가").utf8))
        try content.setCharShapes(in: 0 ..< 1, includesEnd: true) { _ in 2 }
        expect { try codec.source(of: content) }.to(throwError(errorType: HwpEditError.self))
    }

    /// 읽기 경로가 `hp:switch`를 풀어 센 모양은 바이트에서 센 번호와 어긋난다.
    func testConditionalFamiliesAreReadOnly() throws {
        let fixture = try fixture(charPr: "<hh:charPr id=\"0\"/>"
            + "<hp:switch xmlns:hp=\"http://www.hancom.co.kr/hwpml/2011/paragraph\"><hp:default>"
            + "<hh:charPr id=\"1\"/></hp:default></hp:switch><hh:charPr id=\"2\"/>")
        expect(fixture.charShapes.count) == 3
        expect(try fixture.source.readOnlyReason(for: fixture.file))
            == .unsupportedStructure("shape definitions differ from the model")
    }

    func testAlignmentIsAddedWhenMissing() throws {
        let fixture = try fixture(
            charPr: "<hh:charPr id=\"0\"/>",
            paraPr: "<hh:paraPr id=\"0\"><hh:heading type=\"NONE\"/></hh:paraPr>"
        )
        var shapes = HwpAppendedShapes()
        _ = try fixture.source.paraShape(
            applying: .center, to: 0, model: fixture.paraShapes[0], shapes: &shapes
        )
        expect(shapes.paraShapes.map(Support.string)) == ["""
        <hh:paraPr id="1"><hh:align horizontal="CENTER" vertical="BASELINE"/>\
        <hh:heading type="NONE"/></hh:paraPr>
        """]
        shapes = HwpAppendedShapes()
        let same = try fixture.source.paraShape(
            applying: .justify, to: 0, model: fixture.paraShapes[0], shapes: &shapes
        )
        expect(same.id) == 0
        expect(same.model) == fixture.paraShapes[0]
        expect(shapes.isEmpty).to(beTrue())
    }

    func testConditionalDefinitionsAreRefused() throws {
        let condition = { (inner: String) in
            "<hp:switch xmlns:hp=\"http://www.hancom.co.kr/hwpml/2011/paragraph\"><hp:default>"
                + "\(inner)</hp:default></hp:switch>"
        }
        let fixture = try fixture(
            charPr: "<hh:charPr id=\"0\">\(condition("<hh:bold/>"))</hh:charPr>",
            paraPr: "<hh:paraPr id=\"0\">\(condition("<hh:align horizontal=\"LEFT\"/>"))</hh:paraPr>"
        )
        var shapes = HwpAppendedShapes()
        expect {
            try fixture.source.charShape(
                applying: HwpCharShapeChange(isBold: false), to: 0,
                model: fixture.charShapes[0], shapes: &shapes
            )
        }.to(throwError(errorType: HwpEditError.self))
        expect {
            try fixture.source.paraShape(
                applying: .center, to: 0, model: fixture.paraShapes[0], shapes: &shapes
            )
        }.to(throwError(errorType: HwpEditError.self))
        expect(shapes.isEmpty).to(beTrue())
    }

    func testUnknownShapesThrow() throws {
        let fixture = try fixture(charPr: "<hh:charPr id=\"0\"/>")
        var shapes = HwpAppendedShapes()
        for id in [-1, 1, 65536] {
            expect {
                try fixture.source.charShape(
                    applying: HwpCharShapeChange(isBold: true), to: id,
                    model: fixture.charShapes[0], shapes: &shapes
                )
            }.to(throwError(errorType: HwpEditError.self))
        }
        // 정의가 없는 모양을 쓰는 문단은 되쓰지 않는다 — 0번 모양으로 읽히게 된다.
        let codec = fixture.source.paragraphCodec(for: shapes)
        var content = try codec.content(of: Data(Support.text("가").utf8))
        try content.insert("나", at: 1, charShapeId: 5)
        expect { try codec.source(of: content) }.to(throwError(errorType: HwpEditError.self))
    }

    /// 실물의 charPr id는 순번과 어긋날 수 있다. 참조는 번호가 아니라 id로 써야 한다.
    func testReferencesUseIdsNotOffsets() throws {
        let fixture = try fixture(charPr: "<hh:charPr id=\"0\"/><hh:charPr id=\"40\"><hh:bold/></hh:charPr>")
        let codec = fixture.source.paragraphCodec(for: .init())
        var content = try codec.content(of: Data(Support.text("가").utf8))
        try content.insert("나", at: 1, charShapeId: 1)
        // 문단 끝 문자의 모양은 그대로라 빈 구간이 뒤에 남는다.
        expect(Support.string(try codec.source(of: content))) == Support.paragraph(
            "<hp:run charPrIDRef=\"0\"><hp:t>가</hp:t></hp:run>"
                + "<hp:run charPrIDRef=\"40\"><hp:t>나</hp:t></hp:run><hp:run charPrIDRef=\"0\"/>"
        )
    }

    /// 한 구간 일부의 모양만 바꾸면 그 구간의 다른 속성은 이어받는다.
    func testChangingPartOfARunSplitsIt() throws {
        let fixture = try fixture(charPr: "<hh:charPr id=\"0\"/><hh:charPr id=\"1\"><hh:bold/></hh:charPr>")
        let codec = fixture.source.paragraphCodec(for: .init())
        let xml = Support.paragraph("<hp:run charPrIDRef=\"0\" charTcId=\"0\"><hp:t>가나다</hp:t></hp:run>")
        var content = try codec.content(of: Data(xml.utf8))
        try content.setCharShapes(in: 1 ..< 2, includesEnd: false) { _ in 1 }
        expect(Support.string(try codec.source(of: content))) == Support.paragraph(
            "<hp:run charPrIDRef=\"0\" charTcId=\"0\"><hp:t>가</hp:t></hp:run>"
                + "<hp:run charPrIDRef=\"1\" charTcId=\"0\"><hp:t>나</hp:t></hp:run>"
                + "<hp:run charPrIDRef=\"0\" charTcId=\"0\"><hp:t>다</hp:t></hp:run>"
        )
        // 문단 끝 모양만 다르면 빈 구간으로 남는다.
        content = try codec.content(of: Data(Support.text("가").utf8))
        try content.setCharShapes(in: 1 ..< 1, includesEnd: true) { _ in 1 }
        expect(Support.string(try codec.source(of: content))) == Support.paragraph(
            "<hp:run charPrIDRef=\"0\"><hp:t>가</hp:t></hp:run><hp:run charPrIDRef=\"1\"/>"
        )
    }
}
