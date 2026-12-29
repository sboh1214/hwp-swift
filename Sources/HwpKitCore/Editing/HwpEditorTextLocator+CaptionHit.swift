import CoreGraphics
import Foundation

/// 표 캡션이 놓인 자리의 점 → 편집 캐럿.
///
/// 캡션은 바탕이 없어 아래의 글자와 표가 비친다. 그래서 문단과 칸의 자리가 아니라 거기 보이는 글자로 고른다.
/// 나머지 자리는 `caret(at:pageIndex:)`가 문단과 칸의 자리로 고른다.
extension HwpEditorTextLocator {
    /// 점에 표 캡션이나, 칸에 든 캡션 때문에 다른 내용과 겹치는 표가 놓였는가. 캡션보다 넓은 그림처럼 캡션의 자리
    /// 밖에 칠한 것도 센다.
    func isAroundCaption(_ point: CGPoint, page: Int) -> Bool {
        let finder = HwpEditorContainerFinder(point: point, tester: hitTester(page: page))
        return geometry.document.pages[page].blocks.contains { block in
            guard block.role == .body else { return false }
            let origin = block.frame.origin
            return switch block.payload {
            case let .textbox(textbox):
                !textbox.paintsBackground && finder.caption(textbox, frame: block.frame) != nil
            case let .table(table):
                finder.isAroundCaption(in: table, origin: origin)
            case let .footnote(footnote):
                footnote.nestedTables.contains { finder.isAroundCaption(of: $0, origin: origin) }
            case .shape, .image, .chart, nil:
                false
            }
        }
    }

    /// 캡션이 놓인 자리의 캐럿. 보이는 글자가 없거나 편집하지 않는 것이 보이면 nil.
    func caretAroundCaption(at point: CGPoint, page: Int) -> HwpEditorCaret? {
        let ordinals = pageIndex(page).ordinals
        let candidates: [Int]
        switch captionedContainer(at: point, page: page) {
        case .notEditable, .caption, .throughCaption:
            return nil
        case let .cell(cell):
            // 되풀이한 제목 행의 문단은 원본과 자리가 같아, 그대로 찾으면 앞 단에 있는 원본에 캐럿이 선다.
            guard !cell.isRepeatedHeaderClone else { return nil }
            candidates = cell.paragraphs.flatMap { $0.path.flatMap { ordinals[$0] } ?? [] }
        case .body:
            let body = ordinals.filter(\.key.isTopLevel).flatMap(\.value).sorted()
            candidates = body.isEmpty ? ordinals.flatMap(\.value).sorted() : body
        }
        // 글자 위치로 옮겨진 글자는 다른 문단이나 줄의 자리에 그려질 수 있다. 보이는 글자를 눌렀으면 그 글자의
        // 문단과 줄이다.
        for ordinal in candidates.reversed() {
            guard let line = paintedLine(at: point, pageIndex: page, unitOrdinal: ordinal) else { continue }
            return caret(
                LineLocation(pageIndex: page, unitOrdinal: ordinal, lineIndex: line), atX: point.x
            )
        }
        return nearestCaret(to: point, among: candidates, page: page)
    }

    /// 단위에서 점에 글자를 칠한 마지막 줄. 끌어서 고르는 동안 거듭 불리므로 조판해 둔 줄을 쓰고, 글자가 닿을 수
    /// 없는 단위는 조판하지 않는다.
    ///
    /// 옮겨지지 않은 글자는 그 글자가 아니라 줄 상자로 고른다. 글꼴에 따라 글자의 위 끝이 줄 상자보다 높아 앞 줄의
    /// 아래와 겹친다.
    private func paintedLine(at point: CGPoint, pageIndex page: Int, unitOrdinal: Int) -> Int? {
        guard geometry.textReaches(point, pageIndex: page, unitOrdinal: unitOrdinal) else { return nil }
        let lines = geometry.drawnLines(pageIndex: page, unitOrdinal: unitOrdinal)
        let regions = geometry.textRegions(pageIndex: page, unitOrdinal: unitOrdinal)
        guard let line = regions.lastIndex(where: { $0.painted.contains { $0.contains(point) } })
        else { return nil }
        guard !regions[line].moved.contains(where: { $0.contains(point) }) else { return line }
        return point.y >= lines[0].boxTop ? HwpSelectionGeometry.editorLineIndex(in: lines, atY: point.y) : nil
    }

