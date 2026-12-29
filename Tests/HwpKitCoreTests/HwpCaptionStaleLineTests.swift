import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 저장된 줄이 지금의 조판과 다른 문단에서, 캡션이 있는 표와 캡션의 글이 뒤의 글을 덮지 않는다.
    final class HwpCaptionStaleLineTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private typealias Segment = HwpSynthetic.ColumnCacheSegment

        /// 글 `lead`자 뒤에 200pt 폭 표를 놓고 한 줄로 저장한 문단. 22자(190pt) 뒤의 표에 옆 캡션(58pt)까지는 한 줄에
        /// 못 들어간다. `savedLines`가 2면 표 뒤의 글 `tail`자를 둘째 줄로 저장했다. `last`는 글 뒤에 붙인 표다.
        private func host(
            _ table: CoreHwp.HwpTable, lead: Int = 22, tail: Int = 0, last: CoreHwp.HwpCtrlId? = nil,
            savedLines: Int = 1, spacing: Int32 = 600, at location: Int32 = 0
        ) throws -> CoreHwp.HwpParagraph {
            func text(_ count: Int) -> [CoreHwp.HwpChar] {
                Array(repeating: .init(type: .char, value: 0xAC00), count: count)
            }
            var host = try HwpSynthetic.columnCacheParagraph("", segments: [
                Segment(textIndex: 0, location: location, height: 2000, width: 42520, spacing: spacing),
                Segment(textIndex: UInt32(lead + 8), location: location + 2600, height: 1000, width: 42520),
            ].prefix(savedLines).map { $0 })
            let marker = CoreHwp.HwpChar(type: .extended, value: 11)
            host.paraText = CoreHwp.HwpParaText()
            host.paraText?.charArray = text(lead) + [marker] + text(tail) + (last == nil ? [] : [marker])
            host.ctrlHeaderArray = [.table(table)] + [last].compactMap { $0 }
            return host
        }

        private func table(_ caption: CoreHwp.HwpCaption?) throws -> CoreHwp.HwpTable {
            HwpSynthetic.placed(try Support.table(caption: caption))
        }

        /// 문단의 위 끝, 캡션까지 담은 표의 아래 끝, 뒤 문단의 위 끝.
        private struct Ends {
            var top: CGFloat
            var table: CGFloat
            var next: CGFloat
        }

        private func ends(in paragraphs: [CoreHwp.HwpParagraph]) async throws -> Ends {
            let blocks = try await Support.pages(paragraphs).flatMap(\.blocks)
            return try Ends(
                top: XCTUnwrap(blocks.first { $0.attributedString?.string.contains("가") == true }).frame.minY,
                table: XCTUnwrap(blocks.first { $0.kind == .table }).frame.maxY,
                next: XCTUnwrap(blocks.first { $0.attributedString?.string == "뒤" }).frame.minY
            )
        }

        /// 첫 단과 둘째 단에 한 줄씩 저장된 문단과 그 뒤의 문단. 단의 폭은 `widths`(pt)다. 첫 단에 글 10자, 둘째
        /// 단에 글 10자와 표가 있고, `tail`이 있으면 첫 단에 표와 글 16자, 둘째 단에 글 `tail`자가 있다.
        private func endsInColumns(
            _ caption: CoreHwp.HwpCaption?, widths: [Int], tail: Int? = nil
        ) async throws -> Ends {
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 8000, rowHeights: [2000], cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
            ))
            table.caption = caption
            // 글 86pt와 표 80pt 뒤에 옆 캡션 58pt까지 224pt다.
            func text(_ count: Int) -> [CoreHwp.HwpChar] {
                Array(repeating: .init(type: .char, value: 0xAC00), count: count)
            }
            let marker = CoreHwp.HwpChar(type: .extended, value: 11)
            let lines = tail.map { [[marker] + text(16), text($0)] }
                ?? [text(10) + [.init(type: .char, value: 10)], text(10) + [marker]]
            let start = UInt32(tail == nil ? 19 : 32)
            var paragraph = try HwpSynthetic.columnCacheParagraph("", segments: [
                Segment(textIndex: 0, location: 0, height: tail == nil ? 1000 : 2000, width: Int32(widths[0] * 100)),
                Segment(
                    textIndex: start, location: 0, height: tail == nil ? 2000 : 1000, width: Int32(widths[1] * 100)
                ),
            ], charCount: start + UInt32(tail ?? 18))
            paragraph.paraText = CoreHwp.HwpParaText()
            paragraph.paraText?.charArray = [.init(type: .extended, value: 2)] + lines.joined()
            // 폭은 32768에 대한 비율이다.
            let shares = (widths + [10]).map { UInt16($0 * 32768 / (widths[0] + widths[1] + 10)) }
            paragraph.ctrlHeaderArray = [
                .column(HwpSynthetic.column(count: 2, widths: [shares[0], shares[1]], gaps: [shares[2], 0])),
                .table(table),
            ]
            return try await ends(in: [paragraph, HwpSynthetic.textParagraph("뒤")])
        }

        private func endsInCell(_ paragraphs: [CoreHwp.HwpParagraph]) async throws -> Ends {
            let table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 42500, rowHeights: [2000], cellParagraphs: [[paragraphs]]
            ), treatAsChar: false)
            let blocks = try await Support.pages([Support.host(table)]).flatMap(\.blocks)
            let cell = try XCTUnwrap(blocks.lazy.compactMap { block -> HwpTableCellFrame? in
                guard case let .table(frame) = block.payload else { return nil }
                return frame.rows.first?.cells.first
            }.first)
            return try Ends(
                top: cell.paragraphs[0].rect.minY, table: XCTUnwrap(cell.nestedTables.first).boxRect.maxY,
                next: XCTUnwrap(cell.paragraphs.last).rect.minY
            )
        }

        private func endsInNote(_ paragraphs: [CoreHwp.HwpParagraph]) async throws -> Ends {
            let blocks = try await Support.pages([Support.noted("본문", note: paragraphs)])
                .flatMap(\.blocks).filter { $0.kind == .footnote }
            guard blocks.count == 2, case let .footnote(note) = blocks[0].payload else {
                throw XCTSkip("no note")
            }
            let top = blocks[0].frame.minY
            return try Ends(
                top: top, table: top + XCTUnwrap(note.nestedTables.first).boxRect.maxY,
                next: blocks[1].frame.minY
            )
        }

        /// 문단 `host`를 놓을 수 있는 자리마다. `advance`는 저장된 높이다.
        private func placed(
            advance: Int32, host: (_ location: Int32) throws -> CoreHwp.HwpParagraph
        ) async throws -> [(name: String, ends: Ends)] {
            let paragraphs = [try host(0), try HwpSynthetic.textParagraph("뒤")]
            // 한글이 적어 둔 자리에 놓는 문서.
            let saved = [try host(1600)] + (try [0, 1600].map {
                try HwpSynthetic.lineSegParagraph("뒤", segments: [(location: 1600 + advance + $0, height: 1000)])
            })
            return await [
                ("flow", try ends(in: paragraphs)), ("saved", try ends(in: saved)),
                ("cell", try endsInCell(paragraphs)), ("note", try endsInNote(paragraphs)),
            ]
        }

        /// 옆 캡션 때문에 표가 다음 줄로 넘어가면 저장된 한 줄의 높이를 쓰지 않는다.
        func testParagraphAfterATablePushedToTheNextLineIsNotCovered() async throws {
            for direction in [Support.Direction.left, .right] {
                let caption = Support.caption(direction)
                for (name, ends) in try await placed(advance: 2600, host: { try host(table(caption), at: $0) })
                    + [
                        ("columns", try endsInColumns(caption, widths: [207, 208])),
                        ("narrower", try endsInColumns(caption, widths: [235, 180])),
                    ]
                {
                    expect(ends.table).to(
                        beLessThanOrEqualTo(ends.next + 0.01), description: "\(name) \(direction) \(ends)"
                    )
                }
                for (name, ends) in try await placed(
                    advance: 4200, host: { try host(table(caption), tail: 30, savedLines: 2, at: $0) }
                ) {
                    // 글 16pt, 표 26pt, 글 10pt가 뒤 문단 위에 놓인다.
                    expect(ends.next - ends.top).to(
                        beGreaterThanOrEqualTo(51.99), description: "\(name) \(direction) \(ends)"
                    )
                }
            }
        }

        /// 표는 제 줄에 있어도 옆 캡션이 줄을 넓혀 뒤의 표나 그림이나 글이 다음 줄로 넘어가면 저장된 높이를 쓰지 않는다.
        func testParagraphAfterWhatACaptionPushedToTheNextLineIsNotCovered() async throws {
            let picture = CoreHwp.HwpCtrlId.genShapeObject(HwpSynthetic.inlineShapeObject(width: 20000, height: 2000))
            for (name, last, tail) in [
                ("table", CoreHwp.HwpCtrlId.table(try table(nil)), 0), ("picture", picture, 0), ("text", nil, 22),
            ] {
                for caption in [Support.caption(.right), nil] {
                    let advances = try await placed(advance: 2600) {
                        try host(table(caption), lead: 1, tail: tail, last: last, at: $0)
                    }.map { ($0.name, $0.ends.next - $0.ends.top) }
                    // 캡션이 없는 칸은 표를 문단 아래에 쌓는다.
                    for (place, advance) in advances where caption != nil || place != "cell" {
                        // 캡션이 없으면 한 줄에 다 들어간다.
                        expect(advance).to(
                            caption == nil ? beCloseTo(26, within: 0.01) : beGreaterThanOrEqualTo(41.99),
                            description: "\(name) \(place) \(caption == nil)"
                        )
                    }
                }
            }
        }

        /// 옆 캡션이 앞 단의 글을 뒤 단으로 밀어내면, 표가 없는 뒤 단도 저장된 줄을 넘치는지 본다.
        func testParagraphAfterTextPushedToTheNextColumnIsNotCovered() async throws {
            for caption in [Support.caption(.right), nil] {
                let ends = try await endsInColumns(caption, widths: [265, 150], tail: 17)
                expect(ends.next - ends.top).to(
                    beCloseTo(caption == nil ? 16 : 42, within: 0.01), description: "\(caption == nil)"
                )
            }
        }

        /// 각주의 끝 문단은 마지막 줄의 줄 간격을 빼고 쌓는다. 저장된 줄 간격이 넓어 저장된 높이가 더 크더라도, 줄이
        /// 늘어 글이 그 줄 간격으로 내려왔으면 저장된 높이를 쓰지 않는다.
        func testTextPushedIntoTheLastLineSpacingOfANoteIsNotCovered() async throws {
            for (caption, height) in [(Support.caption(.right), CGFloat(36)), (nil, 20)] {
                let paragraph = try host(table(caption), lead: 1, tail: 22, spacing: 4000)
                let blocks = try await Support.pages([Support.noted("본문", note: [paragraph])])
                    .flatMap(\.blocks).filter { $0.kind == .footnote }
                // 표가 든 줄 26pt와 글 10pt다. 캡션이 없으면 한 줄이다.
                let note = try XCTUnwrap(blocks.first)
                expect(note.frame.height).to(beCloseTo(height, within: 0.01), description: "\(caption == nil)")
            }
        }

        /// 칸의 끝 문단도 마지막 줄의 줄 간격을 빼고 쌓는다. 줄이 늘어 글이 그 줄 간격으로 내려왔으면 칸이 그 글까지 담는다.
        func testTextPushedIntoTheLastLineSpacingOfACellStaysInTheCell() async throws {
            for (caption, height) in [(Support.caption(.right), CGFloat(36)), (nil, 20)] {
                let paragraph = try host(table(caption), lead: 1, tail: 22, spacing: 4000)
                let table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 42500, rowHeights: [2000, 1000],
                    cellParagraphs: [[[paragraph]], [[try HwpSynthetic.textParagraph("뒤")]]]
                ), treatAsChar: false)
                let rows = try await Support.pages([Support.host(table)]).flatMap(\.blocks)
                    .compactMap { block -> [HwpTableRowFrame]? in
                        guard case let .table(frame) = block.payload else { return nil }
                        return frame.rows
                    }
                // 표가 든 줄 26pt와 글 10pt다. 캡션이 없으면 한 줄이다.
                expect(rows.first?.first?.rowFrame.height).to(
                    beCloseTo(height, within: 0.01), description: "\(caption == nil)"
                )
            }
        }

        /// 둘째 줄에 저장된 표 둘 가운데 앞의 것이 글이 있는 첫 줄로 올라오면, 줄의 수가 그대로여도 저장된 높이를 쓰지
        /// 않는다.
        func testParagraphAfterATableMovedToTheLineBeforeIsNotCovered() async throws {
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 15000, rowHeights: [4000], cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
            ))
            table.caption = Support.caption(.right)
            for lead in [10, 22] {
                let places = try await placed(advance: 6200) { location in
                    var host = try HwpSynthetic.columnCacheParagraph("", segments: [
                        Segment(textIndex: 0, location: location, height: 1000, width: 42520),
                        Segment(textIndex: UInt32(lead), location: location + 1600, height: 4000, width: 42520),
                    ])
                    let marker = CoreHwp.HwpChar(type: .extended, value: 11)
                    host.paraText = CoreHwp.HwpParaText()
                    host.paraText?.charArray = Array(repeating: .init(type: .char, value: 0xAC00), count: lead)
                        + [marker, marker]
                    host.ctrlHeaderArray = [.table(table), .table(table)]
                    return host
                }
                for (name, ends) in places {
                    // 글 86pt 옆에는 표 하나(208pt)가 들어가 두 줄이 다 46pt가 된다. 190pt 옆에도 그렇다.
                    expect(ends.next - ends.top).to(
                        beCloseTo(92, within: 0.01), description: "\(name) \(lead) \(ends)"
                    )
                }
            }
        }

        /// 줄에 자리가 없는 떠 있는 표나 문단이 없는 캡션 때문에 저장된 높이를 버리지 않는다.
        func testSavedHeightStaysWhenNoCaptionWidensTheLine() async throws {
            func advances(
                _ host: (_ location: Int32) throws -> CoreHwp.HwpParagraph
            ) async throws -> [String] {
                // 칸은 캡션이 있는 떠 있는 표를 다르게 쌓는다.
                try await placed(advance: 2600, host: host).filter { $0.name != "cell" }
                    .map { "\($0) \($1.next - $1.top)" }
            }
            func floating(_ caption: CoreHwp.HwpCaption?) throws -> CoreHwp.HwpTable {
                HwpSynthetic.placed(try table(caption), treatAsChar: false, textWrap: .inFrontOfText)
            }
            // 떠 있는 표의 자리는 다음 줄로 넘어가지만 캡션이 줄을 넓히지는 않는다.
            let captioned = try await advances {
                try host(table(nil), tail: 30, last: .table(floating(Support.caption(.right))), at: $0)
            }
            let plain = try await advances { try host(table(nil), tail: 30, last: .table(floating(nil)), at: $0) }
            expect(captioned) == plain
            // 문단을 잰 첫 단에서는 표가 글 옆에 못 들어가도 놓일 단에서는 들어간다.
            let wide = try await endsInColumns(Support.caption(.right), widths: [150, 265])
            expect(wide.next - wide.top).to(beCloseTo(26, within: 0.01))
            // 표가 글 때문에 다음 줄로 넘어간다.
            let empty = try await advances {
                try host(table(Support.caption(.right, paragraphs: [])), lead: 30, at: $0)
            }
            let bare = try await advances { try host(table(nil), lead: 30, at: $0) }
            expect(empty) == bare
        }

        /// 저장할 때와 번호가 달라져 줄이 늘어난 캡션은 저장된 높이를 쓰지 않는다.
        func testCaptionGrowsWhenItsNumberWrapsToAnotherLine() async throws {
            for direction in [Support.Direction.top, .bottom, .left] {
                var caption = Support.numbered("표 ")
                caption.paraLineSeg = try HwpSynthetic.lineSegParagraph(
                    "", segments: [(location: 0, height: 1000)]
                ).paraLineSeg
                caption.ctrlHeaderArray = [HwpSynthetic.autoNumberControl(kind: 4, number: 9)]
                let tables = try (0 ..< 10).map { _ in
                    var table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 2200, rowHeights: [4000],
                        cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
                    ), treatAsChar: false)
                    let category = CoreHwp.HwpCommonCtrlNumberingCategory.table
                    table.commonCtrlProperty.propertyInfo.numberingCategoryRawValue = category.rawValue
                    table.commonCtrlProperty.propertyInfo.numberingCategory = category
                    table.caption = Support.caption(direction, paragraphs: [caption], width: 2200, gap: 0)
                    return Support.host(table, suffix: "")
                }
                let captions = try await Support.pages(tables).flatMap(\.blocks).compactMap { block in
                    if case let .textbox(textbox) = block.payload { textbox } else { nil }
                }
                expect(captions.map { $0.paragraphs[0].frame.lines.count })
                    .to(equal(Array(repeating: 1, count: 9) + [2]), description: "\(direction)")
                expect(captions.last?.outerFrame.height) == 26
            }
        }

        /// 문단 번호가 붙은 캡션은 번호가 저장할 때와 같은지 알 수 없으므로 저장된 높이를 쓰지 않는다.
        func testCaptionGrowsWhenItsListNumberWrapsToAnotherLine() async throws {
            for direction in [Support.Direction.top, .bottom, .left] {
                var caption = try HwpSynthetic.styledParagraph("가", paraShapeId: 11)
                caption.paraLineSeg = try HwpSynthetic.lineSegParagraph(
                    "", segments: [(location: 0, height: 1000)]
                ).paraLineSeg
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 2800, rowHeights: [4000], cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
                ), treatAsChar: false)
                table.caption = Support.caption(direction, paragraphs: [caption], width: 2800, gap: 0)
                let host = Support.host(table, suffix: "")
                let captions = try await Support.pages(
                    in: [Support.section(Array(repeating: host, count: 10))],
                    index: HwpSynthetic.numberingIndex(numberings: [0: HwpSynthetic.numberingDefinition()])
                ).flatMap(\.blocks).compactMap { block in
                    if case let .textbox(textbox) = block.payload { textbox } else { nil }
                }
                expect(captions.map { $0.paragraphs[0].frame.lines.count })
                    .to(equal(Array(repeating: 1, count: 9) + [2]), description: "\(direction)")
                expect(captions.map(\.outerFrame.height))
                    .to(equal(Array(repeating: 10, count: 9) + [26]), description: "\(direction)")
            }
        }

        /// 저장할 때와 번호가 달라져 줄이 줄어든 캡션은 저장된 줄에서 자르지 않는다.
        func testCaptionShrinksWhenItsNumberFitsOnTheLineAgain() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                var caption = Support.numbered("표 ")
                caption.paraLineSeg = try HwpSynthetic.columnCacheParagraph("", segments: [
                    .init(textIndex: 0, location: 0, height: 1000, width: 2800),
                    .init(textIndex: 2, location: 1600, height: 1000, width: 2800),
                ]).paraLineSeg
                caption.ctrlHeaderArray = [HwpSynthetic.autoNumberControl(kind: 4, number: 10)]
                var table = HwpSynthetic.placed(try Support.table(caption: nil), treatAsChar: false)
                table.caption = Support.caption(direction, paragraphs: [caption], width: 2800, gap: 0)
                let captions = try await Support.pages([Support.host(table, suffix: "")]).flatMap(\.blocks)
                    .compactMap { if case let .textbox(textbox) = $0.payload { textbox } else { nil } }
                expect(captions.map { $0.paragraphs.map(\.attributedString.string) })
                    .to(equal([["표 1"]]), description: "\(direction)")
                expect(captions.first?.outerFrame.height).to(equal(10), description: "\(direction)")
            }
        }

        /// 표가 제 줄에 남고 줄의 수가 그대로여도, 큰 글자가 다음 줄로 넘어가 그 줄이 높아지면 뒤 문단이 내려간다.
        func testLargeTextMovedToTheNextLinePushesTheNextParagraph() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            // 행 병합으로만 덮인 행이 있는 표는 우리 높이가 한글보다 크다. 그 몫만 빼고 견준다.
            for (spacing, isMerged) in [(Int32(0), false), (600, false), (0, true), (600, true)] {
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 25000, rowHeights: isMerged ? [2000, 2000] : [4000],
                    cellParagraphs: Array(
                        repeating: [[try HwpSynthetic.textParagraph("칸")]], count: isMerged ? 2 : 1
                    )
                ))
                if isMerged {
                    table.cellArray.removeLast()
                    table.cellArray[0].header.cellProperty?.rowSpan = 2
                    table.cellArray[0].header.cellProperty?.height = 4000
                }
                table.caption = Support.caption(.right, paragraphs: [try HwpSynthetic.textParagraph("옆")])
                // 저장된 첫 줄은 표와 작은 글 열여섯 자와 큰 글 석 자까지다. 우리는 큰 글부터 둘째 줄이다.
                var paragraph = try HwpSynthetic.columnCacheParagraph("", segments: [
                    .init(textIndex: 0, location: 0, height: 4000, width: 42520, spacing: spacing),
                    .init(textIndex: 27, location: 4000 + spacing, height: 1000, width: 42520, spacing: spacing),
                ], charCount: 37)
                paragraph.paraText = CoreHwp.HwpParaText()
                paragraph.paraText?.charArray = [.init(type: .extended, value: 11)]
                    + (0 ..< 28).map { _ in .init(type: .char, value: 0xAC00) }
                paragraph.ctrlHeaderArray = [.table(table)]
                var shapes = CoreHwp.HwpParaCharShape()
                (shapes.startingIndex, shapes.shapeId) = ([0, 24, 27], [0, 1, 0])
                paragraph.paraCharShape = shapes
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([paragraph, HwpSynthetic.textParagraph("뒤")])],
                    index: Shapes.index(shapes: [Shapes.shape(), Shapes.shape(size: 3000)])
                )
                let blocks = try XCTUnwrap(laid.document.pages.first).blocks.filter { $0.kind == .text }
                let host = try XCTUnwrap(blocks.first { $0.attributedString?.string.contains("가") == true })
                let next = try XCTUnwrap(blocks.first { $0.attributedString?.string == "뒤" })
                let lines = HwpDrawnTextLayout.lines(
                    attributedString: try XCTUnwrap(host.attributedString), origin: host.frame.origin,
                    lineWidth: host.frame.width
                )
                expect(lines.count) == 2
                // 표 줄 40pt와 그 줄 간격, 큰 글 줄 30pt.
                expect(next.frame.minY - host.frame.minY)
                    .to(beGreaterThan(70), description: "\(spacing) \(isMerged)")
            }
        }
    }

    extension HwpCaptionStaleLineTests {
        /// 캡션이 칸에 든 표의 것뿐이어도, 폭을 적지 않은 표가 줄에 자리를 비워 뒤 글이 저장된 줄보다 여러 줄이 되면 저장된
        /// 높이를 버린다. 캡션이 없는 표는 종전대로 저장된 높이를 쓴다.
        func testLinesBesideATableAroundACaptionedTableOutgrowTheSavedLine() async throws {
            for (isCaptioned, isNote) in [(true, false), (true, true), (false, false)] {
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 8000, rowHeights: [2000], cellParagraphs: [[[
                        Support.host(try table(isCaptioned ? Support.caption(.bottom) : nil), suffix: ""),
                    ]]]
                ))
                table.commonCtrlProperty.width = 0
                table.cellArray[0].header.cellProperty?.width = 0
                var paragraph = try host(table, lead: 5, tail: 20)
                paragraph.paraLineSeg = try HwpSynthetic.columnCacheParagraph("", segments: [
                    Segment(textIndex: 0, location: 0, height: 5000, width: 42520, spacing: 600),
                ]).paraLineSeg
                let body = try [paragraph, HwpSynthetic.textParagraph("뒤")]
                let page = try await firstPage(isNote ? [Support.noted("본문", note: body)] : body)
                let name = "\(isCaptioned) \(isNote)"
                let texts: [(text: NSAttributedString, rect: CGRect)] = page.blocks.flatMap { block in
                    if case let .footnote(note) = block.payload {
                        return note.paragraphs.map { paragraph in
                            let rect = paragraph.rect.offsetBy(dx: block.frame.minX, dy: block.frame.minY)
                            return (paragraph.attributedString, rect)
                        }
                    }
                    return HwpBlockContentWalker.plainText(of: block).map { [($0, block.frame)] } ?? []
                }
                let own = try XCTUnwrap(texts.first { $0.text.string.contains("가") }, name)
                let next = try XCTUnwrap(texts.first { $0.text.string.hasSuffix("뒤") }, name)
                let lines = HwpDrawnTextLayout.lines(
                    attributedString: own.text, origin: own.rect.origin, lineWidth: own.rect.width
                )
                let bottom = try XCTUnwrap(lines.last).selectionRect.maxY
                expect(lines.count > 1).to(equal(isCaptioned), description: name)
                expect(next.rect.minY).to(beGreaterThanOrEqualTo(bottom - 1), description: name)
            }
        }

        private func firstPage(_ paragraphs: [CoreHwp.HwpParagraph]) async throws -> HwpPage {
            let pages = try await Support.pages(paragraphs)
            return try XCTUnwrap(pages.first)
        }
    }
#endif
