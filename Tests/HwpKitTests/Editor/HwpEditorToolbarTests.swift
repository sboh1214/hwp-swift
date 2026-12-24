#if os(macOS)
    import AppKit
    @testable import HwpKit
    import HwpKitCore
    import Nimble
    import SwiftUI
    import XCTest

    /// 서식 막대의 버튼을 실제로 눌러 편집되는지, 이름이 지금 서식을 말하는지 본다.
    @MainActor
    final class HwpEditorToolbarTests: XCTestCase {
        /// 테스트가 여럿 도는 기기에서는 화면 갱신이 기본 1초 안에 오지 않는다.
        private static let patience = NimbleTimeInterval.seconds(10)

        /// 막대에 놓인 차례대로의 버튼. 메뉴는 뺀다.
        private func buttons(in hosting: NSView) -> [NSButton] {
            controls(in: hosting).filter { !($0 is NSPopUpButton) }
        }

        private func controls(in view: NSView) -> [NSButton] {
            func all(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap(all)
            }
            view.layoutSubtreeIfNeeded()
            return all(view).compactMap { $0 as? NSButton }.sorted {
                $0.convert($0.bounds, to: view).minX < $1.convert($1.bounds, to: view).minX
            }
        }

        private func host(_ editor: HwpDocumentEditor) throws -> NSView {
            let hosting = NSHostingView(rootView: HwpEditorToolbar(editor: editor))
            hosting.frame = CGRect(x: 0, y: 0, width: 700, height: 60)
            let window = NSWindow(
                contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            addTeardownBlock { @MainActor in window.close() }
            try XCTSkipIf(
                buttons(in: hosting).count != 6,
                "이 macOS의 SwiftUI는 버튼을 AppKit 컨트롤로 만들지 않는다"
            )
            return hosting
        }

        func testButtonsToggleTheirFormat() async throws {
            let editor = try HwpDocumentEditor(newDocument: .hwp)
            editor.insertText("가나다")
            editor.selectAll()
            let hosting = try host(editor)
            func format() -> [Bool?] {
                let format = editor.characterFormat
                return [
                    format.isBold, format.isItalic, format.isUnderlined, format.isStruckThrough,
                ]
            }
            for index in 0 ..< 4 {
                buttons(in: hosting)[2 + index].performClick(nil)
                expect(format()) == (0 ..< 4).map { $0 <= index }
            }
            // 실행 취소와 다시 실행은 할 것이 있을 때만 눌린다.
            await expect(self.buttons(in: hosting)[0].isEnabled).toEventually(beTrue(), timeout: Self.patience)
            expect(self.buttons(in: hosting)[1].isEnabled) == false
            buttons(in: hosting)[0].performClick(nil)
            expect(format()) == [true, true, true, false]
            await expect(self.buttons(in: hosting)[1].isEnabled).toEventually(beTrue(), timeout: Self.patience)
            buttons(in: hosting)[1].performClick(nil)
            expect(format()) == [true, true, true, true]
        }

        func testLabelsSpeakTheFormat() throws {
            let editor = try HwpDocumentEditor(newDocument: .hwp)
            let toolbar = HwpEditorToolbar(editor: editor)
            expect(toolbar.sizeText) == "10pt"
            expect(toolbar.sizeAccessibilityLabel) == "글자 크기 10pt"
            expect(toolbar.alignmentAccessibilityLabel) == "문단 정렬 양쪽 정렬"
            editor.paste("가나다\n라마바")
            editor.setAlignment(.right)
            editor.moveCaret(.characterBackward, extendingSelection: true)
            editor.applyCharacterFormat(HwpEditorCharacterFormat(fontSize: 14))
            expect(toolbar.sizeText) == "14pt"
            expect(toolbar.alignmentAccessibilityLabel) == "문단 정렬 오른쪽 정렬"
            // 섞여 있으면 하나로 말하지 않는다.
            editor.selectAll()
            expect(toolbar.sizeText) == "—"
            expect(toolbar.sizeAccessibilityLabel) == "글자 크기 여러 가지"
            expect(toolbar.alignmentAccessibilityLabel) == "문단 정렬 여러 가지"
        }
    }
#endif
