@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 문단 경계의 상태에서 이어 조판하면 처음부터 조판한 것과 같은지 본다.
    final class HwpPaginatorCheckpointTests: XCTestCase {
        /// 상태마다 새 조판기로 한 쪽만 이어 조판해 쪽과 **다음 상태**를 견준다. 다음 상태까지
        /// 같으므로 쪽마다 되풀이하면 문서 끝까지 같다는 뜻이 된다.
        func testResumingFromEveryCheckpointReproducesTheNextPage() async throws {
            for id in ["noori", "page-end-line-box", "footnote-endnote", "Column", "multi-section"] {
                let document = try EditedDocument.fixture(id)
                let mode = HwpAbsoluteCachePlacer
                    .detectAbsoluteCacheMode(sections: document.sections)
                let reference = try await document.pagesFromScratch(absoluteCacheMode: mode)
                let run = try await layOut(document, mode: mode)
                expect(LayoutDeepComparison.difference(run.pages, reference.pages))
                    .to(beNil(), description: id)
                expect(run.outline) == reference.outline
                expect(run.unsupported) == reference.unsupported

                for checkpoint in run.checkpoints {
                    let paginator = makePaginator(document, mode: mode)
                    await paginator.resume(
                        from: checkpoint, pages: Array(run.pages.prefix(checkpoint.pageCount))
                    )
                    let advance = try await paginator.advancePage(stop: HwpLayoutStopToken())
                    let expected = Array(
                        reference.pages[checkpoint.pageCount...].prefix(advance.pages.count)
                    )
                    expect(advance.pages.isEmpty) == false
                    expect(LayoutDeepComparison.difference(advance.pages, expected))
                        .to(beNil(), description: "\(id) after \(checkpoint.cursor)")
                    guard let next = advance.checkpoints.last, advance.end == .page else { continue }
                    let twin = try XCTUnwrap(run.checkpoints.last {
                        $0.cursor == next.cursor && $0.pageCount == next.pageCount
                    })
                    expect(LayoutDeepComparison.difference(next, twin, path: "state"))
                        .to(beNil(), description: "\(id) after \(checkpoint.cursor)")
                    expect(next.outlineCount) == twin.outlineCount
                }
            }
        }

        /// 새 저장 프로퍼티가 상태에도 제외 목록에도 없으면 빨개진다 — 빠진 값은 특정 문서의
        /// 특정 자리에서만 어긋나 다른 테스트가 놓치기 쉽다.
        func testEveryStoredPropertyIsCapturedOrDeliberatelyExcluded() throws {
            let document = try EditedDocument.fixture("noori")
            let paginator = makePaginator(document, mode: true)
            let captured: Set = [
                "nextSectionIndex", "nextParagraphIndex", "retriesCursorParagraph",
                "precedingUnsupportedCount", "currentPageGeometry", "currentSectionDef",
                "currentBlocks", "trackChangeParagraphIds", "contentHeightUsed",
                "currentParagraphFirstPlacedPage", "truncatedTableRowLimits",
                "pendingMemoBalloons", "paragraphAnchorTop", "lastPlacedSpacingBottom",
                "currentParagraphMargins", "trailingSpacesBelowLineBox", "tablesPlacedBeforeText",
                "tablesPlacedBeforeTextParagraph", "paragraphLeavingEmptyPage", "chromeRegisteredBeforeText",
                "chromeScannedBefore", "nextLogicalPageNumber", "pendingPageNumber", "pageChrome",
                "band", "currentParagraphContext", "absoluteCachePlacer", "footnoteCoordinator",
                "outlineCollector", "sideCaptions",
            ]
            let excluded: Set = [
                // 입력 — 이어 조판하는 쪽이 다시 준다
                "sections", "index", "fontResolver", "imageStore", "paragraphNumbering",
                "attributeCache", "maximumPages", "maximumTableSegments",
                // 입력에서 만든 도구
                "paintListBuilder", "tableLayout", "textboxLayout", "unsupportedDetector",
                // 결과 — 세션이 갖고 있다
                "cachedPages", "collectedUnsupported", "didFinishPagination",
                // 순수 캐시와 스케줄링
                "measureMemo", "inlineTableFrames", "inlineAnchorCache", "yieldCounter",
                "isComputingPage", "$__lazy_storage_$_endnoteDestinations",
                // 문단 처리가 읽기 전에 다시 정하는 값
                "paragraphEntryFlow", "collectedFootnotesDuringPlacement",
                "inlineControlsPlacedPerFragment", "pendingChromeRegistration", "isInsideCaption",
                "placedSideCaption", "tableBeingPlaced", "hasRegisteredCaptionChrome", "isInsideOmittedRow",
            ]
            let labels = Mirror(reflecting: paginator).children.compactMap(\.label)
                .filter { $0 != "$defaultActor" }
            expect(Set(labels).subtracting(captured).subtracting(excluded)).to(beEmpty())
            expect(captured.union(excluded).subtracting(labels)).to(beEmpty())
        }

        /// 이전 상태가 고친 문단의 함수인지 가르는 규칙.
        func testRetryCheckpointIsInvalidForItsOwnParagraph() async throws {
            let document = try EditedDocument.fixture("noori")
            let run = try await layOut(document, mode: true)
            var checkpoint = try XCTUnwrap(run.checkpoints.first)
            let cursor = checkpoint.cursor
            let next = HwpLayoutCursor(section: cursor.section, paragraph: cursor.paragraph + 1)
            checkpoint.isRetry = false
            expect(checkpoint.isValid(whenChangedFrom: cursor)) == true
            checkpoint.isRetry = true
            expect(checkpoint.isValid(whenChangedFrom: cursor)) == false
            expect(checkpoint.isValid(whenChangedFrom: next)) == true
        }

        func testStoppedPaginatorReturnsWithoutPages() async throws {
            let document = try EditedDocument.fixture("noori")
            let paginator = makePaginator(document, mode: true)
            let stop = HwpLayoutStopToken()
            stop.stop()
            let advance = try await paginator.advancePage(stop: stop)
            expect(advance.pages).to(beEmpty())
            expect(advance.end == .stopped) == true
        }

        private struct Run {
            var pages: [HwpPage] = []
            var checkpoints: [HwpPaginatorCheckpoint] = []
            var outline: [HwpOutlineItem] = []
            var unsupported: [HwpUnsupportedElement] = []
        }

        private func makePaginator(_ document: EditedDocument, mode: Bool) -> HwpPaginator {
            HwpPaginator(
                sections: document.sections, index: document.index,
                fontResolver: .testDeterministic, imageStore: document.imageStore,
                shared: HwpPaginatorSharedInput(absoluteCacheMode: mode)
            )
        }

        private func layOut(_ document: EditedDocument, mode: Bool) async throws -> Run {
            let paginator = makePaginator(document, mode: mode)
            var run = Run()
            var isFinished = false
            while !isFinished {
                let advance = try await paginator.advancePage(stop: HwpLayoutStopToken())
                run.pages += advance.pages
                run.checkpoints += advance.checkpoints
                run.outline += advance.outline
                run.unsupported += advance.unsupported
                isFinished = advance.end == .finished
            }
            return run
        }
    }
#endif
