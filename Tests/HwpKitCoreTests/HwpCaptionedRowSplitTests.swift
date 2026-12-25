import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 있는 표를 쪽에 나눌 때 합친 칸과 글줄이 조각 밖으로 넘치지 않는지.
    final class HwpCaptionedRowSplitTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame

        /// 두 칸짜리 행들. `plainRows` 뒤에 왼쪽은 첫 두 행, 오른쪽은 뒤 두 행을 합친 세 행이 온다.
        private func chained(plainRows: Int, height: UInt32) throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000, rowHeights: Array(repeating: height, count: plainRows + 3),
                cellParagraphs: try (0 ..< plainRows + 3).map { row in
                    try ["왼", "오"].map { [try HwpSynthetic.textParagraph("\($0)\(row)")] }
                }
            ), treatAsChar: false)
            let first = plainRows * 2
            for index in [first, first + 3] {
                table.cellArray[index].header.cellProperty?.rowSpan = 2
                table.cellArray[index].header.cellProperty?.height = height * 2
            }
            table.cellArray.remove(at: first + 5)
            table.cellArray.remove(at: first + 2)
            return table
        }

        /// 걸친 행이 서로 이어지는 합친 칸들은 한 덩어리다 — 하나만 들어가는 자리에 나눠 놓지 않는다.
        func testChainedMergedCellsStayTogether() async throws {
            func height(rows: CGFloat) -> UInt32 {
                UInt32((content.height - 10) * 100 / rows)
            }
            for direction in [Support.Direction.top, .bottom] {
                for (plainRows, height) in [
                    (0, height(rows: 3)), (1, height(rows: 3)), (1, height(rows: 4)),
                    (2, height(rows: 4)), (1, height(rows: 3.4)), (2, height(rows: 4.4)),
                    (5, height(rows: 7.3)), (20, height(rows: 10)),
                ] {
                    for leading in [0, 1, 3] {
                        var table = try chained(plainRows: plainRows, height: height)
                        table.caption = Support.caption(direction)
                        let before = try (0 ..< leading).map {
                            try HwpSynthetic.textParagraph("앞 \($0)")
                        }
                        let pages = try await Support.pages(before + [Support.host(table)])
                        let name = "\(direction) \(plainRows) \(height) \(leading)"
                        let blocks = pages.flatMap(\.blocks).filter { $0.kind == .table }
                        expect(blocks).notTo(beEmpty(), description: name)
                        for block in blocks {
                            guard case let .table(drawn) = block.payload else { continue }
                            expect(block.frame.maxY)
                                .to(beLessThanOrEqualTo(content.maxY + 0.01), description: name)
                            expect(drawn.rows.flatMap(\.cells).map(\.cellFrame.maxY).max()).to(
                                beLessThanOrEqualTo(block.frame.height + 0.01), description: name
                            )
                        }
                    }
                }
            }
        }

        /// `total` 높이를 `count` 행으로 나누고 왼쪽 칸을 모두 합친 표. 뒤에 20pt 행 `trailingRows`개가 이어진다.
        private func merged(
            total: CGFloat, count: Int, trailingRows: Int = 1, margin: CoreHwp.HWPUNIT16 = 0,
            cellWidth: UInt32 = 10000, property: UInt32 = 2
        ) throws -> CoreHwp.HwpTable {
            let units = UInt32((total * 100).rounded())
            var heights = Array(repeating: units / UInt32(count), count: count)
            heights[count - 1] = units - heights.dropLast().reduce(0, +)
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: cellWidth,
                rowHeights: heights + Array(repeating: 2000, count: trailingRows), property: property,
                cellParagraphs: try (0 ..< count + trailingRows).map { row in
                    try ["왼", "오"].map { [try HwpSynthetic.textParagraph("\($0)\(row)")] }
                }
            ), treatAsChar: false, margins: [0, 0, margin, margin])
            table.cellArray[0].header.cellProperty?.rowSpan = UInt16(count)
            table.cellArray[0].header.cellProperty?.height = units
            table.cellArray.removeAll {
                $0.header.cellProperty?.columnAddress == 0
                    && (1 ..< count).contains(Int($0.header.cellProperty?.rowAddress ?? 0))
            }
            return table
        }

        /// 캡션이 쓰는 높이 (캡션과 표의 간격 포함).
        private func room(_ direction: Support.Direction) async throws -> CGFloat {
            let (table, caption) = try await Support.single([Support.host(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(direction)), treatAsChar: false
            ))])
            return caption.frame.union(table.frame).height - table.frame.height
        }

        /// 캡션과 꼭 맞는 묶음은 바깥 여백이 있어도 캡션과 함께 한 쪽에 통째로 놓는다.
        func testMergedCellsThatExactlyFitStayWithTheCaption() async throws {
            for direction in [Support.Direction.top, .bottom] {
                let room = try await room(direction)
                for (count, slack, margin) in [
                    (2, 0, 0), (3, 0, 0), (7, 0, 0), (2, 0, 600), (3, 0, 600), (2, 5, 600), (2, 11, 600),
                ] as [(Int, CGFloat, CoreHwp.HWPUNIT16)] {
                    var table = try merged(
                        total: content.height - room - slack, count: count, margin: margin
                    )
                    table.caption = Support.caption(direction)
                    // 표를 품은 문단의 줄은 표보다 앞쪽 쪽에 남는다.
                    let pages = try await Array(Support.pages([Support.host(table)])
                        .drop { !$0.blocks.contains { $0.kind == .table } })
                    let name = "\(direction) \(count) \(slack) \(margin)"
                    let blocks = pages.map { $0.blocks.filter { $0.kind == .table } }
                    guard case let .table(first)? = blocks.first?.first?.payload else {
                        fail(name)
                        continue
                    }
                    expect(first.rows.count).to(equal(count), description: name)
                    expect(first.rows.flatMap(\.cells).map(\.cellFrame.maxY).max()).to(
                        beLessThanOrEqualTo(first.outerFrame.height + 0.01), description: name
                    )
                    let captioned = pages.firstIndex { $0.blocks.contains { $0.kind == .textbox } }
                    expect(captioned)
                        .to(equal(direction == .top ? 0 : 1), description: name)
                    expect(blocks.map(\.count)).to(equal([1, 1]), description: name)
                }
            }
        }

        /// 행·여백·캡션의 합이 단의 높이와 같으면 소수점 오차가 있어도 묶음을 나누지 않는다.
        func testRoundingDoesNotSplitMergedCells() async throws {
            for gap in stride(from: CoreHwp.HWPUNIT16(1000), to: 1140, by: 1) {
                for margin in [CoreHwp.HWPUNIT16(0), 333] {
                    // 캡션은 한 줄 10pt다.
                    let taken = 10 + CGFloat(gap) / 100 + CGFloat(margin) / 50
                    var table = try merged(total: content.height - taken, count: 3, margin: margin)
                    table.caption = Support.caption(.top, gap: gap)
                    let tables = try await Support.pages([Support.host(table)])
                        .flatMap(\.blocks).filter { $0.kind == .table }
                    guard case let .table(first)? = tables.first?.payload else {
                        fail("\(gap)")
                        continue
                    }
                    expect(first.rows.count).to(equal(3), description: "\(gap) \(margin)")
                }
            }
        }

        /// 각주 네 줄이 달린 문단 뒤에 표가 오는 두 단짜리 구역.
        private func twoColumns(_ table: CoreHwp.HwpTable) throws -> CoreHwp.HwpSection {
            let noted = try Support.noted("본문", note: (0 ..< 4).map {
                try HwpSynthetic.textParagraph("각주 \($0)")
            })
            return HwpSynthetic.section(
                firstParagraphControls: [
                    .section(HwpSynthetic.sectionDef()),
                    .column(HwpSynthetic.column(count: 2, spacing: 1000)),
                ],
                bodyParagraphs: [noted, Support.host(table)]
            )
        }

        /// 앞 단의 각주는 옆의 빈 단도 줄인다 — 거기에 캡션과 함께 안 들어가는 표는 다음 쪽에 놓는다.
        func testColumnNarrowedByFootnotesIsSkipped() async throws {
            for direction in [Support.Direction.top, .bottom, .left] {
                for property in [UInt32(2), 0] {
                    // 각주가 줄인 단보다는 높고, 캡션과 함께 온전한 단에는 들어간다.
                    var table = try merged(
                        total: content.height - 45, count: 2, trailingRows: 0,
                        cellWidth: 5000, property: property
                    )
                    table.caption = Support.caption(direction)
                    let pages = try await Support.pages(in: [twoColumns(table)])
                        .map(Support.placed)
                    expect(pages.map(\.count))
                        .to(equal([0, 2]), description: "\(direction) \(property)")
                }
            }
        }

        /// 캡션을 이미 놓은 뒤에도, 나누지 못하는 줄은 각주가 줄인 단을 건너뛴다.
        func testUnbreakableLineSkipsANarrowedColumn() async throws {
            var tall = HwpSynthetic.paragraphWithInlineControl(prefix: "높음", suffix: "")
            tall.ctrlHeaderArray = [.genShapeObject(HwpSynthetic.inlineShapeObject(
                width: 800, height: UInt32((content.height - 45) * 100)
            ))]
            for direction in [Support.Direction.top, .bottom] {
                var table = HwpSynthetic.placed(
                    try Support.table(rows: 2, caption: Support.caption(direction)), treatAsChar: false
                )
                table.cellArray[1].paragraphArray = [tall]
                let pages = try await Support.pages(in: [twoColumns(table)])
                let index = try XCTUnwrap(pages.firstIndex { page in
                    Support.placed(on: page).contains { $0.text.contains("높음") }
                })
                expect(index).to(equal(1), description: "\(direction)")
            }
        }

        /// 따로 놓는 캡션도 각주가 줄인 단에 안 들어가면 다음 쪽에 놓는다.
        func testDetachedCaptionSkipsANarrowedColumn() async throws {
            let lines = try (0 ..< Int(content.height / 16) - 1).map {
                try HwpSynthetic.textParagraph("캡션 \($0)")
            }
            for direction in [Support.Direction.top, .bottom] {
                var table = try merged(
                    total: 200, count: 2, trailingRows: 0, cellWidth: 5000, property: 0
                )
                table.caption = Support.caption(direction, paragraphs: lines)
                let pages = try await Support.pages(in: [twoColumns(table)])
                let captioned = try XCTUnwrap(pages.first {
                    $0.blocks.contains { $0.kind == .textbox }
                })
                let caption = try XCTUnwrap(captioned.blocks.first { $0.kind == .textbox })
                let noteTop = captioned.blocks.filter { $0.kind == .footnote }.map(\.frame.minY).min()
                expect(caption.frame.maxY)
                    .to(beLessThanOrEqualTo((noteTop ?? content.maxY) + 0.01), description: "\(direction)")
            }
        }

        /// 쪽 수 상한에 걸리면 표를 놓을 새 쪽이 없어도 조판을 끝낸다.
        func testPageLimitEndsPlacement() async throws {
            for caption in [nil, Support.caption(.top), Support.caption(.bottom), Support.caption(.left)] {
                for property in [UInt32(2), 0] {
                    var table = try merged(total: content.height - 45, count: 2, property: property)
                    table.caption = caption
                    let paginator = try HwpPaginator(
                        sections: [Support.section(
                            (0 ..< 5).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                                + [Support.host(table, table, table)]
                        )],
                        index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
                    )
                    await paginator.overrideMaximumPages(2)
                    var count = 0
                    while try await paginator.page(at: count) != nil {
                        count += 1
                    }
                    expect(count).to(equal(2), description: "\(caption != nil) \(property)")
                }
            }
        }

        /// 한 줄에 16pt인 줄을 채워 표에 `room`만 남기는 캡션.
        private func caption(
            _ direction: Support.Direction, leaving room: CGFloat
        ) async throws -> CoreHwp.HwpCaption {
            let lines = try (0 ..< Int(content.height / 16) - 4).map {
                try HwpSynthetic.textParagraph("캡션 \($0)")
            }
            let height = try await Support.single([Support.host(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.bottom, paragraphs: lines, gap: 0)),
                treatAsChar: false
            ))]).caption.frame.height
            return Support.caption(
                direction, paragraphs: lines,
                gap: CoreHwp.HWPUNIT16((content.height - height - room) * 100)
            )
        }

        /// 줄 간격만 모자란 자리에는 위 캡션과 한 줄을 함께 놓는다. 줄은 10pt, 줄 간격까지는 16pt다.
        func testSingleLineFitsWithoutItsTrailingSpacing() async throws {
            for (room, expected) in [
                (12, [[.textbox, .table], [.table]]), (9, [[.textbox], [.table]]),
            ] as [(CGFloat, [[HwpBlockKind]])] {
                var table = await HwpSynthetic.placed(
                    try Support.table(caption: caption(.top, leaving: room)), treatAsChar: false
                )
                table.cellArray[0].header.cellProperty?.height = 9000
                let pages = try await Support.pages([Support.host(table)]).map(Support.placed)
                expect(pages.filter { !$0.isEmpty }.map { $0.map(\.kind) })
                    .to(equal(expected), description: "\(room)")
            }
        }

        /// 여백까지 꼭 맞는 표는 캡션을 따로 놓아도 여백을 지킨다.
        func testDetachedCaptionKeepsTheTableMargins() async throws {
            for direction in [Support.Direction.top, .bottom] {
                for property in [UInt32(2), 0] {
                    var table = HwpSynthetic.placed(
                        try Support.table(property: property, caption: nil),
                        treatAsChar: false, margins: [0, 0, 500, 500]
                    )
                    table.cellArray[0].header.cellProperty?.height = UInt32((content.height - 10) * 100)
                    // 칸의 위 여백 때문에 첫 줄이 캡션이 남긴 자리에 안 들어간다.
                    table.cellArray[0].header.cellProperty?.marginArray = [0, 0, 1200, 0]
                    table.cellArray[0].header.cellPropertyInfo.appliesInnerMargin = true
                    func top(_ caption: CoreHwp.HwpCaption?) async throws -> CGFloat {
                        table.caption = caption
                        let blocks = try await Support.pages([Support.host(table)]).flatMap(\.blocks)
                        return try XCTUnwrap(blocks.first { $0.kind == .table }).frame.minY
                    }
                    let plain = try await top(nil)
                    expect(plain).to(beCloseTo(content.minY + 5, within: 0.01))
                    let captioned = try await top(caption(direction, leaving: 18))
                    expect(captioned)
                        .to(beCloseTo(plain, within: 0.01), description: "\(direction) \(property)")
                }
            }
        }

        /// 이어지는 합친 칸들이 한 쪽보다 길면 캡션 없는 표처럼 쪽을 채우며 나눈다.
        func testChainLongerThanAPageFillsThePages() async throws {
            func rowCounts(_ caption: CoreHwp.HwpCaption?) async throws -> [Int] {
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: Array(repeating: 2000, count: 81),
                    cellParagraphs: try (0 ..< 81).map { row in
                        try ["왼", "오"].map { [try HwpSynthetic.textParagraph("\($0)\(row)")] }
                    }
                ), treatAsChar: false)
                // 왼쪽은 짝수 행, 오른쪽은 홀수 행부터 두 행씩 합친다.
                table.cellArray.removeAll {
                    guard let cell = $0.header.cellProperty, cell.rowAddress > 0 else { return false }
                    return cell.rowAddress % 2 != cell.columnAddress
                }
                for index in table.cellArray.indices {
                    guard let cell = table.cellArray[index].header.cellProperty,
                          cell.rowAddress % 2 == cell.columnAddress, cell.rowAddress < 80
                    else { continue }
                    table.cellArray[index].header.cellProperty?.rowSpan = 2
                    table.cellArray[index].header.cellProperty?.height = 4000
                }
                table.caption = caption
                return try await Support.pages([Support.host(table)]).flatMap(\.blocks)
                    .compactMap {
                        guard case let .table(drawn) = $0.payload else { return nil }
                        return drawn.rows.count
                    }
            }
            let plain = try await rowCounts(nil)
            expect(plain) == [35, 36, 10]
            // 캡션은 18pt, 행은 20pt다.
            for (direction, expected) in [
                (Support.Direction.top, [34, 36, 11]), (.bottom, [34, 35, 12]),
            ] {
                let captioned = try await rowCounts(Support.caption(direction))
                expect(captioned).to(equal(expected), description: "\(direction)")
            }
        }

        /// 이어진 덩어리가 한 쪽보다 길어도, 뒤 행에서 시작하는 합친 칸이 조각 밖으로 나가지 않는다.
        func testChainLongerThanAPageStaysOnThePage() async throws {
            for plainRows in [0, 1] {
                for share in [2.3, 2.5, 2.9] {
                    for direction in [Support.Direction.top, .bottom] {
                        var table = try chained(
                            plainRows: plainRows, height: UInt32(content.height * 100 / share)
                        )
                        table.caption = Support.caption(direction)
                        for block in try await Support.pages([Support.host(table)]).flatMap(\.blocks) {
                            guard case let .table(drawn) = block.payload else { continue }
                            let bottom = drawn.rows.flatMap(\.cells).map(\.cellFrame.maxY).max() ?? 0
                            expect(block.frame.minY + bottom).to(
                                beLessThanOrEqualTo(content.maxY + 0.01),
                                description: "\(plainRows) \(share) \(direction)"
                            )
                        }
                    }
                }
            }
        }

        /// 줄 간격만 남기고 자르게 되는 자리에서도 안쪽 표는 통째로 다음 쪽으로 간다.
        func testNestedTableDoesNotCrossThePageEnd() async throws {
            for direction in [Support.Direction.top, .bottom] {
                let room = try await room(direction)
                for (nestedCaption, slack) in [
                    (true, 0), (true, 4), (true, 8), (false, 0), (false, 4), (false, 8),
                ] as [(Bool, CGFloat)] {
                    // 안쪽 상자는 10pt 줄 아래에 놓이고, 캡션이 없으면 한 쪽에 들어간다.
                    let caption = nestedCaption ? Support.caption(.bottom) : nil
                    var inner = HwpSynthetic.placed(
                        try Support.table(caption: caption), treatAsChar: false
                    )
                    let innerRoom = nestedCaption ? try await self.room(.bottom) : 0
                    inner.cellArray[0].header.cellProperty?.height =
                        UInt32((content.height - 16 - innerRoom - slack) * 100)
                    var table = HwpSynthetic.placed(try Support.table(
                        caption: Support.caption(direction),
                        cell: [HwpSynthetic.textParagraph("앞"), Support.host(inner)]
                    ), treatAsChar: false)
                    table.cellArray[0].header.cellProperty?.height = 9000
                    let pages = try await Support.pages([Support.host(table)])
                    let name = "\(direction) \(nestedCaption) \(slack) \(room)"
                    var count = 0
                    for block in pages.flatMap(\.blocks) {
                        guard case let .table(drawn) = block.payload else { continue }
                        for nested in drawn.rows.flatMap(\.cells).flatMap(\.nestedTables) {
                            count += 1
                            expect(block.frame.minY + nested.boxRect.maxY)
                                .to(beLessThanOrEqualTo(content.maxY + 0.01), description: name)
                            expect(nested.boxRect.maxY).to(
                                beLessThanOrEqualTo(block.frame.height + 0.01), description: name
                            )
                        }
                    }
                    expect(count).to(equal(1), description: name)
                }
            }
        }

        /// 한 줄짜리 문단은 나누지 못한다 — 캡션이 남긴 자리에 안 들어가면 다음 쪽으로 보내고, 첫 줄부터
        /// 안 들어가면 캡션을 따로 놓는다.
        func testSingleLinesDoNotCrossThePageEnd() async throws {
            // 캡션이 남긴 자리와 칸의 위 여백, 문단 수. 줄은 10~16pt다.
            for direction in [Support.Direction.top, .bottom] {
                for (room, padding, count) in [
                    (18, 1200, 1), (11, 1200, 1), (18, 0, 1), (30, 1200, 1),
                    (18, 0, 2), (18, 0, 4), (40, 0, 4), (40, 1200, 4), (18, 1200, 4), (24, 700, 3),
                ] as [(CGFloat, CoreHwp.HWPUNIT16, Int)] {
                    let words = (0 ..< count).map { "칸 \($0)" }
                    var table = await HwpSynthetic.placed(try Support.table(
                        caption: caption(direction, leaving: room),
                        cell: words.map(HwpSynthetic.textParagraph)
                    ), treatAsChar: false)
                    table.cellArray[0].header.cellProperty?.height = 9000
                    table.cellArray[0].header.cellProperty?.marginArray = [0, 0, padding, 0]
                    table.cellArray[0].header.cellPropertyInfo.appliesInnerMargin = true
                    let pages = try await Support.pages([Support.host(table)])
                    let name = "\(direction) \(room) \(padding) \(count)"
                    var texts: [String] = []
                    for block in pages.flatMap(\.blocks) {
                        guard case let .table(drawn) = block.payload else { continue }
                        for paragraph in drawn.rows.flatMap(\.cells).flatMap(\.paragraphs) {
                            texts.append(Support.text(of: paragraph))
                            expect(block.frame.minY + paragraph.rect.minY + 10)
                                .to(beLessThanOrEqualTo(content.maxY + 0.01), description: name)
                            expect(paragraph.rect.minY + 10)
                                .to(beLessThanOrEqualTo(block.frame.height + 0.01), description: name)
                        }
                    }
                    expect(texts).to(equal(words), description: name)
                }
            }
        }
    }
#endif
