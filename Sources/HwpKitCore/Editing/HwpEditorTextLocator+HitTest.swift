import CoreGraphics
import CoreHwp
import Foundation

/// 점 → 편집 캐럿.
///
/// 선택의 히트 테스트(`HwpSelectionGeometry.position(nearest:pageIndex:)`)는 셀의 빈 자리를 눌러도
/// 가장 가까운 글자를 쪽 전체에서 고르므로 옆 셀로 새고, 한 줄 끝(10) 줄의 오른쪽을 누르면 다음
/// 줄로 넘어간다. 편집에서는 누른 칸·누른 줄에 캐럿이 서야 한다.
extension HwpEditorTextLocator {
    /// 점에서 가장 가까운 캐럿. 점이 표 셀 안이면 그 셀, 아니면 본문 문단에서 찾는다. 각주·글상자
    /// 안이거나, 셀에 이 쪽에서 편집할 글자가 없으면(되풀이된 제목 행) nil.
    package func caret(at point: CGPoint, pageIndex page: Int) -> HwpEditorCaret? {
        guard geometry.document.pages.indices.contains(page) else { return nil }
        let ordinals = pageIndex(page).ordinals
        let candidates: [Int]
        // 저장된 줄보다 여러 줄로 나뉜 문단은 다음 문단까지 내려온다. 줄이 문단 자리 밖으로 나간 만큼이다. 본문은
        // 캡션의 빈 자리로 비친 때만 본다.
        var overhangs: [Int: CGSize] = [:]
        switch container(at: point, page: page) {
        case .notEditable, .caption, .throughCaption:
            return nil
        case let .cell(cell):
            candidates = cell.paragraphs.flatMap { paragraph in
                let ordinals = paragraph.path.flatMap { ordinals[$0] } ?? []
                for ordinal in ordinals {
                    overhangs[ordinal] = paragraph.linesOutsideRect
                }
                return ordinals
            }
        case let .body(isUnderCaption):
            let body = ordinals.filter(\.key.isTopLevel).flatMap(\.value).sorted()
            candidates = body.isEmpty ? ordinals.flatMap(\.value).sorted() : body
            if isUnderCaption {
                overhangs = Dictionary(uniqueKeysWithValues: candidates.map {
                    ($0, linesOutsideRect(ofUnit: $0, page: page))
                })
            }
        }
        // 글자 위치로 옮겨진 글자는 다른 문단이나 줄의 자리에 그려질 수 있다. 보이는 글자를 눌렀으면 그 글자의
        // 문단과 줄이다.
        for ordinal in candidates.reversed() {
            guard let line = paintedLine(
                at: point, pageIndex: page, unitOrdinal: ordinal, overhang: overhangs[ordinal] ?? .zero
            ) else { continue }
            return caret(
                LineLocation(pageIndex: page, unitOrdinal: ordinal, lineIndex: line), atX: point.x
            )
        }
        guard let ordinal = nearestUnit(to: point, among: candidates, page: page) else { return nil }
        let lines = geometry.drawnLines(pageIndex: page, unitOrdinal: ordinal)
        return caret(
            LineLocation(
                pageIndex: page, unitOrdinal: ordinal,
                lineIndex: HwpSelectionGeometry.editorLineIndex(in: lines, atY: point.y)
            ),
            atX: point.x
        )
    }

