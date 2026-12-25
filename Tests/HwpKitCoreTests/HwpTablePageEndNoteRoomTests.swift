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

        /// 앞 쪽에서 이어진 각주 때문에 안 들어가는 묶음·행은 쪽 맨 위여도 자르지 않고 각주가 끝난 쪽에 통째로
        /// 놓는다 — 한글 12.30은 다음 단에 통째로 놓는다 (실측 2026-12-25, 제목 묶음·병합 묶음·한 행).
        func testCarriedNoteDoesNotCutTheFirstGroup() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for (mode, headers, heights) in [
                    (UInt32(2), 2, [CoreHwp.HWPUNIT(7000), 7000, 1500]), (1, 2, [7000, 7000, 1500]),
                    (1, 0, [14000, 1500]), (0, 0, [14000, 1500]),
                ] {
                    for noteLines in [13, 14, 15, 30] {
                        let pages = try await Support.pages(bodyParagraphs: [
                            try Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: noteLines),
                            try HwpSynthetic.pageBreakParagraph("새 쪽"),
                            try Support.host(
                                rowHeights: heights,
                                cells: Support.lines("행", heights.count).map { [$0] },
                                pageBreakProperty: mode, headerRowCount: headers, textWrap: wrap
                            ),
                        ])
                        let label = "\(wrap), 나눔 \(mode), 제목 \(headers)행, 각주 \(noteLines)줄"
                        // 되풀이한 제목을 빼면 저작한 행 그대로다 — 가른 행도, 제목이 덜 찬 조각도 없다.
                        let tables = pages.flatMap { Support.tables(on: $0) }.map(\.table.rows)
                        let rows = (tables.first ?? []) + tables.dropFirst().flatMap {
                            $0.dropFirst(headers)
                        }
                        expect(rows.map { ($0.rowFrame.height * 100).rounded() })
                            .to(equal(heights.map { CGFloat($0) }), description: label)
                        // 글 앞으로 표는 앵커 쪽만 비우고, 그 뒤에도 남은 각주에는 겹친다 (같은 날 실측).
                        if wrap == .inFrontOfText {
                            let anchored = pages.drop { !Support.texts(on: $0).contains("앵커") }
                            expect(anchored.prefix(2).map { Support.tables(on: $0).isEmpty })
                                .to(equal([true, false]), description: label)
                        } else {
                            Self.expectNotesBelowTables(on: pages, label)
                        }
                    }
                }
            }
        }

        /// 위 여백보다 굵은 각주 구분선은 획 반 두께가 영역 위로 나간다 — 영역이 상한(본문 절반)에 걸려도 표는
        /// 그 획 위에서 끝난다.
        func testTableStaysAboveAThickSeparatorOfAFullNoteArea() async throws {
            let shape = try HwpFootnoteContinuationBodyBottomTests.thickDividerShape()
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for (mode, notesInCell) in [(UInt32(2), false), (1, false), (2, true), (1, true)] {
                    let rowCount = 25
                    var rows = try Support.lines("행", rowCount).map { [$0] }
                    var before = try HwpSynthetic.textParagraph("앞")
                    if notesInCell {
                        rows[0][0] = try Support.noted(rows[0][0], lineCount: 30)
                    } else {
                        before = try Support.noted(before, lineCount: 30)
                    }
                    var section = HwpSynthetic.sectionDef(pageHeight: 30000)
                    section.footNoteShape = shape
                    let paginator = HwpPaginator(
                        sections: [HwpSynthetic.section(
                            firstParagraphControls: [.section(section)],
                            bodyParagraphs: [before, try Support.host(
                                rowHeights: Array(repeating: 400, count: rowCount), cells: rows,
                                pageBreakProperty: mode, textWrap: wrap
                            ) { table in
                                // 줄보다 낮은 행 — 쪽 끝까지 촘촘히 찬다.
                                for index in table.cellArray.indices where index > 0 {
                                    table.cellArray[index].paragraphArray = []
                                }
                            }]
                        )],
                        index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
                    )
                    var separators = 0
                    for number in await 0 ..< paginator.totalPages() {
                        guard let page = try await paginator.page(at: number) else { continue }
                        let lines = Support.notes(on: page).compactMap { block -> CGRect? in
                            guard case let .footnote(note)? = block.payload else { return nil }
                            return note.separatorLine.isEmpty ? nil : note.separatorLine
                        }
                        separators += lines.count
                        for table in Support.tables(on: page) {
                            expect(table.frame.maxY).to(
                                beLessThanOrEqualTo((lines.map(\.minY).min() ?? .infinity) + 0.01),
                                description: "\(wrap), 나눔 \(mode), 칸 각주 \(notesInCell), \(number)쪽"
                            )
                        }
                    }
                    expect(separators) > (wrap == .inFrontOfText && notesInCell ? -1 : 0)
                }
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

        /// 칸 안 표의 칸에 달린 각주도 자리를 비운다 — 각주를 모을 때는 칸 안 표까지 걷는데 자리를 잴 때는 건너뛰어,
        /// 다음 쪽을 거의 채운 끝 조각을 그 각주가 덮었다.
        func testNotesInsideANestedTableAreReserved() async throws {
            for pageBreakProperty in [UInt32(1), 2] {
                for rowCount in 5 ... 13 {
                    var rows = try Support.lines("행", rowCount).map { [$0] }
                    let nested = HwpSynthetic.placed(
                        HwpSynthetic.table(
                            cellWidth: 6000, rowHeights: [1500],
                            cellParagraphs: [[[try Support.noted(
                                try HwpSynthetic.textParagraph("안"), lineCount: 4
                            )]]]
                        ),
                        treatAsChar: false
                    )
                    rows[0][0].ctrlHeaderArray = [.table(nested)]
                    let pages = try await Support.pages(bodyParagraphs: [try Support.host(
                        rowHeights: Array(repeating: 3000, count: rowCount), cells: rows,
                        pageBreakProperty: pageBreakProperty
                    )])
                    expect(pages.flatMap { Support.notes(on: $0) }).toNot(beEmpty())
                    Self.expectNotesBelowTables(on: pages, "나눔 \(pageBreakProperty), \(rowCount)행")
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

        /// 조각 상한에 걸린 '나눔' 표에 칸 각주는 없고 **미주만** 있어도 그려진 행의 미주는 남고, 안 그린 행의
        /// 미주는 없다.
        func testSegmentCapKeepsTheEndnotesOfTheDrawnRows() async throws {
            for pageBreak in [UInt32(1), 2] {
                var rows = try Support.lines("행", 20).map { [$0] }
                for row in [0, 19] {
                    rows[row][0].ctrlHeaderArray = try [.endnote(HwpSynthetic.listControl(
                        ctrlId: .endnote, paragraphs: [HwpSynthetic.textParagraph("미주 \(row)행")]
                    ))]
                }
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: [try Support.host(
                        rowHeights: Array(repeating: 3000, count: 20), cells: rows,
                        pageBreakProperty: pageBreak
                    )]
                )
                await paginator.overrideMaximumTableSegments(2)
                var notes = ""
                for index in await 0 ..< paginator.totalPages() {
                    guard let page = try await paginator.page(at: index) else { continue }
                    notes += Support.notes(on: page).compactMap { $0.attributedString?.string }.joined()
                }
                expect(notes).to(contain("미주 0행"), description: "나눔 \(pageBreak)")
                expect(notes).toNot(contain("미주 19행"), description: "나눔 \(pageBreak)")
            }
        }
    }
#endif
