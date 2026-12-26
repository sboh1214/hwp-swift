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
    }
#endif
