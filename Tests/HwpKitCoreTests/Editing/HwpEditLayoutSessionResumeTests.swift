@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 옛 결과와 새 결과를 이어 붙이는 자리 — 진행 중인 갱신과, 쪽을 건너 전해지는 상태.
    final class HwpEditLayoutSessionResumeTests: XCTestCase {
        // MARK: 진행 중인 갱신

        /// 항목이 줄어도, 아직 다시 조판하지 않은 쪽의 옛 항목까지 번호가 이어진다.
        func testInterimOutlineStaysNumberedInOrder() async throws {
            var body = try texts(400)
            for number in stride(from: 5, to: body.count, by: 10) {
                body[number].ctrlHeaderArray = [HwpSynthetic.bookmarkControl("책갈피 \(number)")]
            }
            let harness = try await opened(body)
            let updates = try await harness.edit("remove a bookmark") {
                $0.remove(section: 0, paragraphs: 14 ..< 18)
            }
            expect(updates.count) > 2
            for update in updates {
                let outline = update.document.metadata.outline
                expect(outline.map(\.ordinal)) == Array(outline.indices)
                expect(outline.map(\.pageNumber)) == outline.map(\.pageNumber).sorted()
                expect(outline.last?.pageNumber ?? 0) <= update.pages.count
            }
            expect(updates.last?.document.metadata.outline.count) == 39
        }

        /// 먼저 어림잡아 보여 준 쪽은 확정된 쪽이 그 자리에 닿으면 물러난다.
        func testSettledPagesReplaceProvisionalOnes() async throws {
            let harness = try await opened(texts(1200))
            let session = harness.session
            let first = harness.request([
                try harness.document.insert(
                    Array(repeating: "하나", count: 30), section: 0, after: 10
                ),
            ])
            let (started, continuation) = AsyncStream.makeStream(of: Void.self)
            let running = Task {
                await session.relayout(first) { _ in
                    continuation.yield()
                    Thread.sleep(forTimeInterval: 0.02)
                }
            }
            for await _ in started.prefix(1) {}
            let second = harness.request([
                harness.document.append("둘", section: 0, paragraph: 400),
            ])
            let log = LayoutUpdateLog()
            await session.relayout(second) { log.append($0) }
            _ = await running.value
            let edited = try XCTUnwrap(log.updates.first?.editedPageIndex)
            expect(log.updates.first?.settledPages.contains(edited - 1)) == false
            let expected = try await harness.document.pagesFromScratch(
                absoluteCacheMode: session.absoluteCacheMode
            )
            // 앞에서부터 빈틈없이 확정된 쪽은 이미 답이다.
            let passed = log.updates.dropLast().filter {
                $0.settledPages.contains(integersIn: 0 ... edited + 1)
            }
            expect(passed).toNot(beEmpty())
            for update in passed {
                let count = update.settledPages.rangeView.first?.count ?? 0
                expect(LayoutDeepComparison.difference(
                    Array(update.pages.prefix(count)), Array(expected.pages.prefix(count))
                )).to(beNil())
            }
        }

        // MARK: 이어 붙이기

        /// 항목 수가 상한을 넘게 되는 조각은 붙이지 않는다 — 처음부터 조판하면 거기서 잘린다.
        func testSpliceStopsAtTheOutlineLimit() async throws {
            var body = try texts(200)
            for number in stride(from: 5, to: body.count, by: 10) {
                body[number].ctrlHeaderArray = [HwpSynthetic.bookmarkControl("책갈피")]
            }
            let old = try await opened(body).session.front
            body[2].ctrlHeaderArray = [HwpSynthetic.bookmarkControl("더한 책갈피")]
            let new = try await opened(body).session.front
            let cut = HwpLayoutCursor(section: 0, paragraph: 100)
            let range = HwpLayoutInvalidation(start: cut, end: cut)
            let trailing = try XCTUnwrap(old.trailing(after: range))
            var leading = try XCTUnwrap(new.leading(before: .init(
                start: HwpLayoutCursor(
                    section: 0, paragraph: try XCTUnwrap(trailing.origin).cursor.paragraph + 1
                ), end: cut
            )))
            let point = try XCTUnwrap(leading.resumePoint)
            let position = try XCTUnwrap(trailing.position(equivalentTo: point))
            let total = new.outline.count
            expect(total) == old.outline.count + 1
            expect(leading.splice(trailing, after: position, maximumOutlineItems: total - 1)) == false
            expect(leading.splice(trailing, after: position, maximumOutlineItems: total)) == true
            expect(leading.outline) == new.outline
            expect(leading.pages.count) == new.pages.count
        }

        /// 문서 끝에 모이는 미주도 앞쪽 편집으로 바뀐 개요 번호를 따른다.
        func testEndnoteLabelFollowsAnEarlierEdit() async throws {
            var body = try texts(200, paraShape: 9)
            body[3].setParaShape(1)
            var note = try HwpSynthetic.textParagraph("미주")
            note.setParaShape(1)
            body[20].ctrlHeaderArray = [try XCTUnwrap(
                HwpSynthetic.noteControl(.endnote, paragraphs: [note])
            )]
            let harness = try await opened(
                body, index: HwpSynthetic.numberingIndex(
                    numberings: [0: HwpSynthetic.numberingDefinition()]
                )
            )
            func label() async -> String? {
                await harness.session.currentDocument().pages.last?.blocks.lazy
                    .compactMap { block -> String? in
                        guard case let .footnote(footnote)? = block.payload else { return nil }
                        return footnote.paragraphs.first?.attributedString.string
                    }.first
            }
            let before = await label()
            expect(before).to(contain("2."))
            try await harness.edit("plain heading") {
                $0.sections[0].paragraph[4].setParaShape(9)
                return .init(section: 0, firstParagraph: 4, oldCount: 1, newCount: 1)
            }
            let after = await label()
            expect(after).to(contain("1."))
        }

        /// 머리말 문단의 번호표(`paraId`)만 바뀌어도 그 머리말이 실린 뒤쪽들이 새로 나온다.
        func testHeaderParagraphIdReachesLaterPages() async throws {
            func header(_ paraId: UInt32) throws -> CoreHwp.HwpCtrlId {
                var paragraph = try HwpSynthetic.textParagraph("머리말")
                paragraph.setParagraphId(paraId)
                return try XCTUnwrap(HwpSynthetic.noteControl(.header, paragraphs: [paragraph]))
            }
            var body = try texts(200)
            body[0].ctrlHeaderArray = [try header(11)]
            let harness = try await opened(body)
            harness.document.sections[0].paragraph[1].ctrlHeaderArray = [try header(12)]
            let log = LayoutUpdateLog()
            await harness.session.relayout(harness.request([
                .init(section: 0, firstParagraph: 1, oldCount: 1, newCount: 1),
            ])) { log.append($0) }
            // 문단의 `==`가 번호표를 보지 않으므로 harness의 정답 재사용을 거치지 않는다.
            let expected = try await harness.document.pagesFromScratch(absoluteCacheMode: false)
            expect(LayoutDeepComparison.difference(log.updates.last?.pages ?? [], expected.pages))
                .to(beNil())
        }

        // MARK: 취소

        /// 취소된 Task가 만들다 만 번호 표는 다음 요청이나 `layoutAll`이 다시 만든다.
        func testNumberingCutShortByCancellationIsRebuilt() async throws {
            for continuesWithEdit in [false, true] {
                let harness = try await opened(
                    texts(300, paraShape: 1), index: HwpSynthetic.numberingIndex(
                        numberings: [0: HwpSynthetic.numberingDefinition()]
                    )
                )
                harness.document.sections[0].paragraph[2].setParaShape(9)
                let request = harness.request([
                    .init(section: 0, firstParagraph: 2, oldCount: 1, newCount: 1),
                ])
                let session = harness.session
                let cancelled = Task {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return await session.relayout(request) { _ in }
                }
                let outcome = await cancelled.value
                expect(outcome) == .cancelled
                let isCutShort = await session.numbering.isTruncated
                expect(isCutShort) == true
                if continuesWithEdit {
                    try await harness.edit("after cancel") {
                        $0.append("가", section: 0, paragraph: 250)
                    }
                } else {
                    let log = LayoutUpdateLog()
                    await session.layoutAll { log.append($0) }
                    try await harness.verify(log.updates, "layoutAll after cancel")
                }
            }
        }

        // MARK: 도우미

        private func texts(
            _ count: Int, paraShape: UInt16 = 0
        ) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { number in
                var paragraph = try HwpSynthetic.textParagraph("문단 \(number)")
                paragraph.setParaShape(paraShape)
                return paragraph
            }
        }

        private func opened(
            _ body: [CoreHwp.HwpParagraph], index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) async throws -> EditLayoutSessionHarness {
            let harness = EditLayoutSessionHarness(EditedDocument(sections: [
                HwpSynthetic.section(
                    firstParagraphControls: [.section(HwpSynthetic.sectionDef())],
                    bodyParagraphs: body
                ),
            ], index: index))
            let log = LayoutUpdateLog()
            await harness.session.layoutAll { log.append($0) }
            try await harness.verify(log.updates, "initial")
            expect(log.updates.last?.pages.count) > 2
            return harness
        }
    }
#endif
