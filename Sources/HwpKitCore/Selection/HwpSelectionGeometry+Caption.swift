import CoreGraphics
import Foundation

extension HwpSelectionGeometry {
    /// 점을 담은 단위들(`ordinals`, 문서 순서) 가운데 누른 것. 겹친 단위는 문서에서 나중의 것이다.
    ///
    /// 표 캡션은 바탕이 없어 아래의 글이 비치고, 캡션이 있는 표가 든 칸의 표들은 문서 순서와 다르게 쌓인다. 그래서
    /// 캡션을 그리는 블록이 걸리면 그린 차례를 위에서부터 보아 글자가 보이는 것을 고른다. 보이는 글자가 없으면 캡션이
    /// 아닌 맨 위의 것이다.
    func visibleUnit(at point: CGPoint, among ordinals: [Int], pageIndex: Int) -> Int? {
        let page = document.pages[pageIndex]
        let units = units(forPage: pageIndex)
        guard ordinals.count > 1,
              Set(ordinals.map { units[$0].blockIndex }).contains(where: { page.blocks[$0].drawsCaption })
        else { return ordinals.last }
        // 겹친 문단이 많아도 그리기 명령마다 다시 훑지 않게 글로 찾는다.
        let known = Dictionary(grouping: ordinals) { ObjectIdentifier(units[$0].attributedString) }
        var top: Int?
        for command in page.paintList.commands.reversed() {
            switch command {
            case let .drawText(text, origin, _):
                guard let ordinal = known[ObjectIdentifier(text)]?.first(where: { units[$0].rect.origin == origin })
                else { continue }
                guard !paintsText(at: point, pageIndex: pageIndex, unitOrdinal: ordinal) else { return ordinal }
                if let top, !units[top].isInCaption || units[ordinal].isInCaption { continue }
                top = ordinal
            default:
                // 칠한 바탕 아래의 글은 보이지 않는다.
                if let top, command.covers(point) {
                    return top
                }
            }
        }
        return top ?? ordinals.last
    }

    /// 단위의 글자가 점에 있는가. 끌어서 고르는 동안 거듭 불리므로 조판해 둔 줄을 쓴다.
    private func paintsText(at point: CGPoint, pageIndex: Int, unitOrdinal: Int) -> Bool {
        HwpDrawnTextLayout.lineTextRegions(
            of: drawnLines(pageIndex: pageIndex, unitOrdinal: unitOrdinal),
            in: units(forPage: pageIndex)[unitOrdinal].attributedString
        ).contains { $0.painted.contains { $0.contains(point) } }
    }
}

private extension HwpPaintCommand {
    /// 점에 바탕이나 그림을 칠하는가.
    func covers(_ point: CGPoint) -> Bool {
        switch self {
        case let .fillRect(rect, _), let .drawImage(_, rect), let .drawPlaceholder(rect, _):
            rect.contains(point)
        case let .drawImageReference(_, rect, _, clipRect):
            rect.contains(point) && clipRect?.contains(point) != false
        case let .drawPath(path, fill, _, _):
            fill != nil && path.contains(point)
        case .strokeRect, .drawText, .hyperlink:
            false
        }
    }
}
