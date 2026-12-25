@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 지운 글자가 되돌아올 때 원래 모양을 찾아 주는지 본다.
final class HwpDeletedTextTests: XCTestCase {
    private func deleted(_ text: String, _ shapeIds: [UInt32]) -> HwpDeletedText {
        HwpDeletedText(units: Array(text.utf16), shapeIds: shapeIds)
    }

    private func pieces(_ list: (String, UInt32)...) -> [HwpDeletedText.Piece] {
        list.map { HwpDeletedText.Piece(text: $0.0, shapeId: $0.1) }
    }

    func testSameTextGetsItsOwnShapesBack() {
        var memory = deleted("가나다", [1, 1, 2])
        let first = memory.match("가")
        expect(first.pieces) == pieces(("가", 1))
        expect(first.rest) == ""
        expect(memory.nextShapeId) == 1
        let second = memory.match("나다라")
        expect(second.pieces) == pieces(("나", 1), ("다", 2))
        expect(second.rest) == "라"
        expect(memory.nextShapeId).to(beNil())
    }

    func testTheFirstDifferentCharacterTakesTheShapeOfItsPlace() {
        var memory = deleted("0ㄱx", [1, 2, 3])
        let result = memory.match("0가나")
        expect(result.pieces) == pieces(("0", 1), ("가나", 2))
        expect(result.rest) == ""
        // 달라진 뒤로는 지운 글자와 견줄 수 없다.
        expect(memory.nextShapeId).to(beNil())
    }

    func testSurrogatePairsStayTogether() {
        var memory = deleted("\u{1F600}가", [1, 1, 2])
        expect(memory.match("\u{1F600}가").pieces) == pieces(("\u{1F600}", 1), ("가", 2))
        memory = deleted("\u{1F600}", [1, 1])
        expect(memory.match("\u{1F601}").pieces) == pieces(("\u{1F601}", 1))
        memory = deleted("가", [1])
        expect(memory.match("\u{1F600}나").pieces) == pieces(("\u{1F600}나", 1))
    }

    func testCollectingFromADocument() throws {
        for format in [HwpDocumentFormat.hwp, .hwpx] {
            var document = try HwpEditableDocument(blank: format)
            let path = HwpEditPath(section: 0, paragraph: 0)
            let start = document.startOffset(of: path)
            func range(_ lower: Int, _ upper: Int) -> HwpEditRange {
                HwpEditRange(
                    start: .init(path: path, offset: start + lower),
                    end: .init(path: path, offset: start + upper)
                )
            }
            _ = try document.replace(range(0, 0), with: "가나\t다")
            _ = try document.applyCharShape(.init(isBold: true), in: range(1, 2))
            // 표 정의 같은 숨은 문자는 넘기고, 탭은 다른 글자로 본다.
            var memory = try XCTUnwrap(document.deletedText(in: HwpEditRange(
                start: .init(path: path, offset: 0), end: .init(path: path, offset: start + 11)
            )))
            let result = memory.match("가나\t다")
            expect(result.pieces.map(\.text)) == ["가", "나", "\t다"]
            let bold = result.pieces.map { document.charFormat(ofShape: $0.shapeId)?.isBold }
            expect(bold) == [false, true, false]
            expect(document.deletedText(in: range(0, 0))).to(beNil())
            expect(document.charFormat(ofShape: .max)).to(beNil())
        }
    }
}
