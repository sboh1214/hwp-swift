import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// '나눔' 표가 쪽 끝에서 행을 자르는 규칙 (`HwpTableSplitter.fillToPageEnd`) — 한글 12.30
    /// 실측(2026-12-25)의 임계를 합성 표로 잠근다. 칸 여백은 0이고 글줄은 줄 상자 10pt + 간격
    /// 6pt다.
    final class HwpTablePageEndCutTests: XCTestCase {
        // MARK: 줄 단위로 자르기

        /// 줄이 위 조각에 들어가려면 줄 상자에 더해 1.41pt가 남아야 한다 — 첫 줄이 못 들어가면
        /// 자르지 않는다. 위 조각의 상자는 언제나 쪽 끝까지 찬다.
        func testRowIsCutWhereTheNextLineNoLongerFits() throws {
            let rows = try Self.rows(heights: [6000], lines: [[4]])
            expect(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 11.3)).to(beNil())
            for (remaining, expected) in [(11.5, 1), (27.3, 1), (27.5, 2), (43.5, 3)] {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                    rows: rows[...], remaining: CGFloat(remaining)
                ))
                expect(fill.consumed).to(equal(0), description: "\(remaining)")
                let top = try XCTUnwrap(fill.segment.first)
                let bottom = try XCTUnwrap(fill.replacement)
                expect(top.rowFrame.height).to(beCloseTo(CGFloat(remaining), within: 0.01))
                expect(top.cells[0].paragraphs.count).to(equal(expected))
                expect(bottom.cells[0].paragraphs.count).to(equal(4 - expected))
                // 아래 조각의 첫 줄은 조각 상단에서 다시 시작하고, 뒤 행들의 좌표는 그대로다.
                expect(bottom.cells[0].paragraphs[0].rect.minY)
                    .to(beCloseTo(bottom.rowFrame.minY, within: 0.01))
                expect(bottom.rowFrame.maxY).to(beCloseTo(rows[0].rowFrame.maxY, within: 0.01))
            }
        }

        /// 여러 줄 문단은 문단 안에서도 갈라진다 — 줄 수의 합이 보존된다.
        func testOneParagraphIsCutBetweenItsLines() throws {
            let text = String(repeating: "가", count: 60)
            let rows = try Self.rows(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [1000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph(text)]]]
            ))
            let lineCount = rows[0].cells[0].paragraphs[0].frame.lines.count
            expect(lineCount) > 2
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 28))
            let top = try XCTUnwrap(fill.segment.first?.cells.first?.paragraphs.first)
            let bottom = try XCTUnwrap(fill.replacement?.cells.first?.paragraphs.first)
            expect(top.frame.lines.count) == 2
            expect(bottom.frame.lines.count) == lineCount - 2
            expect(top.attributedString.string + bottom.attributedString.string) == text
        }

        /// 첫 줄에만 링크가 있는 문단을 가르면, 링크 없는 뒤 조각이 문단째 링크가 되지 않는다. 문단 전체가
        /// 링크인(스팬 없는) 문단은 두 조각 다 링크다.
        func testPlainContinuationOfALinkedParagraphIsNotALink() throws {
            let url = "https://example.com/first"
            let rows = try Self.rows(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [1000],
                cellParagraphs: [[[
                    try HwpSynthetic.textParagraph(String(repeating: "가", count: 60)),
                ]]]
            ))
            let cell = rows[0].cells[0]
            let plain = cell.paragraphs[0]
            for hasSpan in [true, false] {
                let text = NSMutableAttributedString(attributedString: plain.attributedString)
                if hasSpan {
                    text.addAttribute(
                        HwpAttributedStringKey.hyperlink, value: url,
                        range: NSRange(location: 0, length: 3)
                    )
                }
                let linked = HwpLaidOutParagraph(
                    attributedString: text, frame: plain.frame, rect: plain.rect,
                    paragraphId: plain.paragraphId, hyperlinkURL: url, heightIsMeasured: true
                )
                let row = HwpTableRowFrame(rowFrame: rows[0].rowFrame, cells: [HwpTableCellFrame(
                    cellFrame: cell.cellFrame, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                    paragraphs: [linked], borders: cell.borders, fillColor: nil
                )])
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: [row][...], remaining: 28)
                )
                let bottom = try XCTUnwrap(fill.replacement?.cells.first?.paragraphs.first)
                let regions = HwpDrawnTextLayout.hyperlinkRegions(
                    attributedString: bottom.attributedString, origin: .zero,
                    lineWidth: bottom.rect.width
                )
                expect(regions.isEmpty) == true
                expect(bottom.hyperlinkURL).to(hasSpan ? beNil() : equal(url))
            }
        }

        /// 한 칸이라도 첫 줄이 안 들어가면 행 전체가 다음 쪽으로 간다 — 앞 행까지만 담는다.
        func testRowMovesWholeWhenOneCellCannotStart() throws {
            var tall = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            tall.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 5000, height: 4000)),
            ]
            let rows = try Self.rows(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [2000, 4000],
                cellParagraphs: [
                    [[try HwpSynthetic.textParagraph("앞")], [try HwpSynthetic.textParagraph("앞")]],
                    [[try HwpSynthetic.textParagraph("라벨")], [tall]],
                ]
            ))
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 50))
            expect(fill.segment.count) == 1
            expect(fill.consumed) == 1
            expect(fill.replacement).to(beNil())
            expect(HwpTableSplitter.fillToPageEnd(rows: rows[1...], remaining: 30)).to(beNil())
        }

        // MARK: 내용 없이 남은 높이

        /// 글이 위 조각에 다 들어가면 남은 행 높이는 12pt까지 사라지고 그보다 크면 빈 조각이 된다.
        func testShortRemainderWithoutContentIsDropped() throws {
            let rows = try Self.rows(heights: [3000, 2000], lines: [[1], [1]])
            let dropped = try XCTUnwrap(
                HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 18.5)
            )
            expect(dropped.consumed) == 1
            expect(dropped.replacement).to(beNil())
            expect(dropped.segment.map(\.rowFrame.height)).to(equal([18.5]))

            let kept = try XCTUnwrap(
                HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 17)
            )
            expect(kept.consumed) == 0
            expect(kept.replacement?.rowFrame.height).to(beCloseTo(13, within: 0.01))
            expect(kept.replacement?.cells.first?.paragraphs).to(beEmpty())
        }

        // MARK: 정렬 · 병합

        /// 가운데 정렬 칸은 조각마다 다시 가운데에 놓인다 — 한 줄짜리 라벨은 위 조각의 가운데다.
        func testCenteredCellIsRealignedInTheTopPiece() throws {
            var table = try HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [6000],
                cellParagraphs: [[Self.paragraphs(1), Self.paragraphs(4)]]
            )
            table.cellArray[0].header.propertyInfo.verticalAlignment = .center
            let rows = try Self.rows(table)
            expect(rows[0].cells[0].paragraphs[0].rect.minY).to(beCloseTo(25, within: 0.5))
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 30))
            let label = try XCTUnwrap(fill.segment[0].cells[0].paragraphs.first)
            expect(label.rect.minY).to(beCloseTo(10, within: 0.5))
            expect(fill.replacement?.cells[0].paragraphs).to(beEmpty())
            expect(fill.replacement?.cells[1].paragraphs.count) == 2
        }

        /// 병합 칸이 걸친 행 사이에서도 갈라진다 — 아래 조각은 다음 행에 붙고 그 행부터 표 바닥까지다.
        func testSpanningCellIsSplitWithTheRowsItCovers() throws {
            var table = try HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [3000, 3000, 3000],
                cellParagraphs: [
                    [Self.paragraphs(1), Self.paragraphs(1)],
                    [Self.paragraphs(1), Self.paragraphs(1)],
                    [Self.paragraphs(1), Self.paragraphs(1)],
                ]
            )
            // 첫 칸이 세 행을 병합한다 — 가려진 두 칸은 뺀다.
            table.cellArray[0].header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 0, rowAddress: 0, rowSpan: 3, width: 20000, height: 9000
            )
            table.cellArray.remove(at: 4)
            table.cellArray.remove(at: 2)
            let rows = try Self.rows(table)
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 45))
            expect(fill.segment.count) == 2
            expect(fill.consumed) == 1
            let spanTop = try XCTUnwrap(fill.segment[0].cells.first { $0.rowSpan == 3 })
            expect(spanTop.cellFrame.height).to(beCloseTo(45, within: 0.01))
            let next = try XCTUnwrap(fill.replacement)
            let spanBottom = try XCTUnwrap(next.cells.first { $0.rowSpan == 3 })
            expect(spanBottom.cellFrame.minY).to(beCloseTo(next.rowFrame.minY, within: 0.01))
            expect(spanBottom.cellFrame.maxY).to(beCloseTo(rows[2].rowFrame.maxY, within: 0.01))
        }

        // MARK: 조판

        /// 흐름 표는 쪽 끝까지 차고 나머지 줄이 다음 쪽으로 간다. 행 사이에서만 나뉘는 셀 단위 나눔
        /// 표는 행째 넘긴다.
        func testOnlySplitTablesCutARowThatFitsTheNextPage() async throws {
            for (mode, expected) in [(UInt32(2), [2, 2]), (UInt32(1), [0, 4])] {
                var host = try HwpSynthetic.textParagraph("앵커")
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try HwpSynthetic.table(
                        cellWidth: 20000, rowHeights: [6000], property: mode,
                        cellParagraphs: [[Self.paragraphs(4)]]
                    ), treatAsChar: false, textWrap: .square
                ))]
                // 본문 60.8pt + 글 두 줄 32pt → 표에 남는 자리 28.8pt
                let pages = try await TablePageBreakSupport.pages(
                    pageHeight: 16000, bodyParagraphs: [host]
                )
                expect(pages.map { TablePageBreakSupport.cellLineCount(on: $0) })
                    .to(equal(expected), description: "나눔 \(mode)")
            }
        }

        /// 줄 간격이 글자보다 좁으면 마지막 줄 상자가 가장 낮은 것이 아니다 — 큰 글자 줄의 상자까지 들어가야 그
        /// 줄을 위에 둔다. 한글 12.30 실측 (2026-12-25): 40pt 줄 뒤에 10pt 줄이 겹친 칸은 마지막 줄이 들어가는
        /// 자리에서도 행째 다음 단으로 간다.
        func testTallLineAboveASmallOneMustFit() throws {
            // 30pt 줄(16pt 간격) + 10pt 줄: 상자 바닥은 30pt와 26pt다.
            for cached in [false, true] {
                let table = try HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [6000], cellParagraphs: [[[
                        HwpContainerContentExtentTests.overlappingParagraph(cached: cached),
                    ]]]
                )
                let rows = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                    table: table, availableWidth: 400,
                    index: HwpContainerContentExtentTests.overlappingIndex()
                ).get().rows
                let whole = rows[0].cells[0].paragraphs[0]
                expect(whole.frame.lines.map(\.boxHeight)).to(equal([30, 10]))
                for (room, starts) in [(CGFloat(28), false), (30, false), (32, true)] {
                    let fill = HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: room)
                    let label = "캐시 \(cached), \(room)pt"
                    expect(fill?.segment.first?.cells[0].paragraphs.first?.frame.lines.count)
                        .to(starts ? equal(2) : beNil(), description: label)
                }
            }
        }

        /// 저장본 줄 캐시와 음수 문단 간격으로 높이가 0이 된 여러 줄 문단도 가를 수 있다 (PR 리뷰: 줄마다의 자리를
        /// 하나만 재어 배열 밖을 읽었다).
        func testParagraphWithoutHeightIsCarried() throws {
            // 저장값은 두 배다 — 캐시 한 줄 16pt에서 문단 아래 -16pt를 빼면 높이가 0이다.
            let index = try HwpTablePageEndPieceTests.index(shapes: [0: CoreHwp.HwpParaShape(
                property1: 0, marginLeft: 0, paragraphSpacingBottom: -3200, tabDefId: 0,
                lineSpacing2: 160
            )])
            let flat = try HwpSynthetic.lineSegParagraph(
                String(repeating: "가", count: 80), segments: [(location: 0, height: 1000)]
            )
            for paragraphs in [[flat], [flat, flat], try Self.paragraphs(4) + [flat]] {
                var rows = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                    table: HwpSynthetic.table(
                        cellWidth: 20000, rowHeights: [8000], cellParagraphs: [[paragraphs]]
                    ), availableWidth: 400, index: index
                ).get().rows[...]
                let whole = rows.flatMap(\.cells).flatMap(\.paragraphs)
                let last = try XCTUnwrap(whole.last)
                expect(last.rect.height).to(beCloseTo(0, within: 0.01))
                expect(last.frame.lines.count) >= 3
                var text = ""
                var fragmentCount = 0
                while !rows.isEmpty, fragmentCount < 50 {
                    let fill = HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 30)
                        ?? HwpTableSplitter.forcedPageEndFill(rows: rows, remaining: 30)
                    text += fill.segment.flatMap(\.cells).flatMap(\.paragraphs)
                        .map(\.attributedString.string).joined()
                    fragmentCount += 1
                    fill.advance(&rows)
                }
                expect(rows).to(beEmpty())
                expect(text) == whole.map(\.attributedString.string).joined()
            }
        }

        /// 빈 쪽에도 한 줄이 안 들어가는 행은 강제로 잘라 진행한다 — 쪽이 끝없이 늘지 않는다.
        func testLineTallerThanThePageStillProgresses() async throws {
            var tall = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            tall.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 5000, height: 15000)),
            ]
            var host = try HwpSynthetic.textParagraph("앵커")
            host.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [15000], cellParagraphs: [[[tall]]]
                ), treatAsChar: false
            ))]
            let pages = try await TablePageBreakSupport.pages(
                pageHeight: 16000, bodyParagraphs: [host]
            )
            expect(pages.count) <= 5
            expect(pages.contains { !TablePageBreakSupport.tables(on: $0).isEmpty }) == true
        }

        // MARK: 도우미

        private static func paragraphs(_ count: Int) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try HwpSynthetic.textParagraph("줄 \($0)") }
        }

        private static func rows(
            heights: [UInt32], lines: [[Int]]
        ) throws -> [HwpTableRowFrame] {
            try rows(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: heights,
                cellParagraphs: try lines.map { try $0.map { try paragraphs($0) } }
            ))
        }

        private static func rows(_ table: CoreHwp.HwpTable) throws -> [HwpTableRowFrame] {
            try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows
        }
    }
#endif
