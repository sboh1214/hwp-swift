@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 페이지네이션 취소 응답 — `Task.yield()` 배칭(#73 조각 3)이 취소 관찰을
    /// 늦추지 않음을 고정한다.
    ///
    /// 배칭 전에는 문단마다 양보했으므로 취소가 늦어도 한 문단 안에 관찰됐다.
    /// 배칭 후에는 양보가 `HwpPaginator.yieldBatchSize` 문단마다 한 번인데,
    /// **취소 관찰은 양보가 아니라 `Task.checkCancellation()`이 한다** — 그것은
    /// `processParagraph`가 문단마다 그대로 부른다. 이 스위트가 그 분리를 잠근다.
    ///
    /// `HwpPaginator`가 도는 동안 취소가 관찰되는지를 보는 저장소 최초의 테스트다
    /// (종전에는 `HwpKitNative`의 액터 스모크뿐이었다).
    final class HwpPaginatorCancellationTests: XCTestCase {
        /// 취소하면 `page(at:)`이 `CancellationError`로 끝난다 — 문서 끝까지
        /// 조판하고 나서가 아니라.
        func testCancelDuringPaginationThrowsCancellationError() async throws {
            let paginator = makePaginator(paragraphCount: 4000)

            let task = Task {
                // 마지막 페이지보다 훨씬 뒤 — 취소가 없으면 전량 조판해야 닿는다.
                try await paginator.page(at: 100_000)
            }
            // 조판이 실제로 시작하도록 한 틱 넘긴 뒤 취소한다.
            await Task.yield()
            task.cancel()

            do {
                _ = try await task.value
                fail("취소했는데 CancellationError가 아니라 정상 반환했다")
            } catch is CancellationError {
                // 기대 경로
            } catch {
                fail("CancellationError가 아니라 \(error)")
            }
        }

        /// 취소는 문서를 끝까지 조판하기 전에 관찰된다 — 배칭이 취소를
        /// "문서 끝까지 밀어 버리지" 않음을 페이지 수로 확인한다.
        func testCancelStopsBeforePaginatingWholeDocument() async {
            let paragraphCount = 4000
            let paginator = makePaginator(paragraphCount: paragraphCount)

            let task = Task { try await paginator.page(at: 100_000) }
            await Task.yield()
            task.cancel()
            _ = try? await task.value

            // 전량 조판했다면 문단 수 / 페이지당 줄 수 만큼 페이지가 생긴다.
            let fullDocumentPages = paragraphCount / linesPerPage
            let produced = await paginator.cachedPages.count
            expect(produced) < fullDocumentPages
        }

        /// 취소하지 않으면 같은 문서가 끝까지 조판된다 — 위 두 테스트가
        /// "그냥 아무것도 안 해서" 통과하는 것이 아님을 잠근다.
        func testUncancelledPaginationCompletes() async {
            let paragraphCount = 400
            let paginator = makePaginator(paragraphCount: paragraphCount)
            let totalPages = await paginator.totalPages()
            expect(totalPages) >= paragraphCount / linesPerPage
        }

        /// 이어진 각주가 끝날 때까지 쪽을 넘기는 동안에도 취소를 본다 (PR 리뷰) — 각주만 아니면 들어갈 표를 놓을
        /// 자리를 찾는 반복은 문단 하나 안에서 돌아, 문단마다 하는 확인으로는 각주를 다 실을 때까지 못 멈춘다.
        func testCancelStopsSkippingPagesOfACarriedNote() async throws {
            typealias Support = TablePageBreakSupport
            let clock = ContinuousClock()
            for (mode, headers) in [(UInt32(0), 0), (1, 0), (2, 1)] {
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: [
                        try Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 2000),
                        try HwpSynthetic.pageBreakParagraph("새 쪽"),
                        try Support.host(
                            rowHeights: [12000], cells: [Support.lines("행", 1)],
                            pageBreakProperty: mode, headerRowCount: headers
                        ),
                    ]
                )
                // 각주를 단 쪽까지는 취소 없이 조판한다. 남은 일은 표를 놓을 쪽을 찾아 400쪽을 넘기는 것이고, 이
                // 준비보다 오래 걸린다 — 기기 속도에 매이지 않게 그 시간을 자로 쓴다.
                let start = clock.now
                _ = try await paginator.page(at: 0)
                let setup = clock.now - start
                let task = Task { try await paginator.page(at: 100_000) }
                try await Task.sleep(for: setup / 3)
                let cancelled = clock.now
                task.cancel()
                _ = try? await task.value
                expect(clock.now - cancelled)
                    .to(beLessThan(setup * 0.75), description: "나눔 \(mode)")
                // 끊긴 조판은 이어 가지 않는다 — 다시 부르면 놓다 만 표의 행이 빠지지 않는다.
                let last = await paginator.totalPages() - 1
                let page = try await paginator.page(at: last)
                expect(page.map { Support.cellTexts(on: $0) })
                    .to(equal(["행 0"]), description: "나눔 \(mode)")
            }
        }

        /// 끊긴 조판을 다시 하는 동안에도 이미 낸 것은 줄지 않는다 (PR 리뷰) — 탐색 목록은 낸 목록의 뒤에 이어지고
        /// 진행률은 되돌아가지 않으며, 다시 하는 조판이 앞 조판을 넘어서면 그만큼 나아간다.
        func testRestartedLayoutNeverTakesBackWhatWasReported() async throws {
            let (paginator, setup) = try await Self.paginatorCutInsideATable()
            let reported = await paginator.outline().map(\.title)
            let progress = await paginator.progressEstimate()
            expect(reported) == ["앞 0", "앞 1"]
            // 다시 하는 조판이 첫 문단의 각주를 재는 동안 또 끊는다 — 낸 것이 아직 없다.
            try await Self.cancelLayout(of: paginator, after: setup / 4)
            let resumed = await paginator.outline().map(\.title)
            expect(Array(resumed.prefix(reported.count))) == reported
            let resumedProgress = await paginator.progressEstimate()
            expect(resumedProgress) >= progress
            _ = await paginator.totalPages()
            let finished = await paginator.outline().map(\.title)
            expect(finished) == ["앞 0", "앞 1", "뒤"]
            let finishedProgress = await paginator.progressEstimate()
            expect(finishedProgress) == 1
        }

        /// 다시 하던 조판까지 거듭 끊겨도 조판은 하나만 더 든다 (PR 리뷰) — 끊길 때마다 이으면 문서 하나에 쪽을 든
        /// 조판이 취소 수만큼 쌓인다.
        func testRepeatedCancellationKeepsOneRestartedLayout() async throws {
            let (paginator, setup) = try await Self.paginatorCutInsideATable()
            for round in 0 ..< 2 {
                try await Self.cancelLayout(of: paginator, after: setup * 4 / 3)
                let nested = await paginator.retry?.retry
                expect(nested).to(beNil(), description: "\(round)")
            }
            let last = await paginator.totalPages() - 1
            let isCut = await paginator.retry?.isCutShort
            expect(isCut) == false
            let nested = await paginator.retry?.retry
            expect(nested).to(beNil())
            let page = try await paginator.page(at: last)
            expect(page.map { TablePageBreakSupport.cellTexts(on: $0) }) == ["행 0"]
        }

        // MARK: 헬퍼

        /// 여러 쪽을 넘기는 각주, 책갈피가 있는 두 쪽, 각주가 끝나야 들어가는 표, 책갈피 하나가 차례로 있는 문서를
        /// 조판하다가 표의 자리를 찾는 동안 끊은 paginator와, 책갈피까지 놓는 데 걸린 시간.
        private static func paginatorCutInsideATable() async throws -> (HwpPaginator, Duration) {
            typealias Support = TablePageBreakSupport
            func marked(
                _ name: String, _ paragraph: CoreHwp.HwpParagraph
            ) -> CoreHwp.HwpParagraph {
                var paragraph = paragraph
                paragraph.ctrlHeaderArray = [HwpSynthetic.bookmarkControl(name)]
                return paragraph
            }
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: [
                    try Support.noted(HwpSynthetic.textParagraph("각주"), lineCount: 2000),
                    marked("앞 0", try HwpSynthetic.pageBreakParagraph("앞 0")),
                    marked("앞 1", try HwpSynthetic.pageBreakParagraph("앞 1")),
                    try HwpSynthetic.pageBreakParagraph("새 쪽"),
                    try Support.host(
                        rowHeights: [12000], cells: [Support.lines("행", 1)], pageBreakProperty: 0
                    ),
                    marked("뒤", try HwpSynthetic.textParagraph("뒤")),
                ]
            )
            let clock = ContinuousClock()
            let start = clock.now
            _ = try await paginator.page(at: 2)
            let setup = clock.now - start
            try await cancelLayout(of: paginator, after: setup / 3)
            let isCut = await paginator.isCutShort
            expect(isCut) == true
            return (paginator, setup)
        }

        /// 문서 끝까지 조판하다가 `delay` 뒤에 취소한다.
        private static func cancelLayout(
            of paginator: HwpPaginator, after delay: Duration
        ) async throws {
            let task = Task { try await paginator.page(at: 100_000) }
            try await Task.sleep(for: delay)
            task.cancel()
            _ = try? await task.value
        }

        private let linesPerPage = 34

        private func makePaginator(paragraphCount: Int) -> HwpPaginator {
            let bodyParagraphs = (0 ..< paragraphCount).compactMap { index in
                try? HwpSynthetic.lineSegParagraph(
                    "제\(index)문단 가나다라마바사아자차카타파하 취소 응답 계측 본문",
                    segments: [(
                        location: Int32(2720 + (index % linesPerPage) * 2100),
                        height: 1500
                    )]
                )
            }
            let section = HwpSynthetic.section(
                firstParagraphControls: [.section(HwpSynthetic.sectionDef())],
                bodyParagraphs: bodyParagraphs
            )
            return HwpPaginator(
                sections: [section],
                index: HwpIndex(from: CoreHwp.HwpFile()),
                fontResolver: .testDeterministic
            )
        }
    }
#endif
