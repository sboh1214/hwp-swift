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

        /// 남은 자리에 거의 들어가는 반복 제목도 가르지 않는다 — 가르는 판정과 들어가는 판정의 여유가 다르면 그
        /// 사이의 제목이 줄 단위로 갈린다.
        func testHeaderThatAlmostFitsIsNotCut() throws {
            let table = try HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [2600, 3000],
                cellParagraphs: [[try Support.lines("제목", 2)], [try Support.lines("행", 1)]]
            )
            let rows = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows
            let height = rows[0].rowFrame.height
            for (short, fits) in [(CGFloat(0), true), (0.005, true), (0.02, false), (0.2, false),
                                  (0.45, false), (2, false)]
            {
                let fill = HwpTableSplitter.fillToPageEnd(
                    rows: rows[...], remaining: height - short, headerRowCount: 1
                )
                expect(fill?.consumed).to(fits ? equal(1) : beNil(), description: "\(short)pt 모자람")
            }
        }

        /// 표 전체가 반복 제목이면 되풀이할 조각이 없어도 묶어서 옮긴다 — 한글 12.30 실측 (2026-12-25): 제목이
        /// 아닌 같은 표는 '나눔'이면 가르지만, 제목뿐인 표는 나눔 방식과 배치를 가리지 않고 다음 단에 통째로 놓는다.
        /// 한 쪽보다 크면 보통 행처럼 가른다.
        func testTableMadeOnlyOfHeaderRowsMovesWhole() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for (mode, lines) in [(UInt32(2), [6]), (2, [3, 4]), (1, [3, 4]), (2, [16]), (2, [9, 9])] {
                    let cells = try lines.enumerated().map { row, count in
                        try Support.lines("\(row)행", count)
                    }
                    let pages = try await Support.pages(
                        bodyParagraphs: try Support.lines("앞", 7) + [try Support.host(
                            rowHeights: lines.map { CoreHwp.HWPUNIT($0) * 1600 }, cells: cells,
                            pageBreakProperty: mode, headerRowCount: lines.count, textWrap: wrap
                        )]
                    )
                    let label = "\(wrap), 나눔 \(mode), \(lines)줄"
                    let fits = lines.reduce(0, +) * 16 < 190
                    let tables = pages.flatMap { Support.tables(on: $0) }
                    expect(tables.count).to(fits ? equal(1) : beGreaterThan(1), description: label)
                    if fits {
                        expect(Support.tables(on: pages[0])).to(beEmpty(), description: label)
                    }
                    expect(pages.flatMap { Support.cellTexts(on: $0) }.filter { !$0.isEmpty })
                        .to(equal(lines.enumerated().flatMap { row, count in
                            (0 ..< count).map { "\(row)행 \($0)" }
                        }), description: label)
                }
            }
        }

        /// 쪽을 꽉 채워 되풀이할 수 없는 제목 묶음도 처음 한 번은 가르지 않고 통째로 옮긴다 — 한글 12.30 실측
        /// (2026-12-25). 바깥 여백까지는 안 들어가면 여백을 버린다.
        func testHeaderGroupAsTallAsThePageMovesWhole() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for (mode, height, margin) in [
                    (UInt32(2), CoreHwp.HWPUNIT(10000), CoreHwp.HWPUNIT16(0)), (1, 10000, 0),
                    (2, 10000, 283), (1, 10000, 283), (2, 9900, 283),
                ] {
                    let host = try Support.host(
                        rowHeights: [height, height, 2000],
                        cells: try ["제목 가", "제목 나", "본문"].map {
                            [try HwpSynthetic.textParagraph($0)]
                        },
                        pageBreakProperty: mode, headerRowCount: 2, textWrap: wrap
                    ) { $0.commonCtrlProperty.marginArray = Array(repeating: margin, count: 4) }
                    // 본문 200.8pt에서 80pt쯤 내려온 자리
                    let pages = try await Support.pages(
                        bodyParagraphs: try Support.lines("앞", 4) + [host]
                    )
                    let label = "\(wrap), 나눔 \(mode), 제목 \(height), 여백 \(margin)"
                    let tables = pages.flatMap { Support.tables(on: $0) }
                    expect(Support.tables(on: pages[0])).to(beEmpty(), description: label)
                    expect(tables.first?.table.rows.map(\.rowFrame.height)).to(
                        equal([CGFloat(height) / 100, CGFloat(height) / 100]), description: label
                    )
                    expect(pages.flatMap { Support.cellTexts(on: $0) })
                        .to(equal(["제목 가", "제목 나", "본문"]), description: label)
                }
            }
        }

        /// 쪽보다 큰 제목 묶음도 글 앞으로 표는 앵커 쪽에 가르지 않고 다음 쪽에서 시작한다 — 한글 12.30 실측
        /// (2026-12-26, 나눔 두 방식)은 거기 통째로 두어 넘치게 하고, 우리는 거기서 보통 행처럼 가른다.
        func testHeaderGroupTallerThanThePageLeavesTheAnchorPage() async throws {
            for mode in [UInt32(2), 1] {
                let host = try Support.host(
                    rowHeights: [14000, 14000, 2000],
                    cells: try ["제목 가", "제목 나", "본문"].map {
                        [try HwpSynthetic.textParagraph($0)]
                    },
                    pageBreakProperty: mode, headerRowCount: 2, textWrap: .inFrontOfText
                )
                // 본문 200.8pt에서 32pt 내려온 자리 — 제목 첫 행(140pt)은 들어간다.
                let pages = try await Support.pages(
                    bodyParagraphs: try Support.lines("앞", 1) + [host]
                )
                expect(Support.tables(on: pages[0])).to(beEmpty(), description: "나눔 \(mode)")
                expect(Support.cellTexts(on: pages[1]).first)
                    .to(equal("제목 가"), description: "나눔 \(mode)")
                expect(pages.flatMap { Support.cellTexts(on: $0) }.filter { !$0.isEmpty })
                    .to(equal(["제목 가", "제목 나", "본문"]), description: "나눔 \(mode)")
            }
        }

        /// 쪽 맨 위에서 시작해도 묶음은 갈리지 않는다. 자리 차지 표는 그 자리에서 여백을 버린다 — 행 하나일 때
        /// 종전부터 그랬다. 글 앞으로 표는 한글처럼 다음 쪽에 놓는다 (12.30 실측 — 한글은 자리 차지 표도 그런다).
        func testGroupAsTallAsThePageStaysWholeAtThePageTop() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for (mode, headers) in [(UInt32(2), 2), (1, 2), (1, 0)] {
                    var host = try Support.host(
                        rowHeights: [10000, 10000, 2000],
                        cells: try ["가", "나", "다"].map { [try HwpSynthetic.textParagraph($0)] },
                        pageBreakProperty: mode, headerRowCount: headers, textWrap: wrap
                    ) { table in
                        guard headers == 0 else { return }
                        // 제목 대신 앞 두 행을 덮는 병합 칸으로 묶는다.
                        var span = table.cellArray[0]
                        span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                            columnAddress: 1, rowAddress: 0, rowSpan: 2, width: 10000, height: 20000
                        )
                        table.cellArray.insert(span, at: 1)
                        table.tableProperty.columnCount = 2
                    }
                    host.paraHeader = try HwpSynthetic.pageBreakParagraph("앵커").paraHeader
                    // 쪽 나누기 뒤라 앵커가 둘째 쪽 본문 상단에 놓인다.
                    let pages = try await Support.pages(
                        bodyParagraphs: try Support.lines("앞", 1) + [host]
                    )
                    let label = "\(wrap), 나눔 \(mode), 제목 \(headers)행"
                    let first = wrap == .topAndBottom ? 1 : 2
                    expect(pages.map { Support.tables(on: $0).count }).to(
                        equal(Array(repeating: 0, count: first) + [1, 1]), description: label
                    )
                    guard pages.count == first + 2 else { continue }
                    let whole = try XCTUnwrap(Support.tables(on: pages[first]).first)
                    expect(whole.table.rows.map(\.rowFrame.height))
                        .to(equal([100, 100]), description: label)
                    expect(whole.frame.minY).to(
                        beCloseTo(Support.bodyTop(of: pages[first]), within: 0.01),
                        description: label
                    )
                    expect(Support.cellTexts(on: pages[first + 1]))
                        .to(equal(["다"]), description: label)
                }
            }
        }
    }
#endif
