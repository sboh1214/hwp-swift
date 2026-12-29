import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 있는 표가 있는 칸에서 글과 겹치는 표와 그림의 앞뒤.
    final class HwpOverlaidCellTableTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private static func control(
            _ wrap: CoreHwp.HwpCommonCtrlTextWrap, zOrder: Int32
        ) throws -> [CoreHwp.HwpCtrlId] {
            var table = HwpSynthetic.placed(
                try Support.table(caption: nil), treatAsChar: false, textWrap: wrap
            )
            table.commonCtrlProperty.zOrder = zOrder
            var shape = HwpSynthetic.floatingShapeObject(width: 4000, height: 2000, textWrap: wrap)
            shape.commonCtrlProperty.zOrder = zOrder
            return [.table(table), .genShapeObject(shape)]
        }

        /// 글 앞에 놓인 표도 그림·도형과 함께 겹치는 차례(zOrder, 같으면 저장된 차례)로 그린다.
        func testForegroundTablesFollowTheOrderOfOverlappingObjects() async throws {
            let captioned = CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top)), treatAsChar: false
            ))
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText, .behindText] {
                let (low, high) = try (Self.control(wrap, zOrder: 1), Self.control(wrap, zOrder: 2))
                for (controls, expected) in [
                    ([low[0], high[1]], [0, 1]), ([high[0], low[1]], [1, 0]),
                    ([low[1], high[0]], [0, 1]), ([high[1], low[0]], [1, 0]),
                    ([low[0], low[1]], [0, 1]), ([low[1], low[0]], [0, 1]),
                ] {
                    var host = try HwpSynthetic.textParagraph("앞")
                    host.paraText?.charArray += (0 ... controls.count).map { _ in
                        CoreHwp.HwpChar(type: .extended, value: 11)
                    }
                    host.ctrlHeaderArray = controls + [captioned]
                    let outer = HwpSynthetic.placed(
                        try Support.table(caption: nil, cell: [host]), treatAsChar: false
                    )
                    let page = try await Support.pages([Support.host(outer)]).first
                    let block = try XCTUnwrap(page?.blocks.first { $0.kind == .table })
                    guard case let .table(frame)? = block.payload else { return fail() }
                    var painted: [Int] = []
                    HwpBlockContentWalker.walkTable(
                        frame, origin: .zero, onParagraphText: { _, _, _ in },
                        onCellShape: { shape, _ in painted.append(shape.controlIndex) },
                        onNestedTable: { nested, _ in painted.append(nested.controlIndex) }
                    )
                    expect(painted.filter { controls.indices.contains($0) })
                        .to(equal(expected), description: "\(wrap) \(expected)")
                }
            }
        }

        /// 위에 겹친 글상자가 가린 자리에서는 아래 표의 링크가 열리지 않고, 표가 위면 열린다.
        func testLinkUnderAHigherObjectIsNotOpened() async throws {
            for tableIsOnTop in [true, false] {
                var linked = HwpSynthetic.placed(
                    try Support.table(caption: nil, cell: [Support.linked(link: "링크 글")]),
                    treatAsChar: false, textWrap: .inFrontOfText
                )
                linked.commonCtrlProperty.zOrder = tableIsOnTop ? 2 : 1
                let captioned = HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.bottom)), treatAsChar: false
                )
                var cover = HwpSynthetic.floatingShapeObject(
                    width: 20000, height: 6000, textWrap: .inFrontOfText
                )
                cover.commonCtrlProperty.zOrder = tableIsOnTop ? 1 : 2
                cover.shapeComponentArray = try HwpSynthetic.inlineTextboxObject(
                    width: 20000, height: 6000, text: "덮는 글상자"
                ).shapeComponentArray
                var host = try HwpSynthetic.textParagraph("앞")
                host.paraText?.charArray += (0 ..< 3).map { _ in
                    CoreHwp.HwpChar(type: .extended, value: 11)
                }
                host.ctrlHeaderArray = [.table(linked), .genShapeObject(cover), .table(captioned)]
                let outer = HwpSynthetic.placed(
                    try Support.table(caption: nil, cell: [host]), treatAsChar: false
                )
                let pages = try await Support.pages([Support.host(outer)])
                let page = try XCTUnwrap(pages.first)
                let rect = try XCTUnwrap(Support.linkRects(on: page).first)
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: rect.midX, y: rect.midY))
                var opens = false
                if case .hyperlink = hit {
                    opens = true
                }
                expect(opens).to(equal(tableIsOnTop), description: "\(String(describing: hit))")
            }
        }
    }
#endif
