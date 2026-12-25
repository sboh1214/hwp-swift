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
        switch container(at: point, page: page) {
        case .notEditable, .caption:
            return nil
        case let .cell(paths):
            candidates = paths.flatMap { ordinals[$0] ?? [] }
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

    /// 단위에서 점에 글자를 칠한 마지막 줄. 끌어서 고르는 동안 거듭 불리므로 조판해 둔 줄을 쓴다.
    private func paintedLine(at point: CGPoint, pageIndex page: Int, unitOrdinal: Int) -> Int? {
        let unit = geometry.units(forPage: page)[unitOrdinal]
        guard HwpHitTester.textBounds(unit.rect, of: unit.attributedString).contains(point) else {
            return nil
        }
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
        let bodyUnits = pageIndex(page).ordinals.filter(\.key.isTopLevel).values.joined().map { units[$0] }
        let isOnBodyText = bodyUnits.contains { $0.rect.contains(point) }
        let blocks = AnyHwpBlock.paintOrdered(geometry.document.pages[page].blocks)
        var isInCaption = false
        // 지금까지 본 것 가운데 점에 글자를 칠한 맨 위의 컨테이너. 조판해야 알므로 캡션을 만났을 때만 본다.
        var texts: [() -> HwpEditorContainerFinder.Container?] = []
        func paintedText() -> HwpEditorContainerFinder.Container? {
            texts.lazy.compactMap { $0() }.first
        }
        for (index, block) in blocks.reversed() where block.role == .body {
            switch finder.container(in: block) {
            case nil:
                break
            case .caption(isPainted: false)?:
                isInCaption = true
            case .caption(isPainted: true)?:
                return paintedText() ?? .caption(isPainted: true)
            case let found?:
                guard !isInCaption else { return paintedText() ?? found }
                return block.paintPlane == .behind && isOnBodyText ? .body : found
            }
            texts.append {
                if case let .table(table) = block.payload {
                    return finder.paintedText(in: table, origin: block.frame.origin)
                }
                guard let text = HwpBlockContentWalker.plainText(of: block),
                      finder.tester.textPaints(text, in: block.frame, at: point)
                else { return nil }
                return bodyUnits.contains { $0.blockIndex == index } ? .body : .notEditable
            }
        }
        return isInCaption ? paintedText() ?? .caption(isPainted: false) : .body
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
        case body
        case cell([HwpParagraphPath])
        case notEditable
        /// 표의 캡션. 칠해지지 않은 자리에 아래의 글자가 비치면 그 글자를 누르고, 없으면 편집할 수 없다.
        case caption(isPainted: Bool)

        static func cell(_ cell: HwpTableCellFrame) -> Container {
            .cell(cell.paragraphs.compactMap(\.path))
        }
    }

    /// 본문 블록이 점을 덮었으면 그 컨테이너. 글·그림·도형은 덮지 않는다.
    func container(in block: AnyHwpBlock) -> Container? {
        switch block.payload {
        case let .table(table):
            cell(in: table, origin: block.frame.origin)
        case let .textbox(textbox):
            textbox.paintsBackground
                ? (block.frame.contains(point) ? .notEditable : nil)
                : caption(textbox, frame: block.frame)
        case let .footnote(footnote):
            block.frame.contains(point) ? .notEditable
                : caption(of: footnote.nestedTables, origin: block.frame.origin)
        case .shape, .image, .chart, nil:
            nil
        }
    }

    /// 점에 놓인, 각주에 든 표의 캡션이나 그 칸에 든 캡션. 캡션은 각주의 자리 밖으로 나갈 수 있다.
    func caption(
        of tables: [HwpNestedTableFrame], origin: CGPoint
    ) -> Container? {
        var blank: Container?
        for nested in tables {
            let own = nested.caption.flatMap {
                caption($0.textbox, frame: $0.rect.offsetBy(dx: origin.x, dy: origin.y))
            }
            let inner = cell(in: nested.table, origin: CGPoint(
                x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
            ))
            for case let .caption(isPainted)? in [own, inner] {
                guard !isPainted else { return .caption(isPainted: true) }
                blank = .caption(isPainted: false)
            }
        }
        return blank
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
    func cell(
        in table: HwpTableFrame, origin: CGPoint
    ) -> Container? {
        func placed(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: origin.x, dy: origin.y)
        }
        func container(
            of layer: HwpBlockContentWalker.ContentLayer, in cell: HwpTableCellFrame
        ) -> Container? {
            switch layer {
            case let .nestedTable(nested):
                self.cell(in: nested.table, origin: placed(nested.rect).origin)
            case let .textbox(textbox):
                // 캡션은 셀 밖으로 나간 자리도 가린다. 글상자는 제 셀 안에서만 가린다.
                if textbox.textbox.paintsBackground {
                    placed(textbox.rect).contains(point) && placed(cell.cellFrame).contains(point)
                        ? .notEditable : nil
                } else {
                    caption(textbox.textbox, frame: placed(textbox.rect))
                }
            case .image, .shape:
                nil
            }
        }
        var isInCaption = false
        // 문단이 점을 담은 맨 위 셀. 아래의 것을 가리지만, 글자가 없는 자리의 캡션은 못 가린다.
        var textCell: HwpTableCellFrame?
        // 지금까지 본 것 가운데 점에 글자를 칠한 맨 위의 칸. 조판해야 알므로 캡션을 만났을 때만 본다.
        var texts: [() -> Container?] = []
        func paintedText() -> Container? {
            texts.lazy.compactMap { $0() }.first
        }
        func hasText(_ cell: HwpTableCellFrame) -> Bool {
            cell.paragraphs.contains { placed($0.rect).contains(point) }
                || paintsText(cell, origin: origin)
        }
        func hit(
            _ layers: [HwpBlockContentWalker.ContentLayer], of cell: HwpTableCellFrame,
            isBehindText: Bool = false
        ) -> Container? {
            for layer in layers.reversed() {
                switch container(of: layer, in: cell) {
                case nil:
                    break
                case .caption(isPainted: false)?:
                    isInCaption = true
                case .caption(isPainted: true)?:
                    return paintedText() ?? .caption(isPainted: true)
                case let found?:
                    guard !isInCaption else { return paintedText() ?? found }
                    if let textCell {
                        return .cell(textCell)
                    }
                    guard isBehindText, hasText(cell) else { return found }
                }
                texts.append { self.paintedText(in: [layer], origin: origin) }
            }
            return nil
        }
        let cells = table.rows.flatMap(\.cells)
        for cell in cells.reversed() {
            let layers = HwpBlockContentWalker.cellLayersInPaintOrder(cell)
            if let found = hit(layers.inFrontOfText, of: cell) {
                return found
            }
            texts.append { paintsText(cell, origin: origin) ? .cell(cell) : nil }
            // 글자의 자리는 조판해야 알므로, 점을 담지 않은 칸의 글은 그 뒤에서 무엇을 찾았을 때만 본다.
            if !isInCaption, textCell == nil, placed(cell.cellFrame).contains(point), hasText(cell) {
                textCell = cell
            }
            if let found = hit(layers.behindText, of: cell, isBehindText: true) {
                return found
            }
        }
        guard !isInCaption else { return paintedText() ?? .caption(isPainted: false) }
        return (textCell ?? cells.first { placed($0.cellFrame).contains(point) }).map(Container.cell)
    }

    /// 표에서 점에 글자를 칠한 맨 위의 칸. 글자 위치로 옮겨져 칸이나 표 밖에 그려진 글자도 본다.
    func paintedText(
        in table: HwpTableFrame, origin: CGPoint
    ) -> Container? {
        table.rows.flatMap(\.cells).reversed().lazy.compactMap { cell in
            let layers = HwpBlockContentWalker.cellLayersInPaintOrder(cell)
            return paintedText(in: layers.inFrontOfText, origin: origin)
                ?? (paintsText(cell, origin: origin) ? .cell(cell) : nil)
                ?? paintedText(in: layers.behindText, origin: origin)
        }.first
    }

    func paintedText(
        in layers: [HwpBlockContentWalker.ContentLayer], origin: CGPoint
    ) -> Container? {
        layers.reversed().lazy.compactMap { layer in
            guard case let .nestedTable(nested) = layer else { return nil }
            return paintedText(in: nested.table, origin: CGPoint(
                x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
            ))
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
