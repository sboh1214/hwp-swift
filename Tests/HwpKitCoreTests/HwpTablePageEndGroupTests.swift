import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// '셀 단위로 나눔' 표가 쪽 끝에서 묶어 옮기는 행들 — 병합 칸으로 이어진 행과 반복할 제목 행.
    final class HwpTablePageEndGroupTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 남은 자리에 꼭 맞는 한 행짜리 자리 차지 표는 그 자리에 놓인다 — 소수 자리 반올림으로 모자란다고 보면 다음
        /// 쪽으로 간다.
        func testSingleRowThatExactlyFitsStaysOnThePage() async throws {
            for pageBreakProperty in [UInt32(0), 1, 2] {
                for height in stride(from: CoreHwp.HWPUNIT(2700), to: 2800, by: 5) {
                    // 쪽 여백 9,920 + 앞 글 네 줄(구역 문단·앞 둘·앵커) 6,400
                    let pages = try await Support.pages(
                        pageHeight: 9920 + 6400 + height,
                        bodyParagraphs: try Support.lines("앞", 2) + [Support.host(
                            rowHeights: [height], cells: [try Support.lines("행", 1)],
                            pageBreakProperty: pageBreakProperty, verticalOffset: 2000
                        )]
                    )
                    expect(pages.map { Support.tables(on: $0).count })
                        .to(equal([1]), description: "\(height) \(pageBreakProperty)")
                }
            }
        }

        private static let wraps: [CoreHwp.HwpCommonCtrlTextWrap] = [.inFrontOfText, .topAndBottom]

        /// 30pt 행(또는 `heights`) `rowCount`개, 세 열. 첫 열은 행마다 한 칸이고 `spans`(열, 시작 행)의 두 행짜리
        /// 병합 칸이 나머지 열에 선다 — 빈 자리는 보통 칸이 채운다.
        private static func host(
            rowCount: Int, spans: [(column: Int, row: Int)], wrap: CoreHwp.HwpCommonCtrlTextWrap,
            heights: [CoreHwp.HWPUNIT]? = nil
        ) throws -> CoreHwp.HwpParagraph {
            let heights = heights ?? Array(repeating: 3000, count: rowCount)
            return try Support.host(
                rowHeights: heights,
                cells: try Support.lines("행", rowCount).map { [$0] },
                pageBreakProperty: 1, textWrap: wrap
            ) { table in
                let model = table.cellArray[0]
                func cell(_ column: Int, _ row: Int, _ span: Int) -> CoreHwp.HwpTableCell {
                    var cell = model
                    cell.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: UInt16(column), rowAddress: UInt16(row),
                        rowSpan: UInt16(span), width: 10000,
                        height: heights[row ..< row + span].reduce(0, +)
                    )
                    cell.paragraphArray = (try? Support.lines("칸 \(column)-\(row)", span)) ?? []
                    return cell
                }
                var cells: [CoreHwp.HwpTableCell] = []
                for row in 0 ..< rowCount {
                    cells.append(table.cellArray[row])
                    for column in 1 ... 2 {
                        let starts = spans.contains { $0 == (column, row) }
                        let covered = spans.contains { $0 == (column, row - 1) }
                        guard !covered else { continue }
                        cells.append(cell(column, row, starts ? 2 : 1))
                    }
                }
                table.cellArray = cells
                table.tableProperty.columnCount = 3
            }
        }

        private static func expectCellsInside(_ table: HwpTableFrame, _ label: String) {
            for cell in table.rows.flatMap(\.cells) {
                expect(cell.cellFrame.maxY)
                    .to(beLessThanOrEqualTo(table.outerFrame.height + 0.01), description: label)
            }
        }

        /// 병합 칸이 서로 엇갈려 이어진 행들은 한 묶음이다 — 한글 12.30은 묶음 전체가 안 들어가면 통째로 다음
        /// 단에서 시작한다(실측 2026-12-25, 글 앞으로·자리 차지). 첫 병합 칸만 보면 둘째 병합 칸이 조각 밖으로
        /// 나가고 다음 조각에서 사라진다.
        func testChainedSpansMoveTogether() async throws {
            for wrap in Self.wraps {
                // 첫 빈 줄과 앞 7줄 → 남은 자리 72.8pt − 바깥 여백 5.66pt
                let pages = try await Support.pages(
                    bodyParagraphs: try Support.lines("앞", 7) + [try Self.host(
                        rowCount: 4, spans: [(1, 0), (2, 1)], wrap: wrap
                    )]
                )
                expect(pages.map { Support.tables(on: $0).map(\.table.rows.count) })
                    .to(equal([[], [4]]), description: "\(wrap)")
            }
        }

        /// 표 중간의 묶음은 그 앞 행까지만 놓고 넘긴다 (한글 실측).
        func testPageEndsBeforeAChainInTheMiddle() async throws {
            for wrap in Self.wraps {
                // 첫 빈 줄과 앞 5줄 → 104.8 − 5.66 = 99.1pt: 세 행까지 들어가지만 묶음은 1행부터 3행까지다.
                let pages = try await Support.pages(
                    bodyParagraphs: try Support.lines("앞", 5) + [try Self.host(
                        rowCount: 5, spans: [(1, 1), (2, 2)], wrap: wrap
                    )]
                )
                expect(pages.map { Support.tables(on: $0).map(\.table.rows.count) })
                    .to(equal([[1], [4]]), description: "\(wrap)")
                for table in pages.flatMap({ Support.tables(on: $0) }) {
                    Self.expectCellsInside(table.table, "\(wrap)")
                }
            }
        }

        /// 뒤 단으로 넘긴 묶음의 각주도 앞 단에서 자리를 비운다 — 각주는 쪽 전체 폭이라 앞 단의 조각을 덮는다. 묶음의
        /// 어느 행에 달렸든 같다: 앞 단에서 넘친 첫 행까지만 세면 그 뒤 행의 각주가 앞 단을 덮는다 (PR 리뷰).
        func testNotesOfAGroupMovedToTheNextColumnStayBelowTheFirst() async throws {
            let lineCounts = Array(1 ... 8) + [16]
            for index in 0 ..< 3 * lineCounts.count {
                let notedRow = UInt16(3 + index / lineCounts.count)
                let lineCount = lineCounts[index % lineCounts.count]
                var host = try Self.host(
                    rowCount: 6, spans: [(1, 3), (2, 4)], wrap: .topAndBottom,
                    heights: [4000, 4000, 4000, 2500, 2500, 2500]
                )
                guard case var .table(table)? = host.ctrlHeaderArray?.first else {
                    return fail("표 컨트롤이 없다")
                }
                let index = try XCTUnwrap(table.cellArray.firstIndex {
                    $0.header.cellProperty?.rowAddress == notedRow
                })
                table.cellArray[index].paragraphArray = try Support.lines("행", 1).map {
                    try Support.noted($0, lineCount: lineCount)
                }
                host.ctrlHeaderArray = [.table(table)]
                let pages = try await Support.pages(columns: 2, bodyParagraphs: [host])
                for (number, page) in pages.enumerated() {
                    let noteTop = Support.notes(on: page).map(\.frame.minY).min() ?? .infinity
                    for table in Support.tables(on: page) {
                        expect(table.frame.maxY).to(
                            beLessThanOrEqualTo(noteTop + 0.01),
                            description: "\(notedRow)행의 각주 \(lineCount)줄, \(number)쪽"
                        )
                    }
                }
                // 묶음은 갈리지 않는다.
                let holder = pages.lazy.flatMap { Support.tables(on: $0) }.first { fragment in
                    fragment.table.rows.flatMap(\.cells).contains { $0.row == 3 }
                }
                expect(holder?.table.rows.flatMap(\.cells).map(\.row).max())
                    .to(equal(5), description: "\(notedRow)행의 각주 \(lineCount)줄")
            }
        }

        /// 쪽보다 큰 묶음은 옮길 자리가 없다. 글 앞으로 표는 다음 쪽에서 병합 칸까지 함께 갈라 글을 잃지
        /// 않는다 — 한글은 통째로 두어 쪽 밖으로 넘친다.
        func testChainTallerThanAPageKeepsItsText() async throws {
            for before in [0, 8] {
                let spans = (0 ..< 11).map { (column: 1 + $0 % 2, row: $0) }
                let host = try Self.host(rowCount: 12, spans: spans, wrap: .inFrontOfText)
                guard case let .table(model)? = host.ctrlHeaderArray?.first else {
                    return fail("표 컨트롤이 없다")
                }
                let pages = try await Support.pages(
                    bodyParagraphs: try Support.lines("앞", before) + [host]
                )
                for (index, page) in pages.enumerated() {
                    for table in Support.tables(on: page) {
                        Self.expectCellsInside(table.table, "앞 \(before)줄 \(index)쪽")
                        expect(table.frame.maxY)
                            .to(beLessThanOrEqualTo(Support.bodyBottom(of: page) + 0.01))
                    }
                }
                let texts = model.cellArray.flatMap(\.paragraphArray).count
                expect(pages.flatMap { Support.cellTexts(on: $0) }.count)
                    .to(equal(texts), description: "앞 \(before)줄")
                expect(Set(pages.flatMap { Support.cellTexts(on: $0) }).count).to(equal(texts))
            }
        }

        /// 뒤 행의 각주 때문에 제목 묶음만 남길 때, 각주 없이 들어가는 본문 행도 함께 남긴다 — 제목만 놓으면
        /// 같은 단에 되풀이한 제목과 그 행이 바로 이어 놓인다.
        func testHeaderGroupIsFollowedByTheRowsThatFit() async throws {
            for before in 4 ... 9 {
                for noteLines in 1 ... 6 {
                    var cells = try Support.lines("행", 4).map { [$0] }
                    cells[3][0] = try Support.noted(cells[3][0], lineCount: noteLines)
                    let pages = try await Support.pages(
                        bodyParagraphs: try Support.lines("앞", before) + [try Support.host(
                            rowHeights: [1500, 1500, 1500, 3000], cells: cells,
                            pageBreakProperty: 1, headerRowCount: 2
                        )]
                    )
                    let label = "앞 \(before)줄, 각주 \(noteLines)줄"
                    for page in pages {
                        expect(Support.tables(on: page).count)
                            .to(beLessThanOrEqualTo(1), description: label)
                        if let top = Support.notes(on: page).map(\.frame.minY).min() {
                            for table in Support.tables(on: page) {
                                expect(table.frame.maxY)
                                    .to(beLessThanOrEqualTo(top + 0.01), description: label)
                            }
                        }
                    }
                    expect(pages.flatMap { Support.cellTexts(on: $0) }.filter { $0 == "행 3" }.count)
                        .to(equal(1), description: label)
                }
            }
        }

        /// 되풀이한 제목과 함께는 안 들어가고 제목 없이는 들어가는 병합 묶음은, 그 조각만 제목을 빼고 통째로
        /// 놓는다 — 행 하나일 때와 같다. 첫 행만 보고 제목을 남기면 병합 칸이 조각 밖으로 나간다. 한글은 제목을
        /// 되풀이하고 묶음을 쪽 밖으로 넘긴다 (12.30 실측).
        func testMergedGroupDropsTheRepeatedHeaderThatDoesNotFit() async throws {
            for wrap in Self.wraps {
                for before in 0 ... 9 {
                    // 제목 80, 앞 행 `before`개 × 15, 묶음 60 + 60, 끝 행 15
                    let leading = Array(repeating: CoreHwp.HWPUNIT(1500), count: before)
                    let heights = [8000] + leading + [6000, 6000, 1500]
                    let host = try Support.host(
                        rowHeights: heights,
                        cells: try Support.lines("행", heights.count).map { [$0] },
                        pageBreakProperty: 1, headerRowCount: 1, textWrap: wrap
                    ) { table in
                        var merged = table.cellArray[before + 1]
                        merged.header.cellProperty = CoreHwp.HwpTableCellProperty(
                            columnAddress: 1, rowAddress: UInt16(before + 1), rowSpan: 2,
                            width: 10000, height: 12000
                        )
                        merged.paragraphArray = (try? Support.lines("병합", 1)) ?? []
                        table.cellArray.insert(merged, at: before + 2)
                        table.tableProperty.columnCount = 2
                    }
                    let pages = try await Support.pages(bodyParagraphs: [host])
                    let tables = pages.flatMap { Support.tables(on: $0) }
                    let label = "\(wrap), 앞 \(before)행"
                    for table in tables {
                        Self.expectCellsInside(table.table, label)
                    }
                    let texts = pages.map { Support.cellTexts(on: $0) }
                    let group = texts.filter { $0.contains("병합 0") }
                    expect(group.count).to(equal(1), description: label)
                    expect(group.first).to(
                        contain("행 \(before + 1)", "행 \(before + 2)"), description: label
                    )
                    // 나머지 조각은 제목을 되풀이한다.
                    let others = tables.filter {
                        !$0.table.rows.flatMap(\.cells).flatMap(\.paragraphs)
                            .contains { $0.attributedString.string == "병합 0" }
                    }
                    expect(others.allSatisfy { $0.table.rows[0].rowFrame.height > 79 })
                        .to(beTrue(), description: label)
                }
            }
        }

        /// 제 각주 때문에 빈 쪽에도 통째로 안 들어가는 묶음은 병합 칸까지 함께 가른다 (PR 리뷰) — 첫 행만 담고 병합
        /// 칸을 통째로 그리면 각주를 덮고 아래 조각이 없다. 가른 행의 각주도 비워 둔 자리 안에 놓인다. 셀 단위 나눔이라
        /// 행은 자르지 않는다 — 뒤 행의 각주까지 비우면 안 들어가는 큰 첫 행도 제 각주만 보고 통째로 놓는다.
        func testGroupPushedOutByItsNotesIsCutWithItsSpan() async throws {
            for (columns, notedRow, heights) in [
                (1, 0, [CoreHwp.HWPUNIT(7000), 7000, 2000]), (1, 1, [7000, 7000, 2000]),
                (2, 0, [7000, 7000, 2000]), (2, 1, [7000, 7000, 2000]),
                (1, 1, [12000, 6000, 2000]), (2, 1, [12000, 6000, 2000]),
            ] {
                for lineCount in stride(from: 1, through: 24, by: 1) {
                    var host = try Self.host(
                        rowCount: 3, spans: [(1, 0)], wrap: .topAndBottom, heights: heights
                    )
                    guard case var .table(table)? = host.ctrlHeaderArray?.first else {
                        return fail("표 컨트롤이 없다")
                    }
                    let index = try XCTUnwrap(table.cellArray.firstIndex {
                        $0.header.cellProperty?.rowAddress == UInt16(notedRow)
                    })
                    table.cellArray[index].paragraphArray[0] = try Support.noted(
                        table.cellArray[index].paragraphArray[0], lineCount: lineCount
                    )
                    let texts = table.cellArray.flatMap(\.paragraphArray).count
                    host.ctrlHeaderArray = [.table(table)]
                    let pages = try await Support.pages(columns: columns, bodyParagraphs: [host])
                    let label = "\(columns)단, \(heights), \(notedRow)행의 각주 \(lineCount)줄"
                    for page in pages {
                        let noteTop = Support.notes(on: page).map(\.frame.minY).min() ?? .infinity
                        for table in Support.tables(on: page) {
                            Self.expectCellsInside(table.table, label)
                            expect(table.frame.maxY)
                                .to(beLessThanOrEqualTo(noteTop + 0.01), description: label)
                        }
                    }
                    expect(pages.flatMap { Support.cellTexts(on: $0) }.count)
                        .to(equal(texts), description: label)
                    let drawn = pages.flatMap { Support.tables(on: $0) }.flatMap(\.table.rows)
                        .map { $0.rowFrame.height.rounded() }
                    expect(drawn).to(equal(heights.map { CGFloat($0) / 100 }), description: label)
                }
            }
        }

        /// 앞 문단의 각주가 이어진 쪽에서도 같다 — 묶음이 빈 쪽에도 안 들어가면 첫 행이 들어갈 쪽까지 넘기고, 이어진
        /// 각주 위의 좁은 자리에서 그 행을 가르지 않는다. 병합 없는 행은 원래 그렇게 넘긴다. 글 앞·뒤로 표는 보통 묶음처럼
        /// 각주에 겹쳐 놓는다.
        func testGroupTallerThanThePageKeepsItsFirstRowBelowContinuedNotes() async throws {
            for (heights, ownNote, wrap) in [
                ([CoreHwp.HWPUNIT(16600), 11900, 2000], 0, Self.wraps[1]),
                ([12000, 6000, 2000], 8, Self.wraps[1]), ([16600, 11900, 2000], 0, Self.wraps[0]),
            ] {
                for lineCount in stride(from: 1, through: 24, by: 1) {
                    var host = try Self.host(
                        rowCount: 3, spans: [(1, 0)], wrap: wrap, heights: heights
                    )
                    if ownNote > 0, case var .table(table)? = host.ctrlHeaderArray?.first {
                        let index = try XCTUnwrap(table.cellArray.firstIndex {
                            $0.header.cellProperty?.rowAddress == 1
                        })
                        table.cellArray[index].paragraphArray[0] = try Support.noted(
                            table.cellArray[index].paragraphArray[0], "칸", lineCount: ownNote
                        )
                        host.ctrlHeaderArray = [.table(table)]
                    }
                    let before = try Support.noted(
                        HwpSynthetic.textParagraph("앞"), "앞", lineCount: lineCount
                    )
                    let pages = try await Support.pages(bodyParagraphs: [before, host])
                    let drawn = pages.flatMap { Support.tables(on: $0) }.flatMap(\.table.rows)
                        .map { $0.rowFrame.height.rounded() }
                    expect(drawn).to(
                        equal(heights.map { CGFloat($0) / 100 }),
                        description: "\(wrap), \(heights), 앞 각주 \(lineCount)줄"
                    )
                }
            }
        }

        /// 빈 쪽보다 큰 묶음을 가를 때도 제 각주와 함께 들어가는 행은 다 담는다 — 첫 행만 담고 자리를 남기지 않는다.
        func testGroupTallerThanThePageFillsThePageBesideItsNotes() async throws {
            for (columns, notedRow) in [(1, 0), (1, 1), (2, 0), (2, 1)] {
                var cells = try Support.lines("행", 4).map { [$0] }
                cells[notedRow][0] = try Support.noted(cells[notedRow][0], lineCount: 2)
                let host = try Support.host(
                    rowHeights: [5000, 5000, 12000, 3000], cells: cells, pageBreakProperty: 1
                ) { table in
                    // 앞의 세 행(220pt)을 덮는 병합 칸
                    var span = table.cellArray[0]
                    span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: 1, rowAddress: 0, rowSpan: 3, width: 10000, height: 22000
                    )
                    span.paragraphArray = (try? Support.lines("병합", 1)) ?? []
                    table.cellArray.insert(span, at: 1)
                    table.tableProperty.columnCount = 2
                }
                let pages = try await Support.pages(columns: columns, bodyParagraphs: [host])
                let drawn = pages.flatMap { Support.tables(on: $0) }
                    .map { $0.table.rows.map { $0.rowFrame.height.rounded() } }
                expect(drawn).to(
                    equal([[50, 50], [120, 30]]), description: "\(columns)단, \(notedRow)행의 각주"
                )
            }
        }

        /// 묶음이 들어가는지와 조각을 채우는 것은 같은 여유로 본다 — 들어간다고 보고 첫 행만 담으면 병합 칸이
        /// 조각 밖으로 나간다.
        func testGroupThatFitsWithinRoundingIsPlacedWhole() throws {
            var table = try HwpSynthetic.table(
                cellWidth: 10000, rowHeights: [4500, 4502, 3000],
                cellParagraphs: try Support.lines("행", 3).map { [[$0]] }
            )
            var merged = table.cellArray[0]
            merged.header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 1, rowAddress: 0, rowSpan: 2, width: 10000, height: 9002
            )
            table.cellArray.insert(merged, at: 1)
            table.tableProperty.columnCount = 2
            let frame = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get()
            let rows = frame.rows[...]
            let group = try XCTUnwrap(HwpTableSplitter.mergedGroupHeight(rows, limit: 200))
            expect(group).to(beCloseTo(90.02, within: 0.001))
            for short in [CGFloat(0), 0.004, 0.008, 0.02] {
                let room = group - short
                let fits = HwpTableSplitter.mergedGroupHeight(rows, limit: room) != nil
                let fill = HwpTableSplitter.fillSegment(rows: rows, remaining: room)
                expect(fits).to(equal(short < 0.01), description: "\(short)")
                expect(fill.consumed).to(equal(fits ? 2 : 1), description: "\(short)")
            }
        }
    }
#endif
