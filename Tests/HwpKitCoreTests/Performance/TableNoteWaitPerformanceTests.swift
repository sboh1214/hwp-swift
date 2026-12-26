import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 이어진 각주가 물러나기를 기다리는 표의 비용 (PR 리뷰). 첫 줄이 각주 위의 자리에는 안 들어가고 빈 쪽에는 들어가면 각주가
    /// 이어지는 쪽마다 다시 묻는데, 그때마다 칸의 내용을 모두 훑지 않는다.
    final class TableNoteWaitPerformanceTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        private static let isFull = ProcessInfo.processInfo.environment["HWP_PERF"] != nil

        func testWaitingPagesDoNotRescanTheCell() async throws {
            let paragraphs = Self.isFull ? 20000 : 8000
            let pages = Self.isFull ? 500 : 200
            let waiting = try await Self.elapsed(paragraphs: paragraphs, pages: pages)
            let layout = try await Self.elapsed(paragraphs: paragraphs, pages: 5)
            let notes = try await Self.elapsed(paragraphs: 1, pages: pages)
            print("HWP_PERF note wait: waiting=\(waiting) layout=\(layout) notes=\(notes)")
            // 칸을 놓는 비용과 각주를 놓는 비용의 합 언저리다 — 쪽마다 칸을 다시 훑으면 세 배가 넘는다.
            expect(waiting) < (layout + notes) * 2
        }

        /// 긴 각주 뒤에 첫 줄이 큰 칸을 두고 `pages`쪽까지 조판한 시간 — 표는 그 안에 놓이지 못한다.
        private static func elapsed(paragraphs: Int, pages: Int) async throws -> Duration {
            var cell = try Support.lines("줄", paragraphs)
            cell[0].ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlinePictureObject(
                    width: 3000, height: 14000, binItemId: 1
                )),
            ]
            let paginator = try FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: [
                    Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 12 * pages),
                    HwpSynthetic.pageBreakParagraph("새 쪽"),
                    Support.host(
                        rowHeights: [15000], cells: [cell], textWrap: .topAndBottom
                    ),
                ]
            )
            await paginator.overrideMaximumPages(pages)
            let clock = ContinuousClock()
            let start = clock.now
            let count = await paginator.totalPages()
            let elapsed = clock.now - start
            expect(count) == pages
            let last = try await paginator.page(at: count - 1)
            expect(try Support.tables(on: XCTUnwrap(last)).count) == 0
            return elapsed
        }
    }
#endif
