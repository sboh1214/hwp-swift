import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 흐름 표가 칸 각주에 내주는 자리 — 각주 영역은 본문의 절반까지고, 넘치는 각주는 다음 쪽으로 잇는다.
    /// 단은 200.8pt, 구역 정의를 실은 첫 줄이 16pt다.
    final class HwpTablePageEndNoteRoomTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 쪽보다 긴 칸 각주도 뒤 단의 자리를 절반까지만 줄인다 — 다 빼면 뒤 단이 1pt가 되어 표의 끝이 밀리거나
        /// (나눔) 행이 조각난다 (셀 단위).
        func testHugeNoteLeavesHalfOfTheLaterColumns() async throws {
            for mode in [UInt32(2), 1] {
                for noted in 0 ..< 4 {
                    var rows = try Support.lines("행", 4).map { [$0] }
                    rows[noted][0] = try Support.noted(rows[noted][0], lineCount: 16)
                    let pages = try await Support.pages(columns: 2, bodyParagraphs: [
                        try Support.host(
                            rowHeights: Array(repeating: 3000, count: 4), cells: rows,
                            pageBreakProperty: mode
                        ),
                    ])
                    let label = "나눔 \(mode), 각주 \(noted)행"
                    expect(Support.cellTexts(on: pages[0]))
                        .to(equal((0 ..< 4).map { "행 \($0)" }), description: label)
                    expect(Support.notes(on: pages[0])).toNot(beEmpty(), description: label)
                    Self.expectNotesBelowTables(on: pages, label)
                }
            }
        }

        /// 앞 쪽에서 이어진 긴 각주 옆의 표도 남은 절반에 놓인다.
        func testCarriedNoteLeavesHalfOfThePage() async throws {
            for mode in [UInt32(2), 1, 0] {
                let pages = try await Support.pages(bodyParagraphs: [
                    try Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 30),
                    try HwpSynthetic.pageBreakParagraph("새 쪽"),
                    try Support.host(
                        rowHeights: [3000, 3000], cells: Support.lines("행", 2).map { [$0] },
                        pageBreakProperty: mode
                    ),
                ])
                let tables = pages.flatMap { Support.tables(on: $0) }
                let label = "나눔 \(mode)"
                expect(tables.map(\.table.rows.count)).to(equal([2]), description: label)
                expect(tables.first?.frame.height)
                    .to(beCloseTo(60, within: 0.01), description: label)
                Self.expectNotesBelowTables(on: pages, label)
            }
        }

        /// 단 띠를 아직 열지 않은 문서(구역·단 정의가 없다)에서도 각주와 함께 안 들어가는 행은 다음 쪽으로 간다.
        func testNotedRowLeavesThePageWithoutAColumnBand() async throws {
            for mode in [UInt32(2), 1, 0] {
                for before in 34 ... 40 {
                    let row = try Support.noted(HwpSynthetic.textParagraph("행"), lineCount: 3)
                    let host = try Support.host(
                        rowHeights: [3000], cells: [[row]], pageBreakProperty: mode
                    )
                    let paginator = try HwpPaginator(
                        sections: [HwpSynthetic.section(
                            firstParagraphControls: [],
                            bodyParagraphs: Support.lines("앞", before) + [host]
                        )],
                        index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
                    )
                    var pages: [HwpPage] = []
                    while pages.count < 5, let page = try await paginator.page(at: pages.count) {
                        pages.append(page)
                    }
                    let label = "나눔 \(mode), 앞 \(before)줄"
                    expect(pages.flatMap(Support.notes(on:))).toNot(beEmpty(), description: label)
                    Self.expectNotesBelowTables(on: pages, label)
                }
            }
        }

        /// 나누지 않는 표는 앞선 각주 때문에 뒤 단에도 안 들어가면 다음 쪽까지 간다 — 한 단만 넘기면 쪽 전체 폭인
        /// 각주를 덮는다.
        func testUnsplittableTableSkipsColumnsShortenedByNotes() async throws {
            let host = try Support.host(
                rowHeights: [18000], cells: [Support.lines("칸", 1)], pageBreakProperty: 0
            )
            let noted = try Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 4)
            let pages = try await Support.pages(
                columns: 2, bodyParagraphs: [noted] + Support.lines("글", 2) + [host]
            )
            expect(pages.map { Support.tables(on: $0).count }).to(equal([0, 1]))
            Self.expectNotesBelowTables(on: pages, "나눔 없음")
        }

        /// 쪽 중간에서 시작한 빈 단 묶음이 낮아도 나누지 않는 표는 넘치지 않고 다음 쪽으로 간다.
        func testUnsplittableTableLeavesAShortBand() async throws {
            for columns in [1, 2] {
                for noteLines in [0, 2] {
                    var host = try Support.host(
                        rowHeights: [9000], cells: [Support.lines("칸", 1)], pageBreakProperty: 0
                    )
                    let band = CoreHwp.HwpCtrlId.column(
                        HwpSynthetic.column(count: columns, spacing: 1134)
                    )
                    host.ctrlHeaderArray?.insert(band, at: 0)
                    var before = try Support.lines("앞", 7)
                    if noteLines > 0 {
                        before[0] = try Support.noted(before[0], lineCount: noteLines)
                    }
                    let pages = try await Support.pages(bodyParagraphs: before + [host])
                    let label = "\(columns)단, 각주 \(noteLines)줄"
                    expect(pages.map { Support.tables(on: $0).count })
                        .to(equal([0, 1]), description: label)
                    for page in pages {
                        for table in Support.tables(on: page) {
                            expect(table.frame.maxY) <= Support.bodyBottom(of: page)
                        }
                    }
                }
            }
        }

        /// 조각을 낸 단에는 다시 놓지 않는다 — 각주 자리를 비우느라 행을 남긴 단에, 각주를 싣지 않은 다음 조각이
        /// 이어 놓였다.
        func testCellUnitFragmentClosesItsColumn() async throws {
            for (rowCount, lineCount) in [(11, 5), (12, 5), (12, 9), (13, 3)] {
                for headers in [0, 1] {
                    var rows = try Support.lines("행", rowCount).map { [$0] }
                    let last = rowCount - 1
                    rows[last][0] = try Support.noted(rows[last][0], lineCount: lineCount)
                    let pages = try await Support.pages(columns: 2, bodyParagraphs: [
                        try Support.host(
                            rowHeights: Array(repeating: 1500, count: rowCount), cells: rows,
                            pageBreakProperty: 1, headerRowCount: headers
                        ),
                    ])
                    let label = "\(rowCount)행, 각주 \(lineCount)줄, 제목 \(headers)행"
                    for page in pages {
                        let places = Support.tables(on: page).map(\.frame.minX)
                        expect(Set(places).count).to(equal(places.count), description: label)
                    }
                }
            }
        }

        private static func expectNotesBelowTables(on pages: [HwpPage], _ label: String) {
            for (index, page) in pages.enumerated() {
                let noteTop = Support.notes(on: page).map(\.frame.minY).min() ?? .infinity
                for table in Support.tables(on: page) {
                    expect(table.frame.maxY)
                        .to(beLessThanOrEqualTo(noteTop + 0.01), description: "\(label), \(index)쪽")
                }
            }
        }
    }
#endif
