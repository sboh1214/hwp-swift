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
                // 각주를 단 쪽까지는 취소 없이 조판한다. 남은 일은 표를 놓을 쪽을 찾아 수백 쪽을 넘기는 것이다.
                _ = try await paginator.page(at: 0)
                let probe = CancellationProbe()
                await paginator.observeCancellationChecks { probe.check() }
                await Self.cancelLayout(of: paginator, atCheck: 5, of: probe)
                let isCut = await paginator.isCutShort
                expect(isCut).to(beTrue(), description: "나눔 \(mode)")
                let stopped = await paginator.cachedPages.count
                // 끊긴 조판은 이어 가지 않는다 — 다시 부르면 놓다 만 표의 행이 빠지지 않는다.
                let total = await paginator.totalPages()
                expect(total).to(beGreaterThan(100), description: "나눔 \(mode)")
                expect(stopped).to(beLessThan(10), description: "나눔 \(mode)")
                let page = try await paginator.page(at: total - 1)
                expect(page.map { Support.cellTexts(on: $0) })
                    .to(equal(["행 0"]), description: "나눔 \(mode)")
            }
        }

        /// 표를 가르다가 취소되면 미뤄 둔 칸 각주를 재지 않는다 (PR 리뷰) — 그 쪽은 버려지는데, 행이 많으면 취소한 뒤에
        /// 각주 수천 개를 조판한다.
        func testCancelInsideATableDropsItsDeferredNotes() async throws {
            typealias Support = TablePageBreakSupport
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: [try Support.host(
                    rowHeights: Array(repeating: 3000, count: 60),
                    cells: Support.lines("행", 60).map { [try Support.noted($0)] }
                )]
            )
            let probe = CancellationProbe()
            await paginator.observeCancellationChecks { probe.check() }
            await Self.cancelLayout(of: paginator, atCheck: 9, of: probe)
            let isCut = await paginator.isCutShort
            expect(isCut) == true
            let drawn = await paginator.cachedPages.count
            expect(drawn) >= 1
            let reserved = await paginator.footnoteReservedHeight
            expect(reserved) == 0
        }

        /// 셀 단위로 나누는 표를 놓을 자리를 찾다가 취소되면 그 표의 칸 각주를 미리 재지 않는다 (PR 리뷰) — 버려질 쪽에
        /// 몇 행이 들어가는지 보려고, 취소한 뒤에 각주 수천 개를 조판한다.
        func testCancelWhileAdvancingDoesNotMeasureCellNotes() async throws {
            typealias Support = TablePageBreakSupport
            func paginator() throws -> HwpPaginator {
                FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: [
                        try Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 2000),
                        try HwpSynthetic.pageBreakParagraph("새 쪽"),
                        try Support.host(
                            rowHeights: [12000],
                            cells: Support.lines("행", 1).map { [try Support.noted($0)] },
                            pageBreakProperty: 1
                        ),
                    ]
                )
            }
            func measuredNotes(_ paginator: HwpPaginator) async -> Int {
                await paginator.footnoteCoordinator.footnoteHeightCache.count
            }
            let cut = try paginator()
            _ = try await cut.page(at: 0)
            let measured = await measuredNotes(cut)
            let probe = CancellationProbe()
            await cut.observeCancellationChecks { probe.check() }
            await Self.cancelLayout(of: cut, atCheck: 5, of: probe)
            let isCut = await cut.isCutShort
            expect(isCut) == true
            let afterCancel = await measuredNotes(cut)
            expect(afterCancel) == measured

            let whole = try paginator()
            _ = await whole.totalPages()
            let afterAll = await measuredNotes(whole)
            expect(afterAll) > measured
        }

        /// 칸이 행 차례로 저장되지 않은 표도 조각을 만들기 전에 각주를 모두 조판해 보지 않는다 (PR 리뷰) — 저장된 분할 지점에서
        /// 갈리는 각주를 찾느라, 취소를 묻기도 전에 각주 수천 개를 조판한다.
        func testCancelBeforeAnUnorderedTableMeasuresNoCellNotes() async throws {
            typealias Support = TablePageBreakSupport
            for mode in [1, 2] as [UInt32] {
                func paginator() throws -> HwpPaginator {
                    let source = try Support.host(
                        rowHeights: Array(repeating: 3000, count: 60),
                        cells: Support.lines("행", 60).map { [try Support.noted($0)] },
                        pageBreakProperty: mode
                    ) { $0.cellArray.reverse() }
                    // 절대 캐시 문서라야 각주가 저장된 분할 지점에서 갈린다.
                    var host = try HwpSynthetic.lineSegParagraph(
                        "", segments: [(location: 1600, height: 1000)]
                    )
                    host.ctrlHeaderArray = source.ctrlHeaderArray
                    let tail = try (1 ... 3).map {
                        try HwpSynthetic.lineSegParagraph(
                            "꼬리 \($0)", segments: [(location: 1600 * Int32($0), height: 1000)]
                        )
                    }
                    return FloatingTablePrecedesTextSupport.paginator(
                        columns: 2, pageHeight: 30000, bodyParagraphs: [host] + tail
                    )
                }
                func measured(_ paginator: HwpPaginator) async -> Int {
                    await paginator.footnoteCoordinator.footnoteHeightCache.count
                }
                let whole = try paginator()
                _ = await whole.totalPages()
                let afterAll = await measured(whole)
                expect(afterAll).to(beGreaterThan(0), description: "나눔 \(mode)")

                // 표를 재는 동안에도 취소를 묻는다 — 여덟 번째가 첫 조각을 만들기 직전이다.
                for check in 1 ... 8 {
                    let cut = try paginator()
                    let probe = CancellationProbe()
                    await cut.observeCancellationChecks { probe.check() }
                    await Self.cancelLayout(of: cut, atCheck: check, of: probe)
                    let isCut = await cut.isCutShort
                    expect(isCut).to(beTrue(), description: "나눔 \(mode), \(check)번째")
                    let afterCancel = await measured(cut)
                    expect(afterCancel).to(equal(0), description: "나눔 \(mode), \(check)번째")
                }
            }
        }

        /// 문단의 표를 놓다가 취소되면 그 문단의 글과 각주는 조판하지 않는다 (PR 리뷰) — 버려질 쪽을 위해 각주 수천 개를
        /// 재게 된다. 글자처럼 취급하는 표는 글줄의 높이를 재면서 조판한다.
        func testCancelInsideATableSkipsTheHostTextAndNotes() async throws {
            typealias Support = TablePageBreakSupport
            for treatAsChar in [false, true] {
                func paginator() throws -> HwpPaginator {
                    var host = try Support.host(
                        rowHeights: Array(repeating: 3000, count: treatAsChar ? 1 : 60),
                        cells: Support.lines("행", treatAsChar ? 1 : 60).map { [$0] }
                    ) { $0.commonCtrlProperty.propertyInfo.treatAsChar = treatAsChar }
                    let table = host.ctrlHeaderArray ?? []
                    let noted = try Support.noted(host, lineCount: 20)
                    host.ctrlHeaderArray = table + (noted.ctrlHeaderArray ?? [])
                    return FloatingTablePrecedesTextSupport.paginator(
                        pageHeight: 30000, bodyParagraphs: [host]
                    )
                }
                func measured(_ paginator: HwpPaginator) async -> Int {
                    await paginator.footnoteCoordinator.footnoteHeightCache.count
                        + paginator.footnoteCoordinator.footnoteBlockHeightCache.count
                }
                let label = "글자처럼 \(treatAsChar)"
                let whole = try paginator()
                _ = await whole.totalPages()
                let afterAll = await measured(whole)
                expect(afterAll).to(beGreaterThan(0), description: label)

                let cut = try paginator()
                let probe = CancellationProbe()
                await cut.observeCancellationChecks { probe.check() }
                await Self.cancelLayout(of: cut, atCheck: treatAsChar ? 5 : 9, of: probe)
                let isCut = await cut.isCutShort
                expect(isCut).to(beTrue(), description: label)
                let afterCancel = await measured(cut)
                expect(afterCancel).to(equal(0), description: label)
            }
        }

        /// 문단에 단 글 앞·뒤로 표 사이에서도, 쪽을 확정하며 기다리는 표의 조각을 꺼내는 사이에서도 취소를 본다
        /// (PR 리뷰) — 표마다 조판이라, 많이 달린 문단에서는 버려질 표를 모두 놓을 때까지 멈추지 못한다. 그렇게
        /// 덜 놓은 쪽은 확정하지 않는다.
        func testCancelBetweenFloatingTablesSkipsTheRest() async throws {
            typealias Support = TablePageBreakSupport
            let tableCount = 6
            var host = try Support.host(rowCount: 26)
            host.ctrlHeaderArray = Array(
                repeating: try XCTUnwrap(host.ctrlHeaderArray?.first), count: tableCount
            )
            let bodyParagraphs = [host]
            func paginator() -> HwpPaginator {
                FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: bodyParagraphs
                )
            }
            let whole = paginator()
            _ = await whole.totalPages()
            let pages = await whole.cachedPages
            expect(pages.count) >= 3
            var waiting: Set<Int> = []
            var stopsInsidePage = false
            for check in 1 ... 60 {
                let cut = paginator()
                let probe = CancellationProbe()
                await cut.observeCancellationChecks { probe.check() }
                await Self.cancelLayout(of: cut, atCheck: check, of: probe)
                guard await cut.isCutShort else { continue }
                let carries = await cut.floatingTableCarries
                let confirmed = await cut.cachedPages
                if confirmed.isEmpty {
                    waiting.insert(carries.count)
                } else {
                    stopsInsidePage = stopsInsidePage || Set(carries.map(\.rowLimit)).count > 1
                }
                for (index, page) in confirmed {
                    expect(page.blocks == pages[index]?.blocks)
                        .to(beTrue(), description: "\(check)번째, \(index)쪽")
                }
            }
            expect(waiting).to(contain(Array(1 ..< tableCount)))
            expect(stopsInsidePage) == true
        }

        /// 끊긴 조판을 다시 하는 동안에도 이미 낸 것은 줄지 않는다 (PR 리뷰) — 탐색 목록은 낸 목록의 뒤에 이어지고
        /// 진행률은 되돌아가지 않으며, 다시 하는 조판이 앞 조판을 넘어서면 그만큼 나아간다.
        func testRestartedLayoutNeverTakesBackWhatWasReported() async throws {
            let (paginator, probe, _) = try await Self.paginatorCutInsideATable()
            let reported = await paginator.outline().map(\.title)
            let progress = await paginator.progressEstimate()
            expect(reported) == ["앞 0", "앞 1"]
            // 다시 하는 조판을 첫 문단에서 또 끊는다 — 낸 것이 아직 없다.
            await Self.cancelLayout(of: paginator, atCheck: 1, of: probe)
            expect(probe.count) >= 1
            let resumed = await paginator.outline().map(\.title)
            expect(resumed) == reported
            let resumedProgress = await paginator.progressEstimate()
            expect(resumedProgress) == progress
            _ = await paginator.totalPages()
            let finished = await paginator.outline().map(\.title)
            expect(finished) == ["앞 0", "앞 1", "뒤"]
            let finishedProgress = await paginator.progressEstimate()
            expect(finishedProgress) == 1
        }

        /// 다시 하던 조판까지 거듭 끊겨도 조판은 하나만 더 든다 (PR 리뷰) — 끊길 때마다 이으면 문서 하나에 쪽을 든
        /// 조판이 취소 수만큼 쌓인다.
        func testRepeatedCancellationKeepsOneRestartedLayout() async throws {
            let (paginator, probe, cutAt) = try await Self.paginatorCutInsideATable()
            for round in 0 ..< 3 {
                await Self.cancelLayout(of: paginator, atCheck: cutAt, of: probe)
                expect(probe.count).to(beGreaterThanOrEqualTo(cutAt), description: "\(round)")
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

        /// 표를 놓다 끊긴 문단의 뒤 컨트롤은 보고하지 않는다 (PR 리뷰) — 표가 끝나기 전의 쪽으로 보고하면 다시 한
        /// 조판의 올바른 보고가 같은 개수라 그 틀린 보고에 밀린다.
        func testUnsupportedElementsAfterACutTableAreLeftToTheRestart() async throws {
            typealias Support = TablePageBreakSupport
            // 앞의 것은 글줄 앞에, 뒤의 것은 그림과 같은 차례(글줄 뒤)에 놓는 표다.
            for verticalOffset in [Int32(0), 100] {
                func paginator() throws -> HwpPaginator {
                    var host = try Support.host(
                        rowHeights: Array(repeating: 3000, count: 60),
                        cells: Support.lines("행", 60).map { [$0] }, verticalOffset: verticalOffset
                    )
                    host.ctrlHeaderArray?.append(.genShapeObject(HwpSynthetic.inlinePictureObject(
                        width: 5000, height: 2000, binItemId: 7
                    )))
                    return FloatingTablePrecedesTextSupport.paginator(
                        pageHeight: 30000, bodyParagraphs: [host]
                    )
                }
                let whole = try paginator()
                let pageCount = await whole.totalPages()
                let expected = await whole.unsupportedElements()
                expect(pageCount) > 5
                expect(expected.map(\.page)) == [pageCount]

                let cut = try paginator()
                let probe = CancellationProbe()
                await cut.observeCancellationChecks { probe.check() }
                await Self.cancelLayout(of: cut, atCheck: 6, of: probe)
                let isCut = await cut.isCutShort
                expect(isCut) == true
                let reported = await cut.unsupportedElements()
                expect(reported).to(beEmpty(), description: "\(verticalOffset)")
                _ = await cut.totalPages()
                let finished = await cut.unsupportedElements()
                expect(finished).to(equal(expected), description: "\(verticalOffset)")
            }
        }

        // MARK: 헬퍼

        /// 조판 도중의 취소 확인을 세고, 정한 번째에서 그 조판을 돌리는 태스크를 취소한다 — 시간에 기대면 기기가
        /// 느리거나 바쁠 때 엉뚱한 자리에서 끊긴다 (PR 리뷰).
        private final class CancellationProbe: @unchecked Sendable {
            private let lock = NSLock()
            private var checks = 0
            private var target: Int?

            /// `cancel(at:)` 뒤로 확인한 횟수
            var count: Int {
                lock.withLock { checks }
            }

            func cancel(at check: Int) {
                lock.withLock { (checks, target) = (0, check) }
            }

            /// 더는 취소하지 않는다. 센 횟수는 남는다.
            func stop() {
                lock.withLock { target = nil }
            }

            func check() {
                let cancels = lock.withLock {
                    checks += 1
                    return checks == target
                }
                guard cancels else { return }
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }

        /// 여러 쪽을 넘기는 각주, 책갈피가 있는 두 쪽, 각주가 끝나야 들어가는 표, 책갈피 하나가 차례로 있는 문서를
        /// 조판하다가 표의 자리를 찾는 동안 끊은 paginator와, 처음부터 세어 몇 번째 확인에서 끊었는지.
        private static func paginatorCutInsideATable() async throws
            -> (paginator: HwpPaginator, probe: CancellationProbe, cutAt: Int)
        {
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
            let probe = CancellationProbe()
            await paginator.observeCancellationChecks { probe.check() }
            _ = try await paginator.page(at: 2)
            let placed = probe.count
            await cancelLayout(of: paginator, atCheck: 20, of: probe)
            let isCut = await paginator.isCutShort
            expect(isCut) == true
            return (paginator, probe, placed + 20)
        }

        /// 문서 끝까지 조판하다가 지금부터 `check`번째 취소 확인에서 취소한다.
        private static func cancelLayout(
            of paginator: HwpPaginator, atCheck check: Int, of probe: CancellationProbe
        ) async {
            probe.cancel(at: check)
            let task = Task { try await paginator.page(at: 100_000) }
            _ = try? await task.value
            probe.stop()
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
