import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 문서의 몫·조각 상한·쪽 상한에 걸려 중간에서 그치는 표.
    final class HwpTableTruncationTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 쪽보다 큰 그림은 조각마다 잘려 두 조각에 모두 실린다 — 그림도 문서의 몫에서 뗀다 (PR 리뷰). 칸만 세면 그림
        /// 수천 개를 겹쳐 둔 칸 하나가 쪽마다 그 그림들을 모두 다시 만든다.
        func testImagesSlicedAcrossFragmentsSpendTheCellBudget() async throws {
            let imageCount = 20
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                for (mode, spans) in [(UInt32(1), false), (2, false), (2, true)] {
                    let anchor = try Self.paragraph(imageCount: imageCount, height: 150_000)
                    let host = try Support.host(
                        rowHeights: spans ? [20000, 130_000] : [150_000],
                        cells: [[anchor]] + (spans ? [Support.lines("행", 1)] : []),
                        pageBreakProperty: mode, textWrap: wrap
                    ) { table in
                        guard spans else { return }
                        table.cellArray[0].header.cellProperty = CoreHwp.HwpTableCellProperty(
                            columnAddress: 0, rowAddress: 0, rowSpan: 2, width: 5000, height: 150_000
                        )
                        table.cellArray[1].header.cellProperty = CoreHwp.HwpTableCellProperty(
                            columnAddress: 1, rowAddress: 1, width: 5000, height: 130_000
                        )
                        table.tableProperty.columnCount = 2
                    }
                    func imageCounts(budget: Int) async throws -> [Int] {
                        let paginator = FloatingTablePrecedesTextSupport.paginator(
                            pageHeight: 30000, bodyParagraphs: [host]
                        )
                        await paginator.overrideTableBudget(.init(continuedCells: budget))
                        return try await Self.pages(of: paginator).map { page in
                            Support.tables(on: page).flatMap(\.table.rows).flatMap(\.cells)
                                .map(\.images.count).reduce(0, +)
                        }
                    }
                    let label = "\(wrap), 나눔 \(mode), 병합 \(spans)"
                    let whole = try await imageCounts(budget: 1000)
                    expect(whole.filter { $0 == imageCount }.count)
                        .to(beGreaterThan(4), description: label)
                    let limited = try await imageCounts(budget: 1 + imageCount)
                    expect(limited.reduce(0, +))
                        .to(beLessThanOrEqualTo(3 * imageCount), description: label)
                }
            }
        }

        /// 마지막 쪽이나 마지막 조각에서 각주까지는 못 싣는 행이 있으면 그 앞 행까지는 모두 그린다 (PR 리뷰) — 안 그릴
        /// 행의 각주 자리를 비우느라 그 앞 행까지 잃지 않는다.
        func testRowsBeforeAnUndrawnNoteAreKeptWhenTheTableIsCutShort() async throws {
            for columns in 1 ... 2 {
                // 각주가 없으면 한 쪽에 꼭 들어가는 행 수
                let full = try await Self.pages(
                    columns: columns, rowCount: 60, pageCap: 1, segmentCap: 100
                ).flatMap { Support.cellTexts(on: $0) }.count - 1
                for noteLines in [2, 5, 9, 14, 30] {
                    for (pageCap, segmentCap) in [(1, 100), (50, columns)] {
                        // 마지막 행이나 그 앞 행에만 긴 각주가 있다.
                        for noted in [full - 1, full - 2] {
                            let pages = try await Self.pages(
                                columns: columns, rowCount: full, noted: noted, noteLines: noteLines,
                                pageCap: pageCap, segmentCap: segmentCap
                            )
                            let label = "\(columns)단, \(noted)행에 각주 \(noteLines)줄, "
                                + "상한 \(pageCap)쪽 \(segmentCap)조각"
                            let rows = Set(pages.flatMap { Support.cellTexts(on: $0) }).count
                            expect(rows).to(beGreaterThanOrEqualTo(noted), description: label)
                            expect(pages.flatMap { Support.notes(on: $0) }.isEmpty)
                                .to(equal(rows <= noted), description: label)
                            Self.expectNotesBelowTables(pages, label)
                        }
                    }
                }
            }
        }

        /// 한 조각만 더 낼 수 있는 표가 각주 때문에 이 단에 다 안 들어가도, 뒤 단에서 시작하면 각주와 함께 다 들어가면
        /// 거기서 그린다 (PR 리뷰) — 이 단의 남은 자리가 좁다고 각주가 있는 행을 버리지 않는다.
        func testALimitedTableStartsInTheColumnThatHoldsItsNotes() async throws {
            var movedCount = 0
            for fillerCount in 0 ... 12 {
                for noteLines in 0 ... 4 {
                    var rows = try Support.lines("행", 3).map { [$0] }
                    if noteLines > 0 {
                        rows[2] = [try Support.noted(rows[2][0], lineCount: noteLines)]
                    }
                    let host = try Support.host(rowHeights: [3000, 3000, 3000], cells: rows)
                    let paginator = FloatingTablePrecedesTextSupport.paginator(
                        columns: 2, pageHeight: 30000,
                        bodyParagraphs: try Support.lines("본문", fillerCount) + [host]
                    )
                    await paginator.overrideMaximumTableSegments(1)
                    let pages = try await Self.pages(of: paginator)
                    let texts = pages.flatMap { Support.cellTexts(on: $0) }
                    // 각주가 없어도 한 조각에 다 안 들어가면 그 단에서 그친다.
                    if noteLines == 0, texts.count < 3 {
                        break
                    }
                    let label = "앞 본문 \(fillerCount)줄, 각주 \(noteLines)줄"
                    expect(texts).to(equal(["행 0", "행 1", "행 2"]), description: label)
                    expect(pages.flatMap { Support.notes(on: $0) }.isEmpty)
                        .to(equal(noteLines == 0), description: label)
                    Self.expectNotesBelowTables(pages, label)
                    let page = try XCTUnwrap(pages.first)
                    movedCount += Support.tables(on: page).contains {
                        fillerCount > 0 && $0.frame.minX > page.size.width / 2
                    } ? 1 : 0
                }
            }
            expect(movedCount) > 4
        }

        /// 각주 자리를 다 비우고는 첫 행도 못 놓을 때도 같다 — 자를 자리가 없는 첫 행을 강제로 자르지 않는다.
        func testAnUncuttableFirstRowIsKeptWhenTheTableIsCutShort() async throws {
            for (pageCap, segmentCap) in [(1, 100), (50, 1)] {
                var tall = try HwpSynthetic.textParagraph("행 0")
                tall.ctrlHeaderArray = [.genShapeObject(HwpSynthetic.inlinePictureObject(
                    width: 3000, height: 15000, binItemId: 1
                ))]
                let host = try Support.host(rowHeights: [16000, 3000], cells: [
                    [tall], [Support.noted(HwpSynthetic.textParagraph("행 1"), lineCount: 30)],
                ])
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: [host]
                )
                await paginator.overrideMaximumPages(pageCap)
                await paginator.overrideMaximumTableSegments(segmentCap)
                let pages = try await Self.pages(of: paginator)
                let label = "상한 \(pageCap)쪽 \(segmentCap)조각"
                let cells = pages.flatMap { Support.tables(on: $0) }.flatMap(\.table.rows).flatMap(\.cells)
                expect(cells.map(\.row)).to(equal([0]), description: label)
                expect(cells.first?.cellFrame.height).to(beGreaterThanOrEqualTo(160), description: label)
                expect(pages.flatMap { Support.notes(on: $0) }).to(beEmpty(), description: label)
            }
        }

        /// 뒤 단을 내다볼 때 한도에 안 걸린다고 하면(`mayStop`) 정말 안 걸려야 한다 — 잘려 이어지는 그림도 어림에 넣는다.
        func testSlicedImagesCountTowardTheStopEstimate() async throws {
            let imageCount = 5
            let host = try Support.host(
                rowHeights: [150_000], cells: [[Self.paragraph(imageCount: imageCount, height: 140_000)]]
            )
            let pages = try await Self.pages(of: FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 180_000, bodyParagraphs: [host]
            ))
            let table = try XCTUnwrap(pages.flatMap { Support.tables(on: $0) }.first?.table)
            expect(table.rows.flatMap(\.cells).map(\.images.count)).to(equal([imageCount]))
            for budget in 1 ... 3 * imageCount {
                var limits = HwpTableSegmentLimits(
                    segments: 100, budget: .init(continuedCells: budget), header: [], rows: table.rows
                )
                var rows = HwpTableRows(table.rows)
                while !rows.isEmpty, limits.allows(rows) {
                    let fill = HwpTableSplitter.forcedPageEndFill(rows: rows, remaining: 200)
                    if limits.stops(rows, after: fill) {
                        expect(limits.mayStop(within: 1)).to(beTrue(), description: "몫 \(budget)")
                    }
                    limits.charge(rows, repeatsHeader: false)
                    fill.advance(&rows)
                }
                expect(rows.isEmpty).to(beFalse(), description: "몫 \(budget)")
            }
        }

        // MARK: 도우미

        /// 겹쳐 놓은 그림 `imageCount`개를 단 문단
        private static func paragraph(
            imageCount: Int, height: UInt32
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.textParagraph("그림")
            paragraph.ctrlHeaderArray = (0 ..< imageCount).map { _ in
                var picture = HwpSynthetic.inlinePictureObject(
                    width: 3000, height: height, binItemId: 1
                )
                picture.commonCtrlProperty.propertyInfo.treatAsChar = false
                picture.commonCtrlProperty.propertyInfo.verticalRelativeTo = .paragraph
                picture.commonCtrlProperty.propertyInfo.textWrap = .inFrontOfText
                picture.commonCtrlProperty.propertyInfo.restrictInPage = true
                return .genShapeObject(picture)
            }
            return paragraph
        }

        /// 30pt 행 `rowCount`개짜리 표 하나의 쪽들. `noted`행에 `noteLines`줄짜리 각주가 있다.
        private static func pages(
            columns: Int, rowCount: Int, noted: Int? = nil, noteLines: Int = 1,
            pageCap: Int, segmentCap: Int
        ) async throws -> [HwpPage] {
            let host = try Support.host(
                rowHeights: Array(repeating: 3000, count: rowCount),
                cells: Support.lines("행", rowCount).enumerated().map { row, line in
                    [row == noted ? try Support.noted(line, lineCount: noteLines) : line]
                }
            )
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: columns, pageHeight: 30000, bodyParagraphs: [host]
            )
            await paginator.overrideMaximumPages(pageCap)
            await paginator.overrideMaximumTableSegments(segmentCap)
            return try await pages(of: paginator)
        }

        private static func pages(of paginator: HwpPaginator) async throws -> [HwpPage] {
            var pages: [HwpPage] = []
            while pages.count < 50, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        private static func expectNotesBelowTables(_ pages: [HwpPage], _ label: String) {
            for page in pages {
                let top = Support.notes(on: page).map(\.frame.minY).min() ?? .infinity
                expect(Support.tables(on: page).map(\.frame.maxY).max() ?? 0)
                    .to(beLessThanOrEqualTo(top + 0.5), description: label)
            }
        }
    }
#endif
