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
    }
#endif
