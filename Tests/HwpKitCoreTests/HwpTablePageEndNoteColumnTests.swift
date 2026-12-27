import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// '나눔' 표가 칸 각주 자리를 비우느라 단을 덜 채울 때 뒤 조각이 놓이는 자리.
    final class HwpTablePageEndNoteColumnTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 각주와 함께 끝내려고 표의 끝을 남긴 단에는 다시 조각을 놓지 않는다 — 비워 둔 자리에 반복 제목과
        /// 몇 줄이 한 번 더 놓였다.
        func testHeldRestDoesNotRefillTheSameColumn() async throws {
            for columns in [1, 2] {
                var body = try Support.lines("줄", 9)
                body[0] = try Support.noted(body[0], lineCount: 16)
                let pages = try await Support.pages(columns: columns, bodyParagraphs: [
                    try Support.host(
                        rowHeights: [3000, 14500],
                        cells: [[try HwpSynthetic.textParagraph("제목")], body], headerRowCount: 1
                    ),
                ])
                for (index, page) in pages.enumerated() {
                    let label = "\(columns)단 \(index)쪽"
                    let places = Support.tables(on: page).map(\.frame.minX)
                    expect(Set(places).count).to(equal(places.count), description: label)
                    Self.expectNotesBelowTables(on: page, label)
                }
                expect(pages.flatMap { Support.cellTexts(on: $0) }.filter { $0.hasPrefix("줄") })
                    .to(equal((0 ..< 9).map { "줄 \($0)" }), description: "\(columns)단")
            }
        }

        /// 상한 때문에 각주 자리를 비워도 한 단에 두 조각을 놓지 않고, 그 각주의 행까지 못 그리면 자리를 비우지 않는다.
        func testSpaceLeftByUnplacedNotesIsNotRefilled() async throws {
            for noted in 4 ... 10 {
                var rows = try Support.lines("행", 24).map { [$0] }
                rows[noted][0] = try Support.noted(rows[noted][0], lineCount: 9)
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    columns: 2, pageHeight: 30000, bodyParagraphs: [try Support.host(
                        rowHeights: Array(repeating: 3000, count: 24), cells: rows
                    )]
                )
                await paginator.overrideMaximumTableSegments(2)
                let first = try await paginator.page(at: 0)
                let page = try XCTUnwrap(first)
                let pieces = Support.tables(on: page)
                // 6행의 각주는 어느 단에도 못 싣는다 — 그 앞 행까지 첫 단이 다 담는다.
                let count = noted == 6 ? 1 : 2
                expect(pieces.count).to(equal(count), description: "각주 \(noted)행")
                expect(Set(pieces.map(\.frame.minX)).count).to(equal(count), description: "각주 \(noted)행")
                let texts = Support.cellTexts(on: page).map { $0.filter { $0 != "\r" } }
                expect(Array(texts.prefix(6)))
                    .to(equal((0 ..< 6).map { "행 \($0)" }), description: "각주 \(noted)행")
                if noted == 6 {
                    expect(pieces[0].frame.height).to(beGreaterThan(170))
                }
                Self.expectNotesBelowTables(on: page, "각주 \(noted)행")
            }
        }

        /// 조각 상한이 뒤 단에서 걸려도, 거기까지 그릴 행의 각주 자리를 앞 단 조각부터 비운다 — 각주는 쪽
        /// 전체 폭이라 마지막 조각과 함께 실리면 앞 단의 조각을 덮는다.
        func testSegmentCapReservesNotesInEarlierColumns() async throws {
            for (columns, cap) in [(3, 2), (3, 3), (2, 2)] {
                for row in [0, 5] {
                    var rows = try Support.lines("행", 24).map { [$0] }
                    rows[row][0] = try Support.noted(rows[row][0], lineCount: 2)
                    let paginator = FloatingTablePrecedesTextSupport.paginator(
                        columns: columns, pageHeight: 30000, bodyParagraphs: [try Support.host(
                            rowHeights: Array(repeating: 3000, count: 24), cells: rows
                        )]
                    )
                    await paginator.overrideMaximumTableSegments(cap)
                    let first = try await paginator.page(at: 0)
                    let page = try XCTUnwrap(first)
                    let label = "\(columns)단 상한 \(cap), 각주 \(row)행"
                    expect(Support.tables(on: page).count).to(equal(cap), description: label)
                    expect(Support.notes(on: page)).toNot(beEmpty(), description: label)
                    Self.expectNotesBelowTables(on: page, label)
                }
            }
        }

        /// 각주 자리를 비우느라 제목 반복이 빠지면 조각에 행이 더 들어간다 — 늘어난 행의 각주 자리까지 비운다.
        func testNotesOfRowsGainedByDroppingTheHeaderAreReserved() async throws {
            var rows = try Support.lines("행", 8).map { [$0] }
            for row in [4, 5] {
                rows[row][0] = try Support.noted(rows[row][0], lineCount: 3)
            }
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: [try Support.host(
                    rowHeights: [10000, 3000, 3000, 2000, 9000, 3000, 3000, 3000], cells: rows,
                    headerRowCount: 1
                )]
            )
            // 둘째 조각이 상한이다 — 제목을 되풀이하면 4행까지, 빼면 5행까지 들어간다.
            await paginator.overrideMaximumTableSegments(2)
            var noted = 0
            for index in await 0 ..< paginator.totalPages() {
                guard let page = try await paginator.page(at: index) else { continue }
                noted += Support.notes(on: page).count
                Self.expectNotesBelowTables(on: page, "\(index)쪽")
            }
            expect(noted) > 0
        }

        /// 뒤 단에서 제목 반복을 빼면 끝나는 표도 앞 단 조각부터 각주 자리를 비운다 — 앞보기가 제목을 빼 보지
        /// 않으면 이 쪽에서 안 끝나는 줄 알고 앞 단을 바닥까지 채운다.
        func testLookaheadDropsTheHeaderLikeThePlacement() async throws {
            var tall = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            tall.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 5000, height: 8000)),
            ]
            var rows = try Support.lines("행", 4).map { [$0] }
            rows[1][0] = try Support.noted(rows[1][0], lineCount: 1)
            let host = try Support.host(
                rowHeights: [12000, 5000, 3000, 6000], cells: rows, headerRowCount: 1
            ) { table in
                var span = table.cellArray[2]
                span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                    columnAddress: 1, rowAddress: 2, rowSpan: 2, width: 10000, height: 9000
                )
                span.paragraphArray = [tall]
                table.cellArray.insert(span, at: 3)
                table.tableProperty.columnCount = 2
            }
            for before in 0 ... 2 {
                let pages = try await Support.pages(
                    columns: 2, bodyParagraphs: try Support.lines("앞", before) + [host]
                )
                for (index, page) in pages.enumerated() {
                    Self.expectNotesBelowTables(on: page, "앞 \(before)줄, \(index)쪽")
                }
                expect(pages.flatMap(Support.notes(on:))).toNot(beEmpty())
            }
        }

        /// 셀 단위 나눔에서 반복 제목 묶음은 제 각주만으로 자리를 잰다 — 뒤 본문 행의 큰 각주까지 미리 비우면
        /// 빈 쪽에서도 제목이 갈린다.
        func testHeaderGroupIsNotSplitByTheNotesOfLaterRows() async throws {
            for before in [0, 3, 8] {
                var rows = try Support.lines("행", 4).map { [$0] }
                rows[2][0] = try Support.noted(rows[2][0], lineCount: 16)
                let pages = try await Support.pages(
                    bodyParagraphs: try Support.lines("앞", before) + [try Support.host(
                        rowHeights: [6000, 6000, 3000, 3000], cells: rows, pageBreakProperty: 1,
                        headerRowCount: 2
                    )]
                )
                let first = try XCTUnwrap(pages.flatMap { Support.tables(on: $0) }.first)
                expect(first.table.rows.count)
                    .to(beGreaterThanOrEqualTo(2), description: "앞 \(before)줄")
                for (index, page) in pages.enumerated() {
                    Self.expectNotesBelowTables(on: page, "앞 \(before)줄, \(index)쪽")
                }
            }
        }

        /// 되풀이한 제목 아래에 병합 칸의 다음 줄이 안 들어가면 그 조각만 제목 없이 채운다 — 제목을 둔 채
        /// 강제로 자르면 병합 칸이 조각 밖으로 넘친다.
        func testHeaderIsDroppedWhenASpanCannotContinueBelowIt() async throws {
            // 제목 아래에 남는 높이가 한 줄 안팎이 되도록 제목 높이를 바꿔 가며 본다.
            for header in stride(from: CoreHwp.HWPUNIT(17000), through: 19400, by: 200) {
                let host = try Support.host(
                    rowHeights: [header, 1000, 1000, 1000, 16000],
                    cells: try ["제목", "가", "나", "다", "라"].map {
                        [try HwpSynthetic.textParagraph($0)]
                    },
                    headerRowCount: 1
                ) { table in
                    var span = table.cellArray[1]
                    span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: 1, rowAddress: 1, rowSpan: 4, width: 10000, height: 19000
                    )
                    span.paragraphArray = (try? Support.lines("줄", 10)) ?? []
                    table.cellArray.insert(span, at: 2)
                    table.tableProperty.columnCount = 2
                }
                let pages = try await Support.pages(bodyParagraphs: [host])
                expect(pages.count).to(beLessThan(12), description: "제목 \(header)")
                for (index, page) in pages.enumerated() {
                    for (_, table) in Support.tables(on: page) {
                        let bottom = table.rows.flatMap(\.cells).map(\.cellFrame.maxY).max() ?? 0
                        expect(bottom).to(
                            beLessThanOrEqualTo(table.outerFrame.height + 0.01),
                            description: "제목 \(header), \(index)쪽"
                        )
                    }
                }
            }
        }

        private static func expectNotesBelowTables(on page: HwpPage, _ label: String) {
            guard let top = Support.notes(on: page).map(\.frame.minY).min() else { return }
            for table in Support.tables(on: page) {
                expect(table.frame.maxY).to(beLessThanOrEqualTo(top + 0.01), description: label)
            }
        }

        /// 뒤 단에서 끝날 표인지는 조각마다 지워질 셀 간격을 빼고 본다 — 간격째 세면 이 쪽에서 안 끝난다고 보고
        /// 앞 단에 각주 자리를 안 비워, 각주가 앞 단의 조각을 덮는다.
        func testCellSpacingDoesNotHideTheClosingColumn() async throws {
            for spacing in [CoreHwp.HWPUNIT16(0), 3000, 11000] {
                for height in [CoreHwp.HWPUNIT(15000), 15500, 16000, 16500, 17000] {
                    // 첫 행이 첫 단을 채우고 `height`만큼 둘째 단에 남는다.
                    var cells = try Support.lines("행", 2).map { [$0] }
                    cells[1][0] = try Support.noted(cells[1][0])
                    let pages = try await Support.pages(columns: 3, bodyParagraphs: [
                        try Support.host(
                            rowHeights: [17900 + height, height], cells: cells
                        ) { table in
                            table.tableProperty.cellSpacing = spacing
                        },
                    ])
                    for (index, page) in pages.enumerated() {
                        Self.expectNotesBelowTables(
                            on: page, "간격 \(spacing), 행 \(height), \(index)쪽"
                        )
                    }
                }
            }
        }

        /// 한 번 버린 바깥 여백은 뒤 단의 앞보기에서도 없다 — 되살리면 이 쪽에서 끝날 표가 안 끝난다고 보고 앞 단에
        /// 각주 자리를 안 비운다.
        func testLookaheadKeepsDroppedMargins() async throws {
            var noted = 0
            for last in stride(from: CoreHwp.HWPUNIT(5000), through: 9000, by: 500) {
                var cells = try Support.lines("행", 4).map { [$0] }
                cells[3][0] = try Support.noted(cells[3][0])
                let host = try Support.host(
                    rowHeights: [10400, 16000, 10000, last], cells: cells
                ) { $0.commonCtrlProperty.marginArray = [0, 0, 8000, 0] }
                // 첫 단에는 호스트의 글 한 줄(16pt)을 뺀 184pt가 남아 위 여백과 첫 행이 꼭 맞는다.
                let pages = try await Support.pages(columns: 3, bodyParagraphs: [host])
                for (index, page) in pages.enumerated() {
                    noted += Support.notes(on: page).count
                    Self.expectNotesBelowTables(on: page, "끝 행 \(last), \(index)쪽")
                }
            }
            expect(noted) > 0
        }

        /// 셀 간격까지는 안 들어가 앞 행에서 끝난 단에 다음 행을 이어 놓지 않는다 — 새 조각은 앞 셀 간격을 지우므로
        /// 같은 자리에 들어가고, 저작한 간격 없이 붙는다.
        func testRowRejectedAtASpacedBoundaryStartsTheNextColumn() async throws {
            for (mode, second) in [(UInt32(2), CoreHwp.HWPUNIT(4000)), (1, 1500)] {
                for columns in [1, 2] {
                    for room in stride(from: CoreHwp.HWPUNIT(1000), through: 4500, by: 250) {
                        // 본문 200pt, 표 바깥 여백 위·아래 2.83pt씩
                        let host = try Support.host(
                            rowHeights: [19434 - room, second],
                            cells: Support.lines("행", 2).map { [$0] }, pageBreakProperty: mode
                        ) { $0.tableProperty.cellSpacing = 2000 }
                        let pages = try await Support.pages(columns: columns, bodyParagraphs: [host])
                        let label = "나눔 \(mode), \(columns)단, 남은 자리 \(room)"
                        for page in pages {
                            let places = Support.tables(on: page).map(\.frame.minX)
                            expect(Set(places).count).to(equal(places.count), description: label)
                        }
                        expect(pages.flatMap { Support.cellTexts(on: $0) }.filter { !$0.isEmpty })
                            .to(equal(["행 0", "행 1"]), description: label)
                    }
                }
            }
        }

        /// 본문 행의 각주 때문에 제목 묶음을 가르지 않는다 (PR 리뷰) — 마지막 단에서 넘긴 행의 각주는 다음 쪽에
        /// 실리므로 이 쪽의 자리를 비우지 않고, 첫 단이면 넘긴 행을 다음 쪽으로 보낸다.
        func testLaterNoteDoesNotCutTheHeaderGroup() async throws {
            for (columns, before) in [(1, 0), (2, 0), (2, 11), (3, 0), (3, 23)] {
                var cells = try Support.lines("행", 4).map { [$0] }
                cells[2][0] = try Support.noted(cells[2][0], lineCount: 16)
                let host = try Support.host(
                    rowHeights: [6000, 6000, 3000, 3000], cells: cells, pageBreakProperty: 1,
                    headerRowCount: 2
                )
                let pages = try await Support.pages(
                    columns: columns, bodyParagraphs: Support.lines("앞", before) + [host]
                )
                let label = "\(columns)단, 앞 글 \(before)줄"
                // 첫 조각에 제목 두 행이 다 있고, 어느 행도 갈리지 않는다.
                let first = pages.lazy.flatMap { Support.tables(on: $0) }.first?.table
                expect(first?.rows.prefix(2).map(\.rowFrame.height))
                    .to(equal([60, 60]), description: label)
                expect(pages.flatMap { Support.cellTexts(on: $0) }.filter { !$0.isEmpty }.suffix(1))
                    .to(equal(["행 3"]), description: label)
                for page in pages {
                    Self.expectNotesBelowTables(on: page, label)
                }
            }
        }

        /// 뒤 단에 실으면 각주가 앞 단의 조각을 덮을 행은 다음 쪽에 놓는다 — 각주는 쪽 전체 폭이다. 앞 단에 들어갈
        /// 행들의 각주만 미리 비우면, 앞 단에 못 들어간 뒤 행의 각주가 앞 단을 덮었다.
        func testNoteOfALaterColumnDoesNotCoverTheEarlierFragment() async throws {
            for columns in [2, 3] {
                for noted in 0 ..< 12 {
                    for lineCount in [1, 3, 16] {
                        var cells = try Support.lines("행", 12).map { [$0] }
                        cells[noted][0] = try Support.noted(cells[noted][0], lineCount: lineCount)
                        let pages = try await Support.pages(columns: columns, bodyParagraphs: [
                            try Support.host(
                                rowHeights: Array(repeating: 3000, count: 12), cells: cells,
                                pageBreakProperty: 1
                            ),
                        ])
                        let label = "\(columns)단, \(noted)행의 각주 \(lineCount)줄"
                        expect(pages.flatMap { Support.cellTexts(on: $0) })
                            .to(equal((0 ..< 12).map { "행 \($0)" }), description: label)
                        // 각주 16줄은 한 쪽에 다섯 줄씩 네 쪽에 걸친다.
                        expect(pages.count).to(beLessThanOrEqualTo(5), description: label)
                        for page in pages {
                            Self.expectNotesBelowTables(on: page, label)
                        }
                    }
                }
            }
        }

        /// 되풀이할 제목만 빼면 제 각주와 함께 빈 뒤 단에 들어가는 행도 다음 쪽으로 넘기지 않는다 (PR 리뷰) — 다음 쪽에
        /// 자리가 더 있어 제목을 지킬 수 있어도, 각주 없는 행처럼 이 조각의 제목만 뺀다.
        func testRowFittingWithoutTheHeaderStaysInTheEmptyColumn() async throws {
            for (heights, reserved) in [
                ([CoreHwp.HWPUNIT(6000), 6000, 13500], 0), ([6000, 3000, 9000], 2),
            ] {
                var rows = try ["제목", "앞", "행"].map { [try HwpSynthetic.textParagraph($0)] }
                rows[2][0] = try Support.noted(rows[2][0], lineCount: 1)
                var body = [try Support.host(
                    rowHeights: heights, cells: rows, pageBreakProperty: 1, headerRowCount: 1
                )]
                if reserved > 0 {
                    body.insert(try Support.noted(
                        HwpSynthetic.textParagraph("본문"), "본문 각주", lineCount: reserved
                    ), at: 0)
                }
                let pages = try await Support.pages(columns: 2, bodyParagraphs: body)
                let label = "본문 각주 \(reserved)줄"
                let tables = Support.tables(on: try XCTUnwrap(pages.first))
                expect(tables.map {
                    $0.table.rows.flatMap(\.cells).flatMap(\.paragraphs).map(\.attributedString.string)
                }).to(equal([["제목", "앞"], ["행"]]), description: label)
                Self.expectNotesBelowTables(on: pages[0], label)
            }
        }

        /// 여백만 버리면 제 각주와 함께 빈 뒤 단에 들어가는 행은 다음 쪽으로 넘기지 않는다.
        func testRowThatFitsWithoutMarginsStaysInTheFreshColumn() async throws {
            for height in stride(from: CoreHwp.HWPUNIT(15000), through: 18600, by: 300) {
                let rows = try [
                    [HwpSynthetic.textParagraph("첫 행")],
                    [Support.noted(HwpSynthetic.textParagraph("큰 행"), lineCount: 1)],
                ]
                let pages = try await Support.pages(columns: 2, bodyParagraphs: [try Support.host(
                    rowHeights: [15000, height], cells: rows, pageBreakProperty: 1
                )])
                // 각주 한 줄(10pt)을 빼면 190.8pt가 남는다.
                expect(pages.map { Support.cellTexts(on: $0) }.first)
                    .to(equal(["첫 행", "큰 행"]), description: "\(height)")
                Self.expectNotesBelowTables(on: pages[0], "\(height)")
            }
        }
    }
#endif
