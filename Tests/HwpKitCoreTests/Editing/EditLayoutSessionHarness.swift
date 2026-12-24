@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 세션이 낸 갱신을 모은다. `onUpdate`는 세션 actor에서 불린다.
    final class LayoutUpdateLog: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [HwpLayoutUpdate] = []

        var updates: [HwpLayoutUpdate] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }

        func append(_ update: HwpLayoutUpdate) {
            lock.lock()
            storage.append(update)
            lock.unlock()
        }
    }

    /// 문서 하나를 열어 두고 편집마다 "다시 조판한 결과 = 처음부터 조판한 결과"를 확인한다.
    final class EditLayoutSessionHarness {
        var document: EditedDocument
        let session: HwpEditLayoutSession
        private var revision = 0
        private var lastDisplayed: [HwpPage] = []
        /// 되돌리기처럼 같은 문서로 돌아오는 편집은 정답을 다시 조판하지 않는다.
        private var references: [(document: EditedDocument, layout: ScratchLayout)] = []

        init(_ document: EditedDocument) {
            self.document = document
            session = HwpEditLayoutSession(
                sections: document.sections, index: document.index,
                fontResolver: .testDeterministic, imageStore: document.imageStore
            )
        }

        static func opened(_ id: String) async throws -> EditLayoutSessionHarness {
            let harness = EditLayoutSessionHarness(try EditedDocument.fixture(id))
            let log = LayoutUpdateLog()
            let outcome = await harness.session.layoutAll { log.append($0) }
            expect(outcome) == .completed
            try await harness.verify(log.updates, "\(id) initial")
            return harness
        }

        func request(_ changes: [HwpRelayoutRequest.Change]) -> HwpRelayoutRequest {
            revision += 1
            return HwpRelayoutRequest(
                revision: revision, sections: document.sections, changes: changes
            )
        }

        @discardableResult
        func edit(
            _ label: String,
            _ body: (inout EditedDocument) throws -> HwpRelayoutRequest.Change
        ) async throws -> [HwpLayoutUpdate] {
            let change = try body(&document)
            let log = LayoutUpdateLog()
            let outcome = await session.relayout(request([change])) { log.append($0) }
            expect(outcome).to(equal(.completed), description: label)
            try await verify(log.updates, label)
            return log.updates
        }

        /// 갱신들이 이어지는 이야기인지, 마지막이 정답인지 본다.
        func verify(_ updates: [HwpLayoutUpdate], _ label: String) async throws {
            let last = try XCTUnwrap(updates.last)
            expect(updates.dropLast().contains(where: \.isComplete))
                .to(beFalse(), description: label)
            expect(updates.dropLast().allSatisfy(\.document.unsupportedElements.isEmpty))
                .to(beTrue(), description: label)
            for update in updates {
                expect(update.document.metadata.pageCount) == update.pages.count
                verifyChangedPages(update, label)
                lastDisplayed = update.pages
            }
            let expected = try await reference()
            expect(last.isComplete).to(beTrue(), description: label)
            expect(last.settledPages) == IndexSet(integersIn: 0 ..< last.pages.count)
            expect(last.progress) == 1
            expect(LayoutDeepComparison.difference(last.pages, expected.pages))
                .to(beNil(), description: label)
            expect(last.document.metadata.outline).to(equal(expected.outline), description: label)
            expect(last.document.unsupportedElements)
                .to(equal(expected.unsupported), description: label)
        }

        private func reference() async throws -> ScratchLayout {
            let index = document.index
            let known = references.last {
                $0.document.index.charShapes.count == index.charShapes.count
                    && $0.document.index.paraShapes.count == index.paraShapes.count
                    && index.sharesBase(with: $0.document.index, counts: index.baseCounts)
                    && $0.document.sections == document.sections
            }
            if let known {
                return known.layout
            }
            let layout = try await document.pagesFromScratch(
                absoluteCacheMode: session.absoluteCacheMode
            )
            references.append((document, layout))
            return layout
        }

        /// 바뀌었다고 적지 않은 쪽은 정말 그대로여야 한다 — 뷰가 그 쪽을 다시 그리지 않는다.
        private func verifyChangedPages(_ update: HwpLayoutUpdate, _ label: String) {
            for index in update.pages.indices where !update.changedPages.contains(index) {
                guard index < lastDisplayed.count else {
                    fail("\(label): page \(index) is new but not marked as changed")
                    continue
                }
                let found = LayoutDeepComparison.difference(
                    [update.pages[index]], [lastDisplayed[index]]
                )
                expect(found).to(beNil(), description: "\(label): unmarked change on \(index)")
            }
        }
    }
#endif
