import CoreGraphics
import Foundation

extension HwpSelectionGeometry {
    /// 누른 단위. 가장 가까운 줄이 아니라 글자를 칠한 줄을 눌렀으면 그 줄도 든다.
    typealias PressedUnit = (ordinal: Int, line: HwpDrawnLine?)

    /// 점을 담은 단위들(`ordinals`, 문서 순서) 가운데 누른 것. 겹친 단위는 문서에서 나중의 것이다.
    ///
    /// 표 캡션은 바탕이 없어 아래의 글이 비치고, 캡션이 있는 표가 든 칸의 표들은 문서 순서와 다르게 쌓인다. 그래서
    /// 캡션을 그리는 블록이 걸리면 그린 차례를 위에서부터 보아 글자가 보이는 것을 고른다(`raisedUnits`). 보이는 글자가
    /// 없으면 캡션이 아닌 맨 위의 것이다. 다만 캡션 아래에 비칠 글이 없는 문단은 캡션에 진다 — 줄에 놓인 표를 품은 문단이
    /// 비워 둔 자리와, 문단 아래에 쌓은 표의 캡션과 겹치는 마지막 줄 밑의 줄 간격이다.
    func pressedUnit(at point: CGPoint, among ordinals: [Int], pageIndex: Int) -> PressedUnit? {
        let last = ordinals.last.map { PressedUnit($0, nil) }
        let page = document.pages[pageIndex]
        let units = units(forPage: pageIndex)
        let candidates = ordinals + raisedUnits(at: point, over: ordinals, pageIndex: pageIndex)
        guard candidates.contains(where: { units[$0].overlaps }) || candidates.count > 1 && Set(
            candidates.map { units[$0].blockIndex }
        ).contains(where: { page.blocks[$0].drawsCaption }) else { return last }
        // 겹친 문단이 많아도 그리기 명령마다 다시 훑지 않게 글로 찾는다.
        let known = Dictionary(grouping: candidates) { ObjectIdentifier(units[$0].attributedString) }
        var top: (ordinal: Int, rank: Int)?
        var isCovered = false
        for command in page.paintList.commands.reversed() {
            switch command {
            case let .drawText(text, origin, _):
                guard let ordinal = known[ObjectIdentifier(text)]?.first(where: { units[$0].rect.origin == origin }),
                      !isCovered || units[ordinal].rect.contains(point)
                else { continue }
                guard isCovered || !paintsText(at: point, pageIndex: pageIndex, unitOrdinal: ordinal) else {
                    return (ordinal, displacedLine(at: point, pageIndex: pageIndex, unitOrdinal: ordinal))
                }
                let rank = isOnInlineObject(point, pageIndex: pageIndex, unitOrdinal: ordinal)
                    ? 2 : units[ordinal].isInCaption
                    ? 1 : isBelowLines(point, pageIndex: pageIndex, unitOrdinal: ordinal) ? 2 : 0
                if rank < top?.rank ?? .max {
                    top = (ordinal, rank)
                }
            default:
                // 칠한 바탕 아래의 글은 보이지 않는다.
                guard command.covers(point) else { continue }
                if let top {
                    return (top.ordinal, nil)
                }
                isCovered = true
            }
        }
        return top.map { ($0.ordinal, nil) } ?? last
    }

    /// 제 자리 밖에 있는 점에 글자를 칠한 단위들. 글자 위치를 옮겼거나 단보다 넓은 글자가 그렇다. 캡션이나 겹침
    /// 순서대로 그리는 표의 글자와, 그 위에 그린 글자만 센다.
    private func raisedUnits(at point: CGPoint, over ordinals: [Int], pageIndex: Int) -> [Int] {
        let units = units(forPage: pageIndex)
        func isRaised(_ ordinal: Int) -> Bool {
            !units[ordinal].rect.contains(point)
                && textReaches(point, pageIndex: pageIndex, unitOrdinal: ordinal)
                && displacedLine(at: point, pageIndex: pageIndex, unitOrdinal: ordinal) != nil
        }
        // 그런 글이 걸리지 않는 점에서는 다른 글을 재지 않는다.
        guard ordinals.contains(where: { units[$0].overlaps })
            || units.indices.contains(where: { units[$0].overlaps && isRaised($0) })
        else { return [] }
        return units.indices.filter(isRaised)
    }

    /// 단위의 글자가 점에 닿을 수 있는가. 끌어서 고르는 동안 거듭 불리므로 칸의 글은 조판하지 않고 정한다.
    func textReaches(_ point: CGPoint, pageIndex: Int, unitOrdinal: Int) -> Bool {
        let bounds = textBounds(forPage: pageIndex)[unitOrdinal]
        if bounds.contains(point) {
            return true
        }
        let unit = units(forPage: pageIndex)[unitOrdinal]
        guard unit.linesOutsideRect == nil, bounds.minY <= point.y else { return false }
        // 저장된 줄보다 여러 줄로 나뉜 본문은 아래로 나간다. 조판해야 알지만 블록마다 한 번만 잰다.
        let outside = document.pages[pageIndex].blocks[unit.blockIndex].linesOutsideFrame
        return CGRect(
            x: bounds.minX - outside.width, y: bounds.minY,
            width: bounds.width + outside.width * 2, height: bounds.height + outside.height
        ).contains(point)
    }

