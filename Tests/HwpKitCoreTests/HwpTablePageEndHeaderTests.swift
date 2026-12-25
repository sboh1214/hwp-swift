import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에 걸린 **제목 줄 반복** 표 — 한글 12.30 미리보기 실측(2026-12-25)은 제목 행들을 자르지 않고
    /// 묶어서, 다 안 들어가면 표를 통째로 다음 쪽에서 시작한다. 반복은 제목이 다 나온 뒤의 조각부터다.
    ///
    /// 쪽 300pt의 본문은 200.8pt이고 첫 빈 줄과 앞 글이 한 줄에 16pt씩이다.
    final class HwpTablePageEndHeaderTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 두 줄짜리 제목 행 하나와 본문 행 둘 — 제목의 첫 줄만 들어가는 자리(19.14pt)에서 시작한다.
        private static func twoLineHeaderHost(
            repeats: Bool, wrap: CoreHwp.HwpCommonCtrlTextWrap = .topAndBottom,
            verticalOffset: Int32 = 0
        ) throws -> CoreHwp.HwpParagraph {
            try Support.host(
                rowHeights: [3000, 2000, 2000],
                cells: [
                    try ["성명", "(한글)"].map { try HwpSynthetic.textParagraph($0) },
                    try Support.lines("가", 1), try Support.lines("나", 1),
                ],
                headerRowCount: repeats ? 1 : 0, textWrap: wrap, verticalOffset: verticalOffset
            )
        }

        func testRepeatedHeaderRowIsNotCut() async throws {
            let pages = try await Support.pages(bodyParagraphs:
                try Support.lines("앞", 10) + [try Self.twoLineHeaderHost(repeats: true)])
            expect(pages.map { Support.cellTexts(on: $0) })
                .to(equal([[], ["성명", "(한글)", "가 0", "나 0"]]))
        }

        /// 이어지는 글 앞으로 표도 같다.
        func testRepeatedHeaderRowOfAFloatingTableIsNotCut() async throws {
            let pages = try await Support.pages(bodyParagraphs: [
                try Self.twoLineHeaderHost(
                    repeats: true, wrap: .inFrontOfText, verticalOffset: 16000
                ),
            ])
            expect(pages.map { Support.cellTexts(on: $0) })
                .to(equal([[], ["성명", "(한글)", "가 0", "나 0"]]))
        }

        /// 반복하지 않는 제목 행은 보통 행처럼 자른다.
        func testHeaderRowThatDoesNotRepeatIsCutLikeAnyRow() async throws {
            let pages = try await Support.pages(bodyParagraphs:
                try Support.lines("앞", 10) + [try Self.twoLineHeaderHost(repeats: false)])
            expect(pages.map { Support.cellTexts(on: $0) })
                .to(equal([["성명"], ["(한글)", "가 0", "나 0"]]))
        }

        /// 제목 행이 여럿이면 함께 옮긴다 — 셀 단위 나눔도 같다. 하나만 남기면 다음 쪽이 반복 제목 뒤에
        /// 둘째 제목 행을 한 번 더 싣는다.
        func testHeaderRowsMoveTogether() async throws {
            for mode: UInt32 in [1, 2] {
                // 남은 자리 51.14pt — 제목 행(30pt) 하나와 둘째 행의 첫 줄까지는 들어간다.
                let pages = try await Support.pages(bodyParagraphs:
                    try Support.lines("앞", 8) + [try Support.host(
                        rowHeights: [3000, 3000, 3000],
                        cells: try ["제목 가", "제목 나", "본문"].map {
                            [try HwpSynthetic.textParagraph($0)]
                        },
                        pageBreakProperty: mode, headerRowCount: 2
                    )])
                expect(pages.map { Support.cellTexts(on: $0) }).to(
                    equal([[], ["제목 가", "제목 나", "본문"]]), description: "나눔 \(mode)"
                )
            }
        }

        /// 제목만 들어가는 자리면 제목은 이 쪽에 남고 다음 쪽에서 반복한다.
        func testHeaderAloneStaysAndRepeats() async throws {
            let pages = try await Support.pages(bodyParagraphs:
                try Support.lines("앞", 9) + [try Support.host(
                    rowHeights: [3000, 3000, 3000],
                    cells: try ["제목", "가", "나"].map { [try HwpSynthetic.textParagraph($0)] },
                    headerRowCount: 1
                )])
            expect(pages.map { Support.cellTexts(on: $0) })
                .to(equal([["제목"], ["제목", "가", "나"]]))
        }

        /// 반복 제목의 병합 칸이 본문 행까지 덮으면 그 높이까지 빼고 채운다 — 이어지는 조각이 본문
        /// 하단을 넘지 않는다.
        func testRepeatedHeaderLeavesRoomForItsSpanningCell() async throws {
            for wrap: CoreHwp.HwpCommonCtrlTextWrap in [.inFrontOfText, .topAndBottom] {
                let host = try Support.host(
                    rowHeights: Array(repeating: 3000, count: 14),
                    cells: try Support.lines("행", 14).map { [$0] },
                    headerRowCount: 1, textWrap: wrap
                ) { table in
                    // 둘째 열을 더해 첫 열의 제목 칸이 두 행을 덮게 한다.
                    table = HwpTablePageEndHeaderTests.addingSpanningHeaderColumn(to: table)
                }
                let pages = try await Support.pages(bodyParagraphs: [host])
                expect(pages.count) > 1
                for page in pages {
                    for table in Support.tables(on: page) {
                        expect(table.frame.maxY).to(
                            beLessThanOrEqualTo(Support.bodyBottom(of: page) + 0.01),
                            description: "\(wrap)"
                        )
                    }
                }
            }
        }

        /// 첫 열에 두 행씩 덮는 병합 칸을 더한 2열 표 — 원래 칸은 둘째 열로 간다.
        private static func addingSpanningHeaderColumn(
            to table: CoreHwp.HwpTable
        ) -> CoreHwp.HwpTable {
            var table = table
            var cells: [CoreHwp.HwpTableCell] = []
            for var cell in table.cellArray {
                let row = Int(cell.header.cellProperty?.rowAddress ?? 0)
                if row.isMultiple(of: 2) {
                    var span = cell
                    span.header.cellProperty?.rowSpan = 2
                    span.header.cellProperty?.height *= 2
                    span.paragraphArray = [CoreHwp.HwpParagraph()]
                    cells.append(span)
                }
                cell.header.cellProperty?.columnAddress = 1
                cells.append(cell)
            }
            table.cellArray = cells
            table.tableProperty.columnCount = 2
            return table
        }

        /// 쪽 중간에서 시작한 단 묶음이 제목보다 낮아도 제목은 갈리지 않고, 뒤 쪽 조각마다 되풀이된다.
        func testHeaderTallerThanAShortBandStaysWholeAndRepeats() async throws {
            for (mode, columns) in [(UInt32(1), 1), (2, 1), (1, 2), (2, 2)] {
                var band = try HwpSynthetic.textParagraph("새 단")
                band.ctrlHeaderArray = [
                    .column(HwpSynthetic.column(count: columns, spacing: 1134)),
                ]
                let count = 12
                let host = try Support.host(
                    rowHeights: [10000] + Array(repeating: 3000, count: count),
                    cells: [try Support.lines("제목", 6)] + Support.lines("행", count).map { [$0] },
                    pageBreakProperty: mode, headerRowCount: 1
                )
                let pages = try await Support.pages(
                    bodyParagraphs: try Support.lines("앞", 7) + [band, host]
                )
                let label = "나눔 \(mode), \(columns)단"
                let tables = pages.flatMap { Support.tables(on: $0) }
                expect(tables.count).to(beGreaterThan(1), description: label)
                for table in tables {
                    expect(table.table.rows.first?.rowFrame.height)
                        .to(beCloseTo(100, within: 0.01), description: label)
                    expect(table.table.rows.first?.cells.first?.paragraphs.count)
                        .to(equal(6), description: label)
                }
                expect(pages.flatMap { Support.cellTexts(on: $0) }.filter { $0.hasPrefix("행") })
                    .to(equal((0 ..< count).map { "행 \($0)" }), description: label)
            }
        }
    }
#endif
