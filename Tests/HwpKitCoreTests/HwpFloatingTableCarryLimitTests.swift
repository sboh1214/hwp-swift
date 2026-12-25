import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝을 넘는 글 앞·뒤로 표의 상한 자리 — 단을 거의 다 채우는 반복 제목, 조각·쪽 상한에서 버려지는 행,
    /// 본문보다 큰 각주 예약.
    final class HwpFloatingTableCarryLimitTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 반복 제목 한 행 + 본문 행들. 본문 행마다 책갈피 `BM행`이 첫 문단에 있다.
        private static func headed(
            header: CoreHwp.HWPUNIT, rowHeights: [CoreHwp.HWPUNIT], lineCounts: [Int],
            verticalRelativeTo: CoreHwp.HwpCommonCtrlVerticalRelativeTo = .paragraph
        ) throws -> CoreHwp.HwpParagraph {
            try Support.host(
                rowHeights: [header] + rowHeights,
                cells: [[try HwpSynthetic.textParagraph("제목")]]
                    + lineCounts.enumerated().map { row, count in
                        var lines = try Support.lines("행 \(row) 줄", count)
                        lines[0].ctrlHeaderArray = [HwpSynthetic.bookmarkControl("BM\(row)")]
                        return lines
                    },
                headerRowCount: 1, textWrap: .inFrontOfText,
                verticalRelativeTo: verticalRelativeTo
            )
        }

        private static func bodyTexts(on page: HwpPage) -> [String] {
            Support.cellTexts(on: page).filter { $0 != "제목" }
        }

        // MARK: 반복 제목

        /// 반복 제목 뒤에 남는 자리가 0.04pt면 그 조각에는 제목을 되풀이하지 않는다 — 되풀이하면 줄이 다 나간
        /// 행의 남은 높이가 쪽마다 0.04pt씩 줄어 쪽이 폭주한다.
        func testHeaderIsNotRepeatedWhenTheBodyBarelyAdvances() async throws {
            // 본문 200.8pt − 바깥 여백 5.66 = 195.14pt
            let pages = try await Support.pages(bodyParagraphs: [
                try Self.headed(header: 19510, rowHeights: [50000, 3000], lineCounts: [1, 1]),
            ])
            expect(pages.count) <= 6
            expect(pages.flatMap(Self.bodyTexts)).to(equal(["행 0 줄 0", "행 1 줄 0"]))
        }

        /// 한 줄이라도 들어가면 조각마다 제목을 되풀이한다 (한글 12.30 실측: 단을 거의 다 채우는 제목).
        func testHeaderIsRepeatedWhileALineFits() async throws {
            let pages = try await Support.pages(columns: 4, bodyParagraphs: [
                try Self.headed(header: 17400, rowHeights: [5300], lineCounts: [5]),
            ])
            // 첫 단은 앞 문단만큼 짧아 제목만 놓인다.
            let tables = pages.flatMap { Support.tables(on: $0) }.dropFirst()
            expect(tables.count) == 5
            for (index, table) in tables.enumerated() {
                expect(table.table.rows.flatMap(\.cells).flatMap(\.paragraphs)
                    .map(\.attributedString.string)).to(equal(["제목", "행 0 줄 \(index)"]))
            }
        }

        // MARK: 상한

        /// 조각·쪽 상한을 걸고 조판해, 그려진 칸 글에 든 행과 탐색 목록의 책갈피를 돌려준다.
        private static func drawnAndListed(
            _ host: CoreHwp.HwpParagraph, before: [CoreHwp.HwpParagraph] = [],
            segments: Int? = nil, pages: Int? = nil, columns: Int = 1
        ) async throws -> (drawn: [String], listed: [String]) {
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: columns, pageHeight: 30000, bodyParagraphs: before + [host]
            )
            if let segments {
                await paginator.overrideMaximumTableSegments(segments)
            }
            if let pages {
                await paginator.overrideMaximumPages(pages)
            }
            var drawn: [String] = []
            for index in await 0 ..< paginator.totalPages() {
                let page = try await paginator.page(at: index)
                drawn += page.map(Self.bodyTexts) ?? []
            }
            let marks = drawn.filter { $0.hasSuffix("줄 0") }
                .compactMap { $0.split(separator: " ").dropFirst().first.map { "BM\($0)" } }
            return await (marks, paginator.outline().map(\.title))
        }

        /// 반복 제목이 단의 대부분이면 조각마다 몇 줄씩만 나가므로, 높이로 어림한 조각 수보다 훨씬 많이 든다.
        /// 상한에 걸려 안 그린 마지막 행의 책갈피는 목록에 없다.
        func testSegmentCapCountsTheRoomLeftByTheRepeatedHeader() async throws {
            let host = try Self.headed(
                header: 16000, rowHeights: [40000, 3000], lineCounts: [24, 1]
            )
            let capped = try await Self.drawnAndListed(host, segments: 10)
            expect(capped.drawn).to(equal(["BM0"]))
            expect(capped.listed).to(equal(capped.drawn))
            let whole = try await Self.drawnAndListed(host)
            expect(whole.drawn).to(equal(["BM0", "BM1"]))
            expect(whole.listed).to(equal(whole.drawn))
        }

        /// 문서 쪽 상한에서 버려지는 조각의 책갈피도 목록에 없다 — 쪽은 앵커 문단의 쪽으로 보고되므로 쪽
        /// 번호로는 걸러지지 않는다.
        func testPageCapHidesBookmarksOfDiscardedFragments() async throws {
            for (reference, columns, cap) in [
                (CoreHwp.HwpCommonCtrlVerticalRelativeTo.page, 1, 1), (.page, 2, 2),
                (.paragraph, 1, 2), (.paragraph, 2, 1),
            ] {
                let host = try Self.headed(
                    header: 3000, rowHeights: Array(repeating: 3000, count: 30),
                    lineCounts: Array(repeating: 1, count: 30), verticalRelativeTo: reference
                )
                let label = "\(reference), \(columns)단, \(cap)쪽"
                let result = try await Self.drawnAndListed(host, pages: cap, columns: columns)
                expect(result.drawn.count).to(beGreaterThan(3), description: label)
                expect(result.drawn.count).to(beLessThan(30), description: label)
                expect(result.listed).to(equal(result.drawn), description: label)
            }
        }

        /// 칸 여백은 이어지는 조각마다 다시 드니, 여백이 크면 조각마다 한 줄씩만 나간다 — 40줄이면 40조각이라
        /// 표 높이(단의 다섯 배쯤)로 어림한 수보다 훨씬 많다.
        func testSegmentCapCountsTheCellMarginsOfEveryPiece() async throws {
            let cells = try (0 ..< 2).map { row in
                var lines = try Support.lines("행 \(row) 줄", row == 0 ? 40 : 1)
                lines[0].ctrlHeaderArray = [HwpSynthetic.bookmarkControl("BM\(row)")]
                return lines
            }
            var host = try Support.host(
                rowHeights: [1000, 3000], cells: cells, textWrap: .inFrontOfText
            )
            guard case var .table(table)? = host.ctrlHeaderArray?.first else {
                return fail("표 컨트롤이 없다")
            }
            table.tableProperty.topInnerMargin = 9000
            table.tableProperty.bottomInnerMargin = 9000
            host.ctrlHeaderArray = [.table(table)]
            let result = try await Self.drawnAndListed(host, segments: 30)
            expect(result.drawn).to(equal(["BM0"]))
            expect(result.listed).to(equal(result.drawn))
        }

        /// 상한에 걸린 마지막 조각도 병합 칸을 쪽 끝에서 가른다 — 뒤 행을 먼저 버리면 병합 칸이 넘치는 줄
        /// 모르고 조각 밖까지 그린다.
        func testLastAllowedFragmentCutsItsSpanningCell() async throws {
            let host = try Support.host(
                rowHeights: [3000, 3000, 3000], cells: try Support.lines("행", 3).map { [$0] },
                textWrap: .inFrontOfText
            ) { table in
                var span = table.cellArray[0]
                span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                    columnAddress: 1, rowAddress: 0, rowSpan: 3, width: 10000, height: 9000
                )
                table.cellArray.insert(span, at: 1)
                table.tableProperty.columnCount = 2
            }
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: try Support.lines("앞", 9) + [host]
            )
            await paginator.overrideMaximumTableSegments(1)
            var fragments: [HwpTableFrame] = []
            for index in await 0 ..< paginator.totalPages() {
                let page = try await paginator.page(at: index)
                fragments += page.map { Support.tables(on: $0).map(\.table) } ?? []
            }
            expect(fragments.count) == 1
            let fragment = try XCTUnwrap(fragments.first)
            expect(fragment.rows.flatMap(\.cells).contains { $0.rowSpan == 3 }) == true
            for cell in fragment.rows.flatMap(\.cells) {
                expect(cell.cellFrame.maxY) <= fragment.outerFrame.maxY + 0.01
            }
        }

        /// 제목 행에서 본문까지 뻗은 병합 칸이 쪽보다 크면 제목 묶음을 옮길 자리가 없다 — 보통 행처럼 쪽 끝에서
        /// 가르고 병합 칸도 함께 가른다.
        func testHeaderSpanTallerThanAPageIsCutAtThePageEnd() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText, .topAndBottom] {
                let host = try Support.host(
                    rowHeights: [6000, 8000, 8000, 5000],
                    cells: try Support.lines("행", 4).map { [$0] }, headerRowCount: 1, textWrap: wrap
                ) { table in
                    var span = table.cellArray[0]
                    span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: 1, rowAddress: 0, rowSpan: 4, width: 10000, height: 27000
                    )
                    table.cellArray.insert(span, at: 1)
                    table.tableProperty.columnCount = 2
                }
                let pages = try await Support.pages(bodyParagraphs: [host])
                let fragments = pages.flatMap { Support.tables(on: $0) }.map(\.table)
                expect(fragments.count).to(equal(2), description: "\(wrap)")
                for fragment in fragments {
                    let cells = fragment.rows.flatMap(\.cells)
                    expect(cells.contains { $0.rowSpan > 1 }).to(beTrue(), description: "\(wrap)")
                    expect(cells.map(\.cellFrame.maxY).max()).to(
                        beCloseTo(fragment.outerFrame.height, within: 0.01), description: "\(wrap)"
                    )
                }
            }
        }

        /// 남은 자리에 꼭 맞는 병합 묶음은 셀 단위 나눔에서 통째로 놓인다 — 첫 행의 병합 칸이 자리를 채웠다고
        /// 거기서 끝내면 가려진 행의 옆 칸만 다음 쪽으로 간다.
        func testSpanGroupThatExactlyFitsStaysTogether() throws {
            let host = try Support.host(rowHeights: [3000, 3000, 3000], cells: try Support.lines(
                "행", 3
            ).map { [$0] }, pageBreakProperty: 1, textWrap: .inFrontOfText) { table in
                var span = table.cellArray[0]
                span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                    columnAddress: 1, rowAddress: 0, rowSpan: 2, width: 10000, height: 6000
                )
                table.cellArray.insert(span, at: 1)
                table.tableProperty.columnCount = 2
            }
            guard case let .table(table)? = host.ctrlHeaderArray?.first else {
                return fail("표 컨트롤이 없다")
            }
            let frame = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get()
            let column = CGRect(x: 0, y: 0, width: 400, height: 200)
            var carry = HwpFloatingTableCarry(
                table: table, frame: frame, originX: 0, column: column, startPageIndex: 0,
                fragmentLimit: 10
            )
            let margins = HwpObjectAnchorGeometry.OuterMargins(table.commonCtrlProperty).vertical
            let block = try XCTUnwrap(carry.nextFragment(
                top: 0, in: column, slot: .init(room: 60 + margins)
            ))
            expect(block.frame.height).to(beCloseTo(60, within: 0.01))
            let rest = try XCTUnwrap(carry.nextFragment(top: 0, in: column, slot: .init(room: 200)))
            expect(rest.frame.height).to(beCloseTo(30, within: 0.01))
            expect(carry.isFinished) == true
        }

        /// 앵커 쪽의 긴 각주가 다음 쪽까지 이어지면 상한을 셀 때도 그 쪽의 자리를 줄인다 — 온 쪽으로 세면
        /// 안 그린 행의 책갈피가 목록에 남는다.
        func testPageCapCountsNotesContinuedFromTheAnchorPage() async throws {
            for lineCount in [8, 14, 20] {
                var host = try Self.headed(
                    header: 3000, rowHeights: Array(repeating: 3000, count: 30),
                    lineCounts: Array(repeating: 1, count: 30)
                )
                let noted = try Support.noted(HwpSynthetic.textParagraph("참조"), lineCount: lineCount)
                host.paraHeader = noted.paraHeader
                let result = try await Self.drawnAndListed(host, before: [noted], segments: 2)
                expect(result.drawn.count).to(beGreaterThan(1), description: "\(lineCount)줄")
                expect(result.listed).to(equal(result.drawn), description: "\(lineCount)줄")
            }
        }

        /// 취소된 로드는 조각 수를 끝까지 세지 않고, 세다 만 자리를 표가 잘린 자리로 적지 않는다.
        func testCancelledLoadStopsCountingFragments() async throws {
            let host = try Support.host(rowCount: 60)
            guard case let .table(table)? = host.ctrlHeaderArray?.first else {
                return fail("표 컨트롤이 없다")
            }
            let frame = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get()
            let carry = HwpFloatingTableCarry(
                table: table, frame: frame, originX: 0,
                column: CGRect(x: 0, y: 0, width: 400, height: 200),
                startPageIndex: 0, fragmentLimit: 3
            )
            for cancels in [false, true] {
                let limit = await Task {
                    if cancels {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                    return carry.estimate(
                        slots: [], laterPages: .init(count: 100, columnCount: 1, height: 200)
                    ).rowLimit
                }.value
                expect(limit).to(cancels ? beNil() : beGreaterThan(10))
            }
        }

        // MARK: 먼저 온 각주

        /// 앞 문단의 각주 때문에 뒤 단에 안 들어가는 행·제목 묶음은, 다음 쪽에 통째로 들어가면 자르지 않는다.
        func testRowsTooTallForTheShortenedColumnWaitForTheNextPage() async throws {
            let noted = try Support.noted(HwpSynthetic.textParagraph("참조"), lineCount: 2)
            for (mode, headers, heights) in [
                (UInt32(1), 0, [CoreHwp.HWPUNIT(18000)]), (1, 2, [9000, 9000, 1000]),
                (2, 2, [9000, 9000, 1000]),
            ] {
                let host = try Support.host(
                    rowHeights: heights, cells: heights.indices.map { _ in try Support.lines("줄", 1) },
                    pageBreakProperty: mode, headerRowCount: headers, textWrap: .inFrontOfText
                )
                let pages = try await Support.pages(columns: 2, bodyParagraphs: [noted, host])
                let label = "나눔 \(mode), 제목 \(headers)행"
                expect(pages.map { Support.tables(on: $0).isEmpty }.prefix(2))
                    .to(equal([true, false]), description: label)
                let first = try XCTUnwrap(pages.flatMap { Support.tables(on: $0) }.first)
                expect(first.table.rows.first?.rowFrame.height)
                    .to(beCloseTo(CGFloat(heights[0]) / 100, within: 0.01), description: label)
                expect(first.table.rows.count).to(beGreaterThanOrEqualTo(max(1, headers)))
            }
        }

        // MARK: 큰 각주

        /// 각주 영역은 본문의 절반까지라, 앵커 문단의 각주가 쪽보다 커도 표는 앵커 옆에서 시작해 각주 위까지
        /// 차고 잘게 썰리지 않는다.
        func testTableStaysAboveAFootnoteLargerThanThePage() async throws {
            for (columns, rowCount, expected) in [
                (1, 2, [2]), (2, 2, [2]), (1, 5, [3, 2]), (2, 5, [3, 2]),
            ] {
                var host = try Support.host(
                    rowHeights: Array(repeating: 3000, count: rowCount),
                    cells: try Support.lines("행", rowCount).map { [$0] },
                    textWrap: .inFrontOfText
                )
                host.ctrlHeaderArray = (try Support.noted(
                    HwpSynthetic.textParagraph("각주"), lineCount: 30
                ).ctrlHeaderArray ?? []) + (host.ctrlHeaderArray ?? [])
                let pages = try await Support.pages(columns: columns, bodyParagraphs: [host])
                let label = "\(columns)단 \(rowCount)행"
                expect(pages.flatMap { Support.tables(on: $0) }.map(\.table.rows.count))
                    .to(equal(expected), description: label)
                let anchorPage = try XCTUnwrap(pages.first { Support.texts(on: $0).contains("앵커") })
                expect(Support.tables(on: anchorPage).count).to(equal(1), description: label)
                for page in pages {
                    let noteTop = Support.notes(on: page).map(\.frame.minY).min() ?? .infinity
                    for table in Support.tables(on: page) {
                        expect(table.frame.maxY).to(beLessThanOrEqualTo(noteTop), description: label)
                    }
                }
            }
        }
    }
#endif
