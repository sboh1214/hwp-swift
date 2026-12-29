import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션을 뗄지는 첫 덩어리와 그 각주가 온전한 단에 캡션과 함께 들어가는지로 정한다. 첫 단은 84pt, 뒤 단은
    /// 100pt고 한 줄짜리 첫 각주는 24pt를 쓴다.
    final class HwpCaptionedGroupNoteTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 두 칸짜리 표. `merged` 행부터 두 행의 첫 칸을 합치고 둘째 칸에 각주를 단다.
        private func table(
            _ heights: [CGFloat], merged: Int, headerRowCount: Int = 0,
            caption: Support.Direction, height: CGFloat
        ) throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000, rowHeights: heights.map { UInt32($0 * 100) },
                property: 2 | (headerRowCount > 0 ? 1 << 2 : 0), headerRowCount: headerRowCount,
                cellParagraphs: try heights.indices.map { row in
                    [[try HwpSynthetic.textParagraph("\(row)")], [
                        try row == merged ? Support.noted("", note: [HwpSynthetic.textParagraph("각주")])
                            : HwpSynthetic.textParagraph(""),
                    ]]
                }
            ), treatAsChar: false)
            table.cellArray[merged * 2].header.cellProperty?.rowSpan = 2
            table.cellArray[merged * 2].header.cellProperty?.height *= 2
            table.cellArray.remove(at: (merged + 1) * 2)
            // 캡션은 10pt 한 줄과 간격이다.
            table.caption = Support.caption(caption, gap: CoreHwp.HWPUNIT16((height - 10) * 100))
            return table
        }

        private func pages(
            _ table: CoreHwp.HwpTable, columns: Int = 1, leading: Int = 0, firstNumber: UInt16 = 0,
            columnHeight: UInt32 = 100
        ) async throws -> [HwpPage] {
            let controls: [CoreHwp.HwpCtrlId] = [
                .section(HwpSynthetic.sectionDef(
                    pageHeight: 9920 + columnHeight * 100, footnoteStartingNumber: firstNumber
                )),
                .column(HwpSynthetic.column(count: columns, spacing: 1000)),
            ]
            return try await Support.pages(in: [HwpSynthetic.section(
                firstParagraphControls: Array(controls.prefix(columns)),
                bodyParagraphs: (0 ..< leading).map { _ in try HwpSynthetic.textParagraph("앞") }
                    + [Support.host(table, suffix: "")]
            )])
        }

        /// 쪽마다 놓인 것. 표의 조각은 행의 수다.
        private static func placed(on pages: [HwpPage]) -> [[String]] {
            pages.map { page in
                Support.placed(on: page).map { $0.kind == .table ? "\($0.rowCount)" : "캡션" }
            }
        }

        /// 떼어 놓을 위 캡션은 쪽을 넘기기 전에 놓는다.
        func testDetachedTopCaptionStaysOnThePageBefore() async throws {
            let table = try table([25, 25], merged: 0, caption: .top, height: 40)
            let placed = try await Self.placed(on: pages(table))
            expect(placed) == [["캡션"], ["2"]]
        }

        /// 다음 덩어리가 제 각주 때문에 캡션을 떼어 내면, 이 조각은 캡션 자리 없이 채운다.
        func testGroupWhoseNoteDetachesTheCaptionStaysWithTheHeader() async throws {
            let table = try table([14, 22.5, 22.5], merged: 1, headerRowCount: 1, caption: .bottom, height: 35)
            let placed = try await Self.placed(on: pages(table))
            expect(placed) == [["3"], ["캡션"]]
        }

        /// 제 각주 때문에 어느 단에서도 캡션을 떼는 덩어리도 뒤 단에 실릴 수 있다고 본다.
        func testLaterColumnHoldsTheGroupWhoseNoteDetachesTheCaption() async throws {
            let table = try table([20, 20, 20, 20, 35, 35], merged: 4, caption: .bottom, height: 18)
            let placed = try await Self.placed(on: pages(table, columns: 3))
            expect(placed.first?.compactMap(Int.init).reduce(0, +)) == 6
        }

        /// 다음 덩어리의 각주는 이 조각의 각주 뒤의 번호로 잰다. 번호가 길어져 줄이 늘면 캡션을 떼어 낸다.
        func testNoteOfTheNextGroupIsMeasuredWithItsOwnNumber() async throws {
            func lineCounts(_ pages: [HwpPage]) -> [Int] {
                pages.flatMap(\.blocks).compactMap { block in
                    guard case let .footnote(note) = block.payload else { return nil }
                    return note.paragraphs.reduce(0) { $0 + $1.frame.lines.count }
                }
            }
            var checked = 0
            for length in 60 ..< 76 {
                var table = try table([12, 12, 12], merged: 1, headerRowCount: 0, caption: .bottom, height: 64)
                func note() throws -> CoreHwp.HwpParagraph {
                    var note = Support.numbered("", kind: 1)
                    note.paraText?.charArray += String(repeating: ".", count: length).utf16
                        .map { CoreHwp.HwpChar(type: .char, value: $0) }
                    return note
                }
                table.cellArray[1].paragraphArray = [try Support.noted("", note: [note()])]
                table.cellArray[3].paragraphArray = [try Support.noted("", note: [note()])]
                // 첫 단은 104pt, 뒤 단은 120pt다.
                let pages = try await pages(table, firstNumber: 9, columnHeight: 120)
                guard lineCounts(pages) == [1, 2] else { continue }
                checked += 1
                expect(Self.placed(on: pages)).to(equal([["3"], ["캡션"]]), description: "\(length)")
            }
            expect(checked) > 0
        }

        /// 첫 단에 한 행만 실으면 그 행의 단이 좁아 끝 행의 각주 자리가 없다. 다음 단에서 시작하면 다 실린다.
        func testTableStartsInTheNextColumnWhenThatHoldsMore() async throws {
            for direction in [Support.Direction.top, .bottom] {
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [2000, 2000, 2000], cellParagraphs: [
                        [[try HwpSynthetic.textParagraph("0")]], [[try HwpSynthetic.textParagraph("1")]],
                        [[try Support.noted("2", note: [HwpSynthetic.textParagraph("각주")])]],
                    ]
                ), treatAsChar: false)
                table.caption = Support.caption(direction, gap: 0)
                // 앞 글이 48pt를 써 첫 단에 36pt가 남는다.
                let pages = try await pages(table, columns: 2, leading: 3)
                expect(Self.placed(on: pages).filter { !$0.isEmpty }).to(
                    equal([direction == .top ? ["캡션", "3"] : ["3", "캡션"]]), description: "\(direction)"
                )
            }
        }

        /// 끝의 세 행이 합친 칸 둘로 이어지고, 그 첫 행과 끝 행에 각주가 달린 표. 각주까지는 한 단에 못 들어간다.
        private func chainedTable(_ heights: [CGFloat]) throws -> CoreHwp.HwpTable {
            let first = heights.count - 3
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 5000, rowHeights: heights.map { UInt32($0 * 100) },
                cellParagraphs: try heights.indices.map { row in
                    [[try HwpSynthetic.textParagraph("\(row)")], [
                        try row == first || row == first + 2
                            ? Support.noted("", note: [HwpSynthetic.textParagraph("각주")])
                            : HwpSynthetic.textParagraph(""),
                    ], [try HwpSynthetic.textParagraph("")]]
                }
            ), treatAsChar: false)
            for (cell, row) in [(first * 3, first), (first * 3 + 5, first + 1)] {
                table.cellArray[cell].header.cellProperty?.rowSpan = 2
                table.cellArray[cell].header.cellProperty?.height = UInt32((heights[row] + heights[row + 1]) * 100)
            }
            for cell in [first * 3 + 8, first * 3 + 3] {
                table.cellArray.remove(at: cell)
            }
            table.caption = Support.caption(.top, gap: 0)
            return table
        }

        /// 제 각주와 한 단에 못 들어가 작은 묶음으로 갈릴 행도 뒤 단에 실릴 수 있다고 본다.
        func testLaterColumnHoldsTheSmallerGroupChosenForItsNote() async throws {
            let table = try chainedTable([35, 35, 30, 20, 20, 50])
            let placed = try await Self.placed(on: pages(table, columns: 3))
            // 첫 단을 한 행에서 끝내야 3행의 각주 자리가 남는다.
            expect(placed.first) == ["캡션", "1", "2", "1"]
        }

        /// 그런 작은 묶음은 앞 행 아래에도 이어 싣는다.
        func testSmallerGroupChosenForItsNoteFollowsTheRowAboveIt() async throws {
            let placed = try await Self.placed(on: pages(chainedTable([12, 18, 18, 50])))
            expect(placed.first) == ["캡션", "2"]
        }

        /// 각주 때문에 이어진 묶음을 다 못 실으면, 첫 칸이 걸친 행까지의 묶음을 그대로 싣는다.
        func testSmallerGroupChosenForItsNoteIsNotSplit() async throws {
            for direction in [Support.Direction.right, .bottom] {
                for notedRow in [1, 3] {
                    var table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 10000, rowHeights: Array(repeating: 2000, count: 4),
                        cellParagraphs: try (0 ..< 4).map { row in
                            [[try HwpSynthetic.textParagraph("\(row)")], [
                                try row == notedRow ? Support.noted("", note: [HwpSynthetic.textParagraph("각주")])
                                    : HwpSynthetic.textParagraph(""),
                            ], [try HwpSynthetic.textParagraph("")]]
                        }
                    ), treatAsChar: false)
                    // 첫 칸은 0~2행, 끝 칸은 2~3행에 걸친다.
                    for (cell, span) in [(0, 3), (8, 2)] {
                        table.cellArray[cell].header.cellProperty?.rowSpan = UInt16(span)
                        table.cellArray[cell].header.cellProperty?.height = UInt32(span * 2000)
                    }
                    for cell in [11, 6, 3] {
                        table.cellArray.remove(at: cell)
                    }
                    table.caption = Support.caption(direction, gap: 0)
                    let placed = try await Self.placed(on: pages(table)).filter { !$0.isEmpty }
                    expect(placed.first?.first).to(equal("2"), description: "\(direction) \(notedRow) \(placed)")
                }
            }
        }

        /// 합친 칸이 한 행씩 어긋나 표 끝까지 이어져도, 행마다 한 단을 채울 만큼의 각주만 잰다.
        func testNotesOfALongChainAreNotMeasuredFromEveryRow() async throws {
            let count = 150
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 5000, rowHeights: Array(repeating: 1000, count: count),
                cellParagraphs: try (0 ..< count).map { row in
                    try (0 ..< 2).map { column in
                        // 각주는 열 줄이 넘어 160pt가 넘는다.
                        [try column == row % 2 ? Support.noted("", note: [
                            HwpSynthetic.textParagraph("\(row) " + String(repeating: "각주", count: 270)),
                        ]) : HwpSynthetic.textParagraph("")]
                    }
                }
            ), treatAsChar: false)
            for row in 0 ..< count - 1 {
                table.cellArray[row * 2 + row % 2].header.cellProperty?.rowSpan = 2
                table.cellArray[row * 2 + row % 2].header.cellProperty?.height = 2000
            }
            table.cellArray = table.cellArray.enumerated().filter { index, _ in
                index == 1 || index % 2 == (index / 2) % 2
            }.map(\.element)
            table.caption = Support.caption(.bottom)
            // 쪽마다 번호를 새로 매기면 어느 행부터 재느냐에 따라 같은 각주의 번호가 다르다.
            let paginator = HwpPaginator(
                sections: [Support.section([Support.host(table, suffix: "")], sectionDef: HwpSynthetic.sectionDef(
                    pageHeight: 500_000, footnoteNumberingMode: 2
                ))],
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            _ = try await paginator.page(at: 0)
            let measured = await paginator.footnoteCoordinator.footnoteHeightCache.count
            // 단은 5000pt다. 묶음마다 끝까지 재면 만 번이 넘는다.
            expect(measured) < count * 32
        }
    }
#endif
