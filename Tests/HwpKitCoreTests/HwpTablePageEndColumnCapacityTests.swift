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

        /// 쪽 중간에서 시작한 짧은 단 묶음에 안 들어가 다음 쪽으로 간 표도 바깥 여백을 지킨다 (PR 리뷰) — 표에 들어서며 그 낮은
        /// 묶음의 높이로 여백을 버리면, 여백까지 넉넉한 다음 쪽에서도 표와 뒤의 글이 그만큼 올라간다.
        func testATableMovedOutOfAShortBandKeepsItsMargins() async throws {
            let margin = CoreHwp.HWPUNIT16(1500)
            for columns in [1, 2] {
                var band = try HwpSynthetic.textParagraph("새 단")
                band.ctrlHeaderArray = [
                    .column(HwpSynthetic.column(count: columns, spacing: 1134)),
                ]
                let lead = try Support.lines("앞", 7) + [band]
                for (mode, merges) in [(UInt32(0), false), (1, false), (1, true)] {
                    // 묶음은 단 묶음보다 높고, 여백까지 더해도 쪽보다 낮다.
                    let heights = merges ? [5000, 5000] : [10000] as [CoreHwp.HWPUNIT]
                    let host = try Support.host(
                        rowHeights: heights, cells: try Support.lines("칸", heights.count).map { [$0] },
                        pageBreakProperty: mode
                    ) { table in
                        table.commonCtrlProperty.marginArray = [0, 0, margin, margin]
                        guard merges else { return }
                        table.cellArray[0].header.cellProperty?.rowSpan = 2
                        table.cellArray[0].header.cellProperty?.height = 10000
                        table.cellArray.removeLast()
                    }
                    let label = "\(columns)단, 나눔 \(mode), 병합 \(merges)"
                    let pages = try await Support.pages(bodyParagraphs: lead + [host])
                    let page = try XCTUnwrap(pages.last)
                    expect(pages.count).to(equal(2), description: label)
                    let table = try XCTUnwrap(Support.tables(on: page).first, label).frame
                    expect(table.minY - Support.bodyTop(of: page))
                        .to(beCloseTo(15, within: 0.01), description: label)
                    let text = page.blocks.first { $0.attributedString?.string.hasPrefix("앵커") == true }
                    expect(try XCTUnwrap(text, label).frame.minY - table.maxY)
                        .to(beCloseTo(15, within: 0.01), description: label)
                }
            }
        }

        /// 여백을 빼야 짧은 단 묶음에 들어가는 표도 단 중간에는 놓지 않고 다음 단으로 보낸다 (한글 12.30 실측 2026-12-28).
        func testATableThatFitsAShortBandOnlyWithoutItsMarginsMovesToTheNextColumn() async throws {
            var band = try HwpSynthetic.textParagraph("새 단")
            band.ctrlHeaderArray = [.column(HwpSynthetic.column(count: 2, spacing: 1134))]
            for mode in [0, 1] as [UInt32] {
                let host = try Support.host(
                    rowHeights: [11700], cells: [Support.lines("칸", 1)], pageBreakProperty: mode
                ) { $0.commonCtrlProperty.marginArray = [0, 0, 1100, 1100] }
                let pages = try await Support.pages(
                    bodyParagraphs: Support.lines("앞", 3) + [band, host]
                )
                let page = try XCTUnwrap(pages.first)
                let table = try XCTUnwrap(Support.tables(on: page).first, "나눔 \(mode)").frame
                expect(table.minX).to(beGreaterThan(page.size.width / 2), description: "나눔 \(mode)")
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
