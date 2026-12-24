#if os(macOS)
    import AppKit
    @testable import HwpKit
    import HwpKitCore
    import HwpKitNative
    import Nimble
    import SwiftUI
    import XCTest

    /// SwiftUI로 띄운 편집 화면과 도구 모음이 호스트의 편집기 하나를 함께 쓰는지 본다.
    @MainActor
    final class HwpDocumentEditorViewTests: XCTestCase {
        private final class Box {
            var zoom: CGFloat = 1
            var page = 1
            var fit: HwpZoomFit?
        }

        private func binding<Value>(
            _ box: Box, _ path: ReferenceWritableKeyPath<Box, Value>
        ) -> Binding<Value> {
            Binding(get: { box[keyPath: path] }, set: { box[keyPath: path] = $0 })
        }

        private func host<Content: View>(_ view: Content) -> NSHostingView<Content> {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = CGRect(x: 0, y: 0, width: 700, height: 640)
            let window = NSWindow(
                contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            return hosting
        }

        private func native(in view: NSView) -> HwpDocumentEditorNSView? {
            (view as? HwpDocumentEditorNSView)
                ?? view.subviews.lazy.compactMap { self.native(in: $0) }.first
        }

        private func documentHeight(in view: NSView) -> CGFloat? {
            view.layoutSubtreeIfNeeded()
            return native(in: view)?.frame.height
        }

        /// 테스트가 여럿 도는 기기에서는 화면 갱신이 기본 1초 안에 오지 않는다.
        private static let patience = NimbleTimeInterval.seconds(10)

        /// 강조색(빨강)으로 칠한 점의 개수.
        private func tintedPixels(in view: NSView) -> Int {
            view.layoutSubtreeIfNeeded()
            // 화면 배율은 기기마다 다르므로 (CI 러너는 1배) 언제나 2배로 그린다.
            guard let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else {
                return -1
            }
            bitmap.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let bytes = bitmap.bitmapData else { return -1 }
            var count = 0
            for y in 0 ..< bitmap.pixelsHigh {
                for x in 0 ..< bitmap.pixelsWide {
                    let pixel = bytes + y * bitmap.bytesPerRow + x * 4
                    if Int(pixel[0]) > Int(pixel[1]) + 25 {
                        count += 1
                    }
                }
            }
            return count
        }

        private func noori() async throws -> HwpDocumentEditor {
            let url = HwpEditorTestDocument.pair("noori")[0].url
            let editor = try await HwpDocumentLoader(fontResolver: .testDeterministic)
                .loadEditor(from: url)
            await editor.waitForLayout()
            return editor
        }

        func testViewShowsTheEditorOfTheHost() async throws {
            let editor = try await noori()
            let hosting = host(HwpDocumentEditorView(editor: editor))
            let view = try XCTUnwrap(native(in: hosting))
            expect(view.editor) === editor
            editor.selectAll()
            editor.insertText("바꾼 글")
            await editor.waitForLayout()
            expect(view.document?.pages.count) == editor.document.pages.count
        }

        func testReplacingTheEditorMakesANewNativeView() async throws {
            let first = try HwpDocumentEditor(newDocument: .hwp)
            let second = try HwpDocumentEditor(newDocument: .hwpx)
            let hosting = host(HwpDocumentEditorView(editor: first))
            expect(self.native(in: hosting)?.editor) === first
            hosting.rootView = HwpDocumentEditorView(editor: second)
            hosting.layoutSubtreeIfNeeded()
            await expect(self.native(in: hosting)?.editor).toEventually(beIdenticalTo(second), timeout: Self.patience)
        }

        func testBindingsDriveTheNativeView() async throws {
            let editor = try await noori()
            let box = Box()
            box.page = 2
            let make = { [self] in
                HwpDocumentEditorView(
                    editor: editor, zoomScale: binding(box, \.zoom),
                    fitZoom: binding(box, \.fit), currentPage: binding(box, \.page)
                )
            }
            let hosting = host(make())
            let view = try XCTUnwrap(native(in: hosting))
            await expect(view.currentVisiblePage()).toEventually(equal(1), timeout: Self.patience)
            // 뷰가 받지 않는 배율과 쪽은 실제 값으로 되돌아온다.
            box.zoom = 9
            hosting.rootView = make()
            hosting.layoutSubtreeIfNeeded()
            await expect(box.zoom).toEventually(equal(5), timeout: Self.patience)
            expect(view.zoomScale) == 5
            box.page = 99
            box.fit = .page
            hosting.rootView = make()
            hosting.layoutSubtreeIfNeeded()
            await expect(box.fit).toEventually(beNil(), timeout: Self.patience)
            await expect(box.page).toEventually(equal(editor.document.pages.count), timeout: Self.patience)
        }

        func testRefusedCommandsAndReadOnlyDocumentsAreAnnounced() async throws {
            let editor = try HwpDocumentEditor(newDocument: .hwp)
            await editor.waitForLayout()
            let plain = host(HwpDocumentEditorView(editor: editor))
            let height = try XCTUnwrap(native(in: plain)).frame.height
            editor.lastError = .readOnly(.recoveredFromDamage)
            // 띠가 생긴 만큼 문서 뷰가 줄고, 알림을 닫으면 되돌아온다.
            await expect(self.documentHeight(in: plain)).toEventually(beLessThan(height), timeout: Self.patience)
            editor.lastError = nil
            await expect(self.documentHeight(in: plain)).toEventually(equal(height), timeout: Self.patience)
        }

        func testToolbarHighlightsTheActiveFormat() async throws {
            let editor = try HwpDocumentEditor(newDocument: .hwp)
            let hosting = host(HwpEditorToolbar(editor: editor).tint(.red))
            hosting.frame.size.height = 60
            let idle = tintedPixels(in: hosting)
            editor.toggleBold()
            // 켜진 버튼은 글자색뿐 아니라 바탕까지 칠해져 점이 크게 는다.
            await expect(self.tintedPixels(in: hosting)).toEventually(beGreaterThan(idle + 800), timeout: Self.patience)
            editor.toggleBold()
            // 실행 취소 버튼이 살아난 몫은 남는다.
            await expect(self.tintedPixels(in: hosting)).toEventually(beLessThan(idle + 400), timeout: Self.patience)
        }

        func testPaletteAndAlignmentsAreDistinct() {
            let palette = HwpEditorPaletteColor.allCases
            expect(Set(palette.map(\.name)).count) == palette.count
            expect(Set(palette.map(\.color)).count) == palette.count
            let alignments = HwpEditorAlignment.allCases
            expect(Set(alignments.map(\.name)).count) == alignments.count
            expect(alignments.allSatisfy {
                NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: nil) != nil
            }) == true
            expect(HwpEditorToolbar.sizeText(10)) == "10pt"
            expect(HwpEditorToolbar.sizeText(10.25)) == "10.2pt"
        }
    }
#endif
