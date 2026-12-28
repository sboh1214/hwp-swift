import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 상태의 필드를 **하나씩** 바꿔 본다.
    ///
    /// 문서로 하는 테스트에서는 여러 값이 함께 어긋나 조건 하나가 빠져도 다른 조건이 대신
    /// 걸러 준다. 빠진 조건은 그 값만 다른 문서에서 옛 쪽을 남기므로 여기서 따로 잠근다.
    final class HwpPaginatorStateTests: XCTestCase {
        private typealias Change = (inout HwpPaginatorState) throws -> Void

        /// 이름은 `HwpPaginatorState`의 저장 프로퍼티, 점 뒤는 그 안의 프로퍼티다.
        private let changes: [String: Change] = [
            "pageGeometry": {
                let sectionDef = HwpSynthetic.sectionDef(pageWidth: 30000)
                $0.pageGeometry = HwpPageGeometry.compute(
                    pageDef: sectionDef.pageDef, sectionDef: sectionDef
                )
            },
            "sectionDef": { $0.sectionDef = HwpSynthetic.sectionDef(pageStartNumber: 9) },
            "blocks": { state in
                // 글자는 같고 속성만 다르다 — `AnyHwpBlock`의 `==`는 같다고 한다.
                let block = state.blocks[0]
                let text = NSMutableAttributedString(
                    attributedString: block.attributedString ?? NSAttributedString()
                )
                text.addAttribute(
                    .init("test"), value: 1, range: NSRange(location: 0, length: text.length)
                )
                state.blocks[0] = AnyHwpBlock(
                    frame: block.frame, kind: block.kind, attributedString: text,
                    hyperlinkURL: block.hyperlinkURL, payload: block.payload, source: block.source,
                    role: block.role, paintPlane: block.paintPlane, zOrder: block.zOrder
                )
            },
            "trackChangeParagraphIds": { $0.trackChangeParagraphIds.insert(77) },
            "contentHeightUsed": { $0.contentHeightUsed += 1 },
            "firstPlacedPage": { $0.firstPlacedPage = 5 },
            "truncatedTableRowLimits": {
                let table = HwpSynthetic.table(
                    cellWidth: 5000, rowHeights: [1000], cellParagraphs: [[[]]]
                )
                $0.truncatedTableRowLimits = [3: [(table, 2)]]
            },
            "memoBalloons": {
                $0.memoBalloons.append(.init(anchorY: 1, author: "a", dateText: "b", body: "c"))
            },
            "paragraphAnchorTop": { $0.paragraphAnchorTop += 1 },
            "lastPlacedSpacingBottom": { $0.lastPlacedSpacingBottom += 1 },
            "paragraphMargins": { $0.paragraphMargins.right += 1 },
            "trailingSpacesBelowLineBox": { $0.trailingSpacesBelowLineBox[900] = 1 },
            "tablesPlacedBeforeText": { $0.tablesPlacedBeforeText = [0: 1] },
            "leavesEmptyPage": { $0.leavesEmptyPage.toggle() },
            "sideCaptions": { $0.sideCaptions = HwpPaginatorStateTests.sideCaptions(inParagraph: 1) },
            "chromeRegisteredBeforeText": { $0.chromeRegisteredBeforeText.insert(4) },
            "chromeScannedBefore": { $0.chromeScannedBefore += 1 },
            "nextLogicalPageNumber": { $0.nextLogicalPageNumber += 1 },
            "pendingPageNumber": { $0.pendingPageNumber = 40 },
            "chrome.activeHeaders": {
                $0.chrome.activeHeaders[.bothPages] = try HwpPaginatorStateTests.band("머리말")
            },
            "chrome.activeFooters": {
                $0.chrome.activeFooters[.bothPages] = try HwpPaginatorStateTests.band("꼬리말")
            },
            "chrome.activePageNumberPosition": {
                guard case let .pageNumberPosition(position) =
                    HwpSynthetic.pageNumberPositionControl()
                else { return }
                $0.chrome.activePageNumberPosition = position
            },
            "chrome.latest": {
                $0.chrome.latest[.header(.bothPages)] = .init(
                    position: [3], decoration: .band(try HwpPaginatorStateTests.band("머리말"))
                )
            },
            "chrome.pageHideMask": { $0.chrome.pageHideMask ^= 1 },
            "chrome.sectionHideMask": { $0.chrome.sectionHideMask ^= 1 },
            "band.currentColumnDef": { $0.band.currentColumnDef = HwpSynthetic.column(count: 3) },
            "band.columnFrames": { $0.band.columnFrames.append(.zero) },
            "band.columnIndex": { $0.band.columnIndex += 1 },
            "band.bandUsedBottom": { $0.band.bandUsedBottom += 1 },
            "band.bandTextBlocks": {
                $0.band.bandTextBlocks.append(.init(
                    blockIndex: 0, lines: [], heightIsMeasured: true, paraShape: nil,
                    startsParagraph: true, metricsReference: nil
                ))
            },
            "band.bandHasNonTextContent": { $0.band.bandHasNonTextContent.toggle() },
            "band.bandTrailingLineSpacing": { $0.band.bandTrailingLineSpacing += 1 },
            "band.dividersEmitted": { $0.band.dividersEmitted.toggle() },
            "paragraphContext": {
                $0.paragraphContext = (CGRect(x: 1, y: 2, width: 3, height: 4), [])
            },
            "cachePlacer": { $0.cachePlacer.lastAbsoluteCacheLoc = 1234 },
            "notes.pendingFootnotes": { $0.notes.pendingFootnotes = [try HwpPaginatorStateTests.note("각주")] },
            "notes.pendingEndnotes": { $0.notes.pendingEndnotes = [try HwpPaginatorStateTests.note("미주")] },
            "notes.footnoteReservedHeight": { $0.notes.footnoteReservedHeight += 1 },
            "notes.reservationStopsAtSplit": { $0.notes.reservationStopsAtSplit.toggle() },
            "notes.footnoteCounter": { $0.notes.footnoteCounter += 1 },
            "notes.endnoteCounter": { $0.notes.endnoteCounter += 1 },
            "notes.noteSequence": { $0.notes.noteSequence += 1 },
            "outlineReachedLimit": { $0.outlineReachedLimit.toggle() },
        ]

        /// 다시 만들면 되는 값이라 상태로 옮기지도 견주지도 않는 것.
        private let derived: Set = ["chrome.bandBlocksCache"]

        func testChangesCoverEveryField() async throws {
            let state = try await checkpoint().state
            var labels: Set<String> = []
            for child in Mirror(reflecting: state).children {
                let label = try XCTUnwrap(child.label)
                if ["chrome", "band", "notes"].contains(label) {
                    labels.formUnion(Mirror(reflecting: child.value).children.compactMap {
                        $0.label.map { "\(label).\($0)" }
                    })
                } else {
                    labels.insert(label)
                }
            }
            let compared = labels.subtracting(derived)
            expect(compared) == Set(changes.keys)
        }

        func testEveryFieldSeparatesTwoStates() async throws {
            let base = try await checkpoint()
            expect(base.isEquivalent(to: base)) == true
            for (name, change) in changes {
                var other = base
                try change(&other.state)
                expect(base.isEquivalent(to: other)).to(beFalse(), description: name)
                expect(other.isEquivalent(to: base)).to(beFalse(), description: name)
            }
            var other = base
            other.pageCount += 1
            expect(base.isEquivalent(to: other)) == false
            other = base
            other.cursor.paragraph += 1
            expect(base.isEquivalent(to: other)) == false
        }

        /// 대기 각주는 여러 쪽 뒤에 그려지므로 내용까지 갈라야 한다.
        func testPendingNotesAreComparedByContent() async throws {
            var base = try await checkpoint()
            base.state.notes.pendingFootnotes = [try Self.note("각주")]
            var same = base
            same.state.notes.pendingFootnotes = [try Self.note("각주")]
            expect(base.isEquivalent(to: same)) == true
            for notes: HwpFootnoteLayout.PendingNotes in try [
                [Self.note("다른 각주")], [Self.note("각주", number: 2)],
                [Self.note("각주"), Self.note("각주")],
            ] {
                var other = base
                other.state.notes.pendingFootnotes = notes
                expect(base.isEquivalent(to: other)) == false
            }
        }

        /// 모든 필드를 눈에 띄는 값으로 바꾼 상태가 이어 조판하는 조판기에 그대로 실린다.
        func testResumeRestoresEveryField() async throws {
            var changed = try await checkpoint()
            for change in changes.values {
                try change(&changed.state)
            }
            // 이어 조판할 문단의 캡션만 실린다.
            changed.state.sideCaptions = Self.sideCaptions(inParagraph: changed.cursor.paragraph)
            // 세션이 정리할 상태를 가리는 표식이지 조판 상태가 아니다.
            changed.isEditPoint = false
            changed.outlineCount = 12
            changed.unsupportedCount = 3
            let document = try document()
            let paginator = paginator(document)
            let pages = try await document.pagesFromScratch(absoluteCacheMode: false).pages
            await paginator.resume(from: changed, pages: Array(pages.prefix(changed.pageCount)))
            let restored = await paginator.makeCheckpoint()
            expect(LayoutDeepComparison.difference(restored, changed, path: "checkpoint"))
                .to(beNil())
        }

        // MARK: 재료

        private static func sideCaptions(
            inParagraph index: Int
        ) -> HwpSideCaptionLog.Entries {
            let table = HwpCaptionNumbers.Owner(
                host: HwpParagraphPath(sectionIndex: 0, paragraphIndex: index), controlIndex: 0
            )
            return [table: .init(visible: .init(paragraphCount: 1, hiddenControls: []))]
        }

        private func document() throws -> EditedDocument {
            EditedDocument(sections: [HwpSynthetic.section(
                firstParagraphControls: [.section(HwpSynthetic.sectionDef())],
                bodyParagraphs: try (0 ..< 120).map {
                    try HwpSynthetic.textParagraph("문단 \($0) 본문")
                }
            )])
        }

        private func paginator(_ document: EditedDocument) -> HwpPaginator {
            HwpPaginator(
                sections: document.sections, index: document.index,
                fontResolver: .testDeterministic, imageStore: document.imageStore,
                shared: HwpPaginatorSharedInput(absoluteCacheMode: false)
            )
        }

        /// 둘째 쪽 중간의 상태 — 텍스트 블록이 여럿 쌓여 있다.
        private func checkpoint() async throws -> HwpPaginatorCheckpoint {
            let paginator = paginator(try document())
            let edited = HwpLayoutCursor(section: 0, paragraph: 70)
            while true {
                let advance = try await paginator.advancePage(
                    stop: HwpLayoutStopToken(), edited: edited
                )
                if let found = advance.checkpoints.first(where: { $0.cursor == edited }) {
                    expect(found.pageCount) == 1
                    expect(found.state.blocks.count) > 3
                    return found
                }
                expect(advance.end == .page) == true
            }
        }

        private static func note(
            _ text: String, number: Int = 1
        ) throws -> HwpFootnoteLayout.Input {
            HwpFootnoteLayout.Input(
                paragraph: try HwpSynthetic.textParagraph(text), number: number
            )
        }

        private static func band(_ text: String) throws -> HwpPageChromeBuilder.Band {
            HwpPageChromeBuilder.Band(
                list: HwpSynthetic.listControl(
                    ctrlId: .header, paragraphs: [try HwpSynthetic.textParagraph(text)]
                ),
                numbering: nil
            )
        }
    }
#endif
