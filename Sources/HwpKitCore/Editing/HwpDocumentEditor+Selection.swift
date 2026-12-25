import CoreGraphics
import CoreHwp
import Foundation

/// 캐럿을 옮기는 단위와 방향.
public enum HwpEditorMovement: Hashable, Sendable, CaseIterable {
    case characterBackward
    case characterForward
    case wordBackward
    case wordForward
    case lineUp
    case lineDown
    case lineStart
    case lineEnd
    case paragraphStart
    case paragraphEnd
    case documentStart
    case documentEnd

    var isVertical: Bool {
        self == .lineUp || self == .lineDown
    }
}

public extension HwpDocumentEditor {
    /// 캐럿이나 선택을 옮긴다. 없는 문단이거나 편집할 수 없는 자리면 `false`이고 선택은
    /// 그대로다. 글자 가운데를 가리키는 오프셋은 그 글자의 앞으로 맞춘다.
    @discardableResult
    func select(_ selection: HwpEditorSelection) -> Bool {
        guard let anchor = engine.editPosition(for: selection.anchor),
              let focus = engine.editPosition(for: selection.focus)
        else {
            return false
        }
        moveSelection(anchor: anchor, focus: focus)
        return true
    }

    /// 캐럿이 든 목록을 모두 고른다. 셀 안에서는 그 셀을, 이미 셀을 다 골랐거나 본문이면 문서
    /// 전체를 고른다.
    func selectAll() {
        let path = focus.path
        if !path.steps.isEmpty {
            let last = path.sibling(at: engine.paragraphCount(inListOf: path) - 1)
            let first = path.sibling(at: 0)
            let start = HwpEditPosition(path: first, offset: engine.startOffset(of: first))
            let end = HwpEditPosition(path: last, offset: engine.endOffset(of: last))
            if editRange != HwpEditRange(start: start, end: end) {
                moveSelection(anchor: start, focus: end)
                return
            }
        }
        moveSelection(anchor: engine.startPosition, focus: engine.endPosition)
    }

    /// 자리에 걸친 단어를 고른다.
    @discardableResult
    func selectWord(at position: HwpEditorPosition) -> Bool {
        guard let position = engine.editPosition(for: position) else {
            return false
        }
        let range = engine.wordRange(at: position)
        moveSelection(anchor: range.start, focus: range.end)
        return true
    }

    /// 캐럿을 옮긴다. 고른 구간이 있는데 늘리지 않고 좌우로 옮기면 그 구간의 끝에 선다.
    ///
    /// 줄 단위 이동은 화면의 줄바꿈을 따르므로 조판이 끝난 문단에서만 움직인다.
    /// - Returns: 캐럿이 움직였는가
    @discardableResult
    func moveCaret(_ movement: HwpEditorMovement, extendingSelection: Bool = false) -> Bool {
        commitMarkedText()
        if !extendingSelection, anchor != focus,
           movement == .characterBackward || movement == .characterForward
        {
            let range = editRange
            let edge = movement == .characterBackward ? range.start : range.end
            moveSelection(anchor: edge, focus: edge)
            return true
        }
        guard let target = target(
            of: movement, from: focus, affinity: focusAffinity, column: preferredX
        ) else {
            return false
        }
        let column = movement.isVertical ? target.column : nil
        let isMoving = target.position != focus || target.affinity != focusAffinity
            || (!extendingSelection && anchor != focus)
        moveSelection(
            anchor: extendingSelection ? anchor : target.position, focus: target.position,
            affinity: target.affinity
        )
        preferredX = column
        return isMoving
    }

    /// 문단의 처음이나 끝으로 옮긴다. 이미 거기면 이웃 문단의 처음이나 끝으로 간다.
    package func moveCaretByParagraph(forward: Bool, extendingSelection: Bool) {
        moveCaret(
            forward ? .characterForward : .characterBackward, extendingSelection: extendingSelection
        )
        moveCaret(forward ? .paragraphEnd : .paragraphStart, extendingSelection: extendingSelection)
    }

    /// 문서의 첫 자리와 마지막 자리.
    var documentSelection: HwpEditorSelection {
        HwpEditorSelection(
            anchor: engine.editorPosition(for: engine.startPosition),
            focus: engine.editorPosition(for: engine.endPosition)
        )
    }

    /// 문단의 글자. 표·그림 같은 개체는 빠지고, 탭과 줄 나눔은 그 문자로 들어간다. 편집할 수
    /// 없는 문단이면 `nil`이다.
    func text(of paragraph: HwpParagraphPath) -> String? {
        engine.editPath(for: paragraph).map {
            engine.plainText(in: HwpEditRange(
                start: HwpEditPosition(path: $0, offset: 0),
                end: HwpEditPosition(path: $0, offset: engine.length(of: $0))
            ))
        }
    }