    /// 이 쪽의 글을 조판해 둔 줄로 판정하는 히트 테스트. 끌어서 고르는 동안 거듭 불려도 글을 다시 조판하지 않는다.
    private func hitTester(page: Int) -> HwpHitTester {
        let ordinals = pageIndex(page).textOrdinals
        var tester = HwpHitTester()
        tester.laidOutLines = { [geometry] text, width in
            guard let ordinal = ordinals[ObjectIdentifier(text)] else { return nil }
            let rect = geometry.units(forPage: page)[ordinal].rect
            return rect.width == width
                ? (geometry.drawnLines(pageIndex: page, unitOrdinal: ordinal), rect.origin) : nil
        }
        return tester
    }

    /// 점에 그려진 것 가운데 맨 위의 컨테이너. 글 뒤로 배치한 개체는 글자가 그 위에 있는 자리를 글자에
    /// 내준다 — 배경으로 깐 글상자 하나가 그 위의 본문을 통째로 누를 수 없게 만들지 않는다. 캡션은 바탕이
    /// 없어, 문단의 자리라도 글자가 없으면 거기 보이는 캡션을 누른 것이다.
    private func captionedContainer(at point: CGPoint, page: Int) -> HwpEditorContainerFinder.Container {
        let finder = HwpEditorContainerFinder(point: point, tester: hitTester(page: page))
        let units = geometry.units(forPage: page)
        let bodyUnits = pageIndex(page).ordinals.lazy.filter(\.key.isTopLevel).flatMap(\.value).map { units[$0] }
        let isOnBodyText = bodyUnits.contains { $0.rect.contains(point) }
        let blocks = AnyHwpBlock.paintOrdered(geometry.document.pages[page].blocks)
            .reversed().filter { $0.block.role == .body }
        // 앞에서부터 `count`개 가운데 점에 글자를 칠한 맨 위의 것. 조판해야 알므로 캡션을 만났을 때만 본다. 각주의
        // 자리 밖으로 나간 각주의 표도 캡션 앞에 놓였으면 밑의 본문이 아니라 각주를 누른 것이다.
        func painted(above count: Int) -> HwpEditorContainerFinder.Painted? {
            blocks.prefix(count).lazy.compactMap { [self] index, block -> HwpEditorContainerFinder.Painted? in
                if case let .table(table) = block.payload {
                    return finder.painted(in: table, origin: block.frame.origin)
                }
                if case let .textbox(textbox) = block.payload {
                    return finder.paintsText(textbox, origin: block.frame.origin) ? .text(.notEditable) : nil
                }
                if case let .footnote(footnote) = block.payload {
                    if finder.covers(footnote, origin: block.frame.origin) { return .text(.notEditable) }
                    guard let found = finder.container(in: block, isUnderCaption: true) else { return nil }
                    if case .caption(isPainted: false) = found { return nil }
                    return .text(.notEditable)
                }
                guard let text = HwpBlockContentWalker.plainText(of: block),
                      let ordinal = pageIndex(page).textOrdinals[ObjectIdentifier(text)],
                      geometry.paintsText(at: point, pageIndex: page, unitOrdinal: ordinal)
                else { return nil }
                return .text(bodyUnits.contains { $0.blockIndex == index } ? .body : .notEditable)
            }.first
        }
        // 앞에 놓인 표의 빈 칸으로 비치는 글자. 편집하지 않는 글자는 배경으로 깐 것일 수 있어 그 칸에 진다.
        func textThroughClearCell(above count: Int) -> HwpEditorContainerFinder.Container? {
            guard case let .text(text)? = painted(above: count) else { return nil }
            if case .notEditable = text { return nil }
            return text
        }
        var isInCaption = false
        // 바탕을 칠하지 않은 칸. 그 뒤에 캡션의 글자가 보이면 캡션을 누른 것이다.
        var clearCell: HwpEditorContainerFinder.Container?
        for (offset, (_, block)) in blocks.enumerated() {
            var found = finder.container(in: block, isUnderCaption: isInCaption)
            if case let .throughCaption(container)? = found {
                isInCaption = clearCell == nil
                found = container
            }
            switch found {
            case nil:
                break
            case .caption(isPainted: false)?:
                isInCaption = clearCell == nil
            case .caption(isPainted: true)?:
                return painted(above: offset)?.container ?? .caption(isPainted: true)
            case let found?:
                // 글자나 글상자가 그 앞에 보이면 그것을 누른 것이다.
                if clearCell == nil, let front = painted(above: offset)?.container {
                    return front
                }
                clearCell = clearCell
                    ?? (!isInCaption && block.paintPlane == .behind && isOnBodyText ? .body : found)
                isInCaption = false
                guard case let .table(table) = block.payload,
                      finder.isClear(found, in: table, origin: block.frame.origin)
                else { return textThroughClearCell(above: offset + 1) ?? clearCell ?? found }
            }
        }
        if let clearCell {
            return textThroughClearCell(above: blocks.count) ?? clearCell
        }
        // 캡션이 없으면 겹쳐 그리는 표에서 칸이 없는 자리다.
        return painted(above: blocks.count)?.container ?? (isInCaption ? .caption(isPainted: false) : .body)
    }
}

