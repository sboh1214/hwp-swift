import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에 꼭 맞는 글 앞·뒤로 표 (PR 리뷰).
    final class HwpFloatingTableCarryFitTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 표가 쪽에 들어가면 그 자리에, 아니면 다음 쪽에 놓이고, 어느 쪽이든 뒤 글은 밀리지 않는다. 들어가는지를 놓을 때 한 번 더
        /// 셈하면 본문 하단에 꼭 맞는 표가 소수의 끝자리 때문에 본문 흐름을 통째로 다음 쪽으로 넘긴다.
        func testATableThatJustFitsDoesNotPushTheText() async throws {
            for pageBreakProperty in [0, 1, 2] as [UInt32] {
                for textWrap in [.inFrontOfText, .behindText] as [CoreHwp.HwpCommonCtrlTextWrap] {
                    // 표의 자리는 글 다섯 줄 아래의 104.80pt다.
                    for height in [10478, 10479, 10480, 10483, 10490] as [CoreHwp.HWPUNIT] {
                        let table = try Support.host(
                            rowHeights: [height], cells: [Support.lines("칸", 1)],
                            pageBreakProperty: pageBreakProperty, textWrap: textWrap
                        ) { $0.commonCtrlProperty.marginArray = [0, 0, 0, 0] }
                        let pages = try await Support.pages(
                            bodyParagraphs: Support.lines("앞", 5) + [table] + Support.lines("뒤", 3)
                        )
                        let label = "나눔 \(pageBreakProperty), \(textWrap), 높이 \(height)"
                        let room = try XCTUnwrap(pages[0].blocks.first {
                            $0.attributedString?.string.hasPrefix("앵커") ?? false
                        }).frame.minY
                        expect(Support.bodyBottom(of: pages[0]) - room)
                            .to(beCloseTo(104.8, within: 1e-6), description: label)
                        expect(Support.texts(on: pages[0]).last).to(equal("뒤 2"), description: label)
                        // '나눔'은 넘치는 만큼 갈라 첫 쪽부터 놓는다.
                        if height <= 10480 || pageBreakProperty != 2 {
                            expect(pages.map { Support.tables(on: $0).count })
                                .to(equal(height <= 10480 ? [1] : [0, 1]), description: label)
                        }
                    }
                }
            }
        }
    }
#endif
