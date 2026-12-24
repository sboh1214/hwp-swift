import CoreHwp
import Foundation

/// 지우고 곧바로 다시 넣는 글자를 고쳐 쓰기로 다룬다.
///
/// iOS 한글 자판은 조합 표시를 쓰지 않는다. 자모를 칠 때마다 앞 글자까지 고르고, 지우고, 다시
/// 넣는다. 사용자에게는 글자 하나를 친 것이므로 모양도 실행 취소 단계도 그렇게 남아야 한다.
extension HwpDocumentEditor {
    /// 입력기가 고쳐 쓰려고 구간을 고른다. 캐럿을 옮기는 것이 아니므로 이어 치기를 끊지 않는다.
    @discardableResult
    package func selectForInput(_ selection: HwpEditorSelection) -> Bool {
        guard let anchor = engine.editPosition(for: selection.anchor),
              let focus = engine.editPosition(for: selection.focus)
        else {
            return false
        }
        guard anchor != focus, let caret = rewriteCaret ?? (isCaret ? self.focus : nil) else {
            moveSelection(anchor: anchor, focus: focus)
            return true
        }
        commitMarkedText()
        typingFormat = nil
        deletedText = nil
        setSelection(anchor: anchor, focus: focus)
        rewriteCaret = caret
        return true
    }

    private var isCaret: Bool {
        anchor == focus
    }

    /// 선택 구간을 지우고, 이어서 넣을 글자를 위해 지운 글자를 기억한다.
    func deleteSelection(kind: HwpEditKind = .command, undoSelection: HwpEditRange? = nil) -> Bool {
        if let rewriteCaret {
            return delete(
                editRange, kind: .typing, undoSelection: HwpEditRange(caret: rewriteCaret)
            )
        }
        return delete(editRange, kind: kind, undoSelection: undoSelection)
    }

    /// - Parameter undoSelection: 되돌렸을 때의 선택. nil이면 `range`다.
    func delete(_ range: HwpEditRange, kind: HwpEditKind, undoSelection: HwpEditRange?) -> Bool {
        let deleted = engine.deletedText(in: range)
        guard perform({
            try $0.replace(range, with: "", kind: kind, selection: undoSelection)
        }) else {
            return false
        }
        deletedText = deleted
        return true
    }

    /// 지운 자리에 글자를 넣는다. 지운 글자가 되돌아오면 원래 모양을, 달라진 첫 글자부터는 그
    /// 자리에 있던 글자의 모양을 준다. 그 뒤로는 왼쪽 글자를 따른다.
    func retype(_ text: String, replacing deleted: HwpDeletedText) -> Bool {
        var deleted = deleted
        // 지운 뒤에 고른 모양은 넣는 글자 모두에 쓴다.
        let change = typingFormat?.change
        let (pieces, rest) = deleted.match(text)
        for piece in pieces {
            let range = editRange
            guard perform({
                try $0.replace(
                    range, with: piece.text, shapeId: piece.shapeId, applying: change, kind: .typing
                )
            }) else {
                return false
            }
        }
        if !rest.isEmpty {
            let range = editRange
            guard perform({
                try $0.replace(range, with: rest, applying: change, kind: .typing)
            }) else {
                return false
            }
        }
        // 모양을 새로 골랐으면 이어 치는 글자는 방금 넣은 왼쪽 글자를 따른다.
        deletedText = deleted.nextShapeId == nil || change != nil ? nil : deleted
        return true
    }
}
