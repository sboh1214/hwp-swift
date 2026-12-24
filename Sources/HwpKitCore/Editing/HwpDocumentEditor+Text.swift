import CoreHwp
import Foundation

extension HwpDocumentEditor {
    /// 조합 중인 글자. 조합이 바뀔 때마다 시작 전 문서에서 다시 넣으므로, 확정하면 한 번의
    /// 편집으로 남는다.
    struct Composition {
        let snapshot: HwpEditableDocument
        /// 조합을 시작할 때의 선택 — 첫 글자가 이 구간을 대신한다.
        let range: HwpEditRange
        let format: HwpEditorCharacterFormat?
        /// 캐럿 자리에서 방금 지운 글자. 조합 글자가 그 모양을 잇는다.
        let deleted: HwpDeletedText?
        /// 시작 전 문서에서 지금 화면까지 바뀐 문단.
        var changes: [HwpParagraphChange] = []
        /// 화면의 조합 구간.
        var marked: HwpEditRange
    }
}

public extension HwpDocumentEditor {
    /// 선택 구간을 `text`로 바꾸거나 캐럿에 넣는다. 줄 바꿈은 문단을 나눈다.
    ///
    /// 조합 중이면 조합하던 글자를 `text`로 확정한다.
    @discardableResult
    func insertText(_ text: String) -> Bool {
        guard let composition else {
            guard !text.isEmpty || anchor != focus else {
                return false
            }
            // 입력기가 고쳐 쓰려고 고른 구간이면 지우고 넣는 것과 같다.
            if rewriteCaret != nil, anchor != focus, !deleteSelection() {
                return false
            }
            if anchor == focus, let deletedText {
                return retype(text, replacing: deletedText)
            }
            return replaceSelection(with: text, kind: .typing)
        }
        self.composition = nil
        return replace(composition, with: text) != nil
    }

    /// 문단을 나눈다.
    @discardableResult
    func insertParagraphBreak() -> Bool {
        commitMarkedText()
        // 캐럿에서 고른 모양은 새 문단에서 이어 친다.
        let format = typingFormat
        guard replaceSelection(with: "\n", kind: .command) else {
            return false
        }
        typingFormat = format
        return true
    }

    /// 문단을 나누지 않고 줄만 바꾼다.
    @discardableResult
    func insertLineBreak() -> Bool {
        commitMarkedText()
        return replaceSelection(with: "\u{2028}", kind: .command)
    }

    /// 선택 구간을 지운다. 캐럿이면 앞 글자를 지우고, 문단 처음이면 앞 문단과 합친다.
    ///
    /// 앞이 표나 그림이면 먼저 고르기만 한다. 한 번 더 부르면 지워진다.
    @discardableResult
    func deleteBackward() -> Bool {
        delete(forward: false)
    }

    /// 선택 구간을 지운다. 캐럿이면 뒤 글자를 지우고, 문단 끝이면 뒤 문단과 합친다.
    @discardableResult
    func deleteForward() -> Bool {
        delete(forward: true)
    }

    /// 선택 구간을 지운다. 캐럿이면 `movement`로 움직인 자리까지 지운다.
    @discardableResult
    func delete(_ movement: HwpEditorMovement) -> Bool {
        commitMarkedText()
        if anchor == focus {
            let caret = focus
            guard moveCaret(movement, extendingSelection: true), anchor != focus else {
                return false
            }
            return deleteSelection(undoSelection: HwpEditRange(caret: caret))
        }
        return deleteSelection()
    }

    // MARK: 한글 조합

    /// 조합 중인 글자를 보인다. 첫 호출이 선택 구간을 대신하고, 다음 호출은 앞서 보인 글자를
    /// 갈아 끼운다. 빈 글자는 조합을 거둔다.
    ///
    /// 화면 없이 쓰는 호스트도 이것과 `insertText(_:)`·`commitMarkedText()`로 입력기를 붙일
    /// 수 있다. 조합은 확정한 뒤 한 번의 실행 취소로 되돌아간다.
    @discardableResult
    func setMarkedText(_ text: String) -> Bool {
        setMarkedText(text, selecting: nil)
    }

    /// - Parameter selectedRange: 조합 글자 안에서 캐럿이 설 자리. nil이면 끝이다.
    @discardableResult
    package func setMarkedText(_ text: String, selecting selectedRange: NSRange?) -> Bool {
        guard composition != nil || !text.isEmpty else {
            return false
        }
        let range = editRange
        var next = composition ?? Composition(
            snapshot: engine, range: range, format: typingFormat,
            deleted: range.isEmpty ? deletedText : nil, marked: range
        )
        // 조합 글자는 한 문단 안에 머문다.
        let line = text.map { $0.isNewline ? " " : String($0) }.joined()
        guard let changes = replace(next, with: line) else {
            composition = nil
            observers.forEach { $0.editorDidEndComposition(self) }
            return false
        }
        guard !line.isEmpty else {
            composition = nil
            // 거둔 조합은 없던 일이다. 고른 모양도 그대로 남는다.
            typingFormat = next.format
            deletedText = next.deleted
            return true
        }
        next.changes = changes
        next.marked = HwpEditRange(
            start: HwpEditPosition(path: focus.path, offset: focus.offset - line.utf16.count),
            end: focus
        )
        composition = next
        if let selectedRange, NSMaxRange(selectedRange) < line.utf16.count {
            let start = next.marked.start
            setSelection(
                anchor: HwpEditPosition(
                    path: start.path, offset: start.offset + selectedRange.location
                ),
                focus: HwpEditPosition(
                    path: start.path, offset: start.offset + NSMaxRange(selectedRange)
                )
            )
        }
        return true
    }

