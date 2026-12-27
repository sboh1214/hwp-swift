import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 앞 각주가 자리를 차지한 쪽에서 표를 넘길 뒤 단을 고를 때 그 단의 높이로 재는가 (PR 리뷰).
    final class HwpTablePageEndColumnCapacityTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 바깥 여백을 버리면 들어가는 빈 뒤 단을 건너뛰지 않는다. 빈 쪽의 높이로 여백까지 넣어 재면 각주로 짧아진 단에는 안
        /// 들어간다고 보아 쪽을 하나 더 쓴다. 단의 맨 위에서는 여백을 버릴 수 있으므로 여백이 없는 표와 같은 단에 놓인다.
        func testAColumnThatFitsWithoutTheMarginsIsNotSkipped() async throws {
            for pageBreakProperty in [0, 1] as [UInt32] {
                for noted in [false, true] {
                    var places: [Place] = []
                    for height in stride(from: CoreHwp.HWPUNIT(10000), through: 20000, by: 250) {
                        let label = "나눔 \(pageBreakProperty), 칸 각주 \(noted), \(height)"
                        let bare = try await Self.place(
                            height, margin: 0, pageBreakProperty: pageBreakProperty, noted: noted
                        )
                        let place = try await Self.place(
                            height, margin: 1000, pageBreakProperty: pageBreakProperty, noted: noted
                        )
                        expect(place).to(equal(bare), description: label)
                        places.append(place)
                    }
                    // 각주로 짧아진 둘째 단에 들어가는 것부터 다음 쪽에만 들어가는 것까지 지난다.
                    expect(places.first) == Place(page: 0, column: 1)
                    expect(places.last) == Place(page: 1, column: 0)
                }
            }
        }

        // MARK: 도우미

        private struct Place: Equatable {
            let page: Int
            let column: Int
        }

        /// 두 단 문서에서 행 하나짜리 표가 놓인 자리. 앞에 세 줄짜리 각주를 단 글과 그 뒤의 글이 첫 단을 채운다.
        private static func place(
            _ height: CoreHwp.HWPUNIT, margin: CoreHwp.HWPUNIT16, pageBreakProperty: UInt32,
            noted: Bool
        ) async throws -> Place {
            var cell = try HwpSynthetic.textParagraph("칸")
            if noted {
                cell = try Support.noted(cell, "칸")
            }
            let table = try Support.host(
                rowHeights: [height], cells: [[cell]], pageBreakProperty: pageBreakProperty
            ) { $0.commonCtrlProperty.marginArray = [0, 0, margin, margin] }
            let lead = try [Support.noted(HwpSynthetic.textParagraph("앞"), "앞", lineCount: 3)]
                + Support.lines("글", 6)
            let pages = try await Support.pages(columns: 2, bodyParagraphs: lead + [table])
            for (number, page) in pages.enumerated() {
                if let placed = Support.tables(on: page).first {
                    return Place(
                        page: number, column: placed.frame.minX > page.size.width / 2 ? 1 : 0
                    )
                }
            }
            return Place(page: -1, column: -1)
        }
    }
#endif
