import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 가르지 않으려고 넘긴 것(병합 칸·제목 묶음·'나누지 않음' 표)이 넘긴 자리에서 갈리거나 빈 단을 건너뛰지 않는가.
    final class HwpTablePageEndMovedUnitTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 본문 단의 높이
        private static let columnHeight: CGFloat = 200.8

        /// '셀 단위로 나눔' 표 — 첫 열은 행마다 한 칸이고, 그 뒤 열마다 병합 칸 하나(시작 행, 행 수)다.
        private static func host(
            rowHeights: [CoreHwp.HWPUNIT], spans: [(start: Int, count: Int)], headerRowCount: Int = 0,
            margin: CoreHwp.HWPUNIT16 = 0, wrap: CoreHwp.HwpCommonCtrlTextWrap
        ) throws -> CoreHwp.HwpParagraph {
            try Support.host(
                rowHeights: rowHeights, cells: Support.lines("행", rowHeights.count).map { [$0] },
                pageBreakProperty: 1, headerRowCount: headerRowCount, textWrap: wrap
            ) { table in
                table.commonCtrlProperty.marginArray = [0, 0, margin, margin]
                table.tableProperty.columnCount = UInt16(1 + spans.count)
                for (column, span) in spans.enumerated() {
                    var cell = table.cellArray[span.start]
                    cell.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: UInt16(1 + column), rowAddress: UInt16(span.start),
                        rowSpan: UInt16(span.count), width: 3000,
                        height: rowHeights[span.start ..< span.start + span.count].reduce(0, +)
                    )
                    cell.paragraphArray = (try? Support.lines("병합", 1)) ?? []
                    table.cellArray.append(cell)
                }
            }
        }

        private static func rowCounts(_ pages: [HwpPage]) -> [Int] {
            pages.flatMap { Support.tables(on: $0) }.map { piece in
                piece.table.rows.filter { $0.cells.contains { $0.column == 0 } }.count
            }
        }

        /// 엇갈려 이어진 병합 칸들이 쪽보다 크면 첫 행의 병합 칸만 지킨다. 그 칸을 통째로 두려고 넘긴 쪽에서 바깥 여백이나
        /// 되풀이할 제목 때문에 다시 갈리지 않는다 — 앞 쪽만 비고 조각이 는다.
        func testAMovedSpanIsNotCutByTheMarginOrTheRepeatedHeader() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for margin in stride(from: CoreHwp.HWPUNIT16(0), through: 1500, by: 300) {
                    let pages = try await Support.pages(bodyParagraphs: [Self.host(
                        rowHeights: [6500, 7000, 1400, 4900, 1800], spans: [(0, 4), (2, 3)],
                        margin: margin, wrap: wrap
                    )])
                    expect(Self.rowCounts(pages))
                        .to(equal([4, 1]), description: "\(wrap), 여백 \(margin)")
                }
                // 40pt 제목과 함께는 안 들어가고 제목 없이는 들어가는 170pt 병합 칸
                let pages = try await Support.pages(bodyParagraphs: [Self.host(
                    rowHeights: [4000, 9000, 8000, 5000], spans: [(1, 2), (2, 2)], headerRowCount: 1,
                    wrap: wrap
                )])
                expect(Self.rowCounts(pages)).to(equal([1, 2, 2]), description: "\(wrap)")
            }
        }

        /// 제목 행 묶음을 함께 두려고 넘긴 쪽에서 제목을 가르지 않는다 — 제목 행에서 시작한 병합 칸이 본문까지 이어져 쪽보다
        /// 커도, 제목 행까지는 들어간다.
        func testMovedHeaderRowsStayTogether() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for before in 0 ... 3 {
                    let pages = try await Support.pages(
                        bodyParagraphs: Support.lines("앞", before) + [Self.host(
                            rowHeights: [2000, 2000, 7000, 8000, 2000], spans: [(1, 3), (3, 2)],
                            headerRowCount: 2, wrap: wrap
                        )]
                    )
                    let rows = Self.rowCounts(pages)
                    expect(rows.first).to(equal(4), description: "\(wrap), 앞 \(before)줄")
                    expect(rows.count).to(equal(2), description: "\(wrap), 앞 \(before)줄")
                }
            }
        }

        /// 되풀이한 제목 아래에 첫 줄도 안 들어가는 조각에는 제목을 되풀이하지 않는다 — 글이 조각 밖의 각주 위에 그려진다.
        func testARepeatedHeaderDoesNotPushTheFirstLineOutOfThePiece() async throws {
            for header in stride(from: CoreHwp.HWPUNIT(3000), through: 10000, by: 200) {
                for margin in [CoreHwp.HWPUNIT16(0), 1500, 3000] {
                    let before = try Support.noted(
                        HwpSynthetic.textParagraph("앞"), "앞", lineCount: 16
                    )
                    let pages = try await Support.pages(bodyParagraphs: [before, Self.host(
                        rowHeights: [header, 29000], spans: [], headerRowCount: 1, margin: margin,
                        wrap: .inFrontOfText
                    )])
                    let pieces = pages.flatMap { Support.tables(on: $0) }
                    let label = "제목 \(header), 여백 \(margin)"
                    expect(pieces.flatMap { $0.table.rows.flatMap(\.cells).flatMap(\.paragraphs) }.count)
                        .to(beGreaterThanOrEqualTo(2), description: label)
                    for piece in pieces {
                        for paragraph in piece.table.rows.flatMap(\.cells).flatMap(\.paragraphs) {
                            expect(paragraph.rect.maxY).to(
                                beLessThanOrEqualTo(piece.frame.height + 0.5), description: label
                            )
                        }
                    }
                }
            }
        }

        /// '나누지 않음' 표가 제 각주까지는 빈 쪽에도 안 들어가면, 이어진 각주가 없는 이 쪽의 빈 단도 빈 쪽과 같다 — 건너뛰면
        /// 단 하나와 쪽 하나가 빈다.
        func testAnUnsplittableTableUsesTheNextColumn() async throws {
            for height in stride(from: CoreHwp.HWPUNIT(9000), through: 20000, by: 1000) {
                for lineCount in 1 ... 7 {
                    let cell = try Support.noted(
                        HwpSynthetic.textParagraph("칸"), "칸", lineCount: lineCount
                    )
                    let host = try Support.host(
                        rowHeights: [height], cells: [[cell]], pageBreakProperty: 0
                    ) { $0.commonCtrlProperty.marginArray = [0, 0, 0, 0] }
                    // 첫 단은 앞 글 때문에 모자라다.
                    let pages = try await Support.pages(
                        columns: 2, bodyParagraphs: Support.lines("앞", 7) + [host]
                    )
                    let label = "\(height), 각주 \(lineCount)줄"
                    let pieces = Support.tables(on: pages[0])
                    expect(pieces.count).to(equal(1), description: label)
                    expect(pieces.first?.frame.minX).to(beGreaterThan(200), description: label)
                }
            }
        }

        /// 이 쪽에 앞 문단의 각주가 있어 빈 쪽에서보다 각주를 더 덮는 단은 건너뛴다. 각주 자리가 어차피 상한까지 차면 같다.
        func testAnUnsplittableTableDoesNotCoverMoreNotesThanOnAFreshPage() async throws {
            func covered(_ pages: [HwpPage]) -> CGFloat {
                pages.reduce(0) { most, page in
                    let top = page.blocks.compactMap { block -> CGFloat? in
                        guard case let .footnote(note)? = block.payload else { return nil }
                        return note.separatorLine.minY
                    }.min() ?? .infinity
                    return Support.tables(on: page).reduce(most) { max($0, $1.frame.maxY - top) }
                }
            }
            for height in stride(from: CoreHwp.HWPUNIT(9000), through: 20000, by: 1000) {
                for lineCount in 1 ... 7 {
                    let cell = try Support.noted(
                        HwpSynthetic.textParagraph("칸"), "칸", lineCount: lineCount
                    )
                    let host = try Support.host(
                        rowHeights: [height], cells: [[cell]], pageBreakProperty: 0
                    ) { $0.commonCtrlProperty.marginArray = [0, 0, 0, 0] }
                    let alone = try await Support.pages(bodyParagraphs: [host])
                    let before = try Support.noted(HwpSynthetic.textParagraph("앞"), "앞")
                    let pages = try await Support.pages(columns: 2, bodyParagraphs: [before, host])
                    expect(covered(pages)).to(
                        beLessThanOrEqualTo(max(0, covered(alone)) + 0.5),
                        description: "\(height), 각주 \(lineCount)줄"
                    )
                }
            }
        }
    }

    /// '셀 단위로 나눔' 표가 조각의 한도나 마지막 쪽에서 그칠 때, 그릴 수 있는 행을 남기지 않는가.
    final class HwpTablePageEndWholeRowLimitTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        private static func pages(
            columns: Int, segments: Int? = nil, maximumPages: Int? = nil,
            _ paragraphs: [CoreHwp.HwpParagraph]
        ) async throws -> [HwpPage] {
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: columns, pageHeight: 30000, bodyParagraphs: paragraphs
            )
            if let segments { await paginator.overrideMaximumTableSegments(segments) }
            if let maximumPages { await paginator.overrideMaximumPages(maximumPages) }
            var pages: [HwpPage] = []
            while let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        /// 한도 때문에 그리지 않을 뒤 단의 행을 위해 앞 단에 각주 자리를 비우지 않는다 (PR 리뷰) — 그만큼 앞 행까지 잃는다.
        func testNothingIsReservedForRowsBeyondTheSegmentLimit() async throws {
            for columns in 2 ... 3 {
                for segments in 1 ... columns {
                    func drawn(noted row: Int?) async throws -> [String] {
                        var cells = try Support.lines("행", 24).map { [$0] }
                        if let row {
                            cells[row][0] = try Support.noted(cells[row][0], lineCount: 4)
                        }
                        return try await Self.pages(columns: columns, segments: segments, [Support.host(
                            rowHeights: Array(repeating: 3000, count: 24), cells: cells,
                            pageBreakProperty: 1
                        )]).flatMap(Support.cellTexts(on:))
                    }
                    let plain = try await drawn(noted: nil)
                    expect(plain.count) == 5 + 6 * (segments - 1)
                    for row in plain.count ..< min(24, plain.count + 7) {
                        let rows = try await drawn(noted: row)
                        expect(rows).to(equal(plain), description: "\(columns)단 상한 \(segments), \(row)행")
                    }
                }
            }
        }

        /// 뒤가 없는 조각은 엇갈려 이어진 병합 칸들을 다음 단에 남기지 않는다 — 남긴 묶음은 그려지지 않는다.
        func testTheLastPieceDoesNotLeaveAGroupBehind() async throws {
            let limits: [(Int?, Int?, CoreHwp.HwpCommonCtrlTextWrap)] = [
                (1, nil, .topAndBottom), (nil, 1, .topAndBottom), (1, nil, .inFrontOfText),
            ]
            for (segments, maximumPages, wrap) in limits {
                for lead in 1 ... 2 {
                    let host = try Support.host(
                        rowHeights: Array(repeating: 3000, count: lead + 5),
                        cells: Support.lines("행", lead + 5).map { [$0] }, pageBreakProperty: 1,
                        textWrap: wrap
                    ) { table in
                        for column in 1 ... 2 {
                            var span = table.cellArray[lead]
                            span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                                columnAddress: UInt16(column),
                                rowAddress: UInt16(lead + 2 * (column - 1)), rowSpan: 3,
                                width: 3000, height: 9000
                            )
                            table.cellArray.append(span)
                        }
                        table.tableProperty.columnCount = 3
                    }
                    let pages = try await Self.pages(
                        columns: 1, segments: segments, maximumPages: maximumPages, [host]
                    )
                    let rows = pages.flatMap { Support.tables(on: $0) }.flatMap(\.table.rows)
                    expect(rows.count).to(
                        equal(5), description: "앞 \(lead)행, 조각 \(segments ?? 0), \(wrap)"
                    )
                }
            }
        }

        /// 마지막 쪽의 빈 단에서는 이어진 각주가 끝난 쪽을 기다리지 않는다 — 넘긴 묶음은 버려진다.
        func testAGroupDoesNotLeaveTheFinalPage() async throws {
            for (columns, noteLines) in [(1, 0), (1, 1), (2, 0), (2, 1)] {
                for lineCount in 8 ... 14 {
                    var cells = try Support.lines("행", 5).map { [$0] }
                    if noteLines > 0 {
                        cells[0][0] = try Support.noted(cells[0][0], "칸", lineCount: noteLines)
                    }
                    let host = try Support.host(
                        rowHeights: Array(repeating: 3000, count: 5), cells: cells, pageBreakProperty: 1
                    ) { table in
                        var span = table.cellArray[0]
                        span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                            columnAddress: 1, rowAddress: 0, rowSpan: 5, width: 3000, height: 15000
                        )
                        span.paragraphArray = (try? Support.lines("병합", 1)) ?? []
                        table.cellArray.append(span)
                        table.tableProperty.columnCount = 2
                    }
                    let before = try Support.noted(
                        HwpSynthetic.textParagraph("앞"), "앞", lineCount: lineCount
                    )
                    let pages = try await Self.pages(
                        columns: columns, maximumPages: 2, [before, host]
                    )
                    let label = "\(columns)단, 앞 각주 \(lineCount)줄, 칸 각주 \(noteLines)줄"
                    expect(pages.flatMap { Support.tables(on: $0) })
                        .toNot(beEmpty(), description: label)
                }
            }
        }
    }
#endif