    /// 구간의 평문. 문단은 줄 바꿈으로 가르고, 구간에 든 표는 칸을 탭으로 가른다.
    func text(in selection: HwpEditorSelection) -> String? {
        guard let anchor = engine.editPosition(for: selection.anchor),
              let focus = engine.editPosition(for: selection.focus)
        else {
            return nil
        }
        return engine.plainText(in: engine.range(from: anchor, to: focus))
    }
}

extension HwpDocumentEditor {
    /// 명령이 다룰 구간 — 셀 안팎에 걸친 선택은 표를 통째로 품은 구간이 된다.
    var editRange: HwpEditRange {
        anchor == focus ? HwpEditRange(caret: focus) : engine.range(from: anchor, to: focus)
    }

    /// 사용자가 캐럿을 옮겼다. 조합과 이어 치기를 끝낸다.
    func moveSelection(
        anchor: HwpEditPosition, focus: HwpEditPosition,
        affinity: HwpCaretAffinity = .downstream
    ) {
        commitMarkedText()
        // 입력기는 이미 그 자리인 선택을 다시 넣기도 한다. 그것은 캐럿을 옮긴 것이 아니다.
        if anchor != self.anchor || focus != self.focus {
            engine.endCoalescing()
            typingFormat = nil
            deletedText = nil
        }
        setSelection(anchor: anchor, focus: focus, affinity: affinity)
    }

    func setSelection(
        anchor: HwpEditPosition, focus: HwpEditPosition,
        affinity: HwpCaretAffinity = .downstream
    ) {
        self.anchor = anchor
        self.focus = focus
        focusAffinity = affinity
        preferredX = nil
        rewriteCaret = nil
        let selection = HwpEditorSelection(
            anchor: engine.editorPosition(for: anchor),
            focus: engine.editorPosition(for: focus)
        )
        if self.selection != selection {
            self.selection = selection
        }
        observers.forEach { $0.editorDidChangeSelection(self) }
    }

    struct Target {
        var position: HwpEditPosition
        var affinity = HwpCaretAffinity.downstream
        var column: CGFloat?
    }

    func target(
        of movement: HwpEditorMovement, from focus: HwpEditPosition,
        affinity: HwpCaretAffinity = .downstream, column: CGFloat? = nil
    ) -> Target? {
        let path = focus.path
        let position: HwpEditPosition? = switch movement {
        case .characterBackward: engine.position(before: focus)
        case .characterForward: engine.position(after: focus)
        case .wordBackward: engine.position(byWordFrom: focus, forward: false)
        case .wordForward: engine.position(byWordFrom: focus, forward: true)
        case .paragraphStart: HwpEditPosition(path: path, offset: engine.startOffset(of: path))
        case .paragraphEnd: HwpEditPosition(path: path, offset: engine.endOffset(of: path))
        case .documentStart: engine.startPosition
        case .documentEnd: engine.endPosition
        case .lineUp, .lineDown, .lineStart, .lineEnd: nil
        }
        if let position {
            return Target(position: position)
        }
        guard let caret = layout.caret(for: focus, affinity: affinity) else {
            return nil
        }
        return lineTarget(of: movement, from: caret, in: path, column: column)
    }

    private func lineTarget(
        of movement: HwpEditorMovement, from caret: HwpEditorCaret, in path: HwpEditPath,
        column: CGFloat?
    ) -> Target? {
        let column = column ?? layout.rect(of: caret)?.minX
        func line(_ direction: HwpEditorTextLocator.VerticalDirection) -> Target? {
            column.flatMap { layout.linePosition(from: caret, moving: direction, preferredX: $0) }
                .map { Target(position: $0.position, affinity: $0.affinity) }
        }
        func edge(_ caret: HwpEditorCaret?) -> Target? {
            caret.flatMap { caret in
                layout.position(of: caret).map { Target(position: $0, affinity: caret.affinity) }
            }
        }
        let next: Target? = switch movement {
        case .lineUp: line(.up)
        case .lineDown: line(.down)
        case .lineStart: edge(layout.lineStart(of: caret))
        case .lineEnd: edge(layout.lineEnd(of: caret))
        default: nil
        }
        guard let next, let position = engine.validated(next.position) else {
            // 첫 줄에서 위로, 마지막 줄에서 아래로 가면 문서의 끝에 선다. 이웃 줄이 아직 조판되지
            // 않은 것이면 그대로 있는다.
            let edge = movement == .lineUp ? engine.startPosition : engine.endPosition
            let isAtEdge = path.section == edge.path.section
                && path.paragraph == edge.path.paragraph
            return movement.isVertical && (isLayoutComplete || isAtEdge)
                ? Target(position: edge, column: column) : nil
        }
        return Target(position: position, affinity: next.affinity, column: column)
    }
}
