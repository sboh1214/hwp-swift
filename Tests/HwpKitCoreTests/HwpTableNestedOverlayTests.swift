import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸 안의 글 앞으로·글 뒤로 중첩 표 (`HwpTableLayout.NestedOverlay`) — 한글 12.30 실측(2026-12-25):
    /// 문단 상단에서 오프셋과 바깥 여백만큼 들어가 겹쳐 놓이고, 뒤 글은 영향을 받지 않으며, 칸은 표
    /// 바닥 + 아래 바깥 여백까지 자란다.
    final class HwpTableNestedOverlayTests: XCTestCase {
        /// "앞" 문단 / 100pt 중첩 표를 품은 "앵커" 문단 / "뒤" 문단을 담은 1×1 표의 칸
        private static func cell(
            textWrap: CoreHwp.HwpCommonCtrlTextWrap = .inFrontOfText,
            restrictsToPage: Bool = true
        ) throws -> HwpTableCellFrame {
            var nested = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [10000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("안")]]]
                ),
                treatAsChar: false, verticalOffset: 200, textWrap: textWrap,
                margins: [300, 300, 400, 500], horizontalOffset: 700
            )
            nested.commonCtrlProperty.propertyInfo.restrictInPage = restrictsToPage
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = [.table(nested)]
            let table = HwpSynthetic.table(
                cellWidth: 30000, rowHeights: [1000],
                cellParagraphs: [[[
                    try HwpSynthetic.textParagraph("앞"), anchor,
                    try HwpSynthetic.textParagraph("뒤"),
                ]]]
            )
            let frame = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get()
            return try XCTUnwrap(frame.rows.first?.cells.first)
        }

        func testOverlayTableSitsAtItsParagraphTopWithoutMovingText() throws {
            for wrap: CoreHwp.HwpCommonCtrlTextWrap in [.inFrontOfText, .behindText] {
                let cell = try Self.cell(textWrap: wrap)
                expect(cell.paragraphs.map(\.rect.minY)).to(equal([0, 16, 32]))
                let nested = try XCTUnwrap(cell.nestedTables.first)
                expect(nested.rect.minX).to(beCloseTo(10, within: 0.01))
                expect(nested.rect.minY).to(beCloseTo(16 + 6, within: 0.01))
                expect(nested.paintsBehindText) == (wrap == .behindText)
                // 칸 바닥 = 표 바닥(122) + 아래 바깥 여백 5
                expect(cell.cellFrame.height).to(beCloseTo(127, within: 0.01))
            }
        }

        /// 자리 차지 표와 쪽 영역 제한이 없는 글 앞으로 표는 종전대로 문단 아래에 쌓인다.
        func testOtherNestedTablesStillStackBelowTheirParagraph() throws {
            for cell in [
                try Self.cell(textWrap: .topAndBottom), try Self.cell(restrictsToPage: false),
            ] {
                let nested = try XCTUnwrap(cell.nestedTables.first)
                expect(nested.rect.minY) >= cell.paragraphs[1].rect.minY + 10
                expect(cell.paragraphs[2].rect.minY) >= nested.rect.maxY
            }
        }
    }
#endif
