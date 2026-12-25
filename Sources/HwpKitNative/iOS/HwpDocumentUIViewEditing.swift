#if os(iOS)
    import HwpKitCore
    import UIKit

    extension HwpDocumentUIView {
        /// 편집한 결과를 넣는다. macOS의 같은 이름과 같은 계약이다.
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