    /// 조합 중인 글자를 그대로 확정한다. 조합 중이 아니면 아무 일도 하지 않는다.
    func commitMarkedText() {
        guard composition != nil else {
            return
        }
        composition = nil
        observers.forEach { $0.editorDidEndComposition(self) }
    }

    /// 조합 중인 글자의 구간.
    var markedSelection: HwpEditorSelection? {
        _ = contentRevision
        return composition.map {
            HwpEditorSelection(
                anchor: engine.editorPosition(for: $0.marked.start),
                focus: engine.editorPosition(for: $0.marked.end)
            )
        }
    }

    // MARK: 복사와 붙여넣기

    /// 선택 구간의 평문. 고른 것이 없거나 그림처럼 글이 없는 개체만 골랐으면 `nil`이다.
    /// 클립보드에 넣는 일은 호스트가 한다.
    func copy() -> String? {
        commitMarkedText()
        guard anchor != focus else {
            return nil
        }
        let text = engine.plainText(in: editRange)
        return text.isEmpty ? nil : text
    }

    /// ``copy()``가 돌려줄 글이 있는가. 긴 선택의 글을 만들지 않고 답한다.
    package var hasTextToCopy: Bool {
        guard anchor != focus else {
            return false
        }
        let range = editRange
        // 문단을 넘으면 적어도 줄 바꿈이 있다.
        return range.start.path != range.end.path || !engine.plainText(in: range).isEmpty
    }

    /// 선택 구간을 지우고 그 평문을 돌려준다. 돌려줄 글이 없거나 지우지 못하면 문서를 그대로 두고
    /// `nil`이다.
    func cut() -> String? {
        guard let text = copy(), deleteSelection() else {
            return nil
        }
        return text
    }

    /// 평문을 붙여 넣는다. 넣은 글자는 캐럿 자리의 모양을 따른다.
    @discardableResult
    func paste(_ text: String) -> Bool {
        commitMarkedText()
        guard !text.isEmpty else {
            return false
        }
        return replaceSelection(with: text, kind: .command)
    }
}

extension HwpDocumentEditor {
    private func delete(forward: Bool) -> Bool {
        commitMarkedText()
        guard anchor == focus else {
            return deleteSelection()
        }
        let caret = focus
        switch engine.deletion(from: caret, forward: forward) {
        case let .range(range):
            let isDeleted = delete(range, kind: .typing, undoSelection: HwpEditRange(caret: caret))
            // 뒤 글자를 지운 자리에서는 왼쪽 글자를 이어 친다.
            if forward {
                deletedText = nil
            }
            return isDeleted
        case let .object(range):
            moveSelection(anchor: range.start, focus: range.end)
            return false
        case .nothing:
            return false
        }
    }

    private func replaceSelection(with text: String, kind: HwpEditKind) -> Bool {
        let range = editRange
        let change = typingFormat?.change
        return perform { try $0.replace(range, with: text, applying: change, kind: kind) }
    }

    /// 조합을 시작하기 전 문서에서 다시 넣는다. 거절되면 시작 전 문서로 돌아가고 nil이다.
    private func replace(_ composition: Composition, with text: String) -> [HwpParagraphChange]? {
        // 화면에는 앞서 보인 글자가 있으므로, 그것을 되돌린 변화부터 이어서 알린다.
        let undone = composition.changes.reversed().map {
            HwpParagraphChange(
                section: $0.section, firstParagraph: $0.firstParagraph,
                oldCount: $0.newCount, newCount: $0.oldCount
            )
        }
        engine.restore(composition.snapshot)
        guard !text.isEmpty || !composition.range.isEmpty else {
            finish(
                HwpEditOutcome(
                    changes: undone, changesShapes: true, selection: composition.range
                ),
                changes: undone
            )
            return []
        }
        do {
            if let outcome = try engine.replace(
                composition.range, with: text, shapeId: composition.deleted?.nextShapeId,
                applying: composition.format?.change, kind: .typing
            ) {
                finish(outcome, changes: undone + outcome.changes)
                return outcome.changes
            }
        } catch {
            lastError = HwpEditorError(editing: error)
        }
        finish(
            HwpEditOutcome(changes: undone, changesShapes: true, selection: composition.range),
            changes: undone
        )
        return nil
    }
}
