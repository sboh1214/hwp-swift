import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 병합 칸을 그 자리에서 가를 때(`HwpTableCellForcedCut`) 자를 수 없는 단보다 큰 도형·글상자가 실리는 조각 (PR 리뷰).
    ///
    /// 한데 옮길 수 있는지 어림할 때(`Divider.movesAll`)와 하나씩 볼 때(`goesDown`)의 답이 같아야 한다.
    final class HwpTableForcedOversizedObjectTests: XCTestCase {
        /// 줄 간격이 좁으면 뒤 줄의 큰 개체도 단의 맨 위 가까이에서 시작한다 — 아래로 보내면 그 윗부분이 다음 조각 위로
        /// 나가 잘린다.
        func testObjectsStartingNearTheTopOfTheColumnStay() throws {
            for isTextbox in [false, true] {
                for spacing in [20, 40, 60] as [CGFloat] {
                    for height in [40000, 60000] as [CoreHwp.HWPUNIT] {
                        let label = "\(isTextbox ? "글상자" : "도형"), 간격 \(spacing), \(height)"
                        let pieces = try HwpTableForcedSpanLineTests.pieces(
                            span: [Self.paragraph(height: height, isTextbox: isTextbox)],
                            index: Self.index(spacing: spacing)
                        )
                        // 첫 조각은 빈 칸이고, 이어진 조각에서 그 자리에서 가른다.
                        let tops = pieces.map { piece in
                            Self.oversized(in: piece).map { $0.minY - piece.cellFrame.minY }
                        }
                        expect(tops.map(\.count).prefix(3))
                            .to(equal([0, 1, 0]), description: label)
                        expect(tops.flatMap { $0 }.first)
                            .to(beCloseTo(spacing, within: 0.5), description: label)
                    }
                }
            }
        }

        /// 어디서 가르든 저마다의 자리로 정한 조각에 온다.
        func testEveryObjectIsPlacedByItsOwnPosition() throws {
            for spacing in [20, 60, 110, 190] as [CGFloat] {
                let paragraphs = try [
                    Self.paragraph(height: 40000), Self.paragraph(height: 30000),
                    Self.paragraph(height: 2000),
                ]
                let table = HwpSynthetic.table(
                    cellWidth: 5000, rowHeights: [100_000], cellParagraphs: [[paragraphs]]
                )
                let row = try XCTUnwrap(HwpTableLayout(fontResolver: .testDeterministic).layout(
                    table: table, availableWidth: 400, index: Self.index(spacing: spacing)
                ).get().rows.first)
                let cell = try XCTUnwrap(row.cells.first)
                for cutY in stride(from: 15, through: row.rowFrame.height, by: 10) {
                    for column in [nil, 200, 500] as [CGFloat?] {
                        var cut = HwpTableCellForcedCut(cell)
                        let pieces = cut.divided(at: cutY, columnHeight: column)
                        let label = "간격 \(spacing), \(cutY)에서, 단 \(column ?? 0)"
                        let expected = cell.shapes.map(\.rect).filter {
                            min($0.midY, $0.minY + (column ?? .infinity) / 2) < cutY
                        }
                        expect(pieces.top.shapes.map(\.rect))
                            .to(equal(expected), description: label)
                        expect(pieces.bottom.shapes.count).to(
                            equal(cell.shapes.count - expected.count), description: label
                        )
                    }
                }
            }
        }

        // MARK: 도우미

        private static func index(spacing: CGFloat) throws -> HwpIndex {
            try HwpTablePageEndPieceTests.index(shapes: [
                0: LineBoxFixtures.paraShape(rule: .init(kind: .fixed, value: spacing)),
            ])
        }

        /// 쪽보다 큰 도형과 그 옆의 글이 첫 줄을, `height`짜리 개체와 글이 둘째 줄을 채우고 셋째 줄이 이어지는 문단
        private static func paragraph(
            height: CoreHwp.HWPUNIT, isTextbox: Bool = false
        ) throws -> CoreHwp.HwpParagraph {
            let objects = try [
                HwpSynthetic.inlineShapeObject(width: 1100, height: 25000),
                isTextbox
                    ? HwpSynthetic.inlineTextboxObject(width: 3000, height: height, text: "상")
                    : HwpSynthetic.inlineShapeObject(width: 3000, height: height),
            ]
            var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "가나다")
            paragraph.paraText?.charArray += [CoreHwp.HwpChar(type: .extended, value: 11)]
                + "라마바사".utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
            paragraph.ctrlHeaderArray = objects.map { .genShapeObject($0) }
            return paragraph
        }

        /// 조각에 실린, 둘째 줄의 개체
        private static func oversized(in piece: HwpTableCellFrame) -> [CGRect] {
            (piece.shapes.map(\.rect) + piece.textboxes.map(\.rect)).filter { $0.width == 30 }
        }
    }
#endif