    /// 단위마다 글자가 닿을 수 있는 자리. 본문의 줄이 제 자리 밖으로 나간 만큼은 들지 않는다.
    private func textBounds(forPage pageIndex: Int) -> [CGRect] {
        if let cached = textBoundsCache[pageIndex] {
            return cached
        }
        let bounds = units(forPage: pageIndex).map {
            HwpHitTester.textBounds($0.rect, of: $0.attributedString, overhang: $0.linesOutsideRect ?? .zero)
        }
        textBoundsCache[pageIndex] = bounds
        return bounds
    }

    /// 글자 위치를 옮겼거나 단위의 자리 밖으로 나간 글자가 있는 점에서 맨 위에 보이는 글자의 줄. 줄은 차례로
    /// 그리므로 마지막 것이다. 글꼴에 따라 글자의 위 끝이 앞 문단의 아래와 겹치므로, 옮기지 않은 글자는 첫 줄 상자의
    /// 위 끝부터 센다(`HwpEditorTextLocator`와 같다).
    private func displacedLine(at point: CGPoint, pageIndex: Int, unitOrdinal: Int) -> HwpDrawnLine? {
        let lines = drawnLines(pageIndex: pageIndex, unitOrdinal: unitOrdinal)
        let regions = textRegions(pageIndex: pageIndex, unitOrdinal: unitOrdinal)
        guard let first = lines.first,
              let top = regions.lastIndex(where: { $0.painted.contains { $0.contains(point) } }),
              regions.contains(where: { $0.moved.contains { $0.contains(point) } })
              || point.y >= first.boxTop && !units(forPage: pageIndex)[unitOrdinal].rect.contains(point)
        else { return nil }
        return lines[top]
    }

    /// 단위의 글자가 점에 있는가.
    func paintsText(at point: CGPoint, pageIndex: Int, unitOrdinal: Int) -> Bool {
        textReaches(point, pageIndex: pageIndex, unitOrdinal: unitOrdinal)
            && textRegions(pageIndex: pageIndex, unitOrdinal: unitOrdinal)
            .contains { $0.painted.contains { $0.contains(point) } }
    }

    /// 점이 단위의 마지막 줄 아래인가. 글이 없는 줄 간격이나 문단 아래 간격이다.
    private func isBelowLines(_ point: CGPoint, pageIndex: Int, unitOrdinal: Int) -> Bool {
        drawnLines(pageIndex: pageIndex, unitOrdinal: unitOrdinal).last.map {
            point.y > $0.boxTop + $0.boxHeight
        } ?? false
    }

    /// 점이 단위의 줄에 놓인 개체의 자리인가.
    private func isOnInlineObject(_ point: CGPoint, pageIndex: Int, unitOrdinal: Int) -> Bool {
        drawnLines(pageIndex: pageIndex, unitOrdinal: unitOrdinal).contains { line in
            (line.boxTop ... line.boxTop + line.boxHeight).contains(point.y)
                && line.inlineObjectSpans.contains { $0.contains(point.x) }
        }
    }

    func textRegions(pageIndex: Int, unitOrdinal: Int) -> [HwpDrawnTextLayout.LineTextRegions] {
        HwpDrawnTextLayout.lineTextRegions(
            of: drawnLines(pageIndex: pageIndex, unitOrdinal: unitOrdinal),
            in: units(forPage: pageIndex)[unitOrdinal].attributedString, hugsGlyphs: true
        )
    }
}

private extension HwpPaintCommand {
    /// 점에 바탕이나 그림이나 선을 칠하는가. 선은 그려지는 굵기까지만 본다 — 글자를 가로지르는 가는 선은 글자를
    /// 가리지 않는다.
    func covers(_ point: CGPoint) -> Bool {
        switch self {
        case let .fillRect(rect, _), let .drawImage(_, rect), let .drawPlaceholder(rect, _):
            rect.contains(point)
        case let .drawImageReference(_, rect, _, clipRect):
            rect.contains(point) && clipRect?.contains(point) != false
        case let .drawPath(path, fill, stroke, width):
            fill != nil && path.contains(point)
                || stroke != nil && HwpShapeGeometry.strokes(path, width: width, at: point)
        case let .strokeRect(rect, _, width):
            rect.insetBy(dx: -width / 2, dy: -width / 2).contains(point)
                && !rect.insetBy(dx: width / 2, dy: width / 2).contains(point)
        case .drawText, .hyperlink:
            false
        }
    }
}
