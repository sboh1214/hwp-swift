import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 고정 줄 간격에서 행보다 아래로 나간 높은 줄이 있는 표와 그 캡션. 한 단은 100pt이고, 위·아래 캡션은 18pt를 쓴다.
    final class HwpCaptionedLineOverhangTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 높이 `height`인 개체와 10pt 줄. 줄 간격이 8pt라 문단은 18pt다.
        private func tall(_ height: CGFloat) -> CoreHwp.HwpParagraph {
            var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "\n끝")
            paragraph.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 500, height: UInt32(height * 100))),
            ]
            return paragraph
        }

        private func noted(_ text: String, lines: Int) throws -> CoreHwp.HwpParagraph {
            try Support.noted(text, note: (0 ..< lines).map { try HwpSynthetic.textParagraph("각주 \($0)") })
        }

        private func table(
            _ rows: [(height: CGFloat, cells: [CoreHwp.HwpParagraph])], property: UInt32 = 2,
            headerRowCount: Int = 0, caption: Support.Direction
        ) -> CoreHwp.HwpTable {
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000, rowHeights: rows.map { UInt32($0.height * 100) }, property: property,
                headerRowCount: headerRowCount, cellParagraphs: rows.map { $0.cells.map { [$0] } }
            ), treatAsChar: false)
            table.caption = Support.caption(caption)
            return table
        }

        /// 줄 간격이 16pt로 고정된 문단 모양.
        private static let index: HwpIndex = {
            var shape = CoreHwp.HwpParaShape(
                property1: 1, marginLeft: 0, lineSpacing: 1600, tabDefId: 0, lineSpacing2: 1600
            )
            shape.property3 = 1
            return HwpSynthetic.outlineIndex(paraShapes: [0: shape])
        }()

        private func pages(
            _ table: CoreHwp.HwpTable, columns: Int = 1, before: CoreHwp.HwpParagraph? = nil,
            columnHeight: UInt32 = 100
        ) async throws -> [HwpPage] {
            let controls: [CoreHwp.HwpCtrlId] = [
                .section(HwpSynthetic.sectionDef(pageHeight: 9920 + columnHeight * 100)),
                .column(HwpSynthetic.column(count: columns, spacing: 1000)),
            ]
            return try await Support.pages(
                in: [HwpSynthetic.section(
                    firstParagraphControls: Array(controls.prefix(columns)),
                    bodyParagraphs: [before, Support.host(table, suffix: "")].compactMap { $0 }
                )],
                index: Self.index
            )
        }

        /// 두 칸짜리 표에서 높이가 같은 두 행의 첫 칸을 합친다.
        private static func mergeFirstColumn(of table: inout CoreHwp.HwpTable, from row: Int) {
            table.cellArray[row * 2].header.cellProperty?.rowSpan = 2
            table.cellArray[row * 2].header.cellProperty?.height *= 2
            table.cellArray.remove(at: (row + 1) * 2)
        }

        private static func kinds(_ pages: [HwpPage]) -> [[HwpBlockKind]] {
            pages.map { Support.placed(on: $0).map(\.kind) }.filter { !$0.isEmpty }
        }

        /// 높은 줄과 한 단에 못 들어가는 아래 캡션은 그 줄을 덮지 않고 다음 쪽으로 간다.
        func testDetachedBottomCaptionDoesNotCoverTheLine() async throws {
            for property in [UInt32(0), 2] {
                for height in stride(from: CGFloat(60), through: 98, by: 4) {
                    let table = table([(26, [tall(height)])], property: property, caption: .bottom)
                    let kinds = try await Self.kinds(pages(table))
                    expect(kinds).to(equal(
                        height <= 82 ? [[.table, .textbox]] : [[.table], [.textbox]]
                    ), description: "\(property) \(height)")
                }
            }
        }

        /// 표의 줄이 같은 쪽의 각주를 덮지 않는지 보고, 각주가 있는 쪽의 수를 돌려준다.
        private func checkNotes(on pages: [HwpPage], _ name: String) -> Int {
            var count = 0
            for page in pages {
                guard let top = page.blocks.compactMap({ block -> CGFloat? in
                    guard case let .footnote(note) = block.payload else { return nil }
                    return min(block.frame.minY, note.separatorLine.minY)
                }).min() else { continue }
                count += 1
                for block in page.blocks {
                    guard case let .table(table) = block.payload else { continue }
                    for paragraph in table.rows.flatMap(\.cells).flatMap(\.paragraphs) {
                        let height = paragraph.frame.lines.map(\.boxHeight).max() ?? 0
                        expect(block.frame.minY + paragraph.rect.minY + height)
                            .to(beLessThanOrEqualTo(top + 0.6), description: name)
                    }
                }
            }
            return count
        }

        /// 되풀이한 제목의 높은 줄도 각주를 덮지 않는다.
        func testRepeatedHeaderDoesNotCoverTheNotes() async throws {
            var noteCount = 0
            for direction in [Support.Direction.top, .bottom] {
                for height in stride(from: CGFloat(30), through: 90, by: 10) {
                    for lines in 1 ... 3 {
                        let table = table([
                            (26, [tall(height)]), (60, [try HwpSynthetic.textParagraph("본문")]),
                            (20, [try noted("뒤", lines: lines)]),
                        ], property: 2 | 1 << 2, headerRowCount: 1, caption: direction)
                        noteCount += try await checkNotes(on: pages(table), "\(direction) \(height) \(lines)")
                    }
                }
            }
            expect(noteCount) >= 30
        }

        /// 앞 단에 놓은 행의 각주로 좁아진 단에서도 그렇다.
        func testRepeatedHeaderDoesNotCoverTheNotesOfTheColumnBefore() async throws {
            var noteCount = 0
            for direction in [Support.Direction.top, .bottom] {
                for height in stride(from: CGFloat(70), through: 98, by: 2) {
                    let rows: [CGFloat] = [26, 26, 40, 40, 26]
                    let table = try table(rows.enumerated().map { index, row in
                        switch index {
                        case 0: (row, [tall(height)])
                        case 1: (row, [try noted("뒤", lines: 1)])
                        case 4: (row, [tall(90)])
                        default: (row, [try HwpSynthetic.textParagraph("본문")])
                        }
                    }, property: 2 | 1 << 2, headerRowCount: 1, caption: direction)
                    noteCount += try await checkNotes(on: pages(table, columns: 3), "\(direction) \(height)")
                }
            }
            expect(noteCount) >= 30
        }

        /// 옆 캡션은 아무리 높아도 표가 놓일 쪽을 바꾸지 않는다. 한글은 표의 아래 끝에서 캡션을 자른다. 우리는 첫 줄을
        /// 남기므로 그 줄이 표 아래의 글이나 각주와 겹칠 수 있다.
        func testTallSideCaptionDoesNotMoveTheTable() async throws {
            for direction in [Support.Direction.left, .right] {
                for (property, rowHeights) in [(UInt32(0), [CGFloat(35)]), (2, [35]), (2, [35, 70, 20])] {
                    for (columns, noteLines) in [(1, 0), (1, 1), (2, 0), (2, 1)] {
                        let name = "\(direction) \(rowHeights) \(columns) \(noteLines)"
                        let rows = rowHeights.map { ($0, [tall($0 - 20)]) }
                        var table = table(rows, property: property, caption: direction)
                        if noteLines > 0 {
                            table.cellArray[rowHeights.count - 1].paragraphArray = [try noted("뒤", lines: noteLines)]
                        }
                        var placed: [[HwpBlockKind]] = []
                        for height in [CGFloat(10), 40, 90, 140] {
                            table.caption = Support.caption(direction, paragraphs: [tall(height)])
                            let kinds = try await Self.kinds(
                                pages(table, columns: columns, before: HwpSynthetic.textParagraph("앞"))
                            )
                            placed = placed.isEmpty ? kinds : placed
                            expect(kinds).to(equal(placed), description: "\(name) \(height)")
                        }
                    }
                }
            }
        }

        /// 합친 칸이 걸치지 않은 행은, 위 행의 줄이 거기까지 내려와도 합친 칸과 한 덩어리가 아니다.
        func testRowUnderTheLineIsNotPartOfTheMergedGroup() async throws {
            let text = try HwpSynthetic.textParagraph("칸")
            for direction in [Support.Direction.top, .bottom] {
                var table = table(
                    [(20, [text, text]), (20, [text, tall(50)]), (60, [text, text])], caption: direction
                )
                Self.mergeFirstColumn(of: &table, from: 0)
                let kinds = try await Self.kinds(pages(table))
                expect(kinds).to(equal(
                    direction == .top ? [[.textbox, .table], [.table]] : [[.table], [.table, .textbox]]
                ), description: "\(direction)")
            }
        }

        /// 합친 칸의 줄 옆에 놓이는 행도 제 줄이 들어가야 싣는다.
        func testRowBesideTheLineOfAMergedGroupFitsItsOwnLine() async throws {
            let text = try HwpSynthetic.textParagraph("칸")
            for direction in [Support.Direction.top, .bottom] {
                var table = table(
                    [(20, [text, tall(80)]), (20, [text, text]), (30, [text, tall(80)])], caption: direction
                )
                Self.mergeFirstColumn(of: &table, from: 0)
                let kinds = try await Self.kinds(pages(table))
                expect(kinds).to(equal(
                    direction == .top ? [[.textbox, .table], [.table]] : [[.table], [.table, .textbox]]
                ), description: "\(direction)")
            }
        }

        /// 이어진 합친 칸들이 한 단보다 길어 첫 칸만 묶을 때도, 거기 걸친 행의 줄이 캡션과 함께 들어가야 캡션을 붙인다.
        func testFirstSpanOfALongChainCountsTheLinesBesideIt() async throws {
            let text = try HwpSynthetic.textParagraph("칸")
            for direction in [Support.Direction.top, .bottom] {
                for height in [CGFloat(60), 70] {
                    var table = table([
                        (20, [text, text, text]), (20, [text, tall(height), text]), (20, [text, text, text]),
                        (80, [text, text, text]),
                    ], caption: direction)
                    // 첫 열은 1~3행, 셋째 열은 3~4행을 합친다.
                    table.cellArray[0].header.cellProperty?.rowSpan = 3
                    table.cellArray[0].header.cellProperty?.height = 6000
                    table.cellArray[8].header.cellProperty?.rowSpan = 2
                    table.cellArray[8].header.cellProperty?.height = 10000
                    for index in [11, 6, 3] {
                        table.cellArray.remove(at: index)
                    }
                    let first = try await Self.kinds(pages(table)).first
                    expect(first).to(equal(
                        direction == .top && height == 60 ? [.textbox, .table]
                            : direction == .top ? [.textbox] : [.table]
                    ), description: "\(direction) \(height)")
                }
            }
        }

        /// 뒤에 오는 합친 칸의 높은 줄도 각주와 함께 들어가면 그 단에 싣는다.
        func testRoomForNotesHoldsALaterMergedLine() async throws {
            let text = try HwpSynthetic.textParagraph("칸")
            for height in [CGFloat(26), 32] {
                var table = try table([
                    (12, [text, text]), (12, [text, noted("뒤", lines: 1)]), (12, [text, text]),
                ], caption: .top)
                table.cellArray[2].paragraphArray = [tall(height)]
                Self.mergeFirstColumn(of: &table, from: 1)
                let rowCounts = try await pages(table).flatMap(Support.placed)
                    .filter { $0.kind == .table }.map(\.rowCount)
                expect(rowCounts).to(equal(height == 26 ? [3] : [1, 2]), description: "\(height)")
            }
        }

        /// 높이가 거의 없는 행도 묶음에 들어, 묶음을 이어 세면 언제나 끝난다.
        func testGroupOfFlatRowsStillHoldsARow() {
            func row(_ index: Int, span: Int) -> HwpTableRowFrame {
                let frame = CGRect(x: 0, y: 0, width: 100, height: 0)
                return HwpTableRowFrame(rowFrame: frame, cells: [HwpTableCellFrame(
                    cellFrame: frame, row: index, column: 0, rowSpan: span, columnSpan: 1,
                    paragraphs: [],
                    borders: .uniform(width: 0, color: HwpRGBColor(red: 0, green: 0, blue: 0)), fillColor: nil
                )])
            }
            for span in [1, 2] {
                expect(HwpTableRowGroups(
                    rows: [row(0, span: span), row(1, span: 1)], columnHeight: 100
                ).first(at: 0).count)
                    .to(beGreaterThan(0), description: "\(span)")
            }
        }

        /// 각주 자리가 모자라 행을 덜 실을 때도 합친 칸을 가르지 않는다.
        func testRoomForNotesDoesNotSplitAMergedGroup() async throws {
            let text = try HwpSynthetic.textParagraph("칸")
            for direction in [Support.Direction.top, .bottom] {
                var table = try table([
                    (26, [text, tall(66)]), (20, [text, text]), (20, [text, noted("뒤", lines: 2)]),
                ], caption: direction)
                Self.mergeFirstColumn(of: &table, from: 1)
                let rowCounts = try await pages(table).flatMap(Support.placed)
                    .filter { $0.kind == .table }.map(\.rowCount)
                expect(rowCounts).to(equal([1, 2]), description: "\(direction)")
            }
        }

        /// 제 각주와 한 단에 못 들어가는 행 옆에 다음 행과 그 각주까지 싣지 않는다.
        func testRowThatCannotHoldItsNoteIsPlacedAlone() async throws {
            for direction in [Support.Direction.top, .bottom] {
                let table = try table([(26, [tall(90)]), (20, [noted("뒤", lines: 1)])], caption: direction)
                var noted = table
                noted.cellArray[0].paragraphArray.append(try self.noted("앞", lines: 2))
                for table in [table, noted] {
                    let rowCounts = try await pages(table).flatMap(Support.placed)
                        .filter { $0.kind == .table }.map(\.rowCount)
                    expect(rowCounts).to(equal([1, 1]), description: "\(direction)")
                }
            }
        }

        /// 줄이 캡션 자리까지 내려오는 제목은 되풀이하지 않는다. 그 제목 때문에 표의 여백을 버리지도 않는다.
        func testMergedGroupKeepsItsMarginsInsteadOfATallHeader() async throws {
            let text = try HwpSynthetic.textParagraph("칸")
            var table = table(
                [(26, [text, tall(84)]), (40, [text, text]), (25, [text, text]), (25, [text, text])],
                property: 2 | 1 << 2, headerRowCount: 1, caption: .bottom
            )
            Self.mergeFirstColumn(of: &table, from: 2)
            table.commonCtrlProperty.marginArray = [0, 0, 500, 500]
            let placed = try await pages(table).map(Support.placed).filter { !$0.isEmpty }
            expect(placed.map { $0.map(\.kind) }).to(equal([[.table], [.table, .textbox]]))
            expect(placed.last?.first?.rowCount) == 2
            expect(placed.compactMap { $0.first?.frame.minY }).to(allPass(beCloseTo(
                HwpFlowTableHorizontalPlacementTests.geometry.contentFrame.minY + 5, within: 0.01
            )))
        }

        /// 높은 줄 아래에 놓이는 다음 행의 각주가 캡션을 떼어 내지 않는다.
        func testNoteOfTheRowUnderTheLineDoesNotDetachTheCaption() async throws {
            for direction in [Support.Direction.top, .bottom] {
                let table = table([(26, [tall(60)]), (16, [try noted("뒤", lines: 2)])], caption: direction)
                let pages = try await pages(table)
                expect(Self.kinds(pages)).to(equal(
                    direction == .top ? [[.textbox, .table], [.table]] : [[.table], [.table, .textbox]]
                ), description: "\(direction)")
                expect(pages.flatMap(Support.placed).filter { $0.kind == .table }.map(\.rowCount))
                    .to(equal([1, 1]), description: "\(direction)")
            }
        }

        /// 제 각주 때문에 어느 단에서도 캡션과 함께 못 들어가는 합친 칸은, 빈 단을 두고 다음 쪽으로 가지 않는다.
        func testCaptionThatNeverFitsBesideTheNotesDoesNotSkipColumns() async throws {
            let text = try HwpSynthetic.textParagraph("칸")
            for direction in [Support.Direction.top, .bottom] {
                // 합친 칸은 70pt, 캡션은 18pt, 각주는 24pt다. 한 단은 100pt다.
                var table = table([(35, [text, try noted("칸", lines: 1)]), (35, [text, text])], caption: direction)
                Self.mergeFirstColumn(of: &table, from: 0)
                let pages = try await pages(table, columns: 3)
                let page = try XCTUnwrap(pages.first)
                expect(page.blocks.map(\.kind).filter { $0 != .text }).to(equal(
                    direction == .top ? [.textbox, .table, .footnote] : [.table, .textbox, .footnote]
                ), description: "\(direction)")
            }
        }

        /// 합친 칸이 제 각주와 한 단에 못 들어가 행마다 나눌 때, 높은 줄 옆에 놓일 행의 각주가 그 줄을 덮지 않는다.
        func testNoteOfASplitGroupDoesNotCoverTheLineAboveIt() async throws {
            let text = try HwpSynthetic.textParagraph("칸")
            for direction in [Support.Direction.top, .bottom] {
                var table = table([(30, [text, tall(80)]), (30, [text, try noted("뒤", lines: 1)])], caption: direction)
                Self.mergeFirstColumn(of: &table, from: 0)
                let pages = try await pages(table)
                expect(self.checkNotes(on: pages, "\(direction)")) == 1
                expect(pages.flatMap(Support.placed).filter { $0.kind == .table }.map(\.rowCount))
                    .to(equal([1, 1]), description: "\(direction)")
            }
        }

        /// 한글이 표 앞에 비워 둔 자리는 행의 높이로 정한 것이다. 행 아래로 나간 줄이 있어도 그 자리에 놓는다.
        func testSavedRoomBeforeTheTextHoldsTheTableWithATallLine() async throws {
            func cached(_ text: String, at location: Int32) throws -> CoreHwp.HwpParagraph {
                try HwpSynthetic.lineSegParagraph(text, segments: [(location: location, height: 1000)])
            }
            for direction in [Support.Direction.top, .bottom] {
                // 행 26pt와 캡션 18pt만큼 비어 있다.
                var host = try cached("", at: 3200 + 4400)
                host.paraText?.charArray = [CoreHwp.HwpChar(type: .extended, value: 11)]
                    + "글".utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
                host.ctrlHeaderArray = [.table(table([(26, [tall(50)])], caption: direction))]
                let page = try await Support.pages(in: [Support.section([
                    cached("앞", at: 1600), host, cached("뒤", at: 3200 + 4400 + 1600),
                ])], index: Self.index).first
                let blocks = try XCTUnwrap(page).blocks
                let table = try XCTUnwrap(blocks.first { $0.kind == .table }).frame
                let text = try XCTUnwrap(blocks.first { $0.attributedString?.string.hasSuffix("글") == true }).frame
                expect(table.height).to(beCloseTo(26, within: 0.01))
                expect(text.minY - table.maxY).to(
                    beCloseTo(direction == .top ? 0 : 18, within: 0.01), description: "\(direction)"
                )
            }
        }

        /// 뒤 단에 되풀이한 제목의 높은 줄이 각주를 막으면, 그 제목이 없어지는 행부터 뒤 단에 싣는다.
        func testLaterColumnStartsWhereItsHeaderDoesNotBlockTheNotes() async throws {
            // 200pt 단 둘. 각주가 달린 행부터 실으면 180pt까지 내려간 제목을 되풀이하지 않는다.
            var table = try table([(60, [tall(180)])] + [CGFloat(150), 25, 20, 20].enumerated().map { row, height in
                (height, [try row > 1 ? noted("\(row)", lines: 1) : HwpSynthetic.textParagraph("\(row)")])
            }, property: 2 | 1 << 2, headerRowCount: 1, caption: .top)
            table.commonCtrlProperty.marginArray = [0, 0, 0, 0]
            let pages = try await pages(table, columns: 2, columnHeight: 200)
            let heights = pages.map { page in
                page.blocks.compactMap { block -> [CGFloat]? in
                    guard case let .table(table) = block.payload else { return nil }
                    return table.rows.map(\.rowFrame.height)
                }
            }
            expect(heights) == [[[60]], [[150, 25], [20]], [[20]]]
        }

        /// 제목의 높은 줄이 각주 자리까지 내려오면 제목보다 바깥 여백을 먼저 버린다.
        func testMarginsAreDroppedBeforeTheHeaderThatOverflows() async throws {
            for (margin, height, repeats) in [
                (CoreHwp.HWPUNIT16(0), CGFloat(55), true), (1000, 55, true), (1000, 62, false),
            ] {
                // 다음 쪽의 첫 행이 각주 한 줄(24pt)을 달고, 캡션이 18pt를 쓴다.
                var table = try table([(26, [tall(height)])] + (1 ..< 6).map { row in
                    (15, [try row == 3 ? noted("\(row)", lines: 1) : HwpSynthetic.textParagraph("\(row)")])
                }, property: 2 | 1 << 2, headerRowCount: 1, caption: .bottom)
                table.commonCtrlProperty.marginArray = [0, 0, margin, 0]
                let pages = try await pages(table)
                let heights = pages.flatMap(\.blocks).compactMap { block -> [CGFloat]? in
                    guard case let .table(table) = block.payload else { return nil }
                    return table.rows.map(\.rowFrame.height)
                }
                let name = "\(margin) \(height) \(heights)"
                expect(heights.first).to(equal([26, 15, 15]), description: name)
                expect(heights.dropFirst().first?.first == 26).to(equal(repeats), description: name)
            }
        }
    }

    extension HwpCaptionedLineOverhangTests {
        /// 칸에 든 표에서 아래로 나간 줄도 표가 놓일 쪽을 정한다. 한글처럼 글자처럼 취급한 표는 세지 않는다.
        func testLineOfANestedTableDecidesThePageOfTheTableAroundIt() async throws {
            for (isInline, merged) in [(false, false), (true, false), (false, true)] {
                var pageOfTable: [Int] = []
                for columnHeight in stride(from: UInt32(70), through: 150, by: 5) {
                    let nested = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 8000, rowHeights: [2600], cellParagraphs: [[[tall(50)]]]
                    ), treatAsChar: isInline)
                    var outer = try table([
                        (30, [Support.host(nested, suffix: ""), HwpSynthetic.textParagraph("오")]),
                        (30, [HwpSynthetic.textParagraph(""), HwpSynthetic.textParagraph("오")]),
                    ].prefix(merged ? 2 : 1).map { $0 }, property: 0, caption: .top)
                    if merged {
                        Self.mergeFirstColumn(of: &outer, from: 0)
                    }
                    let pages = try await pages(outer, before: tall(20), columnHeight: columnHeight)
                    let name = "\(isInline) \(merged) \(columnHeight)"
                    let index = try XCTUnwrap(pages.firstIndex { $0.blocks.contains { $0.kind == .table } }, name)
                    pageOfTable.append(index)
                    let block = try XCTUnwrap(pages[index].blocks.first { $0.kind == .table })
                    guard case let .table(frame) = block.payload else { return fail(name) }
                    let inner = try XCTUnwrap(frame.rows[0].cells[0].nestedTables.first, name)
                    let bottom = block.frame.minY + inner.rect.minY + 50
                    let content = try XCTUnwrap(pages[index].blocks.map(\.frame.minY).min()) + CGFloat(columnHeight)
                    if isInline {
                        // 앞의 글은 32pt, 캡션은 18pt, 표는 34pt를 쓴다.
                        expect(index).to(equal(columnHeight >= 84 ? 0 : 1), description: name)
                    } else {
                        expect(bottom).to(beLessThanOrEqualTo(content + 0.6), description: name)
                    }
                }
                expect(Set(pageOfTable)) == [0, 1]
            }
        }
    }
#endif
