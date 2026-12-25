@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 편집 한 번 뒤 그 쪽이 다시 나오기까지의 시간.
    ///
    /// 기본 실행은 noori(3쪽)로 경로만 지난다. `HWP_PERF=1`이면 1,030쪽 헌법주석의 500쪽 부근을
    /// 고치고 목표(릴리스 50ms)를 검사한다:
    /// `HWP_PERF=1 swift test -c release -Xswiftc -enable-testing --filter HwpEditLayoutPerformance`
    final class HwpEditLayoutPerformanceTests: XCTestCase {
        private let full = ProcessInfo.processInfo.environment["HWP_PERF"] != nil
        private var repeats: Int {
            full ? 30 : 3
        }

        func testNooriEditLatency() async throws {
            try await measure("noori", pageIndex: 1, verifiesFinalPages: true)
        }

        func testLegacyEditLatency() async throws {
            try XCTSkipUnless(full, "HWP_PERF=1에서만 — 1,030쪽 전체 조판이 필요하다")
            try await measure(
                "legacy-common-control-property", pageIndex: 500, verifiesFinalPages: true
            )
        }

        func testDocumentWideInputCosts() throws {
            try XCTSkipUnless(full, "HWP_PERF=1에서만 — 헌법주석을 연다")
            let file = try CoreHwp.HwpFile(fromPath: Self.path("legacy-common-control-property"))
            let document = EditedDocument(file: file)
            var edited = document
            let change = edited.append("가", section: 22, paragraph: 500)
            let numbering = HwpParagraphNumbering.generate(
                sections: document.sections, index: document.index
            )
            let edits = HwpLayoutEdit.sectionEdits(
                [change], from: document.sections, to: edited.sections
            )
            let old = HwpParagraphNumbering.Source(
                sections: document.sections, index: document.index
            )
            let new = HwpParagraphNumbering.Source(sections: edited.sections, index: edited.index)
            report("HwpIndex.init") { _ = HwpIndex(from: file) }
            report("HwpIndex.sharesBase") {
                _ = document.index.sharesBase(with: edited.index, counts: document.index.baseCounts)
            }
            report("undefined shape scan") {
                _ = HwpUndefinedShapes(in: document.sections, index: document.index)
            }
            report("numbering generate") {
                _ = HwpParagraphNumbering.generate(
                    sections: document.sections, index: document.index
                )
            }
            report("numbering updated, typing") {
                _ = numbering.updated(by: edits, from: old, to: new)
            }
            let shift = [HwpSectionEdit(section: 22, first: 500, oldCount: 0, newCount: 0)]
            report("numbering updated, no-op range") {
                _ = numbering.updated(by: shift, from: old, to: new)
            }
            report("absolute mode vote") {
                _ = HwpAbsoluteCachePlacer.detectAbsoluteCacheMode(sections: document.sections)
            }
            report("edit range") {
                _ = HwpLayoutEdit.invalidation(
                    of: edits[0], from: document.sections, to: edited.sections
                )
            }
        }

        // MARK: 측정

        private func measure(
            _ id: String, pageIndex: Int, verifiesFinalPages: Bool
        ) async throws {
            let file = try CoreHwp.HwpFile(fromPath: Self.path(id))
            var document = EditedDocument(file: file)
            let clock = ContinuousClock()
            let start = clock.now
            let session = HwpEditLayoutSession(
                sections: document.sections, index: document.index,
                fontResolver: .testDeterministic, imageStore: document.imageStore
            )
            let created = clock.now - start
            let initial = TimedUpdates(clock)
            await session.layoutAll { initial.append($0) }
            print("""
            HWP_PERF edit-layout \(id): session init \(ms(created)), \
            first page \(ms(initial.first)), full layout \(ms(initial.last)), \
            \(initial.count) updates
            """)

            let pages = await session.currentDocument().pages
            let source = try XCTUnwrap(
                pages[pageIndex].blocks.lazy.compactMap { $0.source?.paragraphKey }.last
            )
            let sites = [
                ("first edit in section", source.paragraphIndex, 1),
                ("same paragraph again", source.paragraphIndex, repeats),
                ("next paragraph", source.paragraphIndex + 1, repeats),
                ("20 paragraphs earlier", max(0, source.paragraphIndex - 20), 1),
            ]
            let last = document.sections[source.sectionIndex].paragraph.count - 1
            var revision = 0
            for (label, paragraph, count) in sites {
                var samples: [TimedUpdates] = []
                for _ in 0 ..< count {
                    let change = document.append(
                        "가", section: source.sectionIndex, paragraph: min(paragraph, last)
                    )
                    revision += 1
                    let updates = TimedUpdates(clock)
                    await session.relayout(HwpRelayoutRequest(
                        revision: revision, sections: document.sections, changes: [change]
                    )) { updates.append($0) }
                    samples.append(updates)
                }
                let firsts = samples.map(\.first).sorted()
                let slowest = try XCTUnwrap(samples.max { $0.last < $1.last })
                print("""
                HWP_PERF edit-layout \(id) p\(slowest.editedPage + 1) \(label) x\(count): \
                first update min \(ms(firsts[0])) median \(ms(firsts[count / 2])), \
                all pages max \(ms(slowest.last)) (\(slowest.count) updates, \
                \(slowest.changedPages) pages changed)
                """)
                // 중앙값은 다른 작업이 많은 기계에서 두 배가 넘게 흔들려 가장 빠른 값으로 본다.
                if full, count > 1 {
                    expect(firsts[0]) < .milliseconds(50)
                }
            }
            if verifiesFinalPages {
                let expected = try await document.pagesFromScratch(
                    absoluteCacheMode: session.absoluteCacheMode
                )
                let actual = await session.currentDocument().pages
                expect(LayoutDeepComparison.difference(actual, expected.pages)).to(beNil())
            }
        }

        private func report(_ label: String, _ body: () -> Void) {
            let clock = ContinuousClock()
            let samples = (0 ..< 5).map { _ in clock.measure(body) }
            print("HWP_PERF edit-layout input \(label): \(ms(samples.min() ?? .zero))")
        }

        private static func path(_ id: String) -> String {
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("CoreHwpTests/Fixtures/\(id)/document.hwp").path
        }
    }

    private func ms(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return String(format: "%.2f ms", Double(seconds) * 1e3 + Double(attoseconds) / 1e15)
    }

    /// 갱신이 온 시각. 만든 때부터 잰다.
    private final class TimedUpdates: @unchecked Sendable {
        private let clock: ContinuousClock
        private let start: ContinuousClock.Instant
        private let lock = NSLock()
        private(set) var first = Duration.zero
        private(set) var last = Duration.zero
        private(set) var count = 0
        private(set) var editedPage = 0
        private var changed = IndexSet()

        var changedPages: Int {
            changed.count
        }

        init(_ clock: ContinuousClock) {
            self.clock = clock
            start = clock.now
        }

        func append(_ update: HwpLayoutUpdate) {
            let elapsed = clock.now - start
            lock.lock()
            defer { lock.unlock() }
            if count == 0 {
                first = elapsed
                editedPage = update.editedPageIndex ?? 0
            }
            last = elapsed
            count += 1
            changed.formUnion(update.changedPages)
        }
    }
#endif
