@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 각주가 있는 쪽에 글 앞으로 표를 여럿 놓는 비용은 표 수에 비례해야 한다 (PR 리뷰) — 표마다 각주 영역의 상단을
    /// 묻는데(`HwpPaginator.floatingTableBottom`), 그때마다 쪽의 블록을 모두 다시 재면 표 수의 제곱이 든다.
    ///
    /// 기본 (CI): 표 2,000개 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 8,000개 실측.
    final class FloatingTableNotePerformanceTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        func testPlacingFloatingTablesOnANotedPageIsLinear() async throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let count = full ? 8000 : 2000
            let tables = try XCTUnwrap(try Support.host(
                rowHeights: [500], cells: [Support.lines("행", 1)], textWrap: .inFrontOfText
            ).ctrlHeaderArray)
            // 저장본 줄 캐시가 있는 본문이라야 각주 영역이 본문 글 아래까지 자란다 (절대 캐시 배치).
            let noted = try Support.noted(HwpSynthetic.lineSegParagraph(
                "각주 문단", segments: [(location: 1600, height: 1000)]
            ))
            var host = try HwpSynthetic.lineSegParagraph(
                "앵커", segments: [(location: 3200, height: 1000)]
            )
            host.ctrlHeaderArray = (0 ..< count).flatMap { _ in tables }
            let paginator = FloatingTablePrecedesTextSupport.paginator(bodyParagraphs: [noted, host])
            let clock = ContinuousClock()
            let start = clock.now
            let firstPage = try await paginator.page(at: 0)
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print(
                "HWP_PERF floating tables on a noted page: tables=\(count) "
                    + "time=\(String(format: "%.3f", seconds))s"
            )
            let page = try XCTUnwrap(firstPage)
            expect(page.blocks.filter { $0.kind == .table }.count) == count
            expect(Support.notes(on: page).count) == 1
            expect(seconds) < (full ? 12.0 : 6.0)
        }

        /// 앵커 쪽에서 시작하지 못하는 표마다 쪽의 끝 블록을 다시 재지 않는다 (PR 리뷰) — 이 쪽에 블록을 안 남기는
        /// 표들이라, 큰 표 뒤에서 다시 재면 두 표의 크기를 곱한 만큼 든다.
        func testTablesThatCannotStartDoNotRemeasureTheLastBlock() async throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let count = full ? 4000 : 1000
            let columns = 2000
            let cell = [try HwpSynthetic.textParagraph("")]
            let wide = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 20, rowHeights: [3000],
                    cellParagraphs: [Array(repeating: cell, count: columns)]
                ),
                treatAsChar: false
            )
            let tables = try XCTUnwrap(try Support.host(
                rowHeights: [3000], cells: [Support.lines("행", 1)], textWrap: .inFrontOfText,
                verticalOffset: 70000
            ).ctrlHeaderArray)
            let noted = try Support.noted(HwpSynthetic.lineSegParagraph(
                "각주 문단", segments: [(location: 1600, height: 1000)]
            ))
            var host = try HwpSynthetic.lineSegParagraph(
                "앵커", segments: [(location: 3200, height: 1000)]
            )
            host.ctrlHeaderArray = [.table(wide)] + (0 ..< count).flatMap { _ in tables }
            let paginator = FloatingTablePrecedesTextSupport.paginator(bodyParagraphs: [noted, host])
            let clock = ContinuousClock()
            let start = clock.now
            let pageCount = await paginator.totalPages()
            var pages: [HwpPage] = []
            for index in 0 ..< pageCount {
                let page = try await paginator.page(at: index)
                try pages.append(XCTUnwrap(page))
            }
            let seconds = (clock.now - start) / .seconds(1)
            print(
                "HWP_PERF floating tables after a wide table: tables=\(count) "
                    + "time=\(String(format: "%.3f", seconds))s"
            )
            expect(pages.map { Support.tables(on: $0).count }) == [1, count]
            expect(seconds) < (full ? 8.0 : 4.0)
        }

        /// 뒤 단에서 바로 끝나는 표가 많아도 뒤 쪽까지 기다리는 표들을 다시 훑지 않는다 (PR 리뷰) — 끝난 표마다 대기
        /// 목록 전체를 거르면 두 수의 곱이 든다.
        func testTablesEndingInALaterColumnDoNotRescanTheWaitingOnes() async throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let count = full ? 12000 : 2000
            // 2단 쪽 — 한 행짜리 표가 쪽 높이의 한 배 반이면 둘째 단에서 끝나고, 두 배 반이면 다음 쪽까지 간다.
            func table(height: CoreHwp.HWPUNIT) throws -> [CoreHwp.HwpCtrlId] {
                try XCTUnwrap(try Support.host(
                    rowHeights: [height], cells: [Support.lines("행", 1)], textWrap: .inFrontOfText
                ).ctrlHeaderArray)
            }
            let waiting = try table(height: 50000)
            let ending = try table(height: 30000)
            var host = try HwpSynthetic.textParagraph("앵커")
            host.ctrlHeaderArray = (0 ..< count).flatMap { _ in waiting }
                + (0 ..< count).flatMap { _ in ending }
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: 2, pageHeight: 30000, bodyParagraphs: [host]
            )
            await paginator.overrideTableBudget(.init(floatingFragments: count * 10))
            let clock = ContinuousClock()
            let start = clock.now
            let firstPage = try await paginator.page(at: 0)
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print(
                "HWP_PERF floating tables ending beside waiting ones: tables=\(count * 2) "
                    + "time=\(String(format: "%.3f", seconds))s"
            )
            let page = try XCTUnwrap(firstPage)
            expect(page.blocks.filter { $0.kind == .table }.count) == count * 4
            expect(seconds) < (full ? 25.0 : 12.0)
        }

        /// 쪽보다 훨씬 큰 반복 제목 묶음도 조각마다 남은 제목 행을 모두 훑지 않는다 (PR 리뷰) — 훑으면 쪽 수 × 제목 행
        /// 수가 든다.
        func testOversizedHeaderGroupIsNotRescannedForEveryFragment() async throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let count = full ? 32768 : 8192
            let line = try HwpSynthetic.textParagraph("행")
            let host = try Support.host(
                rowHeights: Array(repeating: 15000, count: count),
                cells: Array(repeating: [line], count: count), headerRowCount: count,
                textWrap: .inFrontOfText
            )
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: [host]
            )
            let clock = ContinuousClock()
            let start = clock.now
            let pageCount = await paginator.totalPages()
            let seconds = (clock.now - start) / .seconds(1)
            print(
                "HWP_PERF oversized floating header: rows=\(count) pages=\(pageCount) "
                    + "time=\(String(format: "%.3f", seconds))s"
            )
            expect(pageCount) > HwpTableLayout.maximumTableSegments - 10
            expect(seconds) < (full ? 40.0 : 20.0)
        }
    }
#endif
