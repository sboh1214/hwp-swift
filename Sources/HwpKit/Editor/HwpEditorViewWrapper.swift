import HwpKitCore
import HwpKitNative
import SwiftUI

/// 두 플랫폼의 문서 뷰에서 바인딩이 다루는 몫.
@MainActor
protocol HwpScrollableDocumentView: AnyObject {
    var zoomScale: CGFloat { get set }
    var onPageChanged: ((Int) -> Void)? { get set }
    var onZoomChanged: ((CGFloat) -> Void)? { get set }
    func currentVisiblePage() -> Int
    func scrollToPage(at index: Int)
    @discardableResult func applyFitZoom(_ fit: HwpZoomFit) -> Bool
}

/// 편집 뷰의 배율·쪽 바인딩.
///
/// 문서는 여기를 지나지 않는다. 네이티브 뷰가 편집기를 직접 관찰하므로, 글자를 칠 때마다 SwiftUI
/// 갱신을 기다리지 않는다.
struct HwpEditorViewBindings {
    let zoomScale: Binding<CGFloat>?
    let fitZoom: Binding<HwpZoomFit?>?
    let currentPage: Binding<Int>?
    /// 조판된 쪽이 늘면 아직 없던 쪽으로의 이동을 다시 해 볼 수 있어 값으로 받는다.
    let pageCount: Int
    let isComplete: Bool

    @MainActor
    func makeCoordinator() -> HwpDocumentCoordinator {
        HwpDocumentCoordinator(
            zoomScale: zoomScale, currentPage: currentPage,
            onHyperlinkTapped: nil, onUnsupportedElement: nil
        )
    }

    @MainActor
    func apply(to view: some HwpScrollableDocumentView, coordinator: HwpDocumentCoordinator) {
        coordinator.update(
            zoomScale: zoomScale, currentPage: currentPage,
            onHyperlinkTapped: nil, onUnsupportedElement: nil
        )
        view.onPageChanged = coordinator.handlePageChanged(_:)
        view.onZoomChanged = coordinator.handleZoomChanged(_:)
        // 여기서 일으킨 스크롤과 배율 변화가 되돌아와 바인딩을 덮지 않게 한다.
        coordinator.applyingBinding {
            if let zoomScale, zoomScale.wrappedValue.isFinite,
               view.zoomScale != zoomScale.wrappedValue
            {
                view.zoomScale = zoomScale.wrappedValue
            }
            if let currentPage {
                let index = hwpScrollPageIndex(fromOneBased: currentPage.wrappedValue)
                if view.currentVisiblePage() != index {
                    view.scrollToPage(at: index)
                }
            }
            if let fit = fitZoom?.wrappedValue {
                view.applyFitZoom(fit)
            }
        }
        normalize(nativeScale: view.zoomScale)
    }

    /// 뷰가 받아들이지 않은 값을 실제 값으로 되돌린다. 갱신 도중에는 상태를 쓸 수 없어 미룬다.
    @MainActor
    private func normalize(nativeScale: CGFloat) {
        if let zoomScale, hwpZoomNeedsWriteback(
            current: zoomScale.wrappedValue, native: nativeScale
        ) {
            let requested = zoomScale.wrappedValue
            Task { @MainActor in
                if hwpZoomBindingUnchanged(zoomScale.wrappedValue, requested) {
                    zoomScale.wrappedValue = nativeScale
                }
            }
        }
        if let currentPage, isComplete {
            let requested = currentPage.wrappedValue
            let clamped = min(max(1, requested), max(1, pageCount))
            if clamped != requested {
                Task { @MainActor in
                    if currentPage.wrappedValue == requested {
                        currentPage.wrappedValue = clamped
                    }
                }
            }
        }
        if let fitZoom, let requested = fitZoom.wrappedValue {
            Task { @MainActor in
                if fitZoom.wrappedValue == requested {
                    fitZoom.wrappedValue = nil
                }
            }
        }
    }
}

#if os(macOS)
    extension HwpDocumentNSView: HwpScrollableDocumentView {}

    struct HwpEditorViewWrapper: NSViewRepresentable {
        let editor: HwpDocumentEditor
        let bindings: HwpEditorViewBindings

        func makeCoordinator() -> HwpDocumentCoordinator {
            bindings.makeCoordinator()
        }

        func makeNSView(context: Context) -> HwpDocumentEditorNSView {
            let view = HwpDocumentEditorNSView(editor: editor)
            bindings.apply(to: view, coordinator: context.coordinator)
            return view
        }

        func updateNSView(_ view: HwpDocumentEditorNSView, context: Context) {
            bindings.apply(to: view, coordinator: context.coordinator)
        }

        static func dismantleNSView(
            _ view: HwpDocumentEditorNSView, coordinator _: HwpDocumentCoordinator
        ) {
            view.editor.removeObserver(view)
        }
    }

#elseif os(iOS)
    extension HwpDocumentUIView: HwpScrollableDocumentView {}

    struct HwpEditorViewWrapper: UIViewRepresentable {
        let editor: HwpDocumentEditor
        let bindings: HwpEditorViewBindings

        func makeCoordinator() -> HwpDocumentCoordinator {
            bindings.makeCoordinator()
        }

        func makeUIView(context: Context) -> HwpDocumentEditorUIView {
            let view = HwpDocumentEditorUIView(editor: editor)
            bindings.apply(to: view, coordinator: context.coordinator)
            return view
        }

        func updateUIView(_ view: HwpDocumentEditorUIView, context: Context) {
            bindings.apply(to: view, coordinator: context.coordinator)
        }

        static func dismantleUIView(
            _ view: HwpDocumentEditorUIView, coordinator _: HwpDocumentCoordinator
        ) {
            view.editor.removeObserver(view)
        }
    }
#endif
