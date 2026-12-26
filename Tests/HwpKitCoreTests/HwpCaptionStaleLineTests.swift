import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 저장된 줄이 지금의 조판과 다른 문단에서, 캡션이 있는 표와 캡션의 글이 뒤의 글을 덮지 않는다.
    final class HwpCaptionStaleLineTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 글 190pt 뒤에 200pt 폭 표를 놓고 한 줄로 저장한 문단. 옆 캡션(58pt)까지는 한 줄에 못 들어간다.
        private func host(_ caption: CoreHwp.HwpCaption?, at location: Int32 = 0) throws -> CoreHwp.HwpParagraph {
            var host = Support.host(HwpSynthetic.placed(try Support.table(caption: caption)), suffix: "")
            host.paraText?.charArray.insert(
                contentsOf: Array(repeating: CoreHwp.HwpChar(type: .char, value: 0xAC00), count: 22), at: 0
            )
            host.paraLineSeg = try HwpSynthetic.lineSegParagraph(
                "", segments: [(location: location, height: 2000)]
            ).paraLineSeg
            return host
        }

        /// 캡션까지 담은 표의 아래 끝과 뒤 문단의 위 끝.
        private struct Ends {
            var table: CGFloat
            var next: CGFloat
        }

        private func ends(in paragraphs: [CoreHwp.HwpParagraph]) async throws -> Ends {
            let blocks = try await Support.pages(paragraphs).flatMap(\.blocks)
            return try Ends(
                table: XCTUnwrap(blocks.first { $0.kind == .table }).frame.maxY,
                next: XCTUnwrap(blocks.first { $0.attributedString?.string == "뒤" }).frame.minY
            )
        }

        /// 첫 단에 한 줄, 둘째 단에 글 뒤의 표 한 줄로 저장된 문단과 그 뒤의 문단.
        private func endsInColumns(_ caption: CoreHwp.HwpCaption?) async throws -> Ends {
            var table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 8000, rowHeights: [2000], cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
            ))
            table.caption = caption
            // 단은 207.6pt다. 글 86pt와 표 80pt 뒤에 옆 캡션 58pt는 못 들어간다.
            var paragraph = try HwpSynthetic.columnCacheParagraph("", segments: [
                .init(textIndex: 0, location: 0, height: 1000, width: 20760),
                .init(textIndex: 19, location: 0, height: 2000, width: 20760),
            ], charCount: 37)
            let text = Array(repeating: CoreHwp.HwpChar(type: .char, value: 0xAC00), count: 10)
            paragraph.paraText = CoreHwp.HwpParaText()
            paragraph.paraText?.charArray = [.init(type: .extended, value: 2)] + text
                + [.init(type: .char, value: 10)] + text + [.init(type: .extended, value: 11)]
            paragraph.ctrlHeaderArray = [
                .column(HwpSynthetic.column(count: 2, spacing: 1000)), .table(table),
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
                table: XCTUnwrap(cell.nestedTables.first).boxRect.maxY,
                next: XCTUnwrap(cell.paragraphs.last).rect.minY
            )
        }

        private func endsInNote(_ paragraphs: [CoreHwp.HwpParagraph]) async throws -> Ends {
            let blocks = try await Support.pages([Support.noted("본문", note: paragraphs)])
                .flatMap(\.blocks).filter { $0.kind == .footnote }
            guard blocks.count == 2, case let .footnote(note) = blocks[0].payload else {
                throw XCTSkip("no note")
            }
            return try Ends(
                table: blocks[0].frame.minY + XCTUnwrap(note.nestedTables.first).boxRect.maxY,
                next: blocks[1].frame.minY
            )
        }

        /// 옆 캡션 때문에 표가 다음 줄로 넘어가면 저장된 한 줄의 높이를 쓰지 않는다.
        func testParagraphAfterATablePushedToTheNextLineIsNotCovered() async throws {
            for direction in [Support.Direction.left, .right] {
                let next = try HwpSynthetic.textParagraph("뒤")
                let paragraphs = [try host(Support.caption(direction)), next]
                // 한글이 적어 둔 자리에 놓는 문서.
                let saved = [try host(Support.caption(direction), at: 1600)] + (try [4200, 5800].map {
                    try HwpSynthetic.lineSegParagraph("뒤", segments: [(location: $0, height: 1000)])
                })
                for (name, ends) in await [
                    ("flow", try ends(in: paragraphs)), ("saved", try ends(in: saved)),
                    ("cell", try endsInCell(paragraphs)), ("note", try endsInNote(paragraphs)),
                    ("columns", try endsInColumns(Support.caption(direction))),
                ] {
                    expect(ends.table).to(
                        beLessThanOrEqualTo(ends.next + 0.01), description: "\(name) \(direction) \(ends)"
                    )
                }
            }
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
    }
#endif
