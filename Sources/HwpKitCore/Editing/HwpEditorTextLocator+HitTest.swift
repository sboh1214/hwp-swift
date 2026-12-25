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
        case .notEditable:
            return nil
        case let .cell(paths):
            candidates = paths.flatMap { ordinals[$0] ?? [] }
        case .body:
            let body = ordinals.filter(\.key.isTopLevel).flatMap(\.value).sorted()
            candidates = body.isEmpty ? ordinals.flatMap(\.value).sorted() : body
        }
        guard let ordinal = nearestUnit(to: point, among: candidates, page: page) else {
            return nil
        }
        let lines = geometry.drawnLines(pageIndex: page, unitOrdinal: ordinal)
        return caret(
            LineLocation(
                pageIndex: page, unitOrdinal: ordinal,
                lineIndex: HwpSelectionGeometry.editorLineIndex(in: lines, atY: point.y)
            ),
            atX: point.x
        )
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

    private enum Container {
        case body
        case cell([HwpParagraphPath])
        case notEditable
    }

    /// 점에 그려진 것 가운데 맨 위의 컨테이너. 글 뒤로 배치한 개체는 글자가 그 위에 있는 자리를 글자에
    /// 내준다 — 배경으로 깐 글상자 하나가 그 위의 본문을 통째로 누를 수 없게 만들지 않는다.
    private func container(at point: CGPoint, page: Int) -> Container {
        let isOnBodyText = pageIndex(page).ordinals.contains { path, ordinals in
            path.isTopLevel && ordinals.contains {
                geometry.units(forPage: page)[$0].rect.contains(point)
            }
        }
        let blocks = AnyHwpBlock.paintOrdered(geometry.document.pages[page].blocks)
        // 넘친 캡션 위에 그려진 본문 글자는 그대로 누른다.
        var isUnderText = false
        for (_, block) in blocks.reversed() where block.role == .body {
            guard !(isOnBodyText && block.paintPlane == .behind) else { break }
            switch block.payload {
            case let .table(table):
                if let cell = Self.cell(at: point, in: table, origin: block.frame.origin) {
                    return cell
                }
            case let .textbox(textbox):
                if block.frame.contains(point) || !isUnderText && Self.captionPaints(
                    textbox, origin: block.frame.origin, at: point
                ) {
                    return .notEditable
                }
            case .footnote:
                if block.frame.contains(point) {
                    return .notEditable
                }
            case .shape, .image, .chart, nil:
                isUnderText = isUnderText || block.frame.contains(point)
                    && HwpBlockContentWalker.plainText(of: block) != nil
            }
        }
        return .body
    }

    /// 캡션의 글과 개체가 점을 칠했는가 — 캡션보다 넓은 그림은 캡션 밖의 셀도 덮는다. 보통 글상자는 제 상자만
    /// 가린다.
    private static func captionPaints(
        _ caption: HwpTextboxFrame, origin: CGPoint, at point: CGPoint
    ) -> Bool {
        guard !caption.paintsBackground else { return false }
        let hit = HwpHitTester().containerHit(
            paragraphs: caption.paragraphs, images: caption.images, shapes: caption.shapes,
            textboxes: [], nestedTables: [],
            at: CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        )
        if case .miss = hit {
            return false
        }
        return true
    }

    /// 점을 담은 가장 안쪽 셀. 중첩 표의 깊이는 조판이 제한한다 (`HwpTableLayout.maximumNestingDepth`).
    ///
    /// 그린 순서의 거꾸로 본다 — 모든 셀의 바탕 위에 셀마다 글 뒤 개체, 글, 글 앞 개체가 차례로 쌓인다.
    private static func cell(
        at point: CGPoint, in table: HwpTableFrame, origin: CGPoint
    ) -> Container? {
        func contains(_ rect: CGRect) -> Bool {
            rect.offsetBy(dx: origin.x, dy: origin.y).contains(point)
        }
        func editable(_ cell: HwpTableCellFrame) -> Container {
            .cell(cell.paragraphs.compactMap(\.path))
        }
        func hit(
            _ layers: [HwpBlockContentWalker.ContentLayer], of cell: HwpTableCellFrame
        ) -> Container? {
            layers.reversed().lazy.compactMap { layer in
                switch layer {
                case let .nestedTable(nested):
                    Self.cell(at: point, in: nested.table, origin: CGPoint(
                        x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
                    ))
                case let .textbox(textbox):
                    // 캡션은 셀 밖으로 나간 자리도 가린다. 글상자는 제 셀 안에서만 가린다.
                    contains(textbox.rect)
                        && (!textbox.textbox.hasBackground || contains(cell.cellFrame))
                        || captionPaints(textbox.textbox, origin: CGPoint(
                            x: origin.x + textbox.rect.minX, y: origin.y + textbox.rect.minY
                        ), at: point)
                        ? .notEditable : nil
                case .image, .shape:
                    nil
                }
            }.first
        }
        let cells = table.rows.flatMap(\.cells)
        for cell in cells.reversed() {
            let layers = HwpBlockContentWalker.cellLayersInPaintOrder(cell)
            if let found = hit(layers.inFrontOfText, of: cell) {
                return found
            }
            guard cell.paragraphs.contains(where: { contains($0.rect) }) else {
                if let found = hit(layers.behindText, of: cell) {
                    return found
                }
                continue
            }
            if contains(cell.cellFrame) {
                return editable(cell)
            }
        }
        return cells.first { contains($0.cellFrame) }.map(editable)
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
