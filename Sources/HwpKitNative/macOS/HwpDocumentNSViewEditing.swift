#if os(macOS)
    import AppKit
    import HwpKitCore

    extension HwpDocumentNSView {
        /// 편집한 결과를 넣는다. 스크롤·배율·디코드한 그림은 그대로 두고 바뀐 쪽만 다시 그린다.
        ///
        /// 색이나 굵기만 바뀐 문서는 `==`로 같다고 나오므로 (`AnyHwpBlock`) `document` 대입만으로는
        /// 화면이 바뀌지 않는다. 그래서 바뀐 쪽을 편집기에서 직접 받는다.
        func replaceEdited(
            with newDocument: HwpDocument, geometry: HwpSelectionGeometry, changedPages: IndexSet
        ) {
            guard let old = document, !old.pages.isEmpty else {
                document = newDocument
                selectionController.adopt(geometry)
                return
            }
            isReplacingEditedDocument = true
            document = newDocument
            isReplacingEditedDocument = false
            selectionController.adopt(geometry)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            accessibilityStore.remove(forPages: changedPages)
            HwpDocumentViewSupport.replacePages(
                changedPages, with: newDocument,
                pageLayers: &pageLayers, memoPanelLayers: &memoPanelLayers
            )
            if HwpDocumentViewSupport.hasNewPageFrames(
                from: old, to: newDocument, changedPages: changedPages
            ) {
                rebuildPageOrigins()
                updateContentSize()
                applyPendingFitZoom()
            }
            updateVisiblePages(range: visiblePageRange())
            CATransaction.commit()
        }
    }
#endif