/// 점에 그려진 것 가운데 캐럿이 설 곳을 정한다.
private struct HwpEditorContainerFinder {
    let point: CGPoint
    let tester: HwpHitTester

    enum Container {
        /// 본문의 글.
        case body
        case cell(HwpTableCellFrame)
        case notEditable
        /// 표의 캡션. 칠해지지 않은 자리에 아래의 글자가 비치면 그 글자를 누르고, 없으면 편집할 수 없다.
        case caption(isPainted: Bool)
        /// 표 안에서 캡션의 빈 자리로 비치거나 글자가 보여서 고른 것. 그 위에서는 글자가 있는 자리만 가린다.
        indirect case throughCaption(Container)
    }

    /// 점에 보이는 맨 위의 것.
    enum Painted {
        case text(Container)
        /// 글자가 없는 글상자의 바탕. 글상자는 제 칸 밖으로도 나간다.
        case box
        /// 표의 바탕이나 테두리. 그 아래의 글자는 보이지 않는다.
        case cover

        /// 그것을 눌렀을 때의 컨테이너. 표의 바탕을 누른 것이 어느 칸인지는 `cell(in:origin:isUnderCaption:)`이 정한다.
        var container: Container? {
            switch self {
            case let .text(container): container
            case .box: .notEditable
            case .cover: nil
            }
        }
    }

    /// 칸들에 쌓인 것 가운데 점에 보이는 맨 위의 것을 앞에서부터 찾는다. 겹친 표가 많아도 하나를 한 번만 본다.
    struct PaintedScan {
        /// 앞에서부터 쌓인 것. `layer`가 nil이면 칸의 글이다.
        let stack: [(cell: Int, layer: HwpBlockContentWalker.ContentLayer?)]
        private var count = 0
        private var top: Painted?

        init(stack: [(cell: Int, layer: HwpBlockContentWalker.ContentLayer?)]) {
            self.stack = stack
        }

        /// `position`보다 앞에 놓인 것 가운데 맨 위의 것.
        mutating func top(
            above position: Int, painted: (Int, HwpBlockContentWalker.ContentLayer?) -> Painted?
        ) -> Painted? {
            while top == nil, count < position {
                top = painted(stack[count].cell, stack[count].layer)
                count += 1
            }
            return count <= position ? top : nil
        }
    }

