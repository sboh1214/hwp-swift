import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에서 행 하나를 자르는 비용(`HwpTableSplitter.fillToPageEnd`)은 칸의 문단·중첩 표 수에 비례해야
    /// 한다 (PR 리뷰) — 문단마다 남은 문단을 베끼거나 중첩 표를 처음부터 다시 훑으면 이차다.
    ///
    /// 기본 (CI): 문단 4,000개 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 20,000개 실측.
    final class TablePageEndCutPerformanceTests: XCTestCase {
        func testCuttingACellIsLinearInParagraphCount() throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let count = full ? 20000 : 4000
            let row = try Self.row(paragraphCount: count)
            let clock = ContinuousClock()
            let start = clock.now
            // 문단 대부분을 지나 자른다 — 앞쪽에서 멈추면 훑는 비용이 드러나지 않는다.
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                rows: [row][...], remaining: row.rowFrame.height - 100
            ))
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print(
                "HWP_PERF table page-end cut: paragraphs=\(count) "
                    + "time=\(String(format: "%.3f", seconds))s"
            )
            let top = fill.segment.flatMap(\.cells).flatMap(\.paragraphs).count
            let bottom = fill.replacements.flatMap(\.cells).flatMap(\.paragraphs).count
            expect(top) > count - 20
            expect(top + bottom) == count
            expect(seconds) < (full ? 3.0 : 1.5)
        }

        /// 한 칸을 쪽마다 다시 갈라도 남은 문단을 베끼거나 옮기지 않는다 (PR 리뷰) — 베끼면 쪽 수 × 문단 수가 된다.
        func testCarryingALongCellDoesNotCopyTheRemainingParagraphs() throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            try Self.carry(paragraphCount: full ? 20000 : 8000, content: .text, limit: full ? 3 : 1.5)
        }

        /// 문단마다 붙은 중첩 표와 그림도 남은 것을 조각마다 거르거나 옮기지 않는다 (PR 리뷰).
        func testCarryingALongCellDoesNotCopyTheRemainingObjects() throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            for content in [CellContent.nestedTables, .lineImages, .floatingImages] {
                try Self.carry(
                    paragraphCount: full ? 20000 : 8000, content: content, limit: full ? 6 : 3
                )
            }
        }

        /// 문단이 하나여도 같다 (PR 리뷰) — 조각마다 남은 줄을 다시 재거나 글자열·줄 배열을 새로 만들면 쪽 수 × 줄
        /// 수가 된다. 링크가 걸린 문단은 조각마다 링크 스팬을 찾느라 문단 전체를 다시 조판하지 않아야 한다.
        func testCarryingOneLongParagraphDoesNotRescanItsLines() throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            for isLinked in [false, true] {
                var paragraph = try HwpSynthetic.textParagraph(
                    String(repeating: "가나다라마바사아자차", count: full ? 20000 : 10000)
                )
                if isLinked {
                    var link = CoreHwp.HwpHyperlink()
                    link.url = "https://example.com"
                    paragraph.ctrlHeaderArray = [.hyperLink(link)]
                }
                let table = HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [1000], cellParagraphs: [[[paragraph]]]
                )
                var rows = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                    table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
                ).get().rows[...]
                let whole = try XCTUnwrap(rows.first?.cells.first?.paragraphs.first)
                expect(whole.hyperlinkURL != nil) == isLinked
                let clock = ContinuousClock()
                let start = clock.now
                var lineCount = 0
                var text = ""
                var fragmentCount = 0
                while !rows.isEmpty {
                    let fill = try XCTUnwrap(
                        HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 100)
                    )
                    let pieces = fill.segment.flatMap(\.cells).map { $0.offsetBy(deltaY: 0) }
                        .flatMap(\.paragraphs)
                    lineCount += pieces.reduce(0) { $0 + $1.frame.lines.count }
                    text += pieces.map(\.attributedString.string).joined()
                    fragmentCount += 1
                    fill.advance(&rows)
                }
                let elapsed = clock.now - start
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                print(
                    "HWP_PERF long table paragraph carried: lines=\(lineCount) "
                        + "fragments=\(fragmentCount) time=\(String(format: "%.3f", seconds))s"
                )
                expect(lineCount) == whole.frame.lines.count
                expect(text == whole.attributedString.string) == true
                expect(fragmentCount) >= lineCount / 7
                expect(seconds) < (full ? 6.0 : 4.0)
            }
        }

        /// 긴 문단의 줄마다 그림이 있어도 같다 (PR 리뷰) — 가른 줄 뒤의 그림을 조각마다 베끼면 쪽 수 × 그림 수가 된다.
        func testCarryingOneLongParagraphDoesNotCopyItsInlineObjects() throws {
            try Self.carryInlineObjects(cacheRatio: nil)
        }

        /// 저장본 줄 캐시가 우리 줄들보다 낮아 줄 안 그림이 뒤 내용과 다르게 옮겨지는 문단도 같다 (PR 리뷰).
        func testCarryingAParagraphPastItsCacheDoesNotCopyItsInlineObjects() throws {
            try Self.carryInlineObjects(cacheRatio: 0.9)
        }

        /// `cacheRatio`는 문단의 저장본 높이를 우리 줄들의 높이에 견준 비율이다. 저장본이 없으면 nil.
        private static func carryInlineObjects(cacheRatio: CGFloat?) throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let paragraph = try HwpSynthetic.textParagraph(
                String(repeating: "가나다라마바사아자차", count: full ? 20000 : 10000)
            )
            let table = HwpSynthetic.table(
                cellWidth: 10000, rowHeights: [1000], cellParagraphs: [[[paragraph]]]
            )
            let row = try XCTUnwrap(HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows.first)
            let cell = try XCTUnwrap(row.cells.first)
            var whole = try XCTUnwrap(cell.paragraphs.first)
            if let cacheRatio {
                whole = HwpLaidOutParagraph(
                    attributedString: whole.attributedString, frame: whole.frame,
                    rect: CGRect(
                        origin: whole.rect.origin, size: CGSize(
                            width: whole.rect.width, height: whole.rect.height * cacheRatio
                        )
                    ),
                    paragraphId: whole.paragraphId, heightIsMeasured: false
                )
            }
            let base = try XCTUnwrap(whole.frame.lines.first).origin.y
            var placement = HwpTableCellContentPlacement()
            let images = whole.frame.lines.enumerated().map { index, line in
                placement.lineObjects[index] = .init(paragraph: 0, line: index)
                return HwpCellImage(
                    rect: CGRect(
                        x: 0, y: whole.rect.minY + line.origin.y - base + 1, width: 5, height: 5
                    ),
                    binItemId: 1, style: nil, sourceOrder: index, controlInstanceId: 0,
                    controlIndex: index, paragraphId: whole.paragraphId
                )
            }
            var rows = [HwpTableRowFrame(rowFrame: row.rowFrame, cells: [HwpTableCellFrame(
                cellFrame: cell.cellFrame, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                paragraphs: [whole], borders: cell.borders, fillColor: nil,
                nestedTables: [], images: images, shapes: [], textboxes: []
            ).withContentPlacement(placement)])][...]
            let clock = ContinuousClock()
            let start = clock.now
            var orders: [Int] = []
            var isAligned = true
            var fragmentCount = 0
            while !rows.isEmpty {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 50))
                for piece in fill.segment.flatMap(\.cells) {
                    orders += piece.images.map(\.sourceOrder)
                    expect(piece.images.count) == piece.paragraphs.first?.frame.lines.count
                    // 그림은 제 줄의 상단에서 1pt 아래 그대로다.
                    let text = try XCTUnwrap(piece.paragraphs.first)
                    let first = try XCTUnwrap(text.frame.lines.first)
                    isAligned = isAligned && zip(piece.images, text.frame.lines).allSatisfy {
                        abs($0.rect.minY - 1 - text.rect.minY - $1.origin.y + first.origin.y) < 0.01
                    }
                }
                fragmentCount += 1
                fill.advance(&rows)
            }
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print(
                "HWP_PERF long table paragraph objects carried: images=\(images.count) "
                    + "fragments=\(fragmentCount) time=\(String(format: "%.3f", seconds))s"
            )
            expect(orders == Array(images.indices)) == true
            expect(isAligned) == true
            expect(fragmentCount) >= images.count / 4
            expect(seconds) < (full ? 6.0 : 3.0)
        }

        /// 칸 하나를 끝까지 이어 가르고, 내용이 모두 한 번씩 실렸는지와 걸린 시간을 본다.
        private static func carry(
            paragraphCount count: Int, content: CellContent, limit: Double
        ) throws {
            var row = try Self.row(paragraphCount: count, content: content)
            let clock = ContinuousClock()
            let start = clock.now
            var fragmentCount = 0
            var carried = 0
            var objectCount = 0
            while true {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                    rows: [row][...], remaining: 50
                ))
                fragmentCount += 1
                carried += fill.segment.flatMap(\.cells).flatMap(\.paragraphs).count
                objectCount += fill.segment.flatMap(\.cells)
                    .reduce(0) { $0 + $1.nestedTables.count + $1.images.count }
                guard let rest = fill.replacements.first else { break }
                row = rest
            }
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print(
                "HWP_PERF table cell carried: \(content) paragraphs=\(count) "
                    + "fragments=\(fragmentCount) time=\(String(format: "%.3f", seconds))s"
            )
            expect(carried) == count
            expect(objectCount) == (content == .text ? 0 : count)
            expect(fragmentCount) >= count / 3
            expect(seconds).to(beLessThan(limit), description: "\(content)")
        }

        /// 표 끝까지 뻗은 병합 칸이 많아도 조각마다 남은 행 전부를 다시 훑지 않는다 (PR 리뷰) — 칸마다 덮는 마지막
        /// 행을 앞에서부터 찾으면 칸 수 × 행 수 × 쪽 수가 된다.
        func testCarryingSpansDoesNotRescanTheRemainingRows() throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let rowCount = full ? 20000 : 4000
            var rows = try Self.spannedRows(rowCount: rowCount, spanCount: 39)
            let clock = ContinuousClock()
            let start = clock.now
            var cursor = 0
            var fragmentCount = 0
            while cursor < rows.count {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                    rows: rows[cursor...], remaining: 100
                ))
                cursor += fill.consumed
                rows.replaceSubrange(
                    cursor ..< cursor + fill.replacements.count, with: fill.replacements
                )
                fragmentCount += 1
            }
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print(
                "HWP_PERF table spans carried: rows=\(rowCount) fragments=\(fragmentCount) "
                    + "time=\(String(format: "%.3f", seconds))s"
            )
            expect(fragmentCount) >= rowCount / 5
            expect(seconds) < (full ? 10.0 : 3.0)
        }

        /// 병합 칸의 글이 덮는 행들보다 높아 조각마다 표 끝 행이 자라도, 그 사이 행들을 조각마다 다시 만들지 않는다
        /// (PR 리뷰) — 100pt 자리마다 행은 100pt씩 나가는데 병합 칸의 글은 30pt 줄 셋씩만 나간다.
        func testGrowingSpanDoesNotRebuildTheRowsItCovers() throws {
            let rowCount = ProcessInfo.processInfo.environment["HWP_PERF"] != nil ? 30000 : 6000
            let lineCount = rowCount * 2 / 3
            var rows = HwpTableRows(try Self.spannedRows(
                rowCount: rowCount, spanCount: 1, spanLineCount: lineCount
            ))
            let clock = ContinuousClock()
            let start = clock.now
            var fragmentCount = 0
            var lines: [UInt32] = []
            while !rows.isEmpty {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 100))
                lines += fill.segment.flatMap(\.cells).filter { $0.column == 1 }
                    .flatMap(\.paragraphs).map(\.paragraphId)
                fill.advance(&rows)
                fragmentCount += 1
            }
            let seconds = (clock.now - start) / .seconds(1)
            print("HWP_PERF growing span: rows=\(rowCount) fragments=\(fragmentCount) time=\(seconds)s")
            expect(lines) == Array(0 ..< UInt32(lineCount))
            expect(fragmentCount) >= lineCount / 3
            expect(seconds) < Double(rowCount) / 6000 * 2
        }

        /// 자라는 병합 칸 때문에 올라간 행에 칸이 많아도, 병합 칸을 찾느라 그 행을 칸마다 다시 만들지 않는다 (PR 리뷰).
        func testWideRowsBesideAGrowingSpanAreLinearInCellCount() throws {
            let cellCount = ProcessInfo.processInfo.environment["HWP_PERF"] != nil ? 4000 : 1000
            var rows = HwpTableRows(try Self.spannedRows(
                rowCount: 40, spanCount: 1, spanLineCount: 26, cellCount: cellCount
            ))
            let clock = ContinuousClock()
            let start = clock.now
            var texts = 0
            while !rows.isEmpty {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 100))
                texts += fill.segment.flatMap(\.cells).flatMap(\.paragraphs).count
                fill.advance(&rows)
            }
            let seconds = (clock.now - start) / .seconds(1)
            print("HWP_PERF wide rows beside a growing span: cells=\(cellCount) time=\(seconds)s")
            expect(texts) == 40 * cellCount + 26
            expect(seconds) < Double(cellCount) / 1000 * 2
        }

        /// 20pt 행 `rowCount`개 — 행마다 한 줄짜리 칸 `cellCount`개가 있고, `spanCount`열은 첫 행에서 표 끝까지 뻗은
        /// 칸이다. 그 칸의 글은 30pt 줄 `spanLineCount`개다.
        private static func spannedRows(
            rowCount: Int, spanCount: Int, spanLineCount: Int = 1, cellCount: Int = 1
        ) throws -> [HwpTableRowFrame] {
            let model = try XCTUnwrap(Self.row(paragraphCount: 1).cells.first)
            let line = try XCTUnwrap(model.paragraphs.first)
            func cell(row: Int, column: Int, rowSpan: Int) -> HwpTableCellFrame {
                let frame = CGRect(
                    x: CGFloat(column) * 10, y: CGFloat(row) * 20,
                    width: 10, height: CGFloat(rowSpan) * 20
                )
                return HwpTableCellFrame(
                    cellFrame: frame, row: row, column: column, rowSpan: rowSpan, columnSpan: 1,
                    paragraphs: (0 ..< (rowSpan > 1 ? spanLineCount : 1)).map { index in
                        HwpLaidOutParagraph(
                            attributedString: line.attributedString, frame: line.frame,
                            rect: CGRect(
                                origin: frame.origin,
                                size: line.rect.size
                            ).offsetBy(dx: 0, dy: CGFloat(index) * 30),
                            paragraphId: UInt32(row + index), hyperlinkURL: nil,
                            heightIsMeasured: true
                        )
                    },
                    borders: model.borders, fillColor: nil,
                    nestedTables: [], images: [], shapes: [], textboxes: []
                )
            }
            return (0 ..< rowCount).map { row in
                HwpTableRowFrame(
                    rowFrame: CGRect(x: 0, y: CGFloat(row) * 20, width: 400, height: 20),
                    cells: [cell(row: row, column: 0, rowSpan: 1)] + (row > 0 ? [] : (
                        1 ... spanCount
                    ).map { cell(row: 0, column: $0, rowSpan: rowCount) }) + (1 ..< cellCount)
                        .map { cell(row: row, column: spanCount + $0, rowSpan: 1) }
                )
            }
        }

        /// 문단마다 하나씩 붙는 내용 — 없음, 문단 아래에 쌓인 중첩 표, 줄 안 그림, 떠 있는 그림.
        private enum CellContent {
            case text, nestedTables, lineImages, floatingImages
        }

        /// 한 줄짜리 문단 `paragraphCount`개와, 문단마다 하나씩 붙은 `content`를 담은 한 칸 행.
        private static func row(
            paragraphCount: Int, content: CellContent = .nestedTables
        ) throws -> HwpTableRowFrame {
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [1000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("줄")]]]
            )
            let laidOut = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get()
            let cell = try XCTUnwrap(laidOut.rows.first?.cells.first)
            let pitch: CGFloat = 20
            let frame = CGRect(
                x: 0, y: 0, width: cell.cellFrame.width, height: CGFloat(paragraphCount) * pitch
            )
            let line = try XCTUnwrap(cell.paragraphs.first)
            let paragraphs = (0 ..< paragraphCount).map { index in
                HwpLaidOutParagraph(
                    attributedString: line.attributedString, frame: line.frame,
                    rect: line.rect.offsetBy(dx: 0, dy: CGFloat(index) * pitch),
                    paragraphId: UInt32(index), hyperlinkURL: nil, heightIsMeasured: true
                )
            }
            let nested = (0 ..< (content == .nestedTables ? paragraphCount : 0)).map { index in
                HwpNestedTableFrame(
                    rect: CGRect(x: 0, y: CGFloat(index) * pitch + 16, width: 10, height: 2),
                    table: HwpTableFrame(
                        outerFrame: CGRect(x: 0, y: 0, width: 10, height: 2), rows: [],
                        borderColor: laidOut.borderColor, borderWidth: 0
                    ),
                    controlInstanceId: 0,
                    // 감싼 링크 조회는 서수가 있는 개체만 문단을 훑는다 (`wrapperHyperlinkIndex`).
                    controlIndex: 0,
                    paragraphId: UInt32(index)
                )
            }
            let hasImages = content == .lineImages || content == .floatingImages
            let images = (0 ..< (hasImages ? paragraphCount : 0)).map { index in
                HwpCellImage(
                    rect: CGRect(x: 0, y: CGFloat(index) * pitch + 1, width: 5, height: 5),
                    binItemId: 1, style: nil, sourceOrder: index, controlInstanceId: 0,
                    controlIndex: 0, paragraphId: UInt32(index)
                )
            }
            var placement = HwpTableCellContentPlacement()
            for index in images.indices where content == .lineImages {
                placement.lineObjects[index] = .init(paragraph: index, line: 0)
            }
            return HwpTableRowFrame(rowFrame: frame, cells: [HwpTableCellFrame(
                cellFrame: frame, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                paragraphs: paragraphs, borders: cell.borders, fillColor: nil,
                nestedTables: nested, images: images, shapes: [], textboxes: []
            ).withContentPlacement(placement)])
        }
    }
#endif
