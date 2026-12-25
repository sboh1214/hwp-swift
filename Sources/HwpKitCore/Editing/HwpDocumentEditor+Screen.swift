import CoreGraphics
import CoreHwp
import Foundation

/// 마우스나 손가락으로 고르는 단위.
package enum HwpEditorSelectionUnit: Hashable, Sendable {
    case character
    case word
    case paragraph
}

/// 화면에 그릴 캐럿.
package struct HwpEditorCaretPlacement: Hashable, Sendable {
    package let pageIndex: Int
    /// 쪽 왼쪽 위에서 잰 자리. 폭은 0이다.
    package let rect: CGRect
}

/// 네이티브 화면과 잇는 통로 — 화면의 자리와 문서의 자리를 오간다.
package extension HwpDocumentEditor {
    func addObserver(_ observer: any HwpDocumentEditorObserver) {
        observers.add(observer)
    }

    func removeObserver(_ observer: any HwpDocumentEditorObserver) {
        observers.remove(observer)
    }

    /// `document`의 지오메트리. 화면의 선택 하이라이트가 같은 캐시를 쓰게 나눠 준다.
    var screenGeometry: HwpSelectionGeometry? {
        layout.geometry
    }

    /// 지금까지의 편집이 모든 쪽에 나왔는가.
    var isLayoutComplete: Bool {
        layout.isComplete
    }

    // MARK: 캐럿과 하이라이트

    /// 캐럿이 그려질 곳. 그 문단이 아직 조판되지 않았으면 nil이다.
    var caretPlacement: HwpEditorCaretPlacement? {
        placement(of: focus, affinity: focusAffinity)
    }

    /// 캐럿이 있는 쪽이 지금 내용으로 조판됐는가.
    var isCaretPlacementCurrent: Bool {
        caretPlacement.map { layout.isCurrent(page: $0.pageIndex) } ?? false
    }

    /// 캐럿이 앞쪽의 조판이 끝나도 그 자리에 머무는가.
    var isCaretPlacementFinal: Bool {
        caretPlacement.map { layout.isFinal(page: $0.pageIndex) } ?? false
    }

    func caretPlacement(at position: HwpEditorPosition) -> HwpEditorCaretPlacement? {
        engine.editPosition(for: position).flatMap { placement(of: $0, affinity: .downstream) }
    }

    /// 쪽에서 고른 구간이 차지하는 칸.
    func highlightRects(forPage page: Int) -> [CGRect] {
        anchor == focus ? [] : rects(of: editRange, forPage: page)
    }

    /// 쪽에서 조합 중인 글자가 차지하는 칸.
    func markedRects(forPage page: Int) -> [CGRect] {
        composition.map { rects(of: $0.marked, forPage: page) } ?? []
    }

    func rects(of selection: HwpEditorSelection, forPage page: Int) -> [CGRect] {
        guard let anchor = engine.editPosition(for: selection.anchor),
              let focus = engine.editPosition(for: selection.focus)
        else {
            return []
        }
        return rects(of: engine.range(from: anchor, to: focus), forPage: page)
    }

    /// 화면의 글자 자리로 옮긴 선택. 양 끝이 다 조판된 때만 있다.
    var textSelection: HwpTextSelection? {
        guard let start = layout.caret(for: anchor), let end = layout.caret(for: focus) else {
            return nil
        }
        return HwpTextSelection(anchor: start.position, focus: end.position)
    }

    private func placement(
        of position: HwpEditPosition, affinity: HwpCaretAffinity
    ) -> HwpEditorCaretPlacement? {
        guard let caret = layout.caret(for: position, affinity: affinity),
              let rect = layout.rect(of: caret)
        else {
            return nil
        }
        return HwpEditorCaretPlacement(pageIndex: caret.position.pageIndex, rect: rect)
    }

    private func rects(of range: HwpEditRange, forPage page: Int) -> [CGRect] {
        guard !range.isEmpty, let geometry = layout.geometry,
              let start = layout.caret(for: range.start, nearPage: page),
              let end = layout.caret(for: range.end, affinity: .upstream, nearPage: page)
        else {
            return []
        }
        return geometry.highlightRects(
            pageIndex: page,
            selection: HwpTextSelection(anchor: start.position, focus: end.position)
        )
    }

    // MARK: 누르기와 끌기

    /// 쪽 위의 점에서 가장 가까운 자리. 각주나 글상자처럼 고칠 수 없는 곳이면 nil이다.
    func position(at point: CGPoint, pageIndex: Int) -> HwpEditorPosition? {
        location(at: point, pageIndex: pageIndex).map { engine.editorPosition(for: $0.position) }
    }

    /// 점을 눌러 캐럿을 놓거나, 두 번 눌러 단어를, 세 번 눌러 문단을 고른다.
    ///
    /// - Parameter isExtending: 지금 선택의 시작을 두고 그 점까지 늘린다.
    @discardableResult
    func beginSelection(
        at point: CGPoint, pageIndex: Int,
        unit: HwpEditorSelectionUnit = .character, isExtending: Bool = false
    ) -> Bool {
        guard let target = location(at: point, pageIndex: pageIndex) else {
            // 고칠 수 없는 곳에서 시작한 끌기는 앞서 누른 자리를 이어받지 않는다.
            selectionOrigin = nil
            return false
        }
        selectionUnit = unit
        if isExtending {
            selectionOrigin = HwpEditRange(caret: anchor)
            return extendSelection(to: point, pageIndex: pageIndex)
        }
        let range = range(of: unit, at: target.position)
        selectionOrigin = range
        moveSelection(anchor: range.start, focus: range.end, affinity: target.affinity)
        return true
    }

    /// 누른 채 끈다. 처음 고른 단위는 늘 선택에 남는다. 누른 자리가 없거나 그사이 사라졌으면
    /// 선택은 그대로다.
    @discardableResult
    func extendSelection(to point: CGPoint, pageIndex: Int) -> Bool {
        guard let origin = selectionOrigin,
              engine.validated(origin.start) == origin.start,
              engine.validated(origin.end) == origin.end,
              let target = location(at: point, pageIndex: pageIndex)
        else {
            return false
        }
        let range = range(of: selectionUnit, at: target.position)
        if engine.order(of: target.position, relativeTo: origin.start) < 0 {
            moveSelection(anchor: origin.end, focus: range.start, affinity: target.affinity)
        } else {
            let isPast = engine.order(of: range.end, relativeTo: origin.end) > 0
            moveSelection(
                anchor: origin.start, focus: isPast ? range.end : origin.end,
                affinity: target.affinity
            )
        }
        return true
    }

    /// 끌기가 끝났다.
    func endSelection() {
        selectionOrigin = nil
    }

    /// 화면의 글자 자리로 잡은 선택을 따른다.
    @discardableResult
    func select(_ selection: HwpTextSelection) -> Bool {
        guard let anchor = layout.position(of: HwpEditorCaret(position: selection.anchor))
            .flatMap(engine.validated),
            let focus = layout.position(of: HwpEditorCaret(position: selection.focus))
                .flatMap(engine.validated)
        else {
            return false
        }
        moveSelection(anchor: anchor, focus: focus)
        return true
    }

    /// 점이 고른 구간 안인가.
    func isSelected(_ point: CGPoint, pageIndex: Int) -> Bool {
        highlightRects(forPage: pageIndex).contains { $0.contains(point) }
    }

    private func location(
        at point: CGPoint, pageIndex: Int
    ) -> (position: HwpEditPosition, affinity: HwpCaretAffinity)? {
        guard let caret = layout.caret(at: point, pageIndex: pageIndex),
              let position = layout.position(of: caret).flatMap(engine.validated)
        else {
            return nil
        }
        return (position, caret.affinity)
    }

    private func range(
        of unit: HwpEditorSelectionUnit, at position: HwpEditPosition
    ) -> HwpEditRange {
        switch unit {
        case .character: HwpEditRange(caret: position)
        case .word: engine.wordRange(at: position)
        case .paragraph: engine.paragraphRange(at: position.path)
        }
    }
}
