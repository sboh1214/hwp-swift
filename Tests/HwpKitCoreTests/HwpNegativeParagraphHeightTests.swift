import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 음수 문단 간격이 한 줄의 높이보다 크면 문단이 차지하는 높이는 0보다 작다 (PR 리뷰). 글은 문단의 상단에서 시작하므로
    /// 거기 걸린 개체도 그 자리에서 재고, 상자를 옮겨도 글이 따라 올라가지 않는다.
    final class HwpNegativeParagraphHeightTests: XCTestCase {
        /// 1번 문단 모양의 위·아래 간격이 `before`·`after`pt다 — 저장값은 두 배다.
        private static func index(before: CGFloat = 0, after: CGFloat) throws -> HwpIndex {
            try HwpTablePageEndPieceTests.index(shapes: [
                0: shape(before: 0, after: 0), 1: shape(before: before, after: after),
            ])
        }

        private static func shape(before: CGFloat, after: CGFloat) -> CoreHwp.HwpParaShape {
            CoreHwp.HwpParaShape(
                property1: 0, marginLeft: 0, paragraphSpacingTop: Int32(before * 200),
                paragraphSpacingBottom: Int32(after * 200), tabDefId: 0, lineSpacing2: 160
            )
        }

        /// 한 줄(전진량 16pt)의 저장본 문단
        private static func paragraph(controls: [CoreHwp.HwpCtrlId]) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.lineSegParagraph(
                "앵커", segments: [(location: 0, height: 1000)]
            )
            paragraph.paraHeader = try HwpSynthetic.outlineParaHeader(paraShapeId: 1, paraStyleId: 0)
            paragraph.ctrlHeaderArray = controls
            return paragraph
        }

        private static func shapeObject() -> CoreHwp.HwpCtrlId {
            var shape = HwpSynthetic.floatingShapeObject(
                width: 5000, height: 3000, verticalOffset: 200, textWrap: .inFrontOfText
            )
            shape.commonCtrlProperty.propertyInfo.restrictInPage = true
            return .genShapeObject(shape)
        }

        private static func tableObject() -> CoreHwp.HwpCtrlId {
            var table = HwpSynthetic.placed(
                HwpSynthetic.table(cellWidth: 5000, rowHeights: [3000], cellParagraphs: [[[]]]),
                treatAsChar: false, verticalOffset: 200, textWrap: .inFrontOfText
            )
            table.commonCtrlProperty.propertyInfo.restrictInPage = true
            return .table(table)
        }

        private static func cell(
            _ paragraphs: [CoreHwp.HwpParagraph], index: HwpIndex
        ) throws -> HwpTableCellFrame {
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [500], cellParagraphs: [[paragraphs]]
            )
            return try XCTUnwrap(
                try HwpTableLayout(fontResolver: .testDeterministic).layout(
                    table: table, availableWidth: 400, index: index
                ).get().rows.first?.cells.first
            )
        }

        func testObjectsHangFromTheTopOfTheText() throws {
            for spacing in [0, -8, -16, -24, -40] as [CGFloat] {
                for (name, control) in [("표", Self.tableObject()), ("도형", Self.shapeObject())] {
                    let cell = try Self.cell(
                        [try Self.paragraph(controls: [control])], index: Self.index(after: spacing)
                    )
                    let note = "\(name), 문단 아래 \(spacing)pt"
                    let text = try XCTUnwrap(cell.paragraphs.first).rect
                    // 렌더러는 상자의 원점에서 줄을 그린다.
                    expect(text.origin.y).to(beCloseTo(0, within: 0.01), description: note)
                    expect(text.size.height)
                        .to(beCloseTo(max(0, 16 + spacing), within: 0.01), description: note)
                    let object = try XCTUnwrap(
                        cell.nestedTables.first?.rect ?? cell.shapes.first?.rect, note
                    )
                    expect(object.minY).to(beCloseTo(2, within: 0.01), description: note)
                    if name == "표" {
                        // 칸은 겹친 표의 바닥까지 자란다.
                        expect(cell.cellFrame.height)
                            .to(beCloseTo(32, within: 0.01), description: note)
                    }
                }
            }
        }

        /// 겹친 표는 문단 위 간격을 두기 전의 자리에 걸린다 (한글 12.30 미리보기 실측 2026-12-26, probes55) — 글만 그
        /// 간격만큼 아래(음수면 위)에 놓인다.
        func testOverlayTablesHangFromTheParagraphBeforeItsTopSpacing() throws {
            for (before, after) in [(0, 0), (20, 0), (20, -24), (20, -48), (-16, 0)]
                as [(CGFloat, CGFloat)]
            {
                let cell = try Self.cell(
                    [
                        try HwpSynthetic.lineSegParagraph("앞", segments: [(location: 0, height: 1000)]),
                        try HwpSynthetic.lineSegParagraph("앞", segments: [(location: 0, height: 1000)]),
                        try Self.paragraph(controls: [Self.tableObject()]),
                    ],
                    index: Self.index(before: before, after: after)
                )
                let note = "위 \(before)pt, 아래 \(after)pt"
                expect(cell.paragraphs[2].rect.origin.y)
                    .to(beCloseTo(32 + before, within: 0.01), description: note)
                expect(cell.nestedTables.first?.rect.minY)
                    .to(beCloseTo(34, within: 0.01), description: note)
                expect(cell.cellFrame.height).to(beCloseTo(64, within: 0.01), description: note)
            }
        }

        /// 줄어든 상자에서도 마지막 줄 상자의 아래를 잃지 않는다 — 세로 정렬과 쪽 끝 자르기가 읽는 자리다.
        func testTheLastLineBottomSurvivesANegativeHeight() throws {
            for (before, after) in [(0, 0), (0, -24), (0, -40), (20, -48)] as [(CGFloat, CGFloat)] {
                let cell = try Self.cell(
                    [try Self.paragraph(controls: [])], index: Self.index(before: before, after: after)
                )
                let paragraph = try XCTUnwrap(cell.paragraphs.first)
                let note = "위 \(before)pt, 아래 \(after)pt"
                expect(paragraph.rect.origin.y).to(beCloseTo(before, within: 0.01), description: note)
                expect(paragraph.lastLineBottom)
                    .to(beCloseTo(before + 10, within: 0.01), description: note)
                expect(paragraph.spacingBefore).to(beCloseTo(before, within: 0.01), description: note)
            }
        }

        /// 글상자 안 문단도 같다.
        func testObjectsInATextboxHangFromTheTopOfTheText() throws {
            for (before, after) in [(0, 0), (10, -40)] as [(CGFloat, CGFloat)] {
                var object = try HwpSynthetic.inlineTextboxObject(width: 20000, height: 8000, text: "")
                object.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [
                    try Self.paragraph(controls: [Self.shapeObject()]),
                ]
                let frame = try XCTUnwrap(HwpTextboxLayout(fontResolver: .testDeterministic).layout(
                    textbox: object, width: 200, index: Self.index(before: before, after: after)
                ))
                let text = try XCTUnwrap(frame.paragraphs.first).rect
                let shape = try XCTUnwrap(frame.shapes.first).rect
                expect(shape.minY - text.origin.y)
                    .to(beCloseTo(2, within: 0.01), description: "위 \(before)pt, 아래 \(after)pt")
            }
        }
    }
#endif
