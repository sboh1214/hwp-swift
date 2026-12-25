#if os(macOS)
    import AppKit
    import HwpKitCore
    @testable import HwpKitNative
    import Nimble
    import XCTest

    /// 자판을 누른 순간부터 그 쪽이 다시 조판돼 그려지기까지의 시간.
    ///
    /// 기본 실행은 noori로 경로만 지난다. `HWP_PERF=1`이면 1,030쪽 헌법주석까지 재고 목표
    /// (noori 100ms)를 검사한다. 재는 뜻이 있는 것은 릴리스 빌드뿐이다:
    /// `HWP_PERF=1 swift test -c release -Xswiftc -enable-testing --filter HwpEditorLatency`
    @MainActor
    final class HwpEditorLatencyTests: XCTestCase {
        private let isFull = ProcessInfo.processInfo.environment["HWP_PERF"] != nil

        /// 한 글자의 시간. `blocked`는 그동안 메인 스레드가 붙잡힌 시간이다.
        private struct Sample {
            let blocked: Duration
            let shown: Duration
        }

        func testNooriTyping() async throws {
            let samples = try await measure("noori", pages: [1], strokes: isFull ? 60 : 3)
            guard isFull else { return }
            expect(samples.map(\.shown).max()) < .milliseconds(100)
        }

        func testLargeDocumentTyping() async throws {
            try XCTSkipUnless(isFull, "HWP_PERF=1에서만 — 1,030쪽 전체 조판이 필요하다")
            try await measure("legacy-common-control-property", pages: [20, 500, 1000], strokes: 30)
        }

        @discardableResult
        private func measure(
            _ id: String, pages: [Int], strokes: Int
        ) async throws -> [Sample] {
            let clock = ContinuousClock()
            let data = try HwpEditorFixture.data(id)
            let start = clock.now
            let editor = try await HwpDocumentEditor.open(data)
            let opened = clock.now - start
            while editor.document.pages.isEmpty {
                await Task.yield()
            }
            let firstPage = clock.now - start
            await editor.waitForLayout()
            print("""
            HWP_PERF editor open \(id): editable \(ms(opened)), first page \(ms(firstPage)), \
            \(editor.document.pages.count) pages \(ms(clock.now - start))
            """)

            let view = HwpDocumentEditorNSView(editor: editor)
            view.frame = NSRect(x: 0, y: 0, width: 700, height: 900)
            let window = NSWindow(
                contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.layoutIfNeeded()
            window.makeFirstResponder(view)
            var samples: [Sample] = []
            for page in pages {
                view.scrollToPage(at: page)
                let size = editor.document.pages[page].size
                expect(editor.beginSelection(
                    at: CGPoint(x: size.width / 2, y: size.height / 2), pageIndex: page
                )) == true
                try await finishFirstDisplay(of: view)
                var typed: [Sample] = []
                for _ in 0 ..< strokes {
                    try await typed.append(type("가", in: view))
                }
                report("\(id) p\(page + 1)", typed)
                samples += typed
            }
            expect(editor.lastError).to(beNil())
            window.close()
            return samples
        }

        private func type(_ text: String, in view: HwpDocumentEditorNSView) async throws -> Sample {
            let clock = ContinuousClock()
            let pressed = clock.now
            view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            let blocked = clock.now - pressed
            while !view.editor.isCaretPlacementCurrent {
                await Task.yield()
            }
            draw(view)
            return Sample(blocked: blocked, shown: clock.now - pressed)
        }

        /// 처음 보인 쪽은 그림 디코드가 끝나면 한 번씩 더 그려진다. 그것은 여는 시간이지 입력
        /// 시간이 아니므로 글자를 치기 전에 끝내 둔다.
        private func finishFirstDisplay(of view: HwpDocumentEditorNSView) async throws {
            draw(view)
            try await Task.sleep(for: .milliseconds(300))
            draw(view)
        }

        /// 화면에 보이는 쪽을 실제로 그린다.
        private func draw(_ view: HwpDocumentEditorNSView) {
            view.window?.layoutIfNeeded()
            view.pageLayers.values.forEach { $0.displayIfNeeded() }
        }

        private func report(_ name: String, _ samples: [Sample]) {
            let shown = samples.map(\.shown).sorted()
            let blocked = samples.map(\.blocked).sorted()
            print("""
            HWP_PERF editor typing \(name): keystroke to screen \
            median \(ms(shown[shown.count / 2])), max \(ms(shown[shown.count - 1])); \
            main thread median \(ms(blocked[blocked.count / 2])), \
            max \(ms(blocked[blocked.count - 1])) (\(samples.count) keystrokes)
            """)
        }

        private func ms(_ duration: Duration) -> String {
            let (seconds, attoseconds) = duration.components
            return String(format: "%.1fms", Double(seconds) * 1000 + Double(attoseconds) / 1e15)
        }
    }
#endif
