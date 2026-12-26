@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 저장된 줄 자리로 여러 쪽에 나누어 놓는 문단을 조판하다가 취소하기.
    final class HwpPaginatorCachedRunCancellationTests: XCTestCase {
        /// 쪽을 확정하다가 취소되면 문단의 남은 조각은 놓지 않는다 (PR 리뷰) — 쪽은 문단 하나 안에서 넘어가, 문단마다
        /// 하는 확인으로는 버려질 조각의 각주와 줄 안 개체를 끝까지 조판한다.
        func testCancelBetweenPagesSkipsTheRemainingRuns() async throws {
            let runCount = 30
            let whole = try Self.paginator(runCount: runCount)
            let pageCount = await whole.totalPages()
            expect(pageCount) >= runCount
            let pages = await whole.cachedPages
            var stopped = 0
            for check in stride(from: 1, through: 120, by: 7) {
                let cut = try Self.paginator(runCount: runCount)
                let counter = CheckCounter(target: check)
                await cut.observeCancellationChecks { counter.check() }
                _ = try? await Task { try await cut.page(at: 100_000) }.value
                guard await cut.isCutShort else { continue }
                let confirmed = await cut.cachedPages
                guard (2 ..< runCount - 2).contains(confirmed.count) else { continue }
                stopped += 1
                // 놓다 만 쪽에 조각 하나까지만 더 놓였다.
                let measured = await cut.footnoteCoordinator.footnoteHeightCache.count
                expect(measured)
                    .to(beLessThanOrEqualTo(confirmed.count + 1), description: "\(check)번째")
                for (index, page) in confirmed {
                    expect(page.blocks == pages[index]?.blocks)
                        .to(beTrue(), description: "\(check)번째, \(index)쪽")
                }
                // 이어서 부르면 처음부터 다시 해 온전히 끝난다.
                let total = await cut.totalPages()
                expect(total).to(equal(pageCount), description: "\(check)번째")
            }
            expect(stopped) >= 3
        }

        /// 컨트롤을 훑다가 취소되면 남은 컨트롤을 하나씩 다시 묻지 않는다 (PR 리뷰) — `for … where`는 그 차례만 거르고 끝까지 돈다.
        func testCancelLeavesTheControlLoops() async throws {
            let controlCount = 2000
            for treatsAsChar in [false, true] {
                var host = try HwpSynthetic.textParagraph("앵커")
                host.ctrlHeaderArray = Array(
                    repeating: HwpSynthetic.bookmarkControl("표식"), count: controlCount
                ) + [.table(HwpSynthetic.placed(
                    HwpSynthetic.table(
                        cellWidth: 10000, rowHeights: [2000],
                        cellParagraphs: [[[try HwpSynthetic.textParagraph("안")]]]
                    ), treatAsChar: treatsAsChar
                ))]
                var stopped = 0
                for target in stride(from: 100, through: controlCount * 4, by: controlCount / 2) {
                    let cut = FloatingTablePrecedesTextSupport.paginator(bodyParagraphs: [host])
                    let counter = CheckCounter(target: target)
                    await cut.observeCancellationChecks { counter.check() }
                    _ = try? await Task { try await cut.page(at: 100_000) }.value
                    guard await cut.isCutShort else { continue }
                    stopped += 1
                    expect(counter.total).to(
                        beLessThan(target + 20), description: "\(treatsAsChar), \(target)번째"
                    )
                }
                expect(stopped).to(beGreaterThan(2), description: "\(treatsAsChar)")
            }
        }

        /// `target`번째 취소 확인에서 조판을 돌리는 태스크를 취소한다.
        private final class CheckCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            private let target: Int

            init(target: Int) {
                self.target = target
            }

            /// 지금까지 확인한 횟수
            var total: Int {
                lock.withLock { count }
            }

            func check() {
                let cancels = lock.withLock {
                    count += 1
                    return count == target
                }
                if cancels {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }

        /// 여러 쪽을 넘기는 글 앞으로 표 뒤에, 쪽마다 한 줄과 각주 하나가 놓이는 저장된 문단
        private static func paginator(runCount: Int) throws -> HwpPaginator {
            var host = try HwpSynthetic.lineSegParagraph(
                "앵커", segments: [(location: 2720, height: 1500)]
            )
            host.ctrlHeaderArray = try TablePageBreakSupport.host(rowCount: 400).ctrlHeaderArray
            var split = try HwpSynthetic.splitParagraphWithNoteMarkers(
                lines: Array(repeating: (characters: 5, marker: true), count: runCount),
                segments: (0 ..< runCount).map {
                    (location: $0 == 0 ? 4820 : 2720, height: 1500, textStart: UInt32($0 * 14))
                }
            )
            split.ctrlHeaderArray = try (0 ..< runCount).map { index in
                .footnote(HwpSynthetic.listControl(ctrlId: .footnote, paragraphs: [
                    try HwpSynthetic.textParagraph("각주 \(index)"),
                ]))
            }
            return HwpPaginator(
                sections: [HwpSynthetic.section(
                    firstParagraphControls: [.section(HwpSynthetic.sectionDef(pageHeight: 30000))],
                    bodyParagraphs: [host, split]
                )],
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
        }
    }
#endif
