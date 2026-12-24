import CoreHwp
import Foundation

/// 운영체제 입력기와 잇는 통로. 자리를 세는 법은 `HwpEditableDocument.inputText(in:)`를 따른다.
package extension HwpDocumentEditor {
    /// 입력기에 보일 문서의 처음과 끝. 캐럿이 셀에 있으면 그 셀이다.
    var inputBounds: HwpEditorSelection {
        editorSelection(for: engine.inputBounds(around: focus.path))
    }

    /// 구간의 글. 개체와 숨은 제어 문자는 U+FFFC로 채워 자리가 어긋나지 않게 한다.
    func inputText(in selection: HwpEditorSelection) -> String {
        guard let anchor = engine.editPosition(for: selection.anchor),
              let focus = engine.editPosition(for: selection.focus)
        else {
            return ""
        }
        return engine.inputText(in: engine.range(from: anchor, to: focus))
    }

    func inputDistance(from start: HwpEditorPosition, to end: HwpEditorPosition) -> Int {
        guard let start = engine.editPosition(for: start),
              let end = engine.editPosition(for: end)
        else {
            return 0
        }
        return engine.inputDistance(from: start, to: end)
    }

    func position(
        from position: HwpEditorPosition, inputDistance distance: Int
    ) -> HwpEditorPosition? {
        engine.editPosition(for: position)
            .flatMap { engine.position(from: $0, inputDistance: distance) }
            .map(engine.editorPosition)
    }

    /// 두 자리의 문서 순서. 앞이면 음수다.
    func order(of position: HwpEditorPosition, relativeTo other: HwpEditorPosition) -> Int {
        guard let position = engine.editPosition(for: position),
              let other = engine.editPosition(for: other)
        else {
            return 0
        }
        return engine.order(of: position, relativeTo: other)
    }

    /// `position`에서 `movement`만큼 옮긴 자리. 캐럿은 그대로다.
    func position(
        from position: HwpEditorPosition, moving movement: HwpEditorMovement
    ) -> HwpEditorPosition? {
        engine.editPosition(for: position)
            .flatMap { target(of: movement, from: $0) }
            .map { engine.editorPosition(for: $0.position) }
    }

    /// 캐럿이 든 문단에서 센 구간을 고른다. 입력기가 이미 넣은 글자를 바꿀 때 쓴다.
    ///
    /// - Parameter isRewriting: 곧바로 그 구간을 확정한 글자로 바꾼다. 이어 치기를 끊지 않는다.
    @discardableResult
    func selectInput(_ range: NSRange, isRewriting: Bool = false) -> Bool {
        let paragraph = selection.focus.paragraph
        let length = engine.length(of: focus.path)
        guard range.location != NSNotFound, range.location >= 0, range.length >= 0,
              range.location <= length, range.length <= length - range.location
        else {
            return false
        }
        let selection = HwpEditorSelection(
            anchor: HwpEditorPosition(paragraph: paragraph, offset: range.location),
            focus: HwpEditorPosition(paragraph: paragraph, offset: NSMaxRange(range))
        )
        return isRewriting ? selectForInput(selection) : select(selection)
    }

    /// `selection`에서 캐럿이 든 문단에 걸친 몫. 문단 처음부터 센다.
    func inputRange(of selection: HwpEditorSelection) -> NSRange {
        guard let anchor = engine.editPosition(for: selection.anchor),
              let focus = engine.editPosition(for: selection.focus)
        else {
            return NSRange(location: NSNotFound, length: 0)
        }
        let range = engine.range(from: anchor, to: focus)
        let path = self.focus.path
        let lower = range.start.path == path ? range.start.offset : 0
        let upper = range.end.path == path ? range.end.offset : engine.length(of: path)
        return NSRange(location: lower, length: max(0, upper - lower))
    }

    /// 캐럿이 든 문단의 글 가운데 `range`에 든 몫과 실제로 준 범위.
    func inputText(in range: NSRange) -> (text: String, range: NSRange)? {
        guard range.location != NSNotFound, range.location >= 0, range.length >= 0 else {
            return nil
        }
        let length = engine.length(of: focus.path)
        let lower = min(range.location, length)
        // 끝을 모르는 쪽은 길이에 가장 큰 수를 넣는다. 더하면 넘친다.
        let upper = lower + min(range.length, length - lower)
        let text = engine.inputText(in: HwpEditRange(
            start: HwpEditPosition(path: focus.path, offset: lower),
            end: HwpEditPosition(path: focus.path, offset: upper)
        ))
        return (text, NSRange(location: lower, length: upper - lower))
    }

    /// 캐럿이 든 문단이 화면에서 나뉜 줄. 아직 조판되지 않았으면 문단이 한 줄이다.
    var inputLines: [NSRange] {
        let path = focus.path
        var lines: [NSRange] = []
        var start = 0
        var position = HwpEditPosition(path: path, offset: engine.startOffset(of: path))
        while let caret = layout.caret(for: position),
              let end = layout.lineEnd(of: caret).flatMap(layout.position),
              end.path == path, end.offset > position.offset
        {
            lines.append(NSRange(location: start, length: end.offset - start))
            start = end.offset
            position = end
        }
        let length = engine.length(of: path)
        if lines.isEmpty || start < length {
            lines.append(NSRange(location: start, length: length - start))
        }
        return lines
    }

    internal func editorSelection(for range: HwpEditRange) -> HwpEditorSelection {
        HwpEditorSelection(
            anchor: engine.editorPosition(for: range.start),
            focus: engine.editorPosition(for: range.end)
        )
    }
}

package extension HwpDocumentEditor {
    /// 조합 중인 글자가 있는가.
    var isComposing: Bool {
        composition != nil
    }
}
