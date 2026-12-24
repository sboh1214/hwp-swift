@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 손으로 고르지 않은 문서와 편집으로 "다시 조판한 결과 = 처음부터 조판한 결과"를 본다.
    final class HwpEditLayoutSessionSweepTests: XCTestCase {
        /// 1,030쪽이라 `HwpEditLayoutPerformanceTests`가 따로 다룬다.
        private static let excluded: Set = ["legacy-common-control-property"]

        /// 표·메모·변경 추적·머리말처럼 전용 테스트가 없는 구성까지 한 번씩 지난다.
        func testEveryFixtureSurvivesAnEditAndItsUndo() async throws {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("CoreHwpTests/Fixtures")
            let ids = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
                .filter { !Self.excluded.contains($0) }
            var checked = 0
            for id in ids {
                guard let document = try? EditedDocument.fixture(id) else { continue }
                let harness = EditLayoutSessionHarness(document)
                await harness.session.layoutAll { _ in }
                let original = harness.document.sections
                let section = original.count / 2
                let paragraph = original[section].paragraph.count / 2
                try await harness.checkFinal("\(id) type") {
                    $0.append("가나다", section: section, paragraph: paragraph)
                }
                try await harness.checkFinal("\(id) insert") {
                    try $0.insert(["새 문단"], section: section, after: 0)
                }
                try await harness.checkFinal("\(id) undo") {
                    $0.sections = original
                    // 두 편집을 한 번에 되돌린다 — 친 문단이 첫 문단일 수도 있다.
                    return .init(
                        section: section, firstParagraph: 0,
                        oldCount: original[section].paragraph.count + 1,
                        newCount: original[section].paragraph.count
                    )
                }
                checked += 1
            }
            // 암호·배포용·DRM 4종만 열리지 않는다.
            expect(checked) == ids.filter { FileManager.default.fileExists(
                atPath: root.appendingPathComponent("\($0)/document.hwp").path
            ) }.count - 4
        }

        /// 앞 요청이 끝나기를 기다리지 않는 무작위 편집. `HWP_LAYOUT_FUZZ=<배수>`로 늘린다.
        func testRandomOverlappingEdits() async throws {
            let scale = ProcessInfo.processInfo.environment["HWP_LAYOUT_FUZZ"].flatMap(Int.init) ?? 1
            for (seed, id) in [
                "page-end-line-box", "noori", "section-page-number-skip", "footnote-endnote",
                "numbering-sequence", "wide-tables",
            ].enumerated() {
                for round in 0 ..< scale {
                    try await runRandomEdits(id, seed: UInt64(seed + 100 * round))
                }
            }
        }

        private func runRandomEdits(_ id: String, seed: UInt64) async throws {
            var random = SeededGenerator(state: seed &* 7919 &+ 17)
            let harness = EditLayoutSessionHarness(try EditedDocument.fixture(id))
            let session = harness.session
            async let initial = session.layoutAll(batchSize: 2) { _ in }
            if Bool.random(using: &random) {
                _ = await initial
            }
            for burst in 0 ..< 4 {
                var pending: [Task<HwpLayoutOutcome, Never>] = []
                let log = LayoutUpdateLog()
                var trail: [String] = []
                for _ in 0 ..< Int.random(in: 1 ... 4, using: &random) {
                    let changes = try (0 ..< Int.random(in: 1 ... 2, using: &random)).map { _ in
                        try harness.document.randomEdit(using: &random)
                    }
                    trail.append("\(changes)")
                    let request = harness.request(changes)
                    let task = Task { await session.relayout(request) { log.append($0) } }
                    pending.append(task)
                    try await Task.sleep(
                        nanoseconds: UInt64.random(in: 200_000 ... 30_000_000, using: &random)
                    )
                }
                for task in pending {
                    _ = await task.value
                }
                try await harness.checkFinal(
                    log.updates.last, "\(id) seed \(seed) burst \(burst): \(trail)"
                )
            }
            _ = await initial
        }
    }

    extension EditLayoutSessionHarness {
        func checkFinal(
            _ label: String,
            _ body: (inout EditedDocument) throws -> HwpRelayoutRequest.Change
        ) async throws {
            let change = try body(&document)
            let log = LayoutUpdateLog()
            await session.relayout(request([change])) { log.append($0) }
            try await checkFinal(log.updates.last, label)
        }

        func checkFinal(_ update: HwpLayoutUpdate?, _ label: String) async throws {
            let last = try XCTUnwrap(update, label)
            let expected = try await document.pagesFromScratch(
                absoluteCacheMode: session.absoluteCacheMode
            )
            expect(last.isComplete).to(beTrue(), description: label)
            expect(LayoutDeepComparison.difference(last.pages, expected.pages))
                .to(beNil(), description: label)
            expect(last.document.metadata.outline).to(equal(expected.outline), description: label)
            expect(last.document.unsupportedElements)
                .to(equal(expected.unsupported), description: label)
        }
    }

    private extension EditedDocument {
        mutating func randomEdit(
            using random: inout SeededGenerator
        ) throws -> HwpRelayoutRequest.Change {
            let section = Int.random(in: 0 ..< sections.count, using: &random)
            let count = sections[section].paragraph.count
            let paragraph = Int.random(in: 0 ..< count, using: &random)
            switch Int.random(in: 0 ..< 6, using: &random) {
            case 0, 1:
                return append("가", section: section, paragraph: paragraph)
            case 2:
                return append(
                    String(repeating: "길어지는 글 ", count: 120), section: section,
                    paragraph: paragraph
                )
            case 3:
                return try insert(
                    Array(repeating: "새 문단", count: Int.random(in: 1 ... 30, using: &random)),
                    section: section, after: paragraph
                )
            case 4 where paragraph > 0:
                let end = min(count, paragraph + Int.random(in: 1 ... 8, using: &random))
                return remove(section: section, paragraphs: paragraph ..< end)
            default:
                return removeText(section: section, paragraph: paragraph)
            }
        }
    }

    /// 실패를 그대로 되풀이할 수 있는 난수 (SplitMix64).
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }
#endif