    /// 단위에서 점에 글자를 칠한 마지막 줄. 끌어서 고르는 동안 거듭 불리므로 조판해 둔 줄을 쓰고, 글자가 닿을 수
    /// 없는 단위는 조판하지 않는다.
    private func paintedLine(
        at point: CGPoint, pageIndex page: Int, unitOrdinal: Int, overhang: CGSize
    ) -> Int? {
        let unit = geometry.units(forPage: page)[unitOrdinal]
        guard HwpHitTester.textBounds(
            unit.rect, of: unit.attributedString, overhang: overhang
        ).contains(point) else { return nil }
        return HwpDrawnTextLayout.lineTextRegions(
            of: geometry.drawnLines(pageIndex: page, unitOrdinal: unitOrdinal),
            in: unit.attributedString
        ).lastIndex { $0.contains { $0.contains(point) } }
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

    // MARK: 줄 → 캐럿

    /// 화면의 줄 하나.
    struct LineLocation: Hashable {
        let pageIndex: Int
        let unitOrdinal: Int
        let lineIndex: Int
    }

    /// 줄의 가로 자리 `x`에 선 캐럿.
    func caret(_ location: LineLocation, atX x: CGFloat) -> HwpEditorCaret? {
        let lines = geometry.drawnLines(
            pageIndex: location.pageIndex, unitOrdinal: location.unitOrdinal
        )
        guard lines.indices.contains(location.lineIndex) else {
            return normalized(location, offset: 0, affinity: .downstream)
        }
        let unit = geometry.units(forPage: location.pageIndex)[location.unitOrdinal]
        let found = geometry.editorCaretOffset(
            inLine: location.lineIndex, of: lines, text: unit.attributedString, atX: x
        )
        return normalized(location, offset: found.offset, affinity: found.affinity)
    }

    /// 단위 안 오프셋을 모델 자리로 옮겼다 되돌려, 번호 라벨·앞머리 정의·제어 문자 안쪽처럼 캐럿이
    /// 설 수 없는 자리를 치운다.
    func normalized(
        _ location: LineLocation, offset: Int, affinity: HwpCaretAffinity
    ) -> HwpEditorCaret? {
        let unit = geometry.units(forPage: location.pageIndex)[location.unitOrdinal]
        let raw = HwpTextPosition(
            pageIndex: location.pageIndex, blockIndex: unit.blockIndex,
            unitIndex: unit.unitIndex, characterOffset: offset
        )
        guard let position = editPosition(for: raw).flatMap({
            textPosition(for: $0, affinity: affinity, nearPage: location.pageIndex)
        }) else { return nil }
        return HwpEditorCaret(position: position, affinity: affinity)
    }

    // MARK: 점 → 단위

    /// 점에 그려진 것 가운데 맨 위의 컨테이너. 글 뒤로 배치한 개체는 글자가 그 위에 있는 자리를 글자에
    /// 내준다 — 배경으로 깐 글상자 하나가 그 위의 본문을 통째로 누를 수 없게 만들지 않는다. 캡션은 바탕이
    /// 없어, 문단의 자리라도 글자가 없으면 거기 보이는 캡션을 누른 것이다.
    private func container(at point: CGPoint, page: Int) -> HwpEditorContainerFinder.Container {
        let finder = HwpEditorContainerFinder(point: point, tester: hitTester(page: page))
        let units = geometry.units(forPage: page)
        let bodyUnits = pageIndex(page).ordinals.lazy.filter(\.key.isTopLevel).flatMap(\.value).map { units[$0] }
        let isOnBodyText = bodyUnits.contains { $0.rect.contains(point) }
        let blocks = AnyHwpBlock.paintOrdered(geometry.document.pages[page].blocks)
            .reversed().filter { $0.block.role == .body }
        // 앞에서부터 `count`개 가운데 점에 글자를 칠한 맨 위의 것. 조판해야 알므로 캡션을 만났을 때만 본다.
        func paintedText(above count: Int) -> HwpEditorContainerFinder.Container? {
            blocks.prefix(count).lazy.compactMap { [self] index, block in
                if case let .table(table) = block.payload {
                    return finder.paintedText(in: table, origin: block.frame.origin)
                }
                guard let text = HwpBlockContentWalker.plainText(of: block),
                      finder.tester.textPaints(
                          text, in: block.frame, at: point,
                          overhang: pageIndex(page).textOrdinals[ObjectIdentifier(text)].map {
                              linesOutsideRect(ofUnit: $0, page: page)
                          } ?? .zero
                      )
                else { return nil }
                return bodyUnits.contains { $0.blockIndex == index } ? .body(isUnderCaption: true) : .notEditable
            }.first
        }
        var isInCaption = false
        for (offset, (_, block)) in blocks.enumerated() {
            var found = finder.container(in: block, isUnderCaption: isInCaption)
            if case let .throughCaption(container)? = found {
                isInCaption = true
                found = container
            }
            switch found {
            case nil:
                break
            case .caption(isPainted: false)?:
                isInCaption = true
            case .caption(isPainted: true)?:
                return paintedText(above: offset) ?? .caption(isPainted: true)
            case let found?:
                guard !isInCaption else { return paintedText(above: offset) ?? found }
                return block.paintPlane == .behind && isOnBodyText ? .body(isUnderCaption: false) : found
            }
        }
        return isInCaption ? paintedText(above: blocks.count) ?? .caption(isPainted: false)
            : .body(isUnderCaption: false)
    }

    /// 점에서 가장 가까운 단위. 먼저 가로로 가장 가까운 단을 정하고 그 단 안에서 세로로 고른다 —
    /// 짧은 단의 아래 빈 자리를 누르면 옆 단이 아니라 그 단의 마지막 줄이어야 한다.
    private func nearestUnit(to point: CGPoint, among candidates: [Int], page: Int) -> Int? {
        let units = geometry.units(forPage: page)
        func horizontal(_ rect: CGRect) -> CGFloat {
            max(rect.minX - point.x, point.x - rect.maxX, 0)
        }
        func vertical(_ rect: CGRect) -> CGFloat {
            max(rect.minY - point.y, point.y - rect.maxY, 0)
        }
        guard let column = candidates.map({ units[$0].rect }).min(by: {
            (horizontal($0), vertical($0)) < (horizontal($1), vertical($1))
        }) else { return nil }
        return candidates
            .filter {
                let rect = units[$0].rect
                return rect.minX <= column.maxX && rect.maxX >= column.minX
            }
            .min {
                let lhs = units[$0].rect
                let rhs = units[$1].rect
                return (vertical(lhs), horizontal(lhs)) < (vertical(rhs), horizontal(rhs))
            }
    }
}

/// 점에 그려진 것 가운데 캐럿이 설 곳을 정한다.
private struct HwpEditorContainerFinder {
    let point: CGPoint
    let tester: HwpHitTester

