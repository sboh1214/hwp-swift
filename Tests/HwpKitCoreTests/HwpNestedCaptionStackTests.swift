import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸 안에서 캡션 있는 표를 쌓는 자리와, 함께 겹치는 개체의 순서.
    final class HwpNestedCaptionStackTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 문단들을 담은 한 칸짜리 표의 칸.
        private func cell(
            _ paragraphs: [CoreHwp.HwpParagraph], index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) async throws -> HwpTableCellFrame {
            var table = HwpSynthetic.placed(
                try Support.table(caption: nil, cell: paragraphs), treatAsChar: false
            )
            table.cellArray[0].header.cellProperty?.height = 100
            let blocks = try await Support.pages(
                in: [Support.section([Support.host(table)])], index: index
            ).flatMap(\.blocks)
            return try XCTUnwrap(blocks.lazy.compactMap { block -> HwpTableCellFrame? in
                guard case let .table(frame) = block.payload else { return nil }
                return frame.rows.first?.cells.first
            }.first)
        }

        /// 줄 간격이 글자보다 좁은 줄 아래에 쌓는 캡션 표는 그 줄의 글과도, 다음 문단과도 겹치지 않는다.
        func testStackedTableStaysBelowATightLine() async throws {
            let shape = CoreHwp.HwpParaShape(
                property1: 0, marginLeft: 0, lineSpacing: 60, tabDefId: 0, lineSpacing2: 60
            )
            let index = try HwpNumberingHeadingRenderTests.index(paraShape: shape)
            for direction in [Support.Direction.top, .bottom] {
                var host = try HwpSynthetic.columnCacheParagraph("앞", segments: [], paraShapeId: 1)
                host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(direction)), treatAsChar: false
                ))]
                let after = try HwpSynthetic.columnCacheParagraph(
                    "다음", segments: [], paraShapeId: 1
                )
                let cell = try await cell([host, after], index: index)
                let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                // 줄 상자는 10pt이고 전진량은 6pt다.
                expect(cell.paragraphs[0].rect.height).to(beCloseTo(6, within: 0.01))
                expect(box.minY).to(beCloseTo(
                    cell.paragraphs[0].rect.minY + 10, within: 0.01
                ), description: "\(direction)")
                expect(cell.paragraphs[1].rect.minY)
                    .to(beCloseTo(box.maxY, within: 0.01), description: "\(direction)")
                expect(cell.paragraphs[1].rect.minY + 10)
                    .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: "\(direction)")
            }
        }

        /// 글 뒤에서 겹치는 표와 그림은 저장된 차례로 그린다.
        func testOverlaidTablesKeepTheOrderOfTheirControls() async throws {
            let captioned = CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top)), treatAsChar: false
            ))
            let table = CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(
                try Support.table(caption: nil), treatAsChar: false, textWrap: .behindText
            ))
            let shape = CoreHwp.HwpCtrlId.genShapeObject(HwpSynthetic.floatingShapeObject(
                width: 4000, height: 2000, textWrap: .behindText
            ))
            let orders: [[CoreHwp.HwpCtrlId]] = [
                [captioned, table, shape], [captioned, shape, table], [table, shape, table, captioned],
                [shape, captioned, table, shape],
            ]
            for controls in orders {
                var host = try HwpSynthetic.textParagraph("앞")
                host.paraText?.charArray += controls.map { _ in
                    CoreHwp.HwpChar(type: .extended, value: 11)
                }
                host.ctrlHeaderArray = controls
                let cell = try await cell([host, host])
                let painted = HwpBlockContentWalker.sortedCellObjects(cell)
                    .filter(\.paintsBehindText).compactMap { object -> Int? in
                        switch object {
                        case let .shape(shape): shape.controlIndex
                        case let .nestedTable(nested): nested.controlIndex
                        case .image, .textbox: nil
                        }
                    }
                let behind = controls.indices.filter { controls[$0] != captioned }
                expect(painted) == behind + behind
            }
        }
    }
#endif
