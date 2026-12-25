import CoreGraphics
import Foundation
import HwpKitCore
import QuartzCore

/// 두 편집 뷰가 함께 쓰는 몫.
extension HwpDocumentViewSupport {
    /// 바뀐 쪽의 레이어에 새 그림을 넣고, 사라진 쪽의 레이어를 뗀다.
    ///
    /// 레이어를 새로 만들지 않으므로 그 위의 하이라이트가 그대로 남는다. 메모 풍선이 있는 쪽만
    /// 떼어 내, 가시 범위 갱신이 풍선까지 다시 만들게 한다.
    static func replacePages(
        _ changedPages: IndexSet, with document: HwpDocument,
        pageLayers: inout [Int: HwpPageLayer], memoPanelLayers: inout [Int: HwpPageLayer]
    ) {
        for (index, layer) in pageLayers {
            let page = document.pages[safe: index]
            if let page, !changedPages.contains(index) || (
                page.memoPanel == nil && memoPanelLayers[index] == nil
            ) {
                if changedPages.contains(index) {
                    layer.paintList = page.paintList
                }
                continue
            }
            layer.removeFromSuperlayer()
            pageLayers[index] = nil
            memoPanelLayers.removeValue(forKey: index)?.removeFromSuperlayer()
        }
    }

    /// 쪽 수나 쪽 크기가 달라졌는가 — 그렇지 않으면 쪽의 자리를 다시 셀 필요가 없다.
    static func hasNewPageFrames(
        from old: HwpDocument, to new: HwpDocument, changedPages: IndexSet
    ) -> Bool {
        old.pages.count != new.pages.count || changedPages.contains { index in
            guard let oldPage = old.pages[safe: index], let newPage = new.pages[safe: index] else {
                return true
            }
            return oldPage.size != newPage.size
                || oldPage.memoPanel?.width != newPage.memoPanel?.width
                || oldPage.memoPanel?.contentHeight != newPage.memoPanel?.contentHeight
        }
    }

    /// 조합 중인 글자 밑의 줄. 종이는 언제나 희므로 검정으로 긋는다.
    static func updateMarkedTextLayers(
        pageLayers: [Int: HwpPageLayer], markedLayers: inout [Int: CAShapeLayer],
        markedRects: (Int) -> [CGRect]
    ) {
        updateHighlightOverlays(
            pageLayers: pageLayers, overlayLayers: &markedLayers,
            highlightRects: { page in
                markedRects(page).map {
                    CGRect(x: $0.minX, y: $0.maxY - 1, width: $0.width, height: 1)
                }
            },
            fillColor: CGColor(gray: 0, alpha: 1), zPosition: HwpOverlayZ.markedText
        )
    }
}