    enum Container {
        /// 본문의 글. `isUnderCaption`은 캡션의 빈 자리로 비친 글자를 누른 것이다.
        case body(isUnderCaption: Bool)
        case cell(HwpTableCellFrame)
        case notEditable
        /// 표의 캡션. 칠해지지 않은 자리에 아래의 글자가 비치면 그 글자를 누르고, 없으면 편집할 수 없다.
        case caption(isPainted: Bool)
        /// 표 안에서 캡션의 빈 자리로 비친 것. 그 위에서는 글자가 있는 자리만 가린다.
        indirect case throughCaption(Container)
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
            block.frame.contains(point) ? .notEditable
                : container(of: footnote.nestedTables, origin: block.frame.origin, isUnderCaption: isUnderCaption)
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
            paintedText(in: nested.table, origin: CGPoint(
                x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
            )) != nil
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
    /// 표가 캡션의 빈 자리로 비치면(`isUnderCaption`) 점을 담은 셀보다 점에 글자를 칠한 셀이 먼저다.
    func cell(in table: HwpTableFrame, origin: CGPoint, isUnderCaption: Bool = false) -> Container? {
        func placed(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: origin.x, dy: origin.y)
        }
        func hasText(_ cell: HwpTableCellFrame) -> Bool {
            cell.paragraphs.contains { placed($0.rect).contains(point) } || paintsText(cell, origin: origin)
        }
        let cells = table.rows.flatMap(\.cells)
        var isInCaption = false
        // 문단이 점을 담은 맨 위 셀. 아래의 것을 가리지만, 글자가 없는 자리의 캡션은 못 가린다.
        var textCell: HwpTableCellFrame?
        // 이 표의 캡션 빈 자리로 비친 것이면 그렇게 알린다. 이 표보다 앞에 놓인 문단의 빈 자리가 가리지 않는다.
        func seen(_ container: Container) -> Container {
            isInCaption ? .throughCaption(container) : container
        }
        // 글자의 자리는 조판해야 알므로, 점을 담지 않은 칸의 글은 그 뒤에서 무엇을 찾았을 때만 본다.
        func noteText(of cell: HwpTableCellFrame) {
            if !isInCaption, textCell == nil, placed(cell.cellFrame).contains(point), hasText(cell) {
                textCell = cell
            }
        }
        for index in cells.indices.reversed() {
            let cell = cells[index]
            guard Self.holdsContainers(cell) else {
                noteText(of: cell)
                continue
            }
            let layers = layers(of: cell)
            for (offset, layer) in layers.enumerated() {
                guard let layer else {
                    noteText(of: cell)
                    continue
                }
                func paintedAbove() -> Container? {
                    paintedText(in: cells[(index + 1)...], origin: origin)
                        ?? paintedText(in: layers.prefix(offset), of: cell, origin: origin)
                }
                var found = container(
                    of: layer, in: cell, origin: origin, isUnderCaption: isInCaption || isUnderCaption
                )
                if case let .throughCaption(container)? = found {
                    isInCaption = true
                    found = container
                }
                switch found {
                case nil:
                    break
                case .caption(isPainted: false)?:
                    isInCaption = true
                case .caption(isPainted: true)?:
                    // 이 표보다 앞에 놓인 문단의 빈 자리는 글자와 캡션을 가리지 않는다.
                    return paintedAbove().map(Container.throughCaption) ?? .caption(isPainted: true)
                case let found?:
                    if isInCaption || isUnderCaption {
                        if let text = paintedAbove() {
                            return seen(text)
                        }
                        // 문단의 빈 자리로 비치는 글자도 그 글자를 누른 것이다.
                        guard !isInCaption, paintedText(in: [layer], of: cell, origin: origin) == nil
                        else { return seen(found) }
                    }
                    if let textCell {
                        return .cell(textCell)
                    }
                    let isBehindText = layers.prefix(offset).contains { $0 == nil }
                    guard isBehindText, hasText(cell) else { return found }
                }
            }
        }
        if isInCaption || isUnderCaption, let text = paintedText(in: table, origin: origin) {
            return seen(text)
        }
        guard !isInCaption else {
            // 칸이 바탕이나 테두리를 칠한 자리면 이 표 아래의 것은 비치지 않는다.
            let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
            return .caption(isPainted: cells.contains { $0.paints(local) })
        }
        return (textCell ?? cells.first { placed($0.cellFrame).contains(point) }).map(Container.cell)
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
            // 캡션은 셀 밖으로 나간 자리도 가린다. 글상자는 제 셀 안에서만 가린다.
            guard textbox.textbox.paintsBackground else {
                return caption(textbox.textbox, frame: placed(textbox.rect))
            }
            return placed(textbox.rect).contains(point) && placed(cell.cellFrame).contains(point)
                ? .notEditable : nil
        case .image, .shape:
            return nil
        }
    }