    /// 표의 칸에 든 표 가운데 `isAroundCaption(of:origin:)`인 것이 있는가. 되풀이한 제목 행에서는 그런 표를 품은 칸
    /// 전체를 센다 — 거기에는 캐럿을 두지 않는다.
    func isAroundCaption(in table: HwpTableFrame, origin: CGPoint) -> Bool {
        table.rows.lazy.flatMap(\.cells).contains { cell in
            cell.nestedTables.contains { isAroundCaption(of: $0, origin: origin) }
                || cell.holdsCaptionedTable && cell.isRepeatedHeaderClone
                && cell.cellFrame.offsetBy(dx: origin.x, dy: origin.y).contains(point)
        }
    }

    /// 안쪽 표나 그 칸에 든 표의 캡션이 점에 놓였는가. 차례대로 겹쳐 그리는 표(`sharesObjectOrder`)의 위와, 그 표
    /// 밖으로 나간 글자도 센다.
    func isAroundCaption(of nested: HwpNestedTableFrame, origin: CGPoint) -> Bool {
        let rect = nested.rect.offsetBy(dx: origin.x, dy: origin.y)
        if nested.sharesObjectOrder,
           rect.contains(point) || painted(in: nested.table, origin: rect.origin)?.container != nil
        {
            return true
        }
        if let caption = nested.caption, self.caption(
            caption.textbox, frame: caption.rect.offsetBy(dx: origin.x, dy: origin.y)
        ) != nil {
            return true
        }
        return isAroundCaption(in: nested.table, origin: rect.origin)
    }

    /// 표에서 찾은 것이 점에 바탕과 테두리를 칠하지 않은 칸인가.
    func isClear(_ found: Container, in table: HwpTableFrame, origin: CGPoint) -> Bool {
        guard case .cell = found else { return false }
        return !table.paints(CGPoint(x: point.x - origin.x, y: point.y - origin.y))
    }

    private func isClear(
        _ found: Container, layer: HwpBlockContentWalker.ContentLayer?, origin: CGPoint
    ) -> Bool {
        guard case let .nestedTable(nested)? = layer else { return false }
        return isClear(found, in: nested.table, origin: CGPoint(
            x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
        ))
    }

    /// 본문 블록이 점을 덮었으면 그 컨테이너. 글·그림·도형은 덮지 않는다.
    func container(in block: AnyHwpBlock, isUnderCaption: Bool) -> Container? {
        switch block.payload {
        case let .table(table):
            cell(in: table, origin: block.frame.origin, isUnderCaption: isUnderCaption)
        case let .textbox(textbox):
            textbox.paintsBackground
                ? (block.frame.contains(point) ? .notEditable : nil)
                : caption(textbox, frame: block.frame)
        case let .footnote(footnote):
            switch container(of: footnote.nestedTables, origin: block.frame.origin, isUnderCaption: isUnderCaption) {
            // 앞에 놓인 빈 칸으로 비치는 캡션은 각주의 자리 안에서도 캡션이다.
            case .caption(isPainted: true)?: .caption(isPainted: true)
            case let found: block.frame.contains(point) ? .notEditable : found
            }
        case .shape, .image, .chart, nil:
            nil
        }
    }

