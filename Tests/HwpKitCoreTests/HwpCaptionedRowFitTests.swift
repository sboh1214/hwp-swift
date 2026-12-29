import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 있는 표의 조각에 행을 얼마나 싣는지.
    final class HwpCaptionedRowFitTests: XCTestCase {
        /// 단을 넘긴 표가 끝낸 앞 단의 아래에는 칸 간격이 남지 않는다. 단 구분선과 다음 단 띠는 그려진 표의 아래 끝부터다.
        func testRowSpacingIsDroppedWithTheColumn() async throws {
            var checksBand = false
            for pageHeight in stride(from: UInt32(80188), through: 84188, by: 1000) {
                for direction in [nil, Support.Direction.top, .bottom, .right] {
                    var columns = HwpSynthetic.column(count: 2, spacing: 1000)
                    (columns.dividerType, columns.dividerThickness) = (1, 1)
                    var table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 10000, rowHeights: Array(repeating: 2000, count: 25), cellSpacing: 2000,
                        cellParagraphs: try (0 ..< 25).map { [[try HwpSynthetic.textParagraph("\($0)")]] }
                    ), treatAsChar: false)
                    table.caption = direction.map { Support.caption($0) }
                    var next = try HwpSynthetic.textParagraph("새 띠")
                    next.ctrlHeaderArray = [.column(HwpSynthetic.column(count: 1))]
                    let sectionDef = HwpSynthetic.sectionDef(pageHeight: pageHeight)
                    let pages = try await Support.pages(in: [HwpSynthetic.section(
                        firstParagraphControls: [.section(sectionDef), .column(columns)],
                        bodyParagraphs: [Support.host(table, suffix: ""), next]
                    )])
                    let page = try XCTUnwrap(pages.first)
                    let tables = Support.placed(on: page).filter { $0.kind == .table }.map(\.frame)
                    expect(Set(tables.map(\.minX)).count) == 2
                    let drawn = try XCTUnwrap(tables.map(\.maxY).max())
                    let name = "\(direction.map { "\($0)" } ?? "none") \(pageHeight)"
                    let divider = try XCTUnwrap(page.blocks.first { $0.kind == .shape && $0.role == .pageChrome })
                    expect(divider.frame.maxY).to(beCloseTo(drawn, within: 0.1), description: name)
                    let content = HwpPageGeometry.compute(
                        pageDef: sectionDef.pageDef, sectionDef: sectionDef
                    ).contentFrame
                    guard drawn < content.maxY - 12 else { continue }
                    checksBand = true
                    let text = page.blocks.first { $0.attributedString?.string.contains("새 띠") == true }
                    expect(text?.frame.minY ?? 0).to(beCloseTo(drawn, within: 0.1), description: name)
                }
            }
            expect(checksBand) == true
        }

        private typealias Support = TableCaptionSupport

        private let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame

        /// 앞 행 뒤에 오는 묶음도 꼭 맞으면 소수점 오차가 있어도 앞 행과 함께 놓는다.
        func testRoundingKeepsMergedCellsWithThePrecedingRow() async throws {
            for step in 0 ..< 140 {
                let (first, second) = (4005 + UInt32(step) * 7, 6020 + UInt32(step) * 11)
                let gap = 1000 + CoreHwp.HWPUNIT16(step)
                // 앞 글줄은 16pt, 캡션은 10pt, 위·아래 여백은 3.33pt다.
                let total = UInt32((content.height * 100).rounded()) - 3266 - UInt32(gap)
                let heights = [first, second, total - first - second]
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: heights,
                    cellParagraphs: try (0 ..< 3).map { row in
                        try ["왼", "오"].map { [try HwpSynthetic.textParagraph("\($0)\(row)")] }
                    }
                ), treatAsChar: false, margins: [0, 0, 333, 333])
                table.cellArray[2].header.cellProperty?.rowSpan = 2
                table.cellArray[2].header.cellProperty?.height = heights[1] + heights[2]
                table.cellArray.remove(at: 4)
                table.caption = Support.caption(.top, gap: gap)
                let tables = try await Support.pages([Support.host(table)])
                    .flatMap(Support.placed).filter { $0.kind == .table }
                expect(tables.map(\.rowCount)).to(equal([3]), description: "\(step)")
            }
        }

        /// 합친 칸이 없는 행도 남은 자리에 꼭 맞으면 소수점 오차가 있어도 다음 쪽으로 넘기지 않는다.
        func testRoundingKeepsAnOrdinaryRowInTheRemainingRoom() async throws {
            for step in 0 ..< 140 {
                let gap = 1000 + CoreHwp.HWPUNIT16(step) * 7
                // 쪽의 본문은 316pt, 앞 글줄은 16pt, 캡션은 10pt, 위·아래 여백은 3.33pt다.
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [31600 - 3266 - UInt32(gap)],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
                ), treatAsChar: false, margins: [0, 0, 333, 333])
                table.caption = Support.caption(.top, gap: gap)
                let pages = try await Support.pages(
                    [Support.host(table)], sectionDef: HwpSynthetic.sectionDef(pageHeight: 41520)
                )
                let kinds = pages.first.map { Support.placed(on: $0).map(\.kind) }
                expect(kinds).to(equal([.textbox, .table]), description: "\(step)")
            }
        }

        /// 글자처럼 놓인 표는 캡션과 함께 한 쪽보다 길어도 한글처럼 캡션을 붙인 채 넘친다.
        func testTableInALineKeepsItsCaptionWhenBothAreTallerThanAPage() async throws {
            for direction in [Support.Direction.top, .bottom] {
                for height in [UInt32(90), 98] {
                    var table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 10000, rowHeights: [height * 50, height * 50],
                        cellParagraphs: try (0 ..< 2).map { [[try HwpSynthetic.textParagraph("행\($0)")]] }
                    ))
                    table.caption = Support.caption(direction)
                    // 한 단은 100pt이고, 캡션은 18pt를 쓴다.
                    let placed = try await Support.pages(
                        [Support.host(table)], sectionDef: HwpSynthetic.sectionDef(pageHeight: 19920)
                    ).map(Support.placed).filter { $0.contains { $0.kind == .table } }
                    let name = "\(direction) \(height)"
                    expect(placed.count).to(equal(1), description: name)
                    let blocks = placed.first ?? []
                    let box = blocks.reduce(CGRect.null) { $0.union($1.frame) }
                    expect(blocks.map(\.kind).filter { $0 == .table || $0 == .textbox }).to(
                        equal(direction == .top ? [.textbox, .table] : [.table, .textbox]), description: name
                    )
                    expect(box.height).to(beCloseTo(CGFloat(height) + 18, within: 1), description: name)
                }
            }
        }

        /// 캡션을 표에서 떼어야 하는 묶음은 앞 행과 한 조각에 놓는다 — 같은 단에서 갈라 제목을 두 번 그리지
        /// 않는다.
        func testMergedCellsThatDetachTheCaptionStayWithTheHeader() async throws {
            let lines = try (0 ..< 6).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            for margin in [CoreHwp.HWPUNIT16(0), 300] {
                for plainRows in [0, 2] {
                    let half = UInt32((content.height - 60 - CGFloat(plainRows) * 5) * 50)
                    let count = plainRows + 3
                    var table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 10000,
                        rowHeights: [1500] + Array(repeating: 500, count: plainRows) + [half, half],
                        property: 2 | 1 << 2, headerRowCount: 1,
                        cellParagraphs: try (0 ..< count).map { row in
                            try ["왼", "오"].map {
                                [try HwpSynthetic.textParagraph(row == 0 ? "\($0)제목" : "\($0)\(row)")]
                            }
                        }
                    ), treatAsChar: false, margins: [0, 0, margin, margin])
                    let merged = (count - 2) * 2
                    table.cellArray[merged].header.cellProperty?.rowSpan = 2
                    table.cellArray[merged].header.cellProperty?.height = half * 2
                    table.cellArray.remove(at: merged + 2)
                    table.caption = Support.caption(.bottom, paragraphs: lines)
                    let placed = try await Support.pages([Support.host(table)])
                        .map(Support.placed)
                    let name = "\(margin) \(plainRows)"
                    expect(placed.map { $0.map(\.kind) })
                        .to(equal([[.table], [.textbox]]), description: name)
                    expect(placed.first?.first?.rowCount).to(equal(count), description: name)
                }
            }
        }

        /// 캡션 자리를 거두고 조각을 다시 채워도, 다음 행이 들어갈 자리를 남기지 않는 높은 제목은 반복하지
        /// 않는다.
        func testRefilledFragmentDoesNotRepeatATallHeader() async throws {
            let lines = try (0 ..< 6).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
            // 제목과 마지막 행에는 캡션과 한 쪽에 못 들어가는 줄이 있어 캡션 자리를 거둔다.
            let cells = try ["제목", "일", "이", "높음"].enumerated().map { row, text in
                guard row == 0 || row == 3 else { return [try HwpSynthetic.textParagraph(text)] }
                var tall = HwpSynthetic.paragraphWithInlineControl(prefix: text, suffix: "")
                tall.ctrlHeaderArray = [.genShapeObject(HwpSynthetic.inlineShapeObject(
                    width: 800, height: UInt32((content.height - 60) * 100)
                ))]
                return [tall]
            }
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000,
                rowHeights: [
                    UInt32((content.height - 20) * 100), 25000, 25000,
                    UInt32((content.height - 50) * 100),
                ],
                property: 2 | 1 << 2, headerRowCount: 1, cellParagraphs: cells.map { [$0] }
            ), treatAsChar: false)
            table.caption = Support.caption(.bottom, paragraphs: lines)
            let tables = try await Support.pages([Support.host(table)]).map { page in
                Support.placed(on: page).filter { $0.kind == .table }.map(\.text)
            }.filter { !$0.isEmpty }
            expect(tables.count) == 3
            expect(tables.dropFirst().first) == ["일이"]
        }

        /// 캡션 자리를 비우느라 줄 높이가 다른 칸들을 줄에 맞춰 자를 수 없으면, 캡션을 떼고 행을 통째로 싣는다.
        func testRowWithUnevenLinesIsNotCutAcrossThem() async throws {
            // 한 단은 100pt, 캡션은 50pt다. 첫 칸의 줄은 16pt, 둘째 칸의 줄은 20pt씩 내려간다.
            let shape = CoreHwp.HwpParaShape(
                property1: 0, marginLeft: 0, lineSpacing: 200, tabDefId: 0, lineSpacing2: 200
            )
            let index = try HwpNumberingHeadingRenderTests.index(paraShape: shape)
            func lines(_ count: Int, paraShapeId: UInt16) throws -> CoreHwp.HwpParagraph {
                var paragraph = try HwpSynthetic.columnCacheParagraph(
                    "", segments: [], paraShapeId: paraShapeId
                )
                paragraph.paraText?.charArray = Array((0 ..< count).map { line in
                    "줄\(line)".utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
                }.joined(separator: [CoreHwp.HwpChar(type: .char, value: 10)]))
                return paragraph
            }
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000, rowHeights: [10000],
                cellParagraphs: [[[try lines(6, paraShapeId: 0)], [try lines(4, paraShapeId: 1)]]]
            ), treatAsChar: false)
            table.caption = Support.caption(.top, paragraphs: try (0 ..< 3).map {
                try HwpSynthetic.textParagraph("캡션 \($0)")
            })
            let pages = try await Support.pages(in: [Support.section(
                [Support.host(table)], sectionDef: HwpSynthetic.sectionDef(pageHeight: 19920)
            )], index: index)
            let frames = pages.flatMap(\.blocks).compactMap { block -> HwpTableFrame? in
                guard case let .table(frame) = block.payload else { return nil }
                return frame
            }
            let tops = frames.flatMap(\.rows).flatMap(\.cells).flatMap(\.paragraphs).map(\.rect.minY)
            expect(tops.min()).to(beGreaterThanOrEqualTo(-0.01))
            expect(frames.count) == 1
        }

        /// 줄 간격이 100%보다 좁으면 줄 상자가 문단보다 높다. 캡션이 남긴 자리에 줄 상자가 안 들어가면 캡션을
        /// 따로 놓는다.
        func testTightlySpacedLineDoesNotCrossThePageEnd() async throws {
            let shape = CoreHwp.HwpParaShape(
                property1: 0, marginLeft: 0, lineSpacing: 60, tabDefId: 0, lineSpacing2: 60
            )
            let index = try HwpNumberingHeadingRenderTests.index(paraShape: shape)
            // 한 단은 100pt, 캡션은 10pt다. 줄 상자는 10pt, 줄은 6pt씩 내려간다.
            for (room, isAttached) in [
                (CoreHwp.HWPUNIT16(800), false), (1000, true), (1400, true), (1800, true),
            ] {
                for direction in [Support.Direction.top, .bottom] {
                    for text in ["칸", "칸\n둘\n셋"] {
                        var paragraph = try HwpSynthetic.columnCacheParagraph(
                            "", segments: [], paraShapeId: 1
                        )
                        paragraph.paraText?.charArray = text.utf16.map {
                            CoreHwp.HwpChar(type: .char, value: $0)
                        }
                        var table = HwpSynthetic.placed(HwpSynthetic.table(
                            cellWidth: 10000, rowHeights: [9500], cellParagraphs: [[[paragraph]]]
                        ), treatAsChar: false)
                        table.caption = Support.caption(direction, gap: 9000 - room)
                        let pages = try await Support.pages(in: [Support.section(
                            [Support.host(table)], sectionDef: HwpSynthetic.sectionDef(pageHeight: 19920)
                        )], index: index)
                        let name = "\(room) \(direction) \(text.count)"
                        var texts = ""
                        for block in pages.flatMap(\.blocks) {
                            guard case let .table(drawn) = block.payload else { continue }
                            for paragraph in drawn.rows.flatMap(\.cells).flatMap(\.paragraphs) {
                                texts += Support.text(of: paragraph)
                                let line = try XCTUnwrap(paragraph.frame.lines.last)
                                let top = line.origin.y - (paragraph.frame.lines.first?.origin.y ?? 0)
                                expect(line.boxHeight).to(beCloseTo(10, within: 0.01))
                                expect(block.frame.minY + paragraph.rect.minY + top + line.boxHeight).to(
                                    beLessThanOrEqualTo(content.minY + 100.01), description: name
                                )
                            }
                        }
                        expect(texts.filter { !$0.isNewline })
                            .to(equal(text.filter { !$0.isNewline }), description: name)
                        let first = pages.map(Support.placed).first { !$0.isEmpty }
                        // 아래 캡션은 표의 마지막 조각에 붙는다.
                        expect(first.map { $0.count == 2 }).to(
                            equal(isAttached && direction == .top), description: name
                        )
                    }
                }
            }
        }

        /// 캡션과 한 단에 못 들어가는 제목도, 캡션 자리를 거둔 조각에서는 반복한다.
        func testHeaderRepeatsWhereTheCaptionRoomIsReleased() async throws {
            // 한 단은 100pt, 제목은 두 행 40pt, 아래 캡션은 65pt, 합친 칸 묶음은 50pt다.
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 10000, rowHeights: [2000, 2000] + Array(repeating: 2500, count: 6),
                property: 2 | 1 << 2, headerRowCount: 2,
                cellParagraphs: try (0 ..< 8).map { row in
                    try ["왼", "오"].map {
                        [try HwpSynthetic.textParagraph(row < 2 ? "\($0)제목\(row)" : "\($0)\(row)")]
                    }
                }
            ), treatAsChar: false)
            for row in [6, 4, 2] {
                table.cellArray[row * 2].header.cellProperty?.rowSpan = 2
                table.cellArray[row * 2].header.cellProperty?.height = 5000
                table.cellArray.remove(at: row * 2 + 2)
            }
            table.caption = Support.caption(.bottom, paragraphs: try (0 ..< 4).map {
                try HwpSynthetic.textParagraph("캡션 \($0)")
            }, gap: 700)
            let tables = try await Support.pages(
                [Support.host(table)], sectionDef: HwpSynthetic.sectionDef(pageHeight: 19920)
            ).map { page in Support.placed(on: page).filter { $0.kind == .table }.map(\.text) }
                .filter { !$0.isEmpty }
            let header = "왼제목0오제목0왼제목1오제목1"
            // 캡션 자리를 비운 첫 조각에는 제목 한 행만 들어간다. 나머지 제목을 마저 실은 뒤부터 반복한다.
            expect(tables) == [
                ["왼제목0오제목0"], ["왼제목1오제목1왼2오2오3"],
                ["\(header)왼4오4오5"], ["\(header)왼6오6오7"],
            ]
        }

        /// 한 단에 이어 놓은 조각 사이에도 칸 간격이 있다. 간격까지 들어가지 않는 행은 다음 단에 놓는다.
        func testRowSpacingIsKeptBetweenFragmentsInAColumn() async throws {
            for (direction, spacing) in [
                (Support.Direction.bottom, CGFloat(5)), (.bottom, 20), (.top, 5), (.top, 20), (.right, 20),
            ] {
                for columns in [1, 2] {
                    for (heights, noted) in [([40, 40, 40], []), ([20, 45, 70, 15, 30], []), ([20, 45, 30], [2])] {
                        for pageHeight in stride(from: UInt32(17000), to: 27000, by: 500) {
                            var table = HwpSynthetic.placed(HwpSynthetic.table(
                                cellWidth: 10000, rowHeights: heights.map { UInt32($0) * 100 },
                                cellSpacing: CoreHwp.HWPUNIT16(spacing * 100),
                                cellParagraphs: try heights.indices.map { row in
                                    [[try noted.contains(row) ? Support.noted(
                                        "\(row)", note: [HwpSynthetic.textParagraph("각주")]
                                    ) : HwpSynthetic.textParagraph("\(row)")]]
                                }
                            ), treatAsChar: false)
                            table.caption = Support.caption(direction)
                            let pages = try await Support.pages(in: [HwpSynthetic.section(
                                firstParagraphControls: [
                                    .section(HwpSynthetic.sectionDef(pageHeight: pageHeight)),
                                    .column(HwpSynthetic.column(count: columns, spacing: 1000)),
                                ],
                                bodyParagraphs: [Support.host(table, suffix: "")]
                            )])
                            for page in pages {
                                let tables = Support.placed(on: page).filter { $0.kind == .table }
                                for (upper, lower) in zip(tables, tables.dropFirst())
                                    where upper.frame.minX == lower.frame.minX
                                    && upper.text.last != lower.text.first
                                {
                                    expect(lower.frame.minY - upper.frame.maxY).to(
                                        beGreaterThanOrEqualTo(spacing - 0.01),
                                        description: "\(direction) \(spacing) \(columns) \(heights) \(pageHeight)"
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        /// 이어진 합친 칸들이 한 단보다 길어 첫 칸만 묶을 때, 묶음 밖으로 내려가는 칸이 시작하는 행의 각주는 그
        /// 묶음을 다음 쪽으로 넘기지 않는다.
        func testNoteOfTheRowLeavingTheMergedGroupDoesNotMoveIt() async throws {
            for noted in [false, true] {
                // 첫 열은 2~3행, 둘째 열은 3~4행을 합친다. 한 단에는 앞의 합친 칸까지 꼭 맞게 들어간다.
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [2000, 8000, 8000, 8000],
                    cellParagraphs: try (0 ..< 4).map { row in
                        try ["왼", "오"].map { side in
                            [try noted && row == 2 && side == "오" ? Support.noted(
                                "\(side)\(row)", note: [HwpSynthetic.textParagraph("각주")]
                            ) : HwpSynthetic.textParagraph("\(side)\(row)")]
                        }
                    }
                ), treatAsChar: false, margins: [0, 0, 1000, 1000])
                for (cell, merged) in [(5, 7), (2, 4)] {
                    table.cellArray[cell].header.cellProperty?.rowSpan = 2
                    table.cellArray[cell].header.cellProperty?.height = 16000
                    table.cellArray.remove(at: merged)
                }
                table.caption = Support.caption(.bottom, gap: 1000)
                let pages = try await Support.pages(
                    [Support.host(table, suffix: "")], sectionDef: HwpSynthetic.sectionDef(pageHeight: 33750)
                ).map { Support.placed(on: $0).filter { $0.kind == .table }.map(\.text) }
                expect(pages).to(equal([["왼0오0왼1오1"], ["오2왼3"]]), description: "\(noted)")
            }
        }
    }
#endif
