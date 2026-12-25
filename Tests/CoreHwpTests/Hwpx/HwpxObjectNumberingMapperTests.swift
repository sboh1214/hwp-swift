@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 해석하지 않은 개체가 그림·표·수식 번호에 미치는 몫. 기대값은 한글 12.30으로 합성 HWPX를 그려 읽은
/// 캡션 번호와 같다 (`HwpxObjectNumberingMapper`).
final class HwpxObjectNumberingMapperTests: XCTestCase {
    private func steps(
        _ xml: String, options: HwpLoadOptions = .default
    ) throws -> [HwpObjectNumberingStep] {
        let section = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody + """
            <hp:p paraPrIDRef="4" styleIDRef="0"><hp:run charPrIDRef="7">\(xml)</hp:run></hp:p>
            """, options: options
        )
        let controls = try XCTUnwrap(section.paragraph.last?.ctrlHeaderArray)
        guard controls.count == 1, case let .notImplemented(header) = controls[0] else {
            fail("not an uninterpreted object: \(controls)")
            return []
        }
        return header.numberingSteps
    }

    private static func text(_ content: String) -> String {
        """
        <hp:drawText><hp:subList><hp:p paraPrIDRef="4"><hp:run charPrIDRef="7">\(content)\
        </hp:run></hp:p></hp:subList></hp:drawText>
        """
    }

    private static let table = #"<hp:tbl numberingType="TABLE"><hp:tr/></hp:tbl>"#
    private static let newNumber = #"<hp:ctrl><hp:newNum num="7" numType="PICTURE"/></hp:ctrl>"#

    func testObjectCountsBeforeItsTextAndItsCaptionComesLast() throws {
        let caption = """
        <hp:caption side="BOTTOM"><hp:subList><hp:p><hp:run>\(Self.newNumber)</hp:run></hp:p>\
        </hp:subList></hp:caption>
        """
        expect(try self.steps("""
        <hp:rect numberingType="PICTURE">\(caption)\(Self.text(Self.table))</hp:rect>
        """)) == [.object(.figure), .object(.table), .newNumber(.picture, 7)]
    }

    /// 번호 종류가 없는 도형은 세지 않지만 그 안의 표는 센다.
    func testObjectWithoutACategoryStillCountsItsContent() throws {
        expect(try self.steps("<hp:rect numberingType=\"NONE\">\(Self.text(Self.table))</hp:rect>"))
            == [.object(.table)]
        expect(try self.steps(#"<hp:line numberingType="NONE"/>"#)).to(beEmpty())
        expect(try self.steps(#"<hp:equation numberingType="EQUATION"/>"#))
            == [.object(.equation)]
    }

    /// 묶음 개체는 하나로 센다 — 묶인 도형이 아니라 그 글 안의 표만 따로 센다.
    func testGroupCountsOnce() throws {
        expect(try self.steps("""
        <hp:container numberingType="PICTURE"><hp:rect numberingType="PICTURE">\(Self.text(Self.table))\
        </hp:rect><hp:pic numberingType="PICTURE"/><hp:container numberingType="PICTURE">\
        <hp:ellipse numberingType="PICTURE"/></hp:container></hp:container>
        """)) == [.object(.figure), .object(.table)]
    }

    /// 표의 칸 안에 있는 개체도 센다.
    func testObjectsInTableCellsAreCounted() throws {
        let nested = """
        <hp:tbl numberingType="TABLE"><hp:tr><hp:tc><hp:subList><hp:p><hp:run>\(Self.table)\
        \(Self.newNumber)</hp:run></hp:p></hp:subList></hp:tc></hp:tr></hp:tbl>
        """
        expect(try self.steps("<hp:rect numberingType=\"NONE\">\(Self.text(nested))</hp:rect>"))
            == [.object(.table), .object(.table), .newNumber(.picture, 7)]
    }

    /// 본문이 읽지 않는 요소에 싸인 것은 번호를 바꾸지 않는다.
    func testContentOfUnknownElementsIsNotCounted() throws {
        let content = Self.table + #"<hp:newNum num="7" numType="PICTURE"/>"#
        for wrapped in [
            "<x:ctrl xmlns:x=\"urn:other\">\(content)</x:ctrl>", "<hp:unheard>\(content)</hp:unheard>",
        ] {
            expect(try self.steps(
                "<hp:rect numberingType=\"NONE\">\(wrapped)\(Self.text(wrapped))</hp:rect>"
            )).to(beEmpty(), description: wrapped)
        }
    }

    /// 아는 요소라도 본문이 읽는 자리에 있을 때만 센다.
    func testMisplacedElementsAreNotCounted() throws {
        let content = Self.table + #"<hp:newNum num="7" numType="PICTURE"/>"#
        let list = "<hp:subList><hp:p><hp:run>\(content)</hp:run></hp:p></hp:subList>"
        let counted: [HwpObjectNumberingStep] = [.object(.table), .newNumber(.picture, 7)]
        for (text, expected) in [
            (list, counted),
            ("<hp:subList><hp:p><hp:run><hp:ctrl>\(content)</hp:ctrl></hp:run></hp:p></hp:subList>", counted),
            (content, []),
            ("<hp:subList>\(content)</hp:subList>", []),
            ("<hp:subList><hp:p>\(content)</hp:p></hp:subList>", []),
            ("<hp:subList><hp:p><hp:ctrl>\(content)</hp:ctrl></hp:p></hp:subList>", []),
            ("<hp:p><hp:run>\(content)</hp:run></hp:p>", []),
            ("<hp:subList><hp:run>\(content)</hp:run></hp:subList>", []),
            // 글은 첫 목록에만 있다.
            ("<hp:subList/>\(list)", []),
            ("<hp:subList><hp:p><hp:run><hp:tbl numberingType=\"NONE\">\(list)</hp:tbl></hp:run></hp:p>"
                + "</hp:subList>", []),
            ("<hp:subList><hp:p><hp:run><hp:ctrl><hp:footNote><hp:p><hp:run>\(content)</hp:run></hp:p>"
                + "</hp:footNote></hp:ctrl></hp:run></hp:p></hp:subList>", []),
            ("<hp:subList><hp:p><hp:run><hp:ctrl><hp:footNote>\(list)</hp:footNote></hp:ctrl></hp:run></hp:p>"
                + "</hp:subList>", counted),
        ] {
            expect(try self.steps(
                "<hp:rect numberingType=\"NONE\"><hp:drawText>\(text)</hp:drawText></hp:rect>"
            )).to(equal(expected), description: text)
        }
        expect(try self.steps("<hp:rect numberingType=\"NONE\">\(content)\(list)</hp:rect>")).to(beEmpty())
    }

    /// 호출자가 정한 깊이까지만 내려간다. 글 목록과 묶음이 한 겹씩이다.
    func testNestingLimitBoundsTheTraversal() throws {
        let inner = Self.text(Self.table + Self.newNumber).replacingOccurrences(of: "drawText", with: "tc")
        let nested = "<hp:tbl numberingType=\"TABLE\"><hp:tr>\(inner)</hp:tr></hp:tbl>"
        let grouped = "<hp:container numberingType=\"NONE\"><hp:rect>\(Self.text(Self.table))</hp:rect>"
            + "</hp:container>"
        for (depth, content, expected) in [
            (1, nested, [.object(.table)]),
            (2, nested, [.object(.table), .object(.table), .newNumber(.picture, 7)]),
            (2, grouped, []), (3, grouped, [.object(.table)]),
        ] as [(Int, String, [HwpObjectNumberingStep])] {
            let options = HwpLoadOptions(readLimits: HwpReadLimits(maxNestingDepth: depth))
            expect(try self.steps(
                "<hp:rect numberingType=\"NONE\">\(Self.text(content))</hp:rect>", options: options
            )).to(equal(expected), description: "\(depth)")
        }
    }

    /// 메모의 글과 낯선 이름공간의 요소는 개체가 아니다.
    func testMemoTextAndForeignElementsAreNotCounted() throws {
        let memo = "<hp:ctrl><hp:fieldBegin type=\"MEMO\"><hp:subList><hp:p><hp:run>\(Self.table)</hp:run>"
            + "</hp:p></hp:subList></hp:fieldBegin></hp:ctrl>"
        let foreign = #"<x:tbl xmlns:x="urn:other" numberingType="TABLE"/>"#
        expect(try self.steps("<hp:rect numberingType=\"NONE\">\(Self.text(memo + foreign))</hp:rect>"))
            .to(beEmpty())
    }
}