    /// 점에 놓인, 각주에 든 표의 캡션이나 그 칸에 든 캡션. 캡션은 각주의 자리 밖으로 나갈 수 있다. 그런 캡션이나
    /// 각주 위에 놓인 캡션(`isUnderCaption`)의 빈 자리로는 각주의 표도 비친다.
    private func container(
        of tables: [HwpNestedTableFrame], origin: CGPoint, isUnderCaption: Bool
    ) -> Container? {
        var isInCaption = false
        var isInTable = false
        for nested in tables {
            let own = nested.caption.flatMap {
                caption($0.textbox, frame: $0.rect.offsetBy(dx: origin.x, dy: origin.y))
            }
            let inner = cell(in: nested.table, origin: CGPoint(
                x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
            ))
            for found in [own, inner] {
                switch found {
                case .caption(isPainted: true)?:
                    return .caption(isPainted: true)
                case .caption(isPainted: false)?:
                    isInCaption = true
                case .throughCaption?:
                    // 비친 것이 각주의 칸이다.
                    return .throughCaption(.notEditable)
                case nil:
                    break
                default:
                    isInTable = true
                }
            }
        }
        guard isInCaption || isUnderCaption else { return nil }
        // 나란히 놓인 다른 표의 칸이나 칸 밖으로 나간 글자가 캡션의 빈 자리에 보여도 각주의 것이다.
        let isOnFootnote = isInTable || tables.contains { nested in
            painted(in: nested.table, origin: CGPoint(
                x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
            ))?.container != nil
        }
        guard isInCaption else { return isOnFootnote ? .notEditable : nil }
        return isOnFootnote ? .throughCaption(.notEditable) : .caption(isPainted: false)
    }

    /// 캡션의 글과 개체가 칠한 자리나, 칠하지 않은 캡션의 자리. 캡션보다 넓은 그림은 캡션 밖도 칠한다. 링크가
    /// 눌리는 자리는 칠한 자리보다 넓으므로(줄 사이까지) 링크로 가리지 않는다.
    func caption(
        _ caption: HwpTextboxFrame, frame: CGRect
    ) -> Container? {
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        guard !tester.paintsContent(of: caption, at: local) else {
            return .caption(isPainted: true)
        }
        return frame.contains(point) ? .caption(isPainted: false) : nil
    }

