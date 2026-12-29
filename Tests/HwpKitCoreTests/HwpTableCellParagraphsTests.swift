import CoreGraphics
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 배열을 함께 쓰는 칸 문단 목록(`HwpTableCellParagraphs`)이 베껴서 옮긴 배열과 같은 문단을 낸다.
final class HwpTableCellParagraphsTests: XCTestCase {
    private func paragraph(_ id: UInt32, y: CGFloat) -> HwpLaidOutParagraph {
        HwpLaidOutParagraph(
            attributedString: NSAttributedString(string: "문단 \(id)"),
            frame: HwpParagraphFrame(totalHeight: 16, lines: []),
            rect: CGRect(x: 0, y: y, width: 100, height: 16), paragraphId: id
        )
    }

    private func tops(_ paragraphs: HwpTableCellParagraphs) -> [CGFloat] {
        paragraphs.map(\.rect.minY)
    }

    func testDroppedAndMovedListKeepsTheRemainingParagraphs() {
        let list = HwpTableCellParagraphs((0 ..< 4).map { paragraph($0, y: CGFloat($0) * 16) })
        expect(list.array.map(\.paragraphId)) == [0, 1, 2, 3]

        // 둘째 문단 안에서 가른 나머지 — 그 문단은 아래 조각으로 바뀌고 뒤 문단은 그대로다.
        let rest = list.dropping(1, head: paragraph(9, y: 24)).offsetBy(deltaY: -24)
        expect(rest.map(\.paragraphId)) == [9, 2, 3]
        expect(self.tops(rest)) == [0, 8, 24]

        // 다시 갈라도 바꾼 첫 문단과 옮긴 거리가 이어진다.
        expect(rest.dropping(0).map(\.paragraphId)) == [9, 2, 3]
        let last = rest.dropping(1).offsetBy(deltaY: -8)
        expect(last.map(\.paragraphId)) == [2, 3]
        expect(self.tops(last)) == [0, 16]
        expect(last.dropping(2).isEmpty) == true
    }

    /// 같은 문단을 내면 어떻게 만들었든 같은 값이다.
    func testEqualityIgnoresHowTheListWasMade() {
        let moved = HwpTableCellParagraphs([paragraph(0, y: 0), paragraph(1, y: 16)])
            .dropping(1).offsetBy(deltaY: -16)
        let copied = HwpTableCellParagraphs([paragraph(1, y: 0)])
        expect(moved) == copied
        expect(moved.hashValue) == copied.hashValue
        expect(moved) != HwpTableCellParagraphs([paragraph(1, y: 1)])
        expect(moved) != HwpTableCellParagraphs([paragraph(1, y: 0), paragraph(1, y: 0)])
    }
}
