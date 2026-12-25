@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 세션의 약속 — 바뀐 쪽 먼저, 되도록 적게, 새 요청이 이어받고, 취소해도 이어 간다.
    final class HwpEditLayoutSessionTests: XCTestCase {
        // MARK: 첫 조판

        func testInitialLayoutPublishesFirstPageAlone() async throws {
            let harness = EditLayoutSessionHarness(try EditedDocument.fixture("page-end-line-box"))
            let log = LayoutUpdateLog()
            await harness.session.layoutAll(batchSize: 8) { log.append($0) }
            try await harness.verify(log.updates, "initial")
            expect(log.updates.first?.pages.count) == 1
            expect(log.updates.first?.isComplete) == false
            expect(log.updates.first?.editedPageIndex).to(beNil())
            expect(log.updates.count) > 2
            expect(log.updates.map(\.progress)) == log.updates.map(\.progress).sorted()
            expect(Set(log.updates.map(\.document.metadata.loadToken)).count) == 1
        }

        func testEmptyDocumentCompletes() async throws {
            let harness = EditLayoutSessionHarness(EditedDocument(sections: []))
            let log = LayoutUpdateLog()
            await harness.session.layoutAll { log.append($0) }
            try await harness.verify(log.updates, "empty")
        }

        // MARK: 수렴

        /// 흐르지 않는 입력은 그 쪽만 다시 조판한다.
        func testTypingWithoutReflowTouchesOnlyItsPages() async throws {
            let harness = try await flowingDocument()
            let edited = 100
            try await harness.edit("first") { $0.append("a", section: 0, paragraph: edited) }
            let updates = try await harness.edit("second") {
                $0.append("b", section: 0, paragraph: edited)
            }
            let changed = updates.reduce(into: IndexSet()) { $0.formUnion($1.changedPages) }
            let page = try XCTUnwrap(updates.first?.editedPageIndex)
            expect(page) > 1
            expect(changed.contains(page)) == true
            expect(changed.count) <= 2
            expect(updates.first?.pages.count) > 5
            expect(updates.first?.settledPages.contains(page)) == true
        }

        /// 한 문단에 이어서 쳐도 상태가 쌓이지 않는다.
        func testRepeatedTypingDoesNotAccumulateCheckpoints() async throws {
            let harness = try await flowingDocument()
            let session = harness.session
            var counts: [Int] = []
            for _ in 0 ..< 12 {
                let change = harness.document.append("a", section: 0, paragraph: 100)
                await session.relayout(harness.request([change])) { _ in }
                await counts.append(session.front.checkpoints.count)
            }
            expect(counts.last) == counts[1]
        }

        /// 문단이 늘면 그 구역은 끝까지 다시 하지만 쪽 수가 그대로면 다음 구역은 남는다.
        func testInsertionKeepsLaterSectionsWhenPageCountStays() async throws {
            var document = try flowingSections(count: 3, paragraphs: 40)
            // 구역마다 여백이 남은 쪽으로 끝나 한 문단이 더 들어간다.
            document.clearLineCaches(section: 0, from: 0)
            let harness = EditLayoutSessionHarness(document)
            let log = LayoutUpdateLog()
            await harness.session.layoutAll { log.append($0) }
            try await harness.verify(log.updates, "initial")
            let before = try XCTUnwrap(log.updates.last).pages.count
            let updates = try await harness.edit("insert") {
                try $0.insert(["새 문단"], section: 0, after: 10)
            }
            let last = try XCTUnwrap(updates.last)
            expect(last.pages.count) == before
            let changed = updates.reduce(into: IndexSet()) { $0.formUnion($1.changedPages) }
            expect(changed.count) <= before / 3 + 1
        }

        /// 쪽이 늘면 뒤쪽의 쪽 번호가 모두 달라지므로 끝까지 다시 한다.
        func testAddedPageRelaysEverythingAfterIt() async throws {
            let harness = try await flowingDocument()
            let before = await harness.session.currentDocument().pages.count
            let updates = try await harness.edit("grow") {
                try $0.insert(
                    Array(repeating: "한 쪽을 넘기는 문단", count: 60), section: 0, after: 100
                )
            }
            let last = try XCTUnwrap(updates.last)
            expect(last.pages.count) > before
            expect(updates.first?.isComplete) == false
            // 중간 갱신의 뒤쪽은 옛 모습이고, 그렇다고 적혀 있다.
            let first = try XCTUnwrap(updates.first)
            expect(first.settledPages.contains(first.pages.count - 1)) == false
        }

        // MARK: 새 요청

        /// 진행 중에 온 요청은 앞 요청을 세우고, 앞 요청의 편집까지 담아 끝낸다.
        func testNewerRequestSupersedesTheRunningOne() async throws {
            for (first, second) in [(20, 150), (150, 20), (80, 81), (80, 80)] {
                let harness = try await flowingDocument()
                // 쪽이 늘어 문서 끝까지 다시 해야 하는 편집
                let change = try harness.document.insert(
                    Array(repeating: "하나", count: 60), section: 0, after: first
                )
                let earlier = harness.request([change])
                let nextChange = harness.document.append("둘", section: 0, paragraph: second)
                let later = harness.request([nextChange])
                let session = harness.session
                let (started, continuation) = AsyncStream.makeStream(of: Void.self)
                let running = Task {
                    await session.relayout(earlier) { _ in
                        continuation.yield()
                        // 세션을 붙들어 둔 동안 다음 요청이 줄을 선다.
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                }
                for await _ in started.prefix(1) {}
                let log = LayoutUpdateLog()
                let outcome = await session.relayout(later) { log.append($0) }
                expect(outcome) == .completed
                let label = "\(first) then \(second)"
                let superseded = await running.value
                expect(superseded).to(equal(.superseded), description: label)
                try await verifyFinal(harness, log.updates, label)
                expect(log.updates.allSatisfy { $0.revision == later.revision }) == true
            }
        }

        /// 앞쪽을 고쳐 뒤가 모두 다시 조판되는 동안 먼 뒤쪽을 고쳐도, 그 쪽이 먼저 나온다.
        func testFarEditShowsItsPageBeforeTheRestCatchesUp() async throws {
            let harness = try await flowingDocument(paragraphs: 3000)
            let session = harness.session
            let change = try harness.document.insert(
                Array(repeating: "하나", count: 60), section: 0, after: 100
            )
            let earlier = harness.request([change])
            let (started, continuation) = AsyncStream.makeStream(of: Void.self)
            let running = Task {
                await session.relayout(earlier) { _ in
                    continuation.yield()
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
            for await _ in started.prefix(1) {}
            // 이어지는 편집도, 앞의 문단 수가 달라진 뒤의 편집도 마찬가지다.
            let edits: [(String, (inout EditedDocument) throws -> HwpRelayoutRequest.Change)] = [
                ("둘", { $0.append("둘", section: 0, paragraph: 2500) }),
                ("셋", { $0.append("셋", section: 0, paragraph: 2500) }),
                ("넷", { try $0.insert(["넷"], section: 0, after: 2500) }),
                ("다섯", { $0.append("다섯", section: 0, paragraph: 2801) }),
            ]
            var runs = [running]
            for (text, body) in edits {
                let request = try harness.request([body(&harness.document)])
                let log = LayoutUpdateLog()
                let (shown, continuation) = AsyncStream.makeStream(of: Void.self)
                runs.append(Task {
                    await session.relayout(request) { update in
                        log.append(update)
                        continuation.yield()
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                })
                for await _ in shown.prefix(1) {}
                let first = try XCTUnwrap(log.updates.first)
                expect(first.isComplete).to(beFalse(), description: text)
                let page = try XCTUnwrap(first.editedPageIndex, text)
                expect(first.settledPages.contains(page)).to(beTrue(), description: text)
                // 그 사이 쪽들은 아직 옛 모습이다 — 기다리지 않았다는 뜻이다.
                expect(first.settledPages.contains(page / 2)).to(beFalse(), description: text)
                let strings = first.pages[page].blocks.compactMap(\.attributedString?.string)
                expect(strings.contains { $0.hasSuffix(text) }).to(beTrue(), description: text)
            }
            var outcomes: [HwpLayoutOutcome] = []
            for run in runs {
                await outcomes.append(run.value)
            }
            expect(outcomes) == Array(repeating: .superseded, count: 4) + [.completed]
            let last = await session.currentDocument()
            let expected = try await harness.document.pagesFromScratch(
                absoluteCacheMode: session.absoluteCacheMode
            )
            expect(LayoutDeepComparison.difference(last.pages, expected.pages)).to(beNil())
            let outdated = await session.outdated.count
            expect(outdated) == 0
        }

        /// 한 자리에 글자를 이어 쳐도, 다시 쓸 수 있는 긴 조각이 짧은 조각들에 밀려나지 않는다.
        func testRepeatedTypingKeepsTheLongSpares() async throws {
            let document = try flowingSections(count: 3, paragraphs: 1000)
            let harness = EditLayoutSessionHarness(document)
            let session = harness.session
            await session.layoutAll { _ in }
            var runs: [Task<HwpLayoutOutcome, Never>] = []
            for stroke in 0 ... 12 {
                let change = stroke == 0
                    // 구역 끝까지 다시 조판해야 하는 편집
                    ? try harness.document.insert(["하나"], section: 0, after: 100)
                    : harness.document.append("가", section: 1, paragraph: 500)
                let request = harness.request([change])
                let (shown, continuation) = AsyncStream.makeStream(of: Void.self)
                runs.append(Task {
                    await session.relayout(request) { _ in
                        continuation.yield()
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                })
                for await _ in shown.prefix(1) {}
                let tail = await session.spares.filter(\.isFinished).map(\.pages.count).max()
                let head = await session.spares.filter { !$0.isFinished }.map(\.pages.count).max()
                let front = await session.front.pageEnd
                let total = await session.displayed.count
                expect(front).to(beLessThan(total / 3), description: "\(stroke)")
                expect(tail ?? 0).to(beGreaterThan(total / 3), description: "\(stroke)")
                // 고친 문단 바로 앞에서 끝나는 조각 — 여기서 이어 조판해야 친 글자가 바로 나온다.
                expect(head ?? 0).to(beGreaterThan(stroke == 0 ? -1 : total / 7), description: "\(stroke)")
            }
            for run in runs {
                _ = await run.value
            }
        }

        /// 같은 문단에 거듭 입력하면 그 문단만 줄을 새로 나눈다.
        ///
        /// 각주가 많은 쪽의 입력 지연이 여기서 정해진다. 시간은 기계마다 달라 횟수로 잠근다.
        func testRepeatedTypingBreaksLinesOnlyInTheEditedParagraph() async throws {
            // noori의 둘은 글자처럼 취급 개체뿐인 문단이다 — 예약이 신원 비교라 늘 새로 조판한다.
            for (id, objects) in [("noori", 2), ("footnote-endnote", 0)] {
                let harness = try await EditLayoutSessionHarness.opened(id)
                let memo = await harness.session.attributeCache.paragraphFrames
                let frames = try XCTUnwrap(memo)
                let paragraph = harness.document.sections[0].paragraph.count / 2
                var recomputed: [Int] = []
                var reused: [Int] = []
                for _ in 0 ..< 5 {
                    let misses = frames.missCount
                    let hits = frames.hitCount
                    try await harness.edit("\(id) type") {
                        $0.append("가", section: 0, paragraph: paragraph)
                    }
                    recomputed.append(frames.missCount - misses)
                    reused.append(frames.hitCount - hits)
                }
                expect(recomputed.dropFirst().max()).to(equal(1 + objects), description: id)
                expect(reused.dropFirst().min()).to(beGreaterThan(0), description: id)
            }
        }

        /// 첫 갱신보다 빨리 요청이 이어져도 (키를 누르고 있을 때) 중간 모습이 나온다.
        func testRequestsFasterThanUpdatesStillShowProgress() async throws {
            let harness = try await flowingDocument()
            let session = harness.session
            let log = LayoutUpdateLog()
            var tasks: [Task<HwpLayoutOutcome, Never>] = []
            for offset in 0 ..< 12 {
                let request = harness.request([
                    harness.document.append("가", section: 0, paragraph: 40 + offset * 5),
                ])
                tasks.append(Task { await session.relayout(request) { log.append($0) } })
                // 앞 요청이 세션에 닿을 만큼만 — 한 쪽을 조판하기에는 짧다.
                try await Task.sleep(nanoseconds: 300_000)
            }
            var outcomes: [HwpLayoutOutcome] = []
            for task in tasks {
                await outcomes.append(task.value)
            }
            expect(outcomes.last) == .completed
            expect(outcomes.contains(.cancelled)) == false
            expect(Set(log.updates.map(\.revision)).count) > 1
            expect(log.updates.map(\.revision)) == log.updates.map(\.revision).sorted()
            try await verifyFinal(harness, log.updates, "burst")
        }

        func testStaleRequestDoesNotRollBackTheDocument() async throws {
            let harness = try await flowingDocument()
            let old = harness.request([
                harness.document.append("하나", section: 0, paragraph: 30),
            ])
            let new = harness.request([
                .init(section: 0, firstParagraph: 30, oldCount: 1, newCount: 1),
                harness.document.append("둘", section: 0, paragraph: 60),
            ])
            await harness.session.relayout(new) { _ in }
            let log = LayoutUpdateLog()
            await harness.session.relayout(old) { log.append($0) }
            expect(log.updates.last?.revision) == new.revision
            try await verifyFinal(harness, log.updates, "stale")
        }

        /// 취소된 조판은 `layoutAll`이 남은 쪽부터 이어 간다.
        func testCancelledLayoutCanBeContinued() async throws {
            let harness = EditLayoutSessionHarness(try flowingSections(count: 1, paragraphs: 300))
            let session = harness.session
            let (started, continuation) = AsyncStream.makeStream(of: Void.self)
            let running = Task {
                await session.layoutAll(batchSize: 1) { _ in continuation.yield() }
            }
            for await _ in started.prefix(1) {}
            running.cancel()
            let outcome = await running.value
            expect(outcome) == .cancelled
            let log = LayoutUpdateLog()
            let resumed = await session.layoutAll { log.append($0) }
            expect(resumed) == .completed
            try await verifyFinal(harness, log.updates, "resumed")
        }

        // MARK: 입력이 달라지는 요청

        /// 줄 캐시를 지우면 다시 투표한 모드는 뒤집히지만 세션은 처음 정한 모드를 지킨다.
        func testAbsoluteCacheModeIsKeptAfterCachesAreCleared() async throws {
            let harness = try await EditLayoutSessionHarness.opened("noori")
            expect(harness.session.absoluteCacheMode) == true
            try await harness.edit("clear") { $0.append("가", section: 0, paragraph: 0) }
            expect(HwpAbsoluteCachePlacer.detectAbsoluteCacheMode(
                sections: harness.document.sections
            )) == false
            expect(harness.session.absoluteCacheMode) == true
        }

        /// 실행 취소로 거둔 글자 모양 번호를 다음 편집이 다른 모양에 다시 써도 섞이지 않는다.
        func testReusedShapeIdUsesTheNewShape() async throws {
            let harness = try await EditLayoutSessionHarness.opened("CharShape")
            let added = UInt32(harness.document.index.charShapes.count)
            let shapes = harness.document.index.charShapes.values
            let big = try XCTUnwrap(shapes.max { $0.baseSize < $1.baseSize })
            let small = try XCTUnwrap(shapes.min { $0.baseSize < $1.baseSize })
            expect(big.baseSize) > small.baseSize
            for (label, shape) in [("big", big), ("small", small)] {
                let original = harness.document
                harness.document.setCharShape(shape, id: added)
                try await relayoutWithIndex(harness, label) {
                    $0.apply(charShape: added, section: 0, paragraph: 0)
                }
                harness.document.setCharShape(nil, id: added)
                try await relayoutWithIndex(harness, "undo \(label)") {
                    $0.sections = original.sections
                    return .init(section: 0, firstParagraph: 0, oldCount: 1, newCount: 1)
                }
            }
        }

        /// 원래 있던 정의가 바뀌거나 구역 수가 달라지면 처음부터 다시 한다.
        func testIncompatibleInputsRestartTheLayout() async throws {
            let harness = try await EditLayoutSessionHarness.opened("multi-section")
            var shape = try XCTUnwrap(harness.document.index.charShapes[0])
            shape.strikethroughColor = CoreHwp.HwpColor(1, 2, 3)
            harness.document.setCharShape(shape, id: 0)
            try await relayoutWithIndex(harness, "changed shape") { _ in
                .init(section: 0, firstParagraph: 0, oldCount: 1, newCount: 1)
            }
            try await harness.edit("removed section") {
                $0.sections.removeLast()
                return .init(section: 0, firstParagraph: 0, oldCount: 1, newCount: 1)
            }
        }

        /// 문서의 첫 구역 정의가 뒤 문단에 있으면 그 정의를 바꿀 때 앞 문단의 쪽도 달라진다.
        func testFirstSectionDefinitionReachesParagraphsBeforeIt() async throws {
            var body = try (0 ..< 6).map { try HwpSynthetic.textParagraph("문단 \($0)") }
            body[2].ctrlHeaderArray = [.section(HwpSynthetic.sectionDef())]
            let harness = EditLayoutSessionHarness(EditedDocument(sections: [
                HwpSynthetic.section(firstParagraphControls: [], bodyParagraphs: body),
            ]))
            let log = LayoutUpdateLog()
            await harness.session.layoutAll { log.append($0) }
            try await harness.verify(log.updates, "initial")
            let updates = try await harness.edit("narrow paper") {
                $0.sections[0].paragraph[3].ctrlHeaderArray = [
                    .section(HwpSynthetic.sectionDef(pageWidth: 30000)),
                ]
                return .init(section: 0, firstParagraph: 3, oldCount: 1, newCount: 1)
            }
            expect(updates.last?.changedPages.contains(0)) == true
        }

        /// 문단 수와 맞지 않는 기록은 그 구역 전체로 본다.
        func testMalformedChangesStillGiveTheRightPages() async throws {
            let harness = try await EditLayoutSessionHarness.opened("noori")
            for change in [
                HwpRelayoutRequest.Change(section: 0, firstParagraph: 0, oldCount: 9, newCount: 1),
                .init(section: 0, firstParagraph: -4, oldCount: Int.max, newCount: Int.max),
                .init(section: 0, firstParagraph: 1, oldCount: 1, newCount: 1),
            ] {
                try await harness.edit("\(change)") {
                    _ = $0.append("가", section: 0, paragraph: 1)
                    return change
                }
            }
        }

        // MARK: 도우미

        private func relayoutWithIndex(
            _ harness: EditLayoutSessionHarness, _ label: String,
            _ body: (inout EditedDocument) -> HwpRelayoutRequest.Change
        ) async throws {
            var request = harness.request([body(&harness.document)])
            request.sections = harness.document.sections
            request.index = harness.document.index
            let log = LayoutUpdateLog()
            let outcome = await harness.session.relayout(request) { log.append($0) }
            expect(outcome) == .completed
            try await harness.verify(log.updates, label)
        }

        private func verifyFinal(
            _ harness: EditLayoutSessionHarness, _ updates: [HwpLayoutUpdate], _ label: String
        ) async throws {
            let last = try XCTUnwrap(updates.last)
            let expected = try await harness.document.pagesFromScratch(
                absoluteCacheMode: harness.session.absoluteCacheMode
            )
            expect(last.isComplete).to(beTrue(), description: label)
            expect(LayoutDeepComparison.difference(last.pages, expected.pages))
                .to(beNil(), description: label)
        }

        private func flowingSections(count: Int, paragraphs: Int) throws -> EditedDocument {
            let body = try (0 ..< paragraphs).map {
                try HwpSynthetic.textParagraph("문단 \($0) 본문이 한 줄에 들어간다")
            }
            return EditedDocument(sections: (0 ..< count).map { _ in
                HwpSynthetic.section(
                    firstParagraphControls: [.section(HwpSynthetic.sectionDef())],
                    bodyParagraphs: body
                )
            })
        }

        private func flowingDocument(
            paragraphs: Int = 300
        ) async throws -> EditLayoutSessionHarness {
            let harness = EditLayoutSessionHarness(
                try flowingSections(count: 1, paragraphs: paragraphs)
            )
            let log = LayoutUpdateLog()
            await harness.session.layoutAll { log.append($0) }
            try await harness.verify(log.updates, "flowing")
            return harness
        }
    }
#endif