    /// 점을 담은 가장 안쪽 셀. 중첩 표의 깊이는 조판이 제한한다 (`HwpTableLayout.maximumNestingDepth`).
    ///
    /// 그린 순서의 거꾸로 본다 — 모든 셀의 바탕 위에 셀마다 글 뒤 개체, 글, 글 앞 개체가 차례로 쌓인다.
    /// 표가 캡션의 빈 자리로 비치거나(`isUnderCaption`) 칸에 차례대로 겹쳐 그리는 표가 들었으면 점을 담은 셀보다 점에
    /// 글자를 칠한 셀이 먼저다.
    func cell(in table: HwpTableFrame, origin: CGPoint, isUnderCaption: Bool = false) -> Container? {
        func placed(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: origin.x, dy: origin.y)
        }
        func hasText(_ cell: HwpTableCellFrame) -> Bool {
            cell.paragraphs.contains { placed($0.rect).contains(point) } || paintsText(cell, origin: origin)
        }
        let cells = table.rows.flatMap(\.cells)
        let picksGlyphs = isUnderCaption
            || cells.contains { $0.nestedTables.contains(where: \.sharesObjectOrder) }
        var isInCaption = false
        // 문단이 점을 담은 맨 위 셀. 아래의 것을 가리지만, 글자가 없는 자리의 캡션은 못 가린다.
        var textCell: Int?
        // 바탕을 칠하지 않은 안쪽 표의 칸. 그 뒤에 캡션의 글자가 보이면 캡션을 누른 것이다.
        var clearCell: Container?
        // 이 표의 캡션 빈 자리로 비친 것이면 그렇게 알린다. 이 표보다 앞에 놓인 문단의 빈 자리가 가리지 않는다.
        func seen(_ container: Container) -> Container {
            isInCaption ? .throughCaption(container) : container
        }
        // 글자의 자리는 조판해야 알므로, 점을 담지 않은 칸의 글은 그 뒤에서 무엇을 찾았을 때만 본다.
        func noteText(of index: Int) {
            if !isInCaption, textCell == nil, placed(cells[index].cellFrame).contains(point), hasText(cells[index]) {
                textCell = index
            }
        }
        var scan = PaintedScan(stack: cells.indices.reversed().flatMap { index in
            layers(of: cells[index]).map { (index, $0) }
        })
        func frontmost(above position: Int) -> Painted? {
            scan.top(above: position) { painted($1, of: cells[$0], origin: origin) }
        }
        // 글까지 본 칸. 그 뒤의 것은 글 뒤에 놓였다.
        var passedText: Int?
        for (position, (index, layer)) in scan.stack.enumerated() {
            let cell = cells[index]
            guard let layer else {
                noteText(of: index)
                passedText = index
                continue
            }
            var found = container(
                of: layer, in: cell, origin: origin, isUnderCaption: isInCaption || picksGlyphs
            )
            if case let .throughCaption(container)? = found {
                isInCaption = clearCell == nil
                found = container
            }
            switch found {
            case nil:
                break
            case .caption(isPainted: false)?:
                isInCaption = clearCell == nil
            case .caption(isPainted: true)?:
                // 이 표보다 앞에 놓인 문단의 빈 자리는 글자와 캡션을 가리지 않는다.
                return frontmost(above: position)?.container.map(Container.throughCaption) ?? .caption(isPainted: true)
            case let found?:
                if isInCaption || picksGlyphs {
                    if let front = frontmost(above: position) {
                        // 앞에 놓인 것이 칠한 바탕에 가려 보이지 않는다.
                        guard let container = front.container else { continue }
                        return .throughCaption(container)
                    }
                    // 문단이나 앞에 놓인 칸의 빈 자리로 비치는 글자도 그 글자를 누른 것이다.
                    if case .text? = frontmost(above: position + 1) {
                        return .throughCaption(found)
                    }
                }
                if clearCell == nil {
                    // 문단의 빈 자리는 다른 칸에서 내려온 표를 가리지 않는다.
                    if !isInCaption, let textCell, paintsText(cells[textCell], origin: origin) {
                        return .cell(cells[textCell])
                    }
                    guard isInCaption || passedText != index || !hasText(cell) else { continue }
                    clearCell = seen(found)
                    isInCaption = false
                }
                guard isClear(found, layer: layer, origin: origin) else { return clearCell }
            }
        }
        if isInCaption || picksGlyphs, case let .text(text)? = frontmost(above: scan.stack.count) {
            return .throughCaption(text)
        }
        if let clearCell {
            return clearCell
        }
        guard !isInCaption else {
            // 칸이 바탕이나 테두리를 칠한 자리면 이 표 아래의 것은 비치지 않는다.
            let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
            return .caption(isPainted: cells.contains { $0.paints(local) })
        }
        guard let index = textCell ?? cells.firstIndex(where: { placed($0.cellFrame).contains(point) })
        else { return nil }
        // 다른 칸에서 나온 글상자가 이 칸의 글을 덮었으면 글상자를 누른 것이다.
        if picksGlyphs, let position = scan.stack.firstIndex(where: { $0.cell == index && $0.layer == nil }),
           case .box? = frontmost(above: position)
        {
            return .throughCaption(.notEditable)
        }
        return .cell(cells[index])
    }

    /// 글 말고도 누를 것이 든 칸인가. 그림과 도형은 누르기를 가리지 않으므로, 큰 표의 칸마다 그것들의 순서를
    /// 정하지 않는다.
    private static func holdsContainers(_ cell: HwpTableCellFrame) -> Bool {
        !cell.nestedTables.isEmpty || !cell.textboxes.isEmpty
    }

    /// 칸에 쌓인 것을 앞에서부터. nil은 칸의 글이다.
    private func layers(of cell: HwpTableCellFrame) -> [HwpBlockContentWalker.ContentLayer?] {
        guard Self.holdsContainers(cell) else { return [nil] }
        let layers = HwpBlockContentWalker.cellLayersInPaintOrder(cell)
        return layers.inFrontOfText.reversed() + [nil] + layers.behindText.reversed()
    }

    private func container(
        of layer: HwpBlockContentWalker.ContentLayer, in cell: HwpTableCellFrame,
        origin: CGPoint, isUnderCaption: Bool
    ) -> Container? {
        func placed(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: origin.x, dy: origin.y)
        }
        switch layer {
        case let .nestedTable(nested):
            return self.cell(
                in: nested.table, origin: placed(nested.rect).origin, isUnderCaption: isUnderCaption
            )
        case let .textbox(textbox):
            // 캡션은 셀 밖으로 나간 자리도 가린다. 글상자가 셀 밖을 가렸는지는 `painted(_:of:origin:)`이 본다.
            guard textbox.textbox.paintsBackground else {
                return caption(textbox.textbox, frame: placed(textbox.rect))
            }
            return placed(textbox.rect).contains(point) && placed(cell.cellFrame).contains(point)
                ? .notEditable : nil
        case .image, .shape:
            return nil
        }
    }

    /// 표가 점에 칠한 맨 위의 것. 글자 위치로 옮겨져 칸이나 표 밖에 그려진 글자도 본다. 칸의 바탕은 모든 칸의 내용보다
    /// 아래다.
    func painted(in table: HwpTableFrame, origin: CGPoint) -> Painted? {
        let cells = table.rows.flatMap(\.cells)
        for cell in cells.reversed() {
            for layer in layers(of: cell) {
                if let content = painted(layer, of: cell, origin: origin) {
                    return content
                }
            }
        }
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        return cells.contains { $0.paints(local) } ? .cover : nil
    }

    /// 칸에 쌓인 것 하나가 점에 칠한 맨 위의 것. nil은 칸의 글이다.
    private func painted(
        _ layer: HwpBlockContentWalker.ContentLayer?, of cell: HwpTableCellFrame, origin: CGPoint
    ) -> Painted? {
        switch layer {
        case nil:
            return paintsText(cell, origin: origin) ? .text(.cell(cell)) : nil
        case let .nestedTable(nested)?:
            return painted(in: nested.table, origin: CGPoint(
                x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
            ))
        case let .textbox(textbox)?:
            let rect = textbox.rect.offsetBy(dx: origin.x, dy: origin.y)
            guard !paintsText(textbox.textbox, origin: rect.origin) else { return .text(.notEditable) }
            return textbox.textbox.paintsBackground && rect.contains(point) ? .box : nil
        case .image?, .shape?:
            return nil
        }
    }

    /// 글상자가 점에 글자를 칠했는가. 글자는 글상자나 그것을 품은 칸의 밖에도 칠해진다. 캡션은 `caption(_:frame:)`이 본다.
    func paintsText(_ textbox: HwpTextboxFrame, origin: CGPoint) -> Bool {
        textbox.paintsBackground && tester.paragraphsPaint(
            textbox.paragraphs, at: CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        )
    }

    /// 각주가 점에 글자나 글상자를 칠했는가. 둘 다 각주의 자리 밖으로 나갈 수 있다. 각주에 든 표는
    /// `container(of:origin:isUnderCaption:)`이 본다.
    func covers(_ footnote: HwpFootnoteBlock, origin: CGPoint) -> Bool {
        tester.paragraphsPaint(footnote.paragraphs, at: CGPoint(x: point.x - origin.x, y: point.y - origin.y))
            || footnote.textboxes.contains { textbox in
                let rect = textbox.rect.offsetBy(dx: origin.x, dy: origin.y)
                return rect.contains(point) || paintsText(textbox.textbox, origin: rect.origin)
            }
    }

    func paintsText(
        _ cell: HwpTableCellFrame, origin: CGPoint
    ) -> Bool {
        tester.paragraphsPaint(
            cell.paragraphs, at: CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        )
    }
}

private extension HwpTableCellFrame {
    var isRepeatedHeaderClone: Bool {
        paragraphs.contains { HwpSelectionGeometry.isRepeatedHeaderClone($0.attributedString) }
    }
}
