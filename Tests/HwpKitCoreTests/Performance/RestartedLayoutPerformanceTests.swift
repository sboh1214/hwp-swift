@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 취소로 끊겨 다시 한 조판의 쪽 수는 이미 아는 값이다 (PR 리뷰) — 물을 때마다 쪽을 하나씩 다시 세고 쪽마다 구역을
    /// 모두 더해 진행률을 재면, 다 끝난 문서에서도 쪽 수와 구역 수를 곱한 만큼 든다.
    ///
    /// 기본 (CI): 구역 1,500개 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 4,000개 실측.
    final class RestartedLayoutPerformanceTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        func testCountingPagesOfARestartedLayoutIsConstant() async throws {
            let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
            let count = full ? 4000 : 1500
            let first = try HwpSynthetic.section(
                firstParagraphControls: [.section(HwpSynthetic.sectionDef())],
                bodyParagraphs: [Support.host(
                    rowHeights: [2000, 2000], cells: Support.lines("행", 2).map { [$0] }
                )]
            )
            let plain = HwpSynthetic.section(
                firstParagraphControls: [.section(HwpSynthetic.sectionDef())], bodyParagraphs: []
            )
            let paginator = HwpPaginator(
                sections: [first] + Array(repeating: plain, count: count - 1),
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            // 표를 놓다가 끊는다.
            await paginator.observeCancellationChecks { withUnsafeCurrentTask { $0?.cancel() } }
            let cut = Task { try await paginator.page(at: 0) }
            _ = try? await cut.value
            let isCut = await paginator.isCutShort
            expect(isCut) == true
            await paginator.observeCancellationChecks {}

            let clock = ContinuousClock()
            let start = clock.now
            let total = await paginator.totalPages()
            let laidOut = clock.now
            expect(total) == count
            for _ in 0 ..< 20 {
                let again = await paginator.totalPages()
                expect(again) == total
            }
            func seconds(_ duration: Duration) -> Double {
                Double(duration.components.seconds)
                    + Double(duration.components.attoseconds) / 1e18
            }
            let (layout, recount) = (seconds(laidOut - start), seconds(clock.now - laidOut))
            print(
                "HWP_PERF restarted page count: sections=\(count) "
                    + "layout=\(String(format: "%.3f", layout))s "
                    + "recount=\(String(format: "%.3f", recount))s"
            )
            expect(recount) < (full ? 0.5 : 0.25)
        }
    }
#endif
