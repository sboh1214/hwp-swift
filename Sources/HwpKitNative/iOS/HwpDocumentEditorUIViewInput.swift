#if os(iOS)
    import HwpKitCore
    import UIKit

    /// 자판에 건네는 자리.
    final class HwpEditorTextPosition: UITextPosition {
        let value: HwpEditorPosition

        init(_ value: HwpEditorPosition) {
            self.value = value
        }
    }

    /// 자판에 건네는 구간. `lower`가 언제나 앞이다.
    final class HwpEditorTextRange: UITextRange {
        let lower: HwpEditorPosition
        let upper: HwpEditorPosition

        init(lower: HwpEditorPosition, upper: HwpEditorPosition) {
            self.lower = lower
            self.upper = upper
        }

        override var start: UITextPosition {
            HwpEditorTextPosition(lower)
        }

        override var end: UITextPosition {
            HwpEditorTextPosition(upper)
        }

        override var isEmpty: Bool {
            lower == upper
        }

        var selection: HwpEditorSelection {
            HwpEditorSelection(anchor: lower, focus: upper)
        }
    }

    // MARK: - 글자 넣고 지우기

    extension HwpDocumentEditorUIView: UITextInput {
        package var hasText: Bool {
            // 빈 문서에서도 지우기 키가 살아 있어야 앞 문단과 합칠 수 있다.
            editor.isEditable
        }

        package func insertText(_ text: String) {
            guard editor.isEditable else { return }
            handleInput {
                if text == "\n" {
                    editor.insertParagraphBreak()
                } else {
                    editor.insertText(text)
                }
            }
        }

        package func deleteBackward() {
            guard editor.isEditable else { return }
            handleInput { _ = editor.deleteBackward() }
        }

        package func text(in range: UITextRange) -> String? {
            (range as? HwpEditorTextRange).map { editor.inputText(in: $0.selection) }
        }

        package func replace(_ range: UITextRange, withText text: String) {
            guard let range = range as? HwpEditorTextRange else { return }
            handleInput {
                if editor.select(range.selection) {
                    editor.insertText(text)
                }
            }
        }

        // MARK: 선택과 조합

        package var selectedTextRange: UITextRange? {
            get {
                editor.isEditable ? textRange(of: editor.selection) : nil
            }
            set {
                guard let range = newValue as? HwpEditorTextRange else { return }
                handleInput { _ = editor.selectForInput(range.selection) }
            }
        }

        package var markedTextRange: UITextRange? {
            editor.markedSelection.map(textRange(of:))
        }

        package func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            handleInput { _ = editor.setMarkedText(markedText ?? "", selecting: selectedRange) }
        }

        package func unmarkText() {
            handleInput { editor.commitMarkedText() }
        }

        func textRange(of selection: HwpEditorSelection) -> HwpEditorTextRange {
            let isForward = editor.order(of: selection.anchor, relativeTo: selection.focus) <= 0
            return HwpEditorTextRange(
                lower: isForward ? selection.anchor : selection.focus,
                upper: isForward ? selection.focus : selection.anchor
            )
        }

        // MARK: 자리 셈

        package var beginningOfDocument: UITextPosition {
            HwpEditorTextPosition(editor.inputBounds.anchor)
        }

        package var endOfDocument: UITextPosition {
            HwpEditorTextPosition(editor.inputBounds.focus)
        }

        package func textRange(
            from fromPosition: UITextPosition, to toPosition: UITextPosition
        ) -> UITextRange? {
            guard let start = value(fromPosition), let end = value(toPosition) else { return nil }
            return textRange(of: HwpEditorSelection(anchor: start, focus: end))
        }

        package func position(
            from position: UITextPosition, offset: Int
        ) -> UITextPosition? {
            value(position)
                .flatMap { editor.position(from: $0, inputDistance: offset) }
                .map(HwpEditorTextPosition.init)
        }

        package func position(
            from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int
        ) -> UITextPosition? {
            let movement: HwpEditorMovement = switch direction {
            case .left: .characterBackward
            case .right: .characterForward
            case .up: .lineUp
            case .down: .lineDown
            @unknown default: .characterForward
            }
            var result = value(position)
            for _ in 0 ..< max(0, offset) {
                result = result.flatMap { editor.position(from: $0, moving: movement) }
            }
            return result.map(HwpEditorTextPosition.init)
        }

        package func compare(
            _ position: UITextPosition, to other: UITextPosition
        ) -> ComparisonResult {
            guard let position = value(position), let other = value(other) else {
                return .orderedSame
            }
            let order = editor.order(of: position, relativeTo: other)
            return order < 0 ? .orderedAscending : order > 0 ? .orderedDescending : .orderedSame
        }

        package func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
            guard let start = value(from), let end = value(toPosition) else { return 0 }
            return editor.inputDistance(from: start, to: end)
        }

        package func position(
            within range: UITextRange, farthestIn direction: UITextLayoutDirection
        ) -> UITextPosition? {
            direction == .left || direction == .up ? range.start : range.end
        }

        package func characterRange(
            byExtending position: UITextPosition, in direction: UITextLayoutDirection
        ) -> UITextRange? {
            self.position(from: position, in: direction, offset: 1)
                .flatMap { textRange(from: position, to: $0) }
        }

        package func baseWritingDirection(
            for _: UITextPosition, in _: UITextStorageDirection
        ) -> NSWritingDirection {
            .leftToRight
        }

        package func setBaseWritingDirection(_: NSWritingDirection, for _: UITextRange) {}

        private func value(_ position: UITextPosition) -> HwpEditorPosition? {
            (position as? HwpEditorTextPosition)?.value
        }

        // MARK: 화면의 자리

        package var textInputView: UIView {
            contentView
        }

        package func firstRect(for range: UITextRange) -> CGRect {
            selectionRects(for: range).first?.rect ?? caretRect(for: range.start)
        }

        package func caretRect(for position: UITextPosition) -> CGRect {
            value(position).flatMap(editor.caretPlacement(at:)).map(contentRect) ?? .zero
        }

        /// 화면에 보이는 쪽만 센다. 전체를 고른 긴 문서에서 모든 쪽을 셀 까닭이 없다.
        package func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
            guard let range = range as? HwpEditorTextRange else { return [] }
            let rects = visiblePageRange().flatMap { page in
                let origin = selectionPageFrame(at: page).origin
                return editor.rects(of: range.selection, forPage: page)
                    .map { $0.offsetBy(dx: origin.x, dy: origin.y) }
            }
            return rects.enumerated().map { index, rect in
                HwpEditorSelectionRect(
                    rect: rect, isFirst: index == 0, isLast: index == rects.count - 1
                )
            }
        }

        package func closestPosition(to point: CGPoint) -> UITextPosition? {
            pagePositionNearest(point)
                .flatMap { editor.position(at: $0.point, pageIndex: $0.pageIndex) }
                .map(HwpEditorTextPosition.init)
        }

        package func closestPosition(
            to point: CGPoint, within range: UITextRange
        ) -> UITextPosition? {
            guard let position = closestPosition(to: point) else { return nil }
            if compare(position, to: range.start) == .orderedAscending {
                return range.start
            }
            return compare(position, to: range.end) == .orderedDescending ? range.end : position
        }

        package func characterRange(at point: CGPoint) -> UITextRange? {
            closestPosition(to: point).flatMap { characterRange(byExtending: $0, in: .right) }
        }

        // MARK: 떠 있는 커서 (자판을 길게 눌러 끌기)

        package func beginFloatingCursor(at point: CGPoint) {
            guard let caretRect else { return }
            floatingCursorOrigin = (point, CGPoint(x: caretRect.midX, y: caretRect.midY))
        }

        package func updateFloatingCursor(at point: CGPoint) {
            guard let origin = floatingCursorOrigin else { return }
            let target = CGPoint(
                x: origin.caret.x + point.x - origin.point.x,
                y: origin.caret.y + point.y - origin.point.y
            )
            guard let (pageIndex, pagePoint) = pagePositionNearest(target) else { return }
            editor.beginSelection(at: pagePoint, pageIndex: pageIndex)
        }

        package func endFloatingCursor() {
            floatingCursorOrigin = nil
        }
    }

    private final class HwpEditorSelectionRect: UITextSelectionRect {
        private let area: CGRect
        private let isFirst: Bool
        private let isLast: Bool

        init(rect: CGRect, isFirst: Bool, isLast: Bool) {
            area = rect
            self.isFirst = isFirst
            self.isLast = isLast
        }

        override var rect: CGRect {
            area
        }

        override var writingDirection: NSWritingDirection {
            .leftToRight
        }

        override var containsStart: Bool {
            isFirst
        }

        override var containsEnd: Bool {
            isLast
        }

        override var isVertical: Bool {
            false
        }
    }
#endif
