import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션과 셀 각주가 한 쪽의 자리를 나눠 쓰는 표.
    final class HwpTableCaptionNoteRoomTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame

        /// 표와 캡션이 쪽과 각주를 침범하지 않고, 글이 한 번씩 나오는지 본다.
        private func expectSound(
            _ pages: [HwpPage], cells: [String], name: String
        ) {
            for page in pages {
                // 각주 영역은 구분선부터다.
                let noteTop = page.blocks.compactMap { block -> CGFloat? in
                    guard case let .footnote(note) = block.payload else { return nil }
                    return min(block.frame.minY, note.separatorLine.minY)
                }.min()
                let limit = min(content.maxY, noteTop ?? content.maxY)
                for block in page.blocks {
                    var bottom = block.frame.maxY
                    switch block.payload {
                    case let .table(table):
                        bottom = table.rows.flatMap(\.cells)
                            .map { block.frame.minY + $0.cellFrame.maxY }.max() ?? bottom
                        // 합친 칸이 걸친 행이 갈리면 칸이 표 블록 밖으로 나간다.
                        expect(bottom).to(
                            beLessThanOrEqualTo(block.frame.maxY + 0.01), description: name
                        )
                    case .textbox: break
                    default: continue
                    }
                    expect(bottom).to(beLessThanOrEqualTo(limit + 0.01), description: name)
                }
            }
            let placed = pages.flatMap(Support.placed)
            expect(placed.filter { $0.kind == .textbox }.count).to(equal(1), description: name)
            let text = placed.filter { $0.kind == .table }.map(\.text).joined()
            for cell in cells {
                expect(text.components(separatedBy: cell).count - 1)
                    .to(equal(1), description: "\(name) \(cell)")
            }
        }

        /// 합친 칸은 캡션이 비운 자리와 셀 각주가 비운 자리를 **함께** 빼고도 들어가야 한다.
        func testMergedCellFitsBesideTheCaptionAndItsNote() async throws {
            for direction in [Support.Direction.top, .bottom] {
                for slack in stride(from: CGFloat(25), through: 80, by: 5) {
                    for leading in [0, 3] {
                        let half = UInt32((content.height - slack) * 50)
                        var table = HwpSynthetic.placed(HwpSynthetic.table(
                            cellWidth: 10000, rowHeights: [half, half],
                            cellParagraphs: try (0 ..< 2).map { row in
                                try ["왼", "오"].map {
                                    [try HwpSynthetic.textParagraph("\($0)\(row)")]
                                }
                            }
                        ), treatAsChar: false)
                        table.caption = Support.caption(direction)
                        table.cellArray[0].header.cellProperty?.rowSpan = 2
                        table.cellArray[0].header.cellProperty?.height = half * 2
                        table.cellArray[1].paragraphArray = [
                            try Support.noted("오0", note: [HwpSynthetic.textParagraph("각주")]),
                        ]
                        table.cellArray.remove(at: 2)
                        let before = try (0 ..< leading).map {
                            try HwpSynthetic.textParagraph("앞 \($0)")
                        }
                        let pages = try await Support.pages(before + [Support.host(table)])
                        expectSound(
                            pages, cells: ["왼0", "오0", "오1"], name: "\(direction) \(slack) \(leading)"
                        )
                    }
                }
            }
        }

        /// 높이가 `heights`인 두 칸짜리 행들. `merges`면 왼쪽 첫 두 행을 합친다. `notes`는 행 번호마다 오른쪽
        /// 칸에 달 각주의 줄 수.
        private func table(
            heights: [CGFloat], merges: Bool, notes: [Int: Int], margin: CoreHwp.HWPUNIT16 = 0
        ) throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000, rowHeights: heights.map { UInt32($0 * 100) },
                cellParagraphs: try heights.indices.map { row in
                    let right = try notes[row].map { count in
                        try Support.noted("오\(row)", note: (0 ..< count).map {
                            try HwpSynthetic.textParagraph("각주 \($0)")
                        })
                    } ?? HwpSynthetic.textParagraph("오\(row)")
                    return [[try HwpSynthetic.textParagraph("왼\(row)")], [right]]
                }
            ), treatAsChar: false, margins: [0, 0, margin, margin])
            if merges {
                table.cellArray[0].header.cellProperty?.rowSpan = 2
                table.cellArray[0].header.cellProperty?.height =
                    UInt32((heights[0] + heights[1]) * 100)
                table.cellArray.remove(at: 2)
            }
            return table
        }

        /// 캡션과 함께 놓일 행을 다음 행의 각주가 밀어내지 않는다 — 각주가 있는 행이 다음 쪽으로 간다.
        func testNoteOfTheNextRowDoesNotDetachTheCaption() async throws {
            for direction in [Support.Direction.top, .bottom] {
                for merges in [true, false] {
                    // 앞 글줄은 16pt, 캡션은 18pt다. 각주를 빼면 뒤 행도 들어간다.
                    let first = content.height - 34 - 60
                    let heights = merges ? [first / 2, first / 2, 50] : [first, 50]
                    var table = try table(
                        heights: heights, merges: merges, notes: [heights.count - 1: 6]
                    )
                    table.caption = Support.caption(direction)
                    let pages = try await Support.pages([Support.host(table)])
                    let placed = pages.map(Support.placed).filter { !$0.isEmpty }
                    let name = "\(direction) \(merges)"
                    expect(placed.map { $0.map(\.kind) }).to(equal(
                        direction == .top
                            ? [[.textbox, .table], [.table]] : [[.table], [.table, .textbox]]
                    ), description: name)
                    expect(placed.flatMap { $0 }.filter { $0.kind == .table }.map(\.rowCount))
                        .to(equal([heights.count - 1, 1]), description: name)
                    expectSound(pages, cells: ["왼0", "오0"], name: name)
                }
            }
        }

        /// 뒤 행의 각주는 그 행과 함께 다음 조각으로 가므로 앞 행들의 자리를 줄이지 않는다.
        func testNoteOfALaterRowDoesNotShortenTheFragment() async throws {
            for direction in [Support.Direction.top, .bottom] {
                // 앞 글줄은 16pt, 캡션은 18pt다. 각주를 빼면 세 행이 들어간다.
                let height = (content.height - 34 - 20) / 3
                var table = try table(
                    heights: Array(repeating: height, count: 3), merges: false, notes: [2: 20]
                )
                table.caption = Support.caption(direction)
                let rows = try await Support.pages([Support.host(table)]).flatMap(Support.placed)
                    .filter { $0.kind == .table }.map(\.rowCount)
                expect(rows).to(equal([2, 1]), description: "\(direction)")
            }
        }

        /// 각주는 쪽의 폭으로 놓이므로 뒤 단에 실은 행의 각주도 앞 단의 표를 덮지 않는다.
        func testNoteOfALaterColumnDoesNotCoverTheTable() async throws {
            var singlePageCount = 0
            for direction in [Support.Direction.top, .bottom, .left] {
                for columns in [2, 3] {
                    for first in stride(from: CGFloat(0.2), through: 0.95, by: 0.15) {
                        for second in [CGFloat(0.1), 0.4, 0.7] {
                            for notes in [[2: 3], [1: 2, 2: 3], [0: 1, 3: 6]] {
                                var table = try table(
                                    heights: [first, second, 0.07, 0.07].map { $0 * content.height },
                                    merges: false, notes: notes
                                )
                                table.caption = Support.caption(direction)
                                let pages = try await Support.pages(in: [HwpSynthetic.section(
                                    firstParagraphControls: [
                                        .section(HwpSynthetic.sectionDef()),
                                        .column(HwpSynthetic.column(count: columns, spacing: 1000)),
                                    ],
                                    bodyParagraphs: [Support.host(table, suffix: "")]
                                )])
                                singlePageCount += pages.count == 1 ? 1 : 0
                                let name = "\(direction) \(columns) \(first) \(second) \(notes)"
                                expectSound(
                                    pages, cells: (0 ..< 4).flatMap { ["왼\($0)", "오\($0)"] }, name: name
                                )
                                // 뒤 단의 각주 자리를 비우느라 끝낸 조각 아래에 다음 행을 잇지 않는다.
                                for page in pages {
                                    let lefts = Support.placed(on: page).filter { $0.kind == .table }
                                        .map(\.frame.minX)
                                    expect(Set(lefts).count).to(equal(lefts.count), description: name)
                                }
                            }
                        }
                    }
                }
            }
            // 각주 자리까지 비우면 한 쪽에 다 들어가는 표를 다음 쪽으로 밀지 않는다.
            expect(singlePageCount) >= 200
        }

        /// 제 각주와 한 단에 못 들어가는 합친 칸은 캡션이 없는 표처럼 행마다 나눈다.
        func testMergedCellTallerThanTheRoomBesideItsNoteSplitsAsWithoutACaption() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                let half = content.height / 2 - 10
                var table = try table(heights: [half, half], merges: true, notes: [0: 1])
                func rows(_ caption: CoreHwp.HwpCaption?) async throws -> [[CGRect]] {
                    table.caption = caption
                    return try await Support.pages([Support.host(table)]).flatMap(\.blocks)
                        .compactMap { block in
                            guard case let .table(frame) = block.payload else { return nil }
                            return [CGRect(origin: .zero, size: block.frame.size)]
                                + frame.rows.flatMap(\.cells).map(\.cellFrame)
                        }
                }
                let plain = try await rows(nil)
                expect(plain.count) == 2
                let captioned = try await rows(Support.caption(direction))
                expect(captioned).to(equal(plain), description: "\(direction)")
            }
        }

        /// 각주 때문에 캡션을 따로 놓게 되면, 캡션과 함께 놓으려고 버린 바깥 여백을 되살린다.
        func testDetachingForANoteRestoresTheMargins() async throws {
            let lines = try (0 ..< 5).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            for direction in [Support.Direction.top, .bottom] {
                let half = (content.height - 100) / 2
                var table = try table(heights: [half, half], merges: true, notes: [0: 1], margin: 1500)
                func top(_ caption: CoreHwp.HwpCaption?) async throws -> CGFloat {
                    table.caption = caption
                    let blocks = try await Support.pages([Support.host(table)]).flatMap(\.blocks)
                    return try XCTUnwrap(blocks.first { $0.kind == .table }).frame.minY
                }
                let plain = try await top(nil)
                expect(plain).to(beCloseTo(content.minY + 31, within: 0.01))
                let captioned = try await top(Support.caption(direction, paragraphs: lines))
                // 다음 쪽에서는 앞 글줄 없이 시작한다.
                let tops = [plain, content.minY + 15]
                expect(tops).to(
                    containElementSatisfying { abs($0 - captioned) < 0.01 },
                    description: "\(direction) \(captioned)"
                )
            }
        }

        /// 나누지 않는 표는 놓일 쪽의 각주 자리로 캡션과 함께 놓을지 정한다. 앞 쪽에 각주가 있으면
        /// 구분선 자리를 이미 낸 셈이라 셀 각주가 더 작아 보인다.
        func testWholeTableLeavesRoomForTheNoteOnItsOwnPage() async throws {
            let noted = try Support.noted("본문", note: [HwpSynthetic.textParagraph("앞 각주")])
            let sectionDef = Self.sectionDef(dividerMarginBottom: 2000)
            // 옆 캡션이 있는 표는 나눌 수 있어도 통째로 놓는다.
            for (direction, property) in [
                (Support.Direction.top, UInt32(0)), (.bottom, 0), (.left, 0), (.left, 2), (.right, 2),
            ] {
                // 나눌 수 없는 표는 각주와 한 쪽에 못 들어가도 넘쳐 놓인다.
                for slack in stride(from: CGFloat(property == 0 ? 31 : 4), through: 60, by: 1) {
                    var table = HwpSynthetic.placed(try Support.table(
                        property: property, caption: Support.caption(direction),
                        cell: [Support.noted("칸", note: [HwpSynthetic.textParagraph("각주")])]
                    ), treatAsChar: false)
                    table.cellArray[0].header.cellProperty?.height =
                        UInt32((content.height - slack) * 100)
                    let pages = try await Support.pages(
                        [noted, Support.host(table)], sectionDef: sectionDef
                    )
                    expectSound(pages, cells: ["칸"], name: "\(direction) \(property) \(slack)")
                }
            }
        }

        /// 첫 행이 높아 캡션과 함께 못 놓여도, 뒤 조각은 저마다 캡션 자리를 비운다.
        func testLaterFragmentsReserveTheCaptionAfterATallRow() async throws {
            var tall = HwpSynthetic.paragraphWithInlineControl(prefix: "높음", suffix: "")
            tall.ctrlHeaderArray = [.genShapeObject(HwpSynthetic.inlineShapeObject(
                width: 800, height: UInt32((content.height - 15) * 100)
            ))]
            for rows in 30 ... 40 {
                var table = HwpSynthetic.placed(
                    try Support.table(rows: rows, caption: Support.caption(.bottom)),
                    treatAsChar: false
                )
                table.cellArray[0].paragraphArray = [tall]
                let pages = try await Support.pages([Support.host(table)])
                let last = try XCTUnwrap(pages.map(Support.placed).last { !$0.isEmpty })
                expect(last.map(\.kind)).to(equal([.table, .textbox]), description: "\(rows)")
                expectSound(pages, cells: ["높음", "칸 \(rows - 1)"], name: "\(rows)")
            }
        }

        /// 표와 캡션이 다음 쪽에 함께 들어가는지는 그 쪽에서 각주가 쓸 자리로 정한다 — 앞 쪽 각주와의 사이
        /// 간격은 다음 쪽에 없다.
        func testNoteSpacingOfThePrecedingPageDoesNotSplitTheTable() async throws {
            let noted = try Support.noted("본문", note: [HwpSynthetic.textParagraph("앞 각주")])
            let sectionDef = Self.sectionDef(dividerMarginBottom: 500, noteSpacing: 6000)
            // 위·아래 캡션은 18pt, 각주는 10pt, 구분선은 5pt다. 앞 쪽에는 16pt 글줄과 각주가 있다. 옆 캡션이
            // 있는 표와 나누지 않는 표는 다음 쪽에 겨우 들어가고, 합친 칸이 모든 행에 걸친 표는 앞 쪽에도 제
            // 각주만 빼면 들어간다.
            for (direction, property, merges, room) in [
                (Support.Direction.left, UInt32(2), false, CGFloat(16)), (.right, 2, false, 16),
                (.top, 0, false, 34), (.bottom, 0, false, 34), (.top, 2, true, 67), (.bottom, 2, true, 67),
            ] {
                var table = try table(
                    heights: [20, content.height - room - 20], merges: merges, notes: [0: 1]
                )
                table.tableProperty.property = property
                table.caption = Support.caption(direction)
                let placed = try await Support.pages(
                    [noted, Support.host(table)], sectionDef: sectionDef
                ).map(Support.placed)
                let name = "\(direction) \(property)"
                expect(placed.first).to(beEmpty(), description: name)
                let drawn = placed.filter { !$0.isEmpty }
                expect(drawn.map(\.count)).to(equal([2]), description: name)
                expect(drawn.first?.first { $0.kind == .table }?.rowCount)
                    .to(equal(2), description: name)
            }
        }

        /// 칸에 든 표의 각주도 바깥 표가 실린 쪽에 놓이므로 그 자리까지 비운다.
        func testNoteOfATableInACellTakesItsRoom() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                for slack in [CGFloat(4), 20, 24] {
                    let half = (content.height - slack) / 2
                    var table = try table(heights: [half, half], merges: false, notes: [:])
                    table.cellArray[1].paragraphArray.append(Support.host(HwpSynthetic.placed(
                        HwpSynthetic.table(
                            cellWidth: 5000, rowHeights: [2000],
                            cellParagraphs: [[[
                                try Support.noted("안", note: [HwpSynthetic.textParagraph("각주")]),
                            ]]]
                        ), treatAsChar: false
                    ), suffix: ""))
                    table.caption = Support.caption(direction)
                    let pages = try await Support.pages([Support.host(table)])
                    let name = "\(direction) \(slack)"
                    expect(pages.flatMap(\.blocks).contains { $0.kind == .footnote })
                        .to(beTrue(), description: name)
                    expectSound(pages, cells: ["왼0", "오0", "왼1", "오1"], name: name)
                }
            }
        }

        /// 쪽마다 번호를 새로 매기면 다음 쪽의 각주 번호는 짧아진다. 표가 거기 통째로 들어가는지는 그 번호로 잰
        /// 높이로 정한다.
        func testFreshPageMeasuresNotesWithItsOwnNumbers() async throws {
            var sectionDef = Self.sectionDef(dividerMarginBottom: 500)
            sectionDef.footNoteShape.property = 2 << 10
            let short = try HwpSynthetic.textParagraph("앞")
            let noted = try (0 ..< 9).map { try Support.noted("본문 \($0)", note: [short]) }
            var wholeCount = 0
            for count in 0 ... 6 {
                let text = String(repeating: "각", count: 48) + String(repeating: ".", count: count)
                let note = Support.numbered(text, kind: 1)
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [2000, UInt32((content.height - 38) * 100)],
                    cellParagraphs: [
                        [[try HwpSynthetic.textParagraph("위")]], [[try Support.noted("칸", note: [note])]],
                    ]
                ), treatAsChar: false)
                table.caption = Support.caption(.left)
                // 앞 각주가 없으면 번호는 처음부터 1이다.
                func pieces(_ before: [CoreHwp.HwpParagraph]) async throws -> [Int?] {
                    try await Support.pages(before + [Support.host(table)], sectionDef: sectionDef)
                        .flatMap(Support.placed).filter { $0.kind == .table }.map(\.rowCount)
                }
                let expected = try await pieces((0 ..< 9).map { _ in short })
                wholeCount += expected == [2] ? 1 : 0
                let actual = try await pieces(noted)
                expect(actual == expected).to(beTrue(), description: "\(count) \(actual) \(expected)")
            }
            expect(wholeCount) > 0
        }

        /// 각주 구분선의 아래 여백과 각주 사이 간격(HWPUNIT)을 정한 구역. 조판은 필드가 아니라 원본
        /// 바이트를 읽는다.
        private static func sectionDef(
            dividerMarginBottom: Int16, noteSpacing: Int16 = 283
        ) -> CoreHwp.HwpSectionDef {
            var payload = Data(count: 16)
            for value in [0, dividerMarginBottom, noteSpacing, 0, 0, 0] {
                withUnsafeBytes(of: value.littleEndian) { payload.append(contentsOf: $0) }
            }
            var sectionDef = HwpSynthetic.sectionDef()
            sectionDef.footNoteShape.rawPayload = payload
            return sectionDef
        }
    }
#endif
