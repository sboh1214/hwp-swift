import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 저장된 줄에 놓인 캡션 표가 다른 표와 한 칸에 있을 때 칸의 높이.
    final class HwpNestedCaptionHeldTableTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 앞 문단에 캡션이 없는 표를 쌓고, 뒤 문단의 저장된 줄에 캡션 표를 놓은 칸.
        private func cell(
            _ caption: CoreHwp.HwpCaption?, above wrap: CoreHwp.HwpCommonCtrlTextWrap
        ) async throws -> HwpTableCellFrame {
            var first = try HwpSynthetic.cachedInlineControlParagraph(segments: [(location: 0, height: 1000)])
            first.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                try Support.table(caption: nil), treatAsChar: false, textWrap: wrap
            ))]
            var second = try HwpSynthetic.cachedInlineControlParagraph(
                segments: [(location: 1600, height: 4000)]
            )
            second.ctrlHeaderArray = [.table(HwpSynthetic.placed(try Support.table(caption: caption)))]
            var table = HwpSynthetic.placed(
                try Support.table(caption: nil, cell: [first, second]), treatAsChar: false
            )
            table.cellArray[0].header.cellProperty?.height = 100
            let pages = try await Support.pages([Support.host(table)])
            return try XCTUnwrap(pages.flatMap(\.blocks).lazy.compactMap { block -> HwpTableCellFrame? in
                guard case let .table(frame) = block.payload else { return nil }
                return frame.rows.first?.cells.first
            }.first)
        }

        /// 앞에 쌓은 표가 줄을 밀어내린 만큼 칸도 커진다. 글 앞으로 놓인 표는 줄을 밀지 않는다.
        func testCellHoldsATablePushedDownByAStackedTable() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                    let cell = try await cell(Support.caption(direction), above: wrap)
                    let name = "\(direction) \(wrap)"
                    let boxes = cell.nestedTables
                    expect(boxes.count).to(equal(2), description: name)
                    let held = try XCTUnwrap(boxes.first { $0.caption != nil }).boxRect
                    expect(held.maxY)
                        .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: name)
                    // 줄 16pt와 40pt, 쌓은 표 20pt.
                    expect(cell.cellFrame.height)
                        .to(beCloseTo(wrap == .topAndBottom ? 76 : 56, within: 0.01), description: name)
                }
            }
        }

        /// 캡션이 없는 표를 한 겹 거쳐 든 캡션 표도 칸이 담는다. 저장된 줄에 들어가는 표는 그 줄에 놓인다.
        func testCellHoldsATableWhoseCellHoldsACaptionedTable() async throws {
            func host(
                _ table: CoreHwp.HwpTable, isInline: Bool, height: Int32
            ) throws -> CoreHwp.HwpParagraph {
                var host = try HwpSynthetic.cachedInlineControlParagraph(segments: [(location: 0, height: height)])
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(table, treatAsChar: isInline))]
                return host
            }
            func shrunk(_ table: CoreHwp.HwpTable) -> CoreHwp.HwpTable {
                var table = table
                table.cellArray[0].header.cellProperty?.height = 100
                return table
            }
            for direction in [Support.Direction.top, .bottom] {
                for (isInline, height) in [(true, Int32(6000)), (true, 1000), (false, 1000)] {
                    let name = "\(direction) \(isInline) \(height)"
                    let inner = try host(
                        Support.table(caption: Support.caption(direction)), isInline: false, height: 1000
                    )
                    let middle = try host(
                        shrunk(Support.table(caption: nil, cell: [inner])), isInline: isInline, height: height
                    )
                    let after = try HwpSynthetic.lineSegParagraph(
                        "다음", segments: [(location: height + 600, height: 1000)]
                    )
                    let outer = HwpSynthetic.placed(
                        shrunk(try Support.table(caption: nil, cell: [middle, after])), treatAsChar: false
                    )
                    let pages = try await Support.pages([Support.host(outer)])
                    let cell = try XCTUnwrap(pages.flatMap(\.blocks).lazy.compactMap { block -> HwpTableCellFrame? in
                        guard case let .table(frame) = block.payload else { return nil }
                        return frame.rows.first?.cells.first
                    }.first)
                    let table = try XCTUnwrap(cell.nestedTables.first)
                    // 줄 상자 10pt와 표 20pt, 캡션 18pt.
                    expect(table.rect.height).to(beCloseTo(48, within: 0.01), description: name)
                    let next = try XCTUnwrap(cell.paragraphs.last).rect
                    expect(next.minY).to(beGreaterThanOrEqualTo(table.rect.maxY - 0.01), description: name)
                    expect(cell.cellFrame.maxY).to(beGreaterThanOrEqualTo(next.minY + 10 - 0.01), description: name)
                    // 줄에 놓이면 줄 66pt와 다음 줄 10pt, 아래에 쌓으면 줄 16pt와 표 48pt, 다음 줄 10pt다.
                    expect(cell.cellFrame.height)
                        .to(beCloseTo(height == 6000 ? 76 : 74, within: 0.01), description: name)
                }
            }
        }
    }
#endif
