import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽을 넘는 표의 캡션 (한글 12.30 실측 규칙).
    final class HwpTableCaptionPageTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 앞 문단 20줄 뒤에 20pt 행 `rows`개짜리 표가 온다.
        private func pages(
            rows: Int, caption: CoreHwp.HwpCaption?, property: UInt32 = 2, leading: Int = 20
        ) async throws -> [[Support.Placed]] {
            let table = HwpSynthetic.placed(
                try Support.table(rows: rows, property: property, caption: caption),
                treatAsChar: false
            )
            let paragraphs = try (0 ..< leading).map { try HwpSynthetic.textParagraph("앞 \($0)") }
            return try await Support.pages(paragraphs + [Support.host(table)])
                .map(Support.placed)
        }

        func testTopCaptionAppearsOnlyOnTheFirstFragment() async throws {
            let pages = try await pages(rows: 40, caption: Support.caption(.top))
            expect(pages.map { $0.map(\.kind) }) == [[.textbox, .table], [.table]]
            expect(pages.flatMap { $0 }.map(\.rowCount).reduce(0, +)) == 40
        }

        /// 아래 캡션은 마지막 조각에 붙고, 그 앞 조각도 캡션 자리만큼 쪽 끝을 비운다.
        func testBottomCaptionAppearsOnTheLastFragment() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            let pages = try await pages(rows: 40, caption: Support.caption(.bottom))
            expect(pages.map { $0.map(\.kind) }) == [[.table], [.table, .textbox]]
            let caption = try XCTUnwrap(pages.last?.last).frame
            expect(caption.minY).to(beCloseTo(pages[1][0].frame.maxY + 8, within: 0.01))
            let room = content.maxY - pages[0][0].frame.maxY
            expect(room) >= caption.height + 8 - 0.01
            expect(room) < caption.height + 8 + 20
        }

        /// 표는 들어가도 캡션 자리가 없으면 마지막 행이 캡션과 함께 넘어간다.
        func testLastRowMovesWithTheBottomCaption() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            let plain = try await pages(rows: 40, caption: nil)
            let fitting = try XCTUnwrap(plain.first?.first).rowCount
            let captioned = try await pages(rows: fitting, caption: Support.caption(.bottom))
            expect(captioned.map { $0.map(\.kind) }) == [[.table], [.table, .textbox]]
            for placed in captioned.flatMap({ $0 }) {
                expect(placed.frame.maxY) <= content.maxY + 0.01
            }
        }

        /// 한글은 옆 캡션이 있는 표를 나누지 않고 다음 쪽으로 넘긴다.
        func testSideCaptionedTableMovesWhole() async throws {
            for direction in [Support.Direction.left, .right] {
                let pages = try await pages(rows: 30, caption: Support.caption(direction))
                expect(pages.map(\.count)) == [0, 2]
                expect(pages[1].first { $0.kind == .table }?.rowCount) == 30
            }
        }

        /// 빈 쪽에도 안 들어가는 표는 나눠서 내용을 지킨다. 캡션이 없는 조각도 같은 자리에 선다.
        func testOversizedSideCaptionedTableIsSplit() async throws {
            let pages = try await pages(rows: 60, caption: Support.caption(.left), leading: 0)
            expect(pages.count) == 2
            expect(pages.map { $0.map(\.kind) }) == [[.textbox, .table], [.table]]
            expect(pages.flatMap { $0 }.map(\.rowCount).reduce(0, +)) == 60
            expect(pages[1][0].frame.minX).to(beCloseTo(pages[0][1].frame.minX, within: 0.01))
        }

        func testUnsplittableTableMovesWithItsCaption() async throws {
            for direction in [Support.Direction.top, .bottom] {
                let pages = try await pages(
                    rows: 30, caption: Support.caption(direction), property: 0
                )
                expect(pages.map(\.count)) == [0, 2]
            }
        }

        /// 나누지 않는 표도 캡션과 함께 한 쪽에 안 들어가면 캡션을 따로 놓는다.
        func testUnsplittableTableLeavesACaptionThatDoesNotFit() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            let rows = Int(content.height / 20)
            let long = try (0 ..< 10).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            for direction in [Support.Direction.top, .bottom] {
                for leading in [0, 5] {
                    let pages = try await pages(
                        rows: rows, caption: Support.caption(direction, paragraphs: long),
                        property: 0, leading: leading
                    )
                    let placed = pages.flatMap { $0 }
                    let name = "\(direction) \(leading)"
                    expect(placed.map(\.kind)).to(equal(
                        direction == .top ? [.textbox, .table] : [.table, .textbox]
                    ), description: name)
                    expect(placed.first { $0.kind == .table }?.rowCount).to(equal(rows))
                    for block in placed {
                        expect(block.frame.maxY)
                            .to(beLessThanOrEqualTo(content.maxY + 0.01), description: name)
                    }
                }
            }
        }

        /// 캡션 속 각주는 그리지도 세지도 않는다 — 캡션에 든 표의 칸도 마찬가지다.
        func testFootnotesInATableInsideACaptionAreDropped() async throws {
            func noted(_ text: String) throws -> CoreHwp.HwpParagraph {
                var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: text, suffix: "")
                paragraph.ctrlHeaderArray = [try XCTUnwrap(HwpSynthetic.noteControl(
                    .footnote, paragraphs: [HwpSynthetic.textParagraph("\(text) 각주")]
                ))]
                return paragraph
            }
            for treatAsChar in [false, true] {
                let inner = HwpSynthetic.placed(
                    try Support.table(caption: nil, cell: [noted("칸")]), treatAsChar: treatAsChar
                )
                let table = HwpSynthetic.placed(try Support.table(
                    caption: Support.caption(.bottom, paragraphs: [Support.host(inner)])
                ), treatAsChar: false)
                let pages = try await Support.pages([Support.host(table), noted("본문")])
                let notes = pages.flatMap(\.blocks).compactMap { block -> Int? in
                    guard case let .footnote(note) = block.payload else { return nil }
                    return note.number
                }
                expect(notes).to(equal([1]), description: "\(treatAsChar)")
            }
        }

        /// 첫 행이 캡션과 함께 한 쪽에 안 들어가면, 캡션 자리를 비우고 그 행을 나눈다.
        func testRowTooTallForTheCaptionIsSplit() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            let lines = try (0 ..< 30).map { try HwpSynthetic.textParagraph("줄 \($0)") }
            for direction in [Support.Direction.top, .bottom] {
                for (leading, rows) in [(0, 1), (3, 1), (0, 2)] {
                    var table = HwpSynthetic.placed(
                        try Support.table(
                            rows: rows, caption: Support.caption(direction), cell: lines
                        ),
                        treatAsChar: false
                    )
                    for index in table.cellArray.indices {
                        table.cellArray[index].header.cellProperty?.height =
                            UInt32((content.height - 10) * 100)
                    }
                    let before = try (0 ..< leading).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                    let pages = try await Support.pages(before + [Support.host(table)])
                        .map(Support.placed)
                    let placed = pages.flatMap { $0 }
                    let name = "\(direction) \(leading) \(rows)"
                    for block in placed {
                        expect(block.frame.maxY)
                            .to(beLessThanOrEqualTo(content.maxY + 0.01), description: name)
                    }
                    expect(placed.filter { $0.kind == .textbox }.count)
                        .to(equal(1), description: name)
                    expect(placed.map(\.text).joined().components(separatedBy: "줄 ").count - 1)
                        .to(equal(30 * rows), description: name)
                    expect(pages.count).to(beLessThanOrEqualTo(rows * 2 + 1), description: name)
                }
            }
        }

        /// 빈 문단만 있는 행도 한 줄의 높이가 있다 — 캡션이 남긴 1~2pt씩 쪽을 넘겨 가며 나누지 않는다.
        func testBlankRowIsNotCutIntoSlivers() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            let lines = try (0 ..< Int(content.height / 16) - 4).map {
                try HwpSynthetic.textParagraph("캡션 \($0)")
            }
            let height = try await Support.single([Support.host(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.bottom, paragraphs: lines, gap: 0)),
                treatAsChar: false
            ))]).caption.frame.height
            let gap = CoreHwp.HWPUNIT16((content.height - height - 1.5) * 100)
            var table = HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.bottom, paragraphs: lines, gap: gap),
                cell: [HwpSynthetic.textParagraph("")]
            ), treatAsChar: false)
            table.cellArray[0].header.cellProperty?.height = 10000
            let pages = try await Support.pages([Support.host(table)]).map(Support.placed)
            expect(pages.filter { !$0.isEmpty }.map { $0.map(\.kind) }) == [[.table], [.textbox]]
        }

        /// 세로로 합친 칸은 나눌 수 없다 — 캡션 자리 때문에 쪽을 넘게 되면 캡션을 따로 놓는다.
        func testCaptionDoesNotPushAMergedCellOffThePage() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            // 마지막 두 행이 합쳐진 묶음은 캡션 없이는 한 쪽에 들어가고, 캡션과 함께는 안 들어간다.
            let half = UInt32((content.height - 10) * 50)
            // 바깥 여백까지 더하면 캡션이 없어도 안 들어간다.
            for (direction, margin) in [
                (Support.Direction.top, CoreHwp.HWPUNIT16(0)), (.bottom, 0), (.top, 600), (.bottom, 600),
            ] {
                for (leading, plainRows) in [(0, 0), (3, 0), (0, 2), (3, 2)] {
                    var table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 10000,
                        rowHeights: Array(repeating: 2000, count: plainRows) + [half, half],
                        cellParagraphs: try (0 ..< plainRows + 2).map { row in
                            try ["왼", "오"].map { [try HwpSynthetic.textParagraph("\($0)\(row)")] }
                        }
                    ), treatAsChar: false, margins: [0, 0, margin, margin])
                    table.caption = Support.caption(direction)
                    table.cellArray[plainRows * 2].header.cellProperty?.rowSpan = 2
                    table.cellArray[plainRows * 2].header.cellProperty?.height = half * 2
                    table.cellArray.remove(at: plainRows * 2 + 2)
                    let before = try (0 ..< leading).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                    let pages = try await Support.pages(before + [Support.host(table)])
                    let name = "\(direction) \(margin) \(leading) \(plainRows)"
                    for block in pages.flatMap(\.blocks) {
                        var bottom = block.frame.maxY
                        if case let .table(drawn) = block.payload {
                            bottom = drawn.rows.flatMap(\.cells)
                                .map { block.frame.minY + $0.cellFrame.maxY }.max() ?? bottom
                        }
                        expect(bottom)
                            .to(beLessThanOrEqualTo(content.maxY + 0.01), description: name)
                    }
                    let text = pages.flatMap(Support.placed).filter { $0.kind == .table }
                        .map(\.text).joined()
                    expect(text.filter { $0 == "왼" }.count)
                        .to(equal(plainRows + 1), description: name)
                    expect(text.filter { $0 == "오" }.count)
                        .to(equal(plainRows + 2), description: name)
                }
            }
        }

        /// 앞 문단의 각주 때문에 캡션과 함께 못 놓는 묶음은 다음 쪽에 캡션과 함께 놓는다.
        func testMergedCellMovesPastAPageNarrowedByFootnotes() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            var noted = HwpSynthetic.paragraphWithInlineControl(prefix: "본문", suffix: "")
            noted.ctrlHeaderArray = [try XCTUnwrap(HwpSynthetic.noteControl(
                .footnote, paragraphs: (0 ..< 4).map { try HwpSynthetic.textParagraph("각주 \($0)") }
            ))]
            let probe = try await Support.pages([noted])
            let noteTop = try XCTUnwrap(
                probe.first?.blocks.first { $0.kind == .footnote }?.frame.minY
            )
            // 각주가 있는 쪽의 빈 단에 표만 겨우 들어가는 묶음과, 거기에도 안 들어가는 묶음.
            let halves = [noteTop - content.minY - 20, noteTop - content.minY + 2].map { UInt32($0 * 50) }
            for (direction, half) in [Support.Direction.top, .bottom].flatMap({ direction in
                halves.map { (direction, $0) }
            }) {
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [half, half],
                    cellParagraphs: try (0 ..< 2).map { row in
                        try ["왼", "오"].map { [try HwpSynthetic.textParagraph("\($0)\(row)")] }
                    }
                ), treatAsChar: false)
                table.caption = Support.caption(direction)
                table.cellArray[0].header.cellProperty?.rowSpan = 2
                table.cellArray[0].header.cellProperty?.height = half * 2
                table.cellArray.remove(at: 2)
                let pages = try await Support.pages([noted, Support.host(table)])
                    .map(Support.placed)
                expect(pages.map(\.count)).to(equal([0, 2]), description: "\(direction) \(half)")
            }
        }

        /// 위 캡션이 제목 행 사이에서 쪽을 넘기면, 제목이 다 나온 뒤의 조각부터 반복한다.
        func testHeaderSplitByTheCaptionIsNotRepeatedYet() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            let long = try (0 ..< Int(content.height / 16) - 5).map {
                try HwpSynthetic.textParagraph("캡션 \($0)")
            }
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [5000, 5000] + Array(repeating: 2000, count: 60),
                property: 2 | 1 << 2, headerRowCount: 2,
                cellParagraphs: try (0 ..< 62).map {
                    [[try HwpSynthetic.textParagraph($0 < 2 ? "제목\($0)" : "칸 \($0)")]]
                }
            ), treatAsChar: false)
            table.caption = Support.caption(.top, paragraphs: long)
            let texts = try await Support.pages([Support.host(table)]).flatMap(Support.placed)
                .filter { $0.kind == .table }.map(\.text)
            expect(texts.count) >= 3
            expect(texts.first) == "제목0"
            expect(texts.dropFirst().first).to(beginWith("제목1칸 2"))
            for text in texts.dropFirst(2) {
                expect(text).to(beginWith("제목0제목1"))
            }
        }

        /// 따로 놓을 캡션의 자리는 이어지는 조각의 제목 행을 밀어내지 않는다.
        func testCaptionPlacedAloneKeepsTheRepeatedHeader() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            let long = try (0 ... Int(content.height / 16)).map {
                try HwpSynthetic.textParagraph("캡션 \($0)")
            }
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: Array(repeating: 2000, count: 60),
                property: 2 | 1 << 2, headerRowCount: 1,
                cellParagraphs: try (0 ..< 60).map {
                    [[try HwpSynthetic.textParagraph($0 == 0 ? "제목" : "칸 \($0)")]]
                }
            ), treatAsChar: false)
            table.caption = Support.caption(.bottom, paragraphs: long)
            let tables = try await Support.pages([Support.host(table)]).flatMap(Support.placed)
                .filter { $0.kind == .table }
            expect(tables.count) >= 2
            for table in tables {
                expect(table.text).to(beginWith("제목"))
            }
        }

        /// 바깥 여백을 버리면 들어가는 제목 행은 조각마다 반복한다.
        func testHeaderThatFitsWithoutMarginsIsRepeated() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            let lines = try (0 ..< 5).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000,
                rowHeights: [UInt32((content.height - 110) * 100)] + Array(repeating: 2000, count: 4),
                property: 2 | 1 << 2, headerRowCount: 1,
                cellParagraphs: try (0 ..< 5).map {
                    [[try HwpSynthetic.textParagraph($0 == 0 ? "제목" : "칸 \($0)")]]
                }
            ), treatAsChar: false, margins: [0, 0, 2000, 2000])
            table.caption = Support.caption(.bottom, paragraphs: lines)
            let texts = try await Support.pages([Support.host(table)]).flatMap(Support.placed)
                .filter { $0.kind == .table }.map(\.text)
            // 첫 쪽에는 앞 글줄이 있어 제목만 들어간다.
            expect(texts) == ["제목", "제목칸 1", "제목칸 2", "제목칸 3", "제목칸 4"]
        }

        /// 단 구성이 바뀐 짧은 단에서 시작한 표도 뒤 쪽에서 제목 행을 반복한다.
        func testHeaderIsRepeatedAfterAShortColumn() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            for direction in [Support.Direction.top, .bottom] {
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [4000] + Array(repeating: 2000, count: 40),
                    property: 2 | 1 << 2, headerRowCount: 1,
                    cellParagraphs: try (0 ..< 41).map {
                        [[try HwpSynthetic.textParagraph($0 == 0 ? "제목" : "칸")]]
                    }
                ), treatAsChar: false, margins: [0, 0, 1000, 1000])
                table.caption = Support.caption(direction)
                // 글줄은 16pt다. 새 단에는 캡션이나 여백을 빼면 제목이 안 들어가는 50pt 남짓이 남는다.
                var band = try HwpSynthetic.textParagraph("새 단")
                band.ctrlHeaderArray = [.column(HwpSynthetic.column(count: 2, spacing: 1000))]
                let lines = Int((content.height - 50) / 16) - 1
                let pages = try await Support.pages(
                    (0 ..< lines).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                        + [band, Support.host(table)]
                )
                let tables = pages.dropFirst().flatMap(Support.placed).filter { $0.kind == .table }
                expect(tables.count).to(beGreaterThan(1), description: "\(direction)")
                expect(tables.dropFirst().map(\.text))
                    .to(allPass(beginWith("제목")), description: "\(direction)")
            }
        }

        /// 다음 행과 한 쪽에 못 들어가는 제목은 자리를 쓰지 않는다 — 그 행이 앞 행과 같은 쪽에 놓인다.
        func testHeaderThatCannotBeRepeatedTakesNoRoom() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000,
                rowHeights: [UInt32((content.height - 10) * 100), 10000, 30000, 30000, 30000],
                property: 2 | 1 << 2, headerRowCount: 1,
                cellParagraphs: try (0 ..< 5).map { row in
                    try ["왼", "오"].map { [try HwpSynthetic.textParagraph("\($0)\(row)")] }
                }
            ), treatAsChar: false, margins: [0, 0, 1000, 1000])
            // 한 쪽보다 긴 합친 칸은 앞 행과 다른 조각이 된다.
            table.cellArray[4].header.cellProperty?.rowSpan = 3
            table.cellArray[4].header.cellProperty?.height = 90000
            table.cellArray.removeAll { cell in
                cell.header.cellProperty?.columnAddress == 0
                    && (cell.header.cellProperty?.rowAddress ?? 0) > 2
            }
            table.caption = Support.caption(.top)
            let pages = try await Support.pages([Support.host(table)]).map { page in
                Support.placed(on: page).filter { $0.kind == .table }.map(\.text).joined()
            }.filter { !$0.isEmpty }
            expect(pages) == ["왼0오0", "왼1오1왼2오2오3", "오4"]
        }

        /// 캡션과 한 줄이 한 쪽에 함께 안 들어가면 캡션만 따로 놓고, 행은 쪽 안에 남는다.
        func testCaptionThatLeavesNoRoomIsPlacedAlone() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            // 한 줄이 16pt라 캡션이 쪽의 거의 전부를 쓴다.
            let count = Int(content.height / 16)
            let long = try (0 ..< count).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            let cell = try (0 ..< 12).map { try HwpSynthetic.textParagraph("줄 \($0)") }
            for direction in [Support.Direction.top, .bottom] {
                for leading in [0, 5] {
                    let table = HwpSynthetic.placed(
                        try Support.table(
                            caption: Support.caption(direction, paragraphs: long), cell: cell
                        ),
                        treatAsChar: false
                    )
                    let before = try (0 ..< leading).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                    let placed = try await Support.pages(before + [Support.host(table)])
                        .flatMap(Support.placed)
                    let kinds: [HwpBlockKind] = direction == .top
                        ? [.textbox, .table] : [.table, .textbox]
                    expect(placed.map(\.kind)).to(equal(kinds), description: "\(direction) \(leading)")
                    for block in placed {
                        expect(block.frame.maxY).to(
                            beLessThanOrEqualTo(content.maxY + 0.01),
                            description: "\(direction) \(leading)"
                        )
                    }
                }
            }
        }

        /// 쪽보다 긴 캡션이 있어도 행을 잃거나 조각내지 않는다.
        func testCaptionTallerThanThePageKeepsEveryRow() async throws {
            let long = try (0 ..< 120).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            for direction in [Support.Direction.top, .bottom] {
                let pages = try await pages(
                    rows: 5, caption: Support.caption(direction, paragraphs: long), leading: 2
                )
                let tables = pages.flatMap { $0 }.filter { $0.kind == .table }
                expect(tables.map(\.rowCount).reduce(0, +)) == 5
                expect(pages.flatMap { $0 }.filter { $0.kind == .textbox }.count) == 1
                expect(pages.count) <= 3
            }
        }
    }
#endif
