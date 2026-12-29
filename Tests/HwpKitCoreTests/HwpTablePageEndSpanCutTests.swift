import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에 걸린 **병합 칸·빈 문단·제목 행**을 가르는 규칙 (`HwpTableSplitter.fillToPageEnd`) — 한글
    /// 12.30 미리보기 실측(2026-12-25). 표는 왼쪽 열이 행을 병합한 2열이고 칸 여백은 0, 글줄은 줄 상자
    /// 10pt + 간격 6pt다.
    final class HwpTablePageEndSpanCutTests: XCTestCase {
        // MARK: 병합 칸

        /// 병합 칸의 첫 줄(큰 개체)이 쪽 끝 위에 안 들어가면 그 칸이 시작한 행부터 다음 쪽으로 간다 —
        /// 앞 행까지만 남고 늘어나지 않는다. 앞 행이 없으면 이 자리에서 시작하지 않는다.
        func testRowsOfASpanThatCannotStartMoveTogether() throws {
            // 행 0은 병합 앞의 보통 행, 병합은 행 1부터 두 행 — 첫 줄이 50pt 개체다.
            let rows = try Self.rows(
                rowHeights: [3000, 3000, 3000], spanStart: 1, spanCount: 2,
                span: [Self.objectParagraph(height: 5000)], lines: [1, 1, 1]
            )
            // 행 0·1은 들어가고 행 2에서 10pt가 남는 자리 — 병합 칸은 40pt만 남는다.
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 70))
            expect(fill.segment.map(\.rowFrame.height)).to(equal([30]))
            expect(fill.consumed) == 1
            expect(fill.replacements).to(beEmpty())
            expect(HwpTableSplitter.fillToPageEnd(rows: rows[1...], remaining: 40)).to(beNil())
        }

        /// 다음 행이 시작하지 못하면 걸친 병합 칸은 **쪽 끝**에서 갈라지고, 위 조각의 마지막 행도 쪽 끝까지
        /// 늘어난다. 다음 행은 온전한 높이로 간다.
        func testLastRowStretchesToThePageEndBesideASplitSpan() throws {
            let rows = try Self.rows(
                rowHeights: [3000, 3000, 3000], spanStart: 0, spanCount: 3,
                span: Self.paragraphs(4), lines: [1, 1, 1]
            )
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 35))
            expect(fill.consumed) == 1
            expect(fill.segment.map(\.rowFrame.height)).to(equal([35]))
            expect(fill.segment[0].cells.map(\.cellFrame.height)).to(equal([35, 35]))
            // 30pt 자리면 한 줄뿐이지만 쪽 끝(35pt)까지는 두 줄이 든다.
            expect(Self.span(in: fill.segment)?.paragraphs.count) == 2
            let next = try XCTUnwrap(fill.replacement)
            expect(next.rowFrame.height).to(beCloseTo(30, within: 0.01))
            expect(Self.span(in: [next])?.paragraphs.count) == 2
        }

        /// 남은 행 높이가 12pt 이하라도 그 행에서 끝나는 병합 칸에 남은 줄이 있으면 버리지 않는다 —
        /// 필요한 높이의 조각을 내고 뒤 행은 그 뒤에 온다.
        func testShortRemainderIsKeptForTheSpanLinesLeft() throws {
            let rows = try Self.rows(
                rowHeights: [3000, 3000, 3000], spanStart: 0, spanCount: 2,
                span: Self.paragraphs(4), lines: [1, 1, 1]
            )
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 50))
            expect(fill.consumed) == 1
            let next = try XCTUnwrap(fill.replacement)
            expect(next.cells.map(\.row).max()) == 1
            let bottom = try XCTUnwrap(Self.span(in: [next]))
            expect(bottom.paragraphs.count) == 1
            expect(bottom.cellFrame.height) >= 10
            expect(next.rowFrame.maxY) <= rows[2].rowFrame.minY + 0.01
        }

        /// 그 병합 칸에도 남은 줄이 없으면 종전처럼 버린다 — 0 높이 조각을 뒤 행에 붙이지 않는다.
        func testShortRemainderWithoutSpanLinesIsDropped() throws {
            let rows = try Self.rows(
                rowHeights: [3000, 3000, 3000], spanStart: 0, spanCount: 2,
                span: Self.paragraphs(3), lines: [1, 1, 1]
            )
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 50))
            expect(fill.consumed) == 2
            expect(fill.replacements).to(beEmpty())
            expect(Self.span(in: fill.segment)?.cellFrame.maxY).to(beCloseTo(50, within: 0.01))
        }

        /// 표의 마지막 행을 버릴 때도 병합 칸의 상자는 쪽 끝에서 끝난다 (뒤 행이 없다).
        func testSpanEndingWithTheTableIsTrimmedAtThePageEnd() throws {
            let rows = try Self.rows(
                rowHeights: [3000, 3000], spanStart: 0, spanCount: 2,
                span: Self.paragraphs(3), lines: [1, 1]
            )
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 50))
            expect(fill.consumed) == 2
            expect(Self.span(in: fill.segment)?.cellFrame.maxY).to(beCloseTo(50, within: 0.01))
        }

        /// 아래 조각에 남은 내용이 남은 행들보다 높으면 병합 칸이 덮는 **마지막 행**이 늘어난다 — 그 사이
        /// 행의 높이와 뒤 행의 자리는 그대로다.
        func testLastCoveredRowGrowsForTheRestOfTheSpan() throws {
            // 병합 칸: 글 한 줄(16pt) 뒤에 70pt 개체 — 행 1·2(60pt)에는 다 안 들어간다.
            let rows = try Self.rows(
                rowHeights: [3000, 3000, 3000, 3000], spanStart: 0, spanCount: 3,
                span: Self.paragraphs(1) + [Self.objectParagraph(height: 7000)],
                lines: [1, 1, 1, 1]
            )
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 35))
            expect(fill.consumed) == 1
            let bottom = try XCTUnwrap(Self.span(in: fill.replacements))
            expect(bottom.cellFrame.height).to(beCloseTo(70, within: 0.01))
            expect(fill.replacements.map(\.rowFrame.height)).to(equal([30, 40]))
            expect(fill.replacements.last?.rowFrame.maxY)
                .to(beCloseTo(rows[3].rowFrame.minY, within: 0.01))
            // 옮긴 행의 내용도 함께 간다 — 첫 줄은 언제나 제 칸 상단이다.
            for row in fill.replacements {
                for cell in row.cells where cell.rowSpan == 1 {
                    expect(cell.paragraphs[0].rect.minY)
                        .to(beCloseTo(row.rowFrame.minY, within: 0.01))
                }
            }
        }

        // MARK: 빈 문단

        /// 빈 문단도 한 줄(줄 상자 10pt) 자리가 있어야 이 쪽에서 시작한다.
        func testBlankParagraphNeedsRoomForItsLine() throws {
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [6000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph(""),
                                   try HwpSynthetic.textParagraph("")]]]
            )
            let rows = try Self.rows(table)
            expect(rows[0].cells[0].paragraphs.allSatisfy(\.frame.lines.isEmpty)) == true
            expect(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 11.3)).to(beNil())
            for (remaining, expected) in [(CGFloat(11.5), 1), (27.3, 1), (27.5, 2)] {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                    rows: rows[...], remaining: remaining
                ))
                expect(fill.segment[0].cells[0].paragraphs.count)
                    .to(equal(expected), description: "\(remaining)")
            }
        }

        // MARK: 강제 절단 뒤의 정렬

        /// 줄이 하나도 안 들어가는 자리에서 강제로 자른 아래 정렬 칸의 내용은 통째로 아래 조각에 남는다 —
        /// 그 조각을 다시 자를 때 정렬 몫을 걷고 세어야 한다.
        func testForcedCutKeepsTheAlignmentOffsetOfUncutContent() throws {
            var table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [12000],
                cellParagraphs: [[Self.paragraphs(2)]]
            )
            table.cellArray[0].header.propertyInfo.verticalAlignment = .bottom
            let rows = try Self.rows(table)
            // 26pt 내용이 120pt 칸 바닥에 있다 (94pt부터). 40pt에서 강제로 자르면 아래 조각은 80pt다.
            let forced = HwpTableSplitter.fillSegment(rows: rows[...], remaining: 40)
            let bottom = try XCTUnwrap(forced.replacement)
            expect(bottom.cells[0].paragraphs.count) == 2
            expect(bottom.cells[0].contentPlacement.alignmentOffset).to(beCloseTo(54, within: 0.01))
            // 다시 30pt 자리에서 자르면 두 줄이 다 들어간다.
            let again = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                rows: [bottom][...], remaining: 30
            ))
            expect(again.segment[0].cells[0].paragraphs.count) == 2
        }

        /// 이어지는 첫 행의 칸은 열 순서다 — 오른쪽 열의 병합 칸이 새 왼쪽 칸보다 앞서면 선택·복사 순서가
        /// 뒤집힌다.
        func testContinuationRowKeepsItsCellsInColumnOrder() throws {
            var table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [3000, 3000],
                cellParagraphs: [[Self.paragraphs(1), Self.paragraphs(4)], [Self.paragraphs(1), []]]
            )
            table.cellArray[1].header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 1, rowAddress: 0, rowSpan: 2, width: 20000, height: 6000
            )
            table.cellArray.remove(at: 3)
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                rows: try Self.rows(table)[...], remaining: 35
            ))
            expect(fill.replacement?.cells.map(\.column)).to(equal([0, 1]))
        }

        /// 빈 쪽에서도 시작 못 하는 병합 칸(쪽보다 높은 줄 안 개체)은 위 조각을 비운 채 가르고 개체는 다음 쪽으로 간다
        /// — 한글 12.30 실측 (2026-12-25). 덮는 행만 소비하면 병합 칸의 나머지가 어디에도 안 그려진다.
        func testSpanThatNeverFitsIsCutWithAnEmptyTop() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText, .topAndBottom] {
                let host = try TablePageBreakSupport.host(
                    rowHeights: [8000, 8000, 3000],
                    cells: try TablePageBreakSupport.lines("행", 3).map { [$0] }, textWrap: wrap
                ) { table in
                    var span = table.cellArray[0]
                    span.paragraphArray = [Self.objectParagraph(height: 13000)]
                    span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: 1, rowAddress: 0, rowSpan: 2, width: 10000, height: 16000
                    )
                    table.cellArray.insert(span, at: 1)
                    table.tableProperty.columnCount = 2
                }
                // 본문 120.8pt
                let pages = try await TablePageBreakSupport.pages(
                    pageHeight: 22000, bodyParagraphs: [host]
                )
                let fragments = pages.flatMap { TablePageBreakSupport.tables(on: $0) }.map(\.table)
                let spans = fragments.map { fragment in
                    fragment.rows.flatMap(\.cells).filter { $0.column == 1 }
                }
                let label = "\(wrap)"
                expect(fragments.count).to(beGreaterThan(1), description: label)
                expect(spans.first?.first?.shapes.count).to(equal(0), description: label)
                expect(spans.first?.first?.cellFrame.maxY)
                    .to(beCloseTo(fragments[0].outerFrame.height, within: 0.01), description: label)
                expect(spans.dropFirst().first?.first?.shapes.count).to(equal(1), description: label)
                expect(pages.flatMap { TablePageBreakSupport.cellTexts(on: $0) }.filter {
                    $0.hasPrefix("행")
                }).to(equal((0 ..< 3).map { "행 \($0)" }), description: label)
            }
        }

        /// 쪽보다 큰 떠 있는 개체로 막힌 병합 칸을 빈 쪽에서 가르면, 글은 위 조각에 남고 개체만 다음 조각의 맨 위로
        /// 간다 — 한글 12.30 실측 (2026-12-26, 자리 차지·글 앞으로 표와 개체가 같다). 위 조각에 두면 쪽 밖으로 나간
        /// 몫이 사라진다.
        func testFloatingObjectBlockingASpanMovesToTheNextFragment() throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for position in [0, 1] {
                    let rows = try Self.rows(
                        rowHeights: [8000, 20000], spanStart: 0, spanCount: 2,
                        span: Self.spanWithObject(at: position, height: 26000, wrap: wrap),
                        lines: [1, 1]
                    )
                    let label = "\(wrap) \(position)"
                    expect(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 200))
                        .to(beNil(), description: label)
                    let fill = HwpTableSplitter.forcedPageEndFill(rows: rows[...], remaining: 200)
                    let top = try XCTUnwrap(Self.span(in: fill.segment), label)
                    expect(top.paragraphs.count).to(equal(3), description: label)
                    expect(top.shapes.count).to(equal(0), description: label)
                    expect(top.cellFrame.maxY).to(beCloseTo(200, within: 0.01), description: label)
                    let bottom = try XCTUnwrap(Self.span(in: fill.replacements), label)
                    expect(bottom.paragraphs.count).to(equal(0), description: label)
                    let shape = try XCTUnwrap(bottom.shapes.first, label)
                    expect(shape.rect.minY)
                        .to(beCloseTo(bottom.cellFrame.minY, within: 0.01), description: label)
                    expect(shape.rect.height).to(beCloseTo(260, within: 0.01), description: label)
                    expect(bottom.cellFrame.height)
                        .to(beCloseTo(260, within: 0.01), description: label)
                }
            }
        }

        /// 글도 넘치면 남은 줄과 개체가 함께 다음 조각의 맨 위에서 시작한다.
        func testBlockingObjectStartsBesideTheRemainingLines() throws {
            var span = try Self.spanWithObject(at: 2, height: 26000, wrap: .inFrontOfText)
            span += Self.paragraphs(20)
            let rows = try Self.rows(
                rowHeights: [8000, 40000], spanStart: 0, spanCount: 2, span: span, lines: [1, 1]
            )
            let fill = HwpTableSplitter.forcedPageEndFill(rows: rows[...], remaining: 200)
            let top = try XCTUnwrap(Self.span(in: fill.segment))
            let bottom = try XCTUnwrap(Self.span(in: fill.replacements))
            expect(top.shapes).to(beEmpty())
            expect(top.paragraphs.count + bottom.paragraphs.count) == 23
            expect(bottom.paragraphs.first?.rect.minY)
                .to(beCloseTo(bottom.cellFrame.minY, within: 0.01))
            expect(bottom.shapes.first?.rect.minY)
                .to(beCloseTo(bottom.cellFrame.minY, within: 0.01))
        }

        /// 병합 칸을 가를 수 있는 행 경계는 앞쪽부터 차례로 막히지 않는다 — 아래 경계에는 떠 있는 개체가 걸치고 그 위의
        /// 경계에서는 개체가 제 문단과 함께 내려가면, 그 위의 경계에서 끝내고 행은 자르지 않는다 (PR 리뷰).
        func testARowBoundaryAboveACrossingObjectIsUsed() throws {
            // 줄은 16pt마다 시작한다. 도형은 셋째 문단(32pt)부터 40pt이므로 60pt 경계에는 걸치고 30pt 경계에서는 내려간다.
            let rows = try Self.rows(
                rowHeights: [3000, 3000, 3000, 3000], spanStart: 0, spanCount: 4,
                span: Self.spanWithObject(at: 2, height: 4000, wrap: .inFrontOfText)
                    + Self.paragraphs(3),
                lines: [1, 1, 1, 1]
            )
            let shape = try XCTUnwrap(rows[0].cells[0].shapes.first).rect
            expect(shape.minY).to(beCloseTo(32, within: 0.5))
            expect(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 30)).toNot(beNil())
            expect(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 60)).to(beNil())
            let fill = HwpTableSplitter.fillWholeRows(
                rows: HwpTableRows(rows), remaining: 75
            ) { _ in .cut }
            expect(fill.segment.map(\.rowFrame.height)) == [30]
            expect(fill.consumed) == 1
            expect(fill.replacements.map(\.rowFrame.height)) == [30]
            expect(Self.span(in: fill.replacements)?.shapes.count) == 1
        }

        /// 이미 조각의 맨 위에 있는데도 안 들어가는 개체는 다시 넘기지 않는다 — 넘기면 병합 칸이 덮는 행마다 빈 쪽이
        /// 생긴다. 그림은 '셀 단위' 강제 절단처럼 잘라 이어 그린다.
        func testObjectTallerThanThePageIsNotMovedAgain() throws {
            for isImage in [false, true] {
                var rows = try Self.rows(
                    rowHeights: [8000, 20000, 20000, 20000], spanStart: 0, spanCount: 4,
                    span: Self.spanWithObject(at: 0, height: 45000, wrap: .topAndBottom),
                    lines: [1, 1, 1, 1]
                )
                if isImage {
                    rows[0] = Self.replacingShapesWithImages(in: rows[0])
                }
                var remaining = rows[...]
                var pieces: [HwpTableCellFrame] = []
                while !remaining.isEmpty, pieces.count < 10 {
                    let fill = HwpTableSplitter.forcedPageEndFill(rows: remaining, remaining: 200)
                    pieces.append(contentsOf: fill.segment.flatMap(\.cells).filter { $0.column == 0 })
                    remaining = remaining.dropFirst(fill.consumed)
                    if !fill.replacements.isEmpty {
                        remaining = (fill.replacements
                            + remaining.dropFirst(fill.replacements.count))[...]
                    }
                }
                let label = isImage ? "그림" : "도형"
                expect(pieces[0].shapes.count + pieces[0].images.count)
                    .to(equal(0), description: label)
                expect(pieces[1].shapes.count + pieces[1].images.count)
                    .to(equal(1), description: label)
                if isImage {
                    // 450pt 그림이 200 + 200 + 50으로 빠짐없이 이어진다.
                    let heights = pieces.flatMap(\.images).map(\.visibleRect.height)
                    expect(heights.reduce(0, +)).to(beCloseTo(450, within: 1), description: label)
                    expect(heights.count).to(equal(3), description: label)
                } else {
                    expect(pieces.flatMap(\.shapes).count).to(equal(1), description: label)
                }
            }
        }

        // MARK: 도우미

        private static func paragraphs(_ count: Int) -> [CoreHwp.HwpParagraph] {
            (0 ..< count).compactMap { try? HwpSynthetic.textParagraph("줄 \($0)") }
        }

        /// 글자처럼 취급 도형 하나만 담은 문단
        private static func objectParagraph(height: UInt32) -> CoreHwp.HwpParagraph {
            var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            paragraph.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 5000, height: height)),
            ]
            return paragraph
        }

        /// 글 세 줄 가운데 `position`번째 문단에 떠 있는 도형을 붙인 것
        private static func spanWithObject(
            at position: Int, height: UInt32, wrap: CoreHwp.HwpCommonCtrlTextWrap
        ) throws -> [CoreHwp.HwpParagraph] {
            var shape = HwpSynthetic.floatingShapeObject(width: 5000, height: height, textWrap: wrap)
            shape.commonCtrlProperty.propertyInfo.restrictInPage = true
            var paragraphs = paragraphs(3)
            paragraphs[position].ctrlHeaderArray = [.genShapeObject(shape)]
            return paragraphs
        }

        /// 첫 칸의 도형을 같은 자리의 그림으로 바꾼 행
        private static func replacingShapesWithImages(in row: HwpTableRowFrame) -> HwpTableRowFrame {
            let cells = row.cells.map { cell in
                HwpTableCellFrame(
                    cellFrame: cell.cellFrame, row: cell.row, column: cell.column,
                    rowSpan: cell.rowSpan, columnSpan: cell.columnSpan,
                    paragraphs: cell.paragraphs, borders: cell.borders, fillColor: cell.fillColor,
                    images: cell.shapes.map {
                        HwpCellImage(
                            rect: $0.rect, binItemId: 1, style: nil, sourceOrder: $0.sourceOrder,
                            controlInstanceId: 1
                        )
                    }
                )
                .withContentPlacement(cell.contentPlacement)
            }
            return HwpTableRowFrame(rowFrame: row.rowFrame, cells: cells)
        }

        private static func span(in rows: [HwpTableRowFrame]) -> HwpTableCellFrame? {
            rows.flatMap(\.cells).first { $0.rowSpan > 1 }
        }

        /// 왼쪽 열이 `spanStart`부터 `spanCount`행을 병합하고 오른쪽 열은 행마다 글 `lines`줄인 표의 행들
        private static func rows(
            rowHeights: [UInt32], spanStart: Int, spanCount: Int,
            span: [CoreHwp.HwpParagraph], lines: [Int]
        ) throws -> [HwpTableRowFrame] {
            var table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: rowHeights,
                cellParagraphs: rowHeights.indices.map { row in
                    [row == spanStart ? span : paragraphs(1), paragraphs(lines[row])]
                }
            )
            table.cellArray[spanStart * 2].header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 0, rowAddress: UInt16(spanStart), rowSpan: UInt16(spanCount),
                width: 20000,
                height: rowHeights[spanStart ..< spanStart + spanCount].reduce(0, +)
            )
            for row in (spanStart + 1 ..< spanStart + spanCount).reversed() {
                table.cellArray.remove(at: row * 2)
            }
            return try rows(table)
        }

        private static func rows(_ table: CoreHwp.HwpTable) throws -> [HwpTableRowFrame] {
            try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows
        }

        /// 쪽 끝이 앞 행과 병합 칸에 가려진 행 사이의 셀 간격에 걸리면 앞 행에서 끝낸다 — 가려진 행을 거기서
        /// 가르면 높이가 음수인 행이 생긴다.
        func testPageEndInTheGapAboveACoveredRow() throws {
            var table = try HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [3000, 30000],
                cellParagraphs: [[try TablePageBreakSupport.lines("줄", 1)], [try TablePageBreakSupport.lines("빈", 1)]]
            )
            table.cellArray[0].header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 0, rowAddress: 0, rowSpan: 2, width: 20000, height: 33000
            )
            // 첫 행의 높이는 둘째 열의 한 행짜리 칸이 정하고, 둘째 행에서 시작하는 칸은 없다.
            table.cellArray[1].header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 1, rowAddress: 0, width: 20000, height: 3000
            )
            table.tableProperty.columnCount = 2
            table.tableProperty.cellSpacing = 500
            let rows = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows
            let top = rows[0].rowFrame.minY
            let first = rows[0].rowFrame.maxY - top
            expect(rows[1].cells).to(beEmpty())
            expect(rows[1].rowFrame.minY - top).to(beCloseTo(first + 5, within: 0.01))
            for room in [first + 2, first + 5, first + 7] {
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: room)
                )
                let label = "\(room)"
                expect(fill.segment.allSatisfy { $0.rowFrame.height > 0 })
                    .to(beTrue(), description: label)
                expect(fill.segment.last?.rowFrame.maxY)
                    .to(beCloseTo(top + room, within: 0.01), description: label)
                expect(fill.replacements.allSatisfy { $0.rowFrame.height > 0 })
                    .to(beTrue(), description: label)
            }
        }
    }
#endif