    /// 표에서 점에 글자를 칠한 맨 위의 칸. 글자 위치로 옮겨져 칸이나 표 밖에 그려진 글자도 본다.
    func paintedText(in table: HwpTableFrame, origin: CGPoint) -> Container? {
        paintedText(in: table.rows.flatMap(\.cells)[...], origin: origin)
    }

    private func paintedText(in cells: ArraySlice<HwpTableCellFrame>, origin: CGPoint) -> Container? {
        cells.reversed().lazy.compactMap { paintedText(in: layers(of: $0)[...], of: $0, origin: origin) }.first
    }

    private func paintedText(
        in layers: ArraySlice<HwpBlockContentWalker.ContentLayer?>, of cell: HwpTableCellFrame, origin: CGPoint
    ) -> Container? {
        layers.lazy.compactMap { layer in
            switch layer {
            case nil:
                paintsText(cell, origin: origin) ? .cell(cell) : nil
            case let .nestedTable(nested)?:
                paintedText(in: nested.table, origin: CGPoint(
                    x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
                ))
            default:
                nil
            }
        }.first
    }

    func paintsText(
        _ cell: HwpTableCellFrame, origin: CGPoint
    ) -> Bool {
        tester.paragraphsPaint(
            cell.paragraphs, at: CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        )
    }
}
