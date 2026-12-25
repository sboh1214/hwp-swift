#if os(macOS)
    import AppKit
    import CoreHwp
    import HwpKitCore
    @testable import HwpKitNative
    import XCTest

    /// 창에 올린 편집 뷰와, 그것에 보낼 실제 이벤트.
    @MainActor
    struct HwpEditorNSScreen {
        let editor: HwpDocumentEditor
        let view: HwpDocumentEditorNSView
        let window: NSWindow

        func windowPoint(page: Int, _ point: CGPoint) -> NSPoint {
            let origin = view.frameForPage(at: page).origin
            return view.documentContentView.convert(
                NSPoint(x: origin.x + point.x, y: origin.y + point.y), to: nil
            )
        }

        func mouse(
            _ type: NSEvent.EventType, page: Int, _ point: CGPoint, clicks: Int = 1,
            modifiers: NSEvent.ModifierFlags = []
        ) throws {
            let location = windowPoint(page: page, point)
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: clicks, pressure: 1
            ))
            // 활성화되지 않은 테스트 프로세스에서는 창이 첫 누름을 삼키므로, 창이 고를 뷰에
            // 바로 건넨다. 거기서부터 응답자 사슬을 타고 편집 뷰에 닿는 길은 앱과 같다.
            let target = try XCTUnwrap(window.contentView?.superview?.hitTest(location))
            switch type {
            case .leftMouseDown: target.mouseDown(with: event)
            case .leftMouseDragged: target.mouseDragged(with: event)
            default: target.mouseUp(with: event)
            }
        }

        func click(
            page: Int, _ point: CGPoint, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []
        ) throws {
            for click in 1 ... clicks {
                try mouse(.leftMouseDown, page: page, point, clicks: click, modifiers: modifiers)
                try mouse(.leftMouseUp, page: page, point, clicks: click, modifiers: modifiers)
            }
        }

        func press(
            _ characters: String, ignoringModifiers: String? = nil, code: UInt16,
            modifiers: NSEvent.ModifierFlags = []
        ) throws {
            try window.sendEvent(XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: ignoringModifiers ?? characters, isARepeat: false, keyCode: code
            )))
        }

        /// 문단의 자리가 화면에 그려진 곳.
        func caret(_ paragraph: Int, _ offset: Int) throws -> HwpEditorCaretPlacement {
            try XCTUnwrap(editor.caretPlacement(at: HwpEditorPosition(
                paragraph: HwpEditorFixture.path(paragraph), offset: offset
            )))
        }

        /// 테스트 프로세스의 창은 키 창이 되지 못해, 캐럿 표시 조건만 대신 채운다.
        private final class KeyWindow: NSWindow {
            override var isKeyWindow: Bool {
                true
            }
        }

        static func make(
            _ test: XCTestCase, _ id: String, isHwpx: Bool = false
        ) async throws -> HwpEditorNSScreen {
            try await make(test, HwpEditorFixture.editor(id, isHwpx: isHwpx))
        }

        static func make(
            _ test: XCTestCase, _ editor: HwpDocumentEditor, height: CGFloat = 900
        ) -> HwpEditorNSScreen {
            let view = HwpDocumentEditorNSView(editor: editor)
            view.pasteboard = NSPasteboard(name: .init("hwp-editor-test-\(UUID().uuidString)"))
            let window = KeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: height),
                styleMask: [.titled, .resizable], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            window.makeFirstResponder(view)
            test.addTeardownBlock { @MainActor in window.close() }
            return HwpEditorNSScreen(editor: editor, view: view, window: window)
        }

        static func point(in rect: CGRect) -> CGPoint {
            CGPoint(x: rect.minX + 1, y: rect.midY)
        }

        /// 조합 중인 글자에 그은 밑줄 수.
        var underlineCount: Int {
            view.pageLayers.values.flatMap { $0.sublayers ?? [] }.filter {
                $0.zPosition == HwpOverlayZ.markedText && !$0.isHidden
                    && ($0 as? CAShapeLayer)?.path?.isEmpty == false
            }.count
        }
    }
#endif
