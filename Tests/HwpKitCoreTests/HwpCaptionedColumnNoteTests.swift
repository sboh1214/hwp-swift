import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 뒤 단에 실린 행의 각주는 쪽의 폭으로 놓인다. 앞 단에 놓은 같은 표의 캡션과 줄을 덮지 않아야 한다.
    final class HwpCaptionedColumnNoteTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame

        private func pages(
            _ paragraphs: [CoreHwp.HwpParagraph], columns: Int, pageHeight: UInt32 = 84188,
            index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) async throws -> [HwpPage] {
            try await Support.pages(in: [HwpSynthetic.section(
                firstParagraphControls: [
                    .section(HwpSynthetic.sectionDef(pageHeight: pageHeight)),
                    .column(HwpSynthetic.column(count: columns, spacing: 1000)),
                ],
                bodyParagraphs: paragraphs
            )], index: index)
        }

        /// 각주 영역의 위 끝. 구분선부터다.
        private func noteTop(on page: HwpPage) -> CGFloat? {
            page.blocks.compactMap { block in
                guard case let .footnote(note) = block.payload else { return nil }
                return min(block.frame.minY, note.separatorLine.minY)
            }.min()
        }

        /// 표와 한 단에 못 들어가 앞 단 아래쪽에 따로 놓인 위 캡션.
        func testNoteOfAWholeTableDoesNotCoverItsDetachedCaption() async throws {
            var detachedCount = 0
            for columns in [2, 3] {
                for leading in stride(from: 30, through: 46, by: 2) {
                    for noteCount in [1, 6] {
                        var table = HwpSynthetic.placed(try Support.table(
                            property: 0, caption: Support.caption(.top),
                            cell: [Support.noted("칸", note: (0 ..< noteCount).map {
                                try HwpSynthetic.textParagraph("각주 \($0)")
                            })]
                        ), treatAsChar: false)
                        // 표와 각주는 한 단에 들어가지만 캡션까지는 안 들어간다.
                        table.cellArray[0].header.cellProperty?.height =
                            UInt32((content.height - CGFloat(noteCount) * 16 - 20) * 100)
                        let before = try (0 ..< leading).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                        let pages = try await pages(before + [Support.host(table, suffix: "")], columns: columns)
                        let name = "\(columns) \(leading) \(noteCount)"
                        let placed = pages.map(Support.placed)
                        expect(placed.flatMap { $0 }.map(\.kind)).to(equal([.textbox, .table]), description: name)
                        for (page, placed) in zip(pages, placed) {
                            guard let top = noteTop(on: page) else { continue }
                            for block in placed {
                                expect(block.frame.maxY).to(beLessThanOrEqualTo(top + 0.01), description: name)
                            }
                        }
                        let lefts = placed.flatMap { $0 }.map(\.frame.minX)
                        detachedCount += Set(lefts).count > 1 || placed.filter { !$0.isEmpty }.count > 1 ? 1 : 0
                    }
                }
            }
            expect(detachedCount) >= 20
        }

        /// 뒤 단의 각주 자리는, 비워서 이 쪽에 행이 더 실릴 때만 앞 단에서 미리 비운다. 첫 단은 84pt, 뒤 단은
        /// 100pt다.
        func testRoomForLaterNotesDoesNotCostRows() async throws {
            for (heights, noteCount, expected) in [
                // 비우면 셋째 행이 다음 쪽으로 밀린다.
                ([36, 44, 65, 20], 1, [["01", "2"], ["3"]]), ([36, 44, 65, 20], 2, [["01", "2"], ["3"]]),
                ([30, 50, 70, 20], 4, [["01", "2"], ["3"]]), ([36, 44, 95, 20], 1, [["01", "2"], ["3"]]),
                // 비우면 각주가 달린 끝 행까지 실린다.
                ([36, 40, 20, 10], 1, [["0", "123"]]), ([20, 20, 40, 20], 1, [["01", "23"]]),
                // 단이 셋이면 셋째 단의 자리까지 본다.
                ([28, 28, 28, 28, 28, 28], 1, [["01", "23", "45"]]),
            ] {
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: heights.map { UInt32($0 * 100) },
                    cellParagraphs: try heights.indices.map { row in
                        [[try row < heights.count - 1 ? HwpSynthetic.textParagraph("\(row)") : Support.noted(
                            "\(row)", note: (0 ..< noteCount).map { try HwpSynthetic.textParagraph("각주 \($0)") }
                        )]]
                    }
                ), treatAsChar: false)
                table.caption = Support.caption(.right)
                let pages = try await pages(
                    [Support.host(table, suffix: "")], columns: heights.count / 2, pageHeight: 19920
                )
                let rows = pages.map { page in
                    Support.placed(on: page).filter { $0.kind == .table }.map(\.text)
                }.filter { !$0.isEmpty }
                expect(rows).to(equal(expected), description: "\(heights) \(noteCount)")
            }
        }

        /// 제목이 두 단에 걸치면 뒤 단은 제목을 되풀이하지 않는다. 그 자리에 각주가 달린 행까지 싣는다.
        func testRoomForLaterNotesCountsTheHeaderOnlyWhereItRepeats() async throws {
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000, rowHeights: [3000, 3000, 2000], property: 2 | 1 << 2, headerRowCount: 2,
                cellParagraphs: [
                    [[try HwpSynthetic.textParagraph("0")]], [[try HwpSynthetic.textParagraph("1")]],
                    [[try Support.noted("2", note: [HwpSynthetic.textParagraph("각주")])]],
                ]
            ), treatAsChar: false)
            table.caption = Support.caption(.top)
            let pages = try await pages([Support.host(table, suffix: "")], columns: 2, pageHeight: 19920)
            expect(pages.map { page in
                Support.placed(on: page).filter { $0.kind == .table }.map(\.text)
            }.filter { !$0.isEmpty }) == [["0", "12"]]
        }

        /// 뒤 단에 실을 행의 각주 자리는 그 단에 실제로 놓을 때와 같은 판단으로 잰다. 첫 단은 84pt, 뒤 단은 100pt고
        /// 한 줄짜리 첫 각주는 24pt를 쓴다.
        func testRoomForLaterNotesFollowsHowLaterColumnsArePlaced() async throws {
            for (name, columns, heights, spacing, headerRows, noted, expected) in [
                // 행 사이의 간격은 단을 넘기면 없어진다.
                ("spacing", 4, [24, 10, 12, 75, 75], 50, 0, [4], [["0", "12", "3", "4"]]),
                // 되풀이할 제목은 첫 행과 그 각주가 함께 안 들어가는 단에서는 버린다.
                ("header", 3, [20, 28, 50], 0, 1, [1, 2], [["0", "01", "2"]]),
            ] {
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: heights.map { UInt32($0 * 100) },
                    property: 2 | (headerRows > 0 ? 1 << 2 : 0), headerRowCount: headerRows,
                    cellSpacing: CoreHwp.HWPUNIT16(spacing * 100),
                    cellParagraphs: try heights.indices.map { row in
                        [[try noted.contains(row) ? Support.noted("\(row)", note: [HwpSynthetic.textParagraph("각주")])
                                : HwpSynthetic.textParagraph("\(row)")]]
                    }
                ), treatAsChar: false)
                table.caption = Support.caption(.right)
                let pages = try await pages(
                    [Support.host(table, suffix: "")], columns: columns, pageHeight: 19920
                )
                expect(pages.map { page in
                    Support.placed(on: page).filter { $0.kind == .table }.map(\.text)
                }.filter { !$0.isEmpty }).to(equal(expected), description: name)
            }
        }

        /// 앞 쪽에서 넘어온 각주 때문에만 모자란 옆 캡션 표는 나누지 않고 그 각주가 없는 쪽으로 넘긴다. 나누면 캡션이
        /// 첫 조각까지만 보인다.
        func testSideCaptionedTableSkipsThePageWithCarriedNotes() async throws {
            let (lineCount, captionCount) = (Int(content.height * 1.4 / 16), Int(content.height / 16) - 8)
            for property in [UInt32(0), 1, 2] {
                let table = HwpSynthetic.placed(try Support.table(
                    rows: Int(content.height / 20) - 4, property: property,
                    caption: Support.caption(.left, paragraphs: (0 ..< captionCount).map {
                        try HwpSynthetic.textParagraph("줄\($0)")
                    })
                ), treatAsChar: false)
                let pages = try await pages([
                    try Support.noted("앞", note: (0 ..< lineCount).map { try HwpSynthetic.textParagraph("각주 \($0)") }),
                    Support.host(table, suffix: ""),
                ], columns: 1)
                let captions = pages.map { page in Support.placed(on: page).filter { $0.kind == .textbox } }
                expect(captions.joined().count).to(equal(1), description: "\(property)")
                expect(captions.joined().first?.text.hasSuffix("줄\(captionCount - 1)")) == true
                // 표가 놓인 쪽의 앞 쪽에는 넘어온 각주만 있다.
                let index = try XCTUnwrap(captions.firstIndex { !$0.isEmpty })
                expect(Set(pages[index - 1].blocks.map(\.kind))).to(equal([.footnote]), description: "\(property)")
            }
        }

        /// 고정 줄 간격에서 행보다 아래로 나간 높은 줄.
        func testNoteOfALaterRowDoesNotCoverALineBelowItsRow() async throws {
            var shape = CoreHwp.HwpParaShape(
                property1: 1, marginLeft: 0, lineSpacing: 1600, tabDefId: 0, lineSpacing2: 1600
            )
            shape.property3 = 1
            // 8pt 간격의 두 줄이라 행은 26pt이고, 첫 줄의 60pt 개체는 그 아래로 나간다.
            var tall = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "\n끝")
            tall.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 500, height: 6000)),
            ]
            var tallCount = 0
            for direction in [Support.Direction.top, .bottom] {
                for leading in 74 ... 84 {
                    for noteCount in [1, 3, 5] {
                        var table = HwpSynthetic.placed(HwpSynthetic.table(
                            cellWidth: 10000, rowHeights: [2600, 30000],
                            cellParagraphs: [
                                [[tall]],
                                [[try Support.noted("칸", note: (0 ..< noteCount).map {
                                    try HwpSynthetic.textParagraph("각주 \($0)")
                                })]],
                            ]
                        ), treatAsChar: false)
                        table.caption = Support.caption(direction)
                        let before = try (0 ..< leading).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                        let pages = try await pages(
                            before + [Support.host(table, suffix: "")], columns: 2,
                            index: HwpSynthetic.outlineIndex(paraShapes: [0: shape])
                        )
                        let name = "\(direction) \(leading) \(noteCount)"
                        for page in pages {
                            guard let top = noteTop(on: page) else { continue }
                            for block in page.blocks {
                                guard case let .table(drawn) = block.payload else { continue }
                                for paragraph in drawn.rows.flatMap(\.cells).flatMap(\.paragraphs) {
                                    let height = paragraph.frame.lines.map(\.boxHeight).max() ?? 0
                                    let bottom = block.frame.minY + paragraph.rect.minY + height
                                    expect(bottom).to(beLessThanOrEqualTo(top + 0.01), description: name)
                                    tallCount += height > 50 ? 1 : 0
                                }
                            }
                        }
                    }
                }
            }
            expect(tallCount) > 10
        }

        /// 칸이 행 순서로 저장되지 않은 표도 행 순서로 저장된 표와 같은 자리에서 나뉘고 각주의 순서도 같다.
        func testNotesFollowTheRowsWhateverTheStorageOrder() async throws {
            typealias Notes = FootnoteContinuationSupport
            // 여섯 줄짜리 각주는 여섯째 줄에서 다음 쪽으로 이어진다.
            let continued = try Notes.note(
                lines: ["하나", "둘", "셋", "넷", "다섯", "여섯"], locations: [0, 1172, 2344, 3516, 4688, 0]
            )
            func drawn(order: [Int], rows: Int, longNoteRow: Int, columns: Int, at location: Int32) async throws
                -> [[String]]
            {
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: Array(repeating: 2000, count: rows),
                    cellParagraphs: try (0 ..< rows).map { row in
                        [[try Support.noted("칸\(row)", note: [
                            row == longNoteRow ? continued
                                : try Notes.note(lines: ["각주 \(row)"], locations: [0]),
                        ])]]
                    }
                ), treatAsChar: false)
                table.cellArray = order.map { table.cellArray[$0] }
                table.caption = Support.caption(.top)
                let paginator = HwpPaginator(
                    sections: [HwpSynthetic.section(
                        firstParagraphControls: [
                            .section(HwpSynthetic.sectionDef()),
                            .column(HwpSynthetic.column(count: columns, spacing: 1000)),
                        ],
                        bodyParagraphs: [
                            try HwpSynthetic.lineSegParagraph("앞", segments: [(location: location, height: 1000)]),
                            Support.host(table, suffix: ""),
                        ] + (try Notes.nextPageBody())
                    )],
                    index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
                )
                var pages: [[String]] = []
                while let page = try await paginator.page(at: pages.count) {
                    pages.append(
                        Support.placed(on: page).map { "\(Int($0.frame.minX)) \($0.text)" }
                            + Notes.footnoteBlocks(on: page).map(Notes.text)
                    )
                }
                return pages
            }
            var layouts: Set<[[String]]> = []
            for (order, longNoteRow) in [([1, 0], 1), ([2, 0, 1], 2), ([3, 2, 1, 0], 2), ([1, 3, 0, 2], 3)] {
                for columns in [1, 2] {
                    for location in stride(from: Int32(40000), through: 64000, by: 1500) {
                        let rows = order.count
                        let sorted = try await drawn(
                            order: Array(0 ..< rows), rows: rows, longNoteRow: longNoteRow,
                            columns: columns, at: location
                        )
                        let shuffled = try await drawn(
                            order: order, rows: rows, longNoteRow: longNoteRow, columns: columns, at: location
                        )
                        layouts.insert(sorted)
                        expect(shuffled).to(equal(sorted), description: "\(order) \(columns) \(location)")
                    }
                }
            }
            expect(layouts.count) > 15
        }

        /// 칸이 거꾸로 저장된 큰 표에서도 칸을 거듭 훑지 않는다.
        func testCellsAreVisitedOnceWhateverTheirOrder() throws {
            let count = 400
            var visits = 0
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: Array(repeating: 100, count: count),
                cellParagraphs: try (0 ..< count).map { _ in [[try Support.bookmarked("칸")]] }
            )
            for isReversed in [false, true] {
                visits = 0
                var cells: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]] = [:]
                for row in 0 ..< count {
                    cells[row] = [(isReversed ? count - row : row, table.cellArray[row])]
                }
                var coordinator = HwpFootnoteCoordinator(
                    index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
                )
                var tally = coordinator.tableNoteTally(from: 0)
                for row in 0 ..< count {
                    let height = coordinator.extend(
                        &tally, through: row, cellsByRow: cells,
                        environment: .init(contentWidth: 400, footnoteShape: nil),
                        childParagraphs: { _ in
                            visits += 1
                            return []
                        }, numbering: nil
                    )
                    expect(height) == 0
                }
                expect(visits).to(equal(count), description: "\(isReversed)")
            }
        }

        /// 이어서 잰 각주는 한꺼번에 잰 것과 같고, 각주가 한도를 넘으면 그 뒤는 재지 않는다.
        func testNotesAreMeasuredOnlyUntilTheyOverflowTheLimit() throws {
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: Array(repeating: 100, count: 50),
                cellParagraphs: try (0 ..< 50).map { row in
                    [[try Support.noted("", note: [HwpSynthetic.textParagraph("각주 \(row)")])]]
                }
            )
            let cells = HwpTableLayout.cellRowIndex(for: table)
            let environment = HwpFootnoteCoordinator.Environment(contentWidth: 400, footnoteShape: nil)
            func coordinator() -> HwpFootnoteCoordinator {
                HwpFootnoteCoordinator(index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic)
            }
            func room(limit: CGFloat, in coordinator: inout HwpFootnoteCoordinator) -> CGFloat {
                coordinator.anticipatedTableCellFootnoteRoom(
                    cellsByRow: cells, rows: 0 ... 49, isCaptioned: true, limit: limit,
                    environment: environment, childParagraphs: { _ in [] }
                ).fresh
            }
            var whole = coordinator()
            let total = room(limit: .infinity, in: &whole)
            var tally = whole.tableNoteTally(from: 0)
            for row in [9, 9, 30, 49] {
                let height = whole.extend(
                    &tally, through: row, cellsByRow: cells, environment: environment,
                    childParagraphs: { _ in [] }, numbering: nil
                )
                expect(height).to(row == 49 ? beCloseTo(total, within: 0.01) : beLessThan(total - 100))
            }
            var brief = coordinator()
            expect(room(limit: 100, in: &brief)) > 100
            expect(brief.footnoteHeightCache.count) < 15
            expect(room(limit: total, in: &brief)) == total
        }

        /// 옆 캡션이 표 아래로 나간 자리는 각주를 밀지 않는다. 칸에 든 표의 캡션과, 캡션에서 표 아래에 떠 있는
        /// 개체도 같다.
        func testSideCaptionBelowItsTableDoesNotPushTheNotes() async throws {
            typealias Notes = FootnoteContinuationSupport
            var floating = try HwpSynthetic.textParagraph("캡션")
            floating.ctrlHeaderArray = [.genShapeObject(HwpSynthetic.floatingShapeObject(
                width: 4000, height: 5000, verticalOffset: 13000, textWrap: .inFrontOfText
            ))]
            let tall = try HwpSynthetic.lineSegParagraph("캡션", segments: [(location: 0, height: 18000)])
            for (isNested, paragraph) in [(false, tall), (true, tall), (false, floating), (true, floating)] {
                for direction in [Support.Direction.right, .left] {
                    var table = HwpSynthetic.placed(try Support.table(caption: nil), treatAsChar: true)
                    table.caption = Support.caption(direction, paragraphs: [paragraph])
                    if isNested {
                        table = HwpSynthetic.placed(HwpSynthetic.table(
                            cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[[Support.host(table, suffix: "")]]]
                        ), treatAsChar: true)
                    }
                    var host = try HwpSynthetic.lineSegParagraph("", segments: [(location: 48268, height: 2000)])
                    host.paraText?.charArray = [CoreHwp.HwpChar(type: .extended, value: 11)]
                    host.ctrlHeaderArray = [.table(table)]
                    // 아홉 줄 각주는 표 아래에는 들어가고 캡션 아래에는 들어가지 않는다.
                    let lines = try Notes.note(
                        lines: (1 ... 9).map { "줄 \($0)" }, locations: (0 ..< 9).map { Int32($0) * 1172 }
                    )
                    let paginator = Notes.paginate(
                        [try Notes.host(at: 40000, notes: [[lines]]), host] + (try Notes.nextPageBody())
                    )
                    let page = try await paginator.page(at: 0)
                    let name = "\(isNested) \(direction)"
                    let note = try XCTUnwrap(Notes.footnoteBlocks(on: page).first, name)
                    let caption = try HwpCaptionGlyphHitTests.caption(on: XCTUnwrap(page))
                    let bottom = caption.rect.minY
                        + (caption.textbox.shapes.first?.rect.maxY ?? caption.rect.height)
                    expect(note.separatorLine.minY).to(beLessThan(bottom), description: name)
                }
            }
        }
    }
#endif
