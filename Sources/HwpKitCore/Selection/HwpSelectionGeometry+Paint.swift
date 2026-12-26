import CoreGraphics
import Foundation

// MARK: - 겹친 글에서 고르기

extension HwpSelectionGeometry {
    /// 점을 포함하는 단위 가운데 그 자리에 **보이는** 것.
    ///
    /// 단위의 상자는 단 폭 전체라 짧은 글의 상자도 옆에 보이는 다른 글을 덮는다. 상자만 견주면 글 뒤로 표의 보이는 글을
    /// 눌러도 그 위를 지나는 본문 줄의 끝이 골라진다 (PR 리뷰). 그래서 겹친 블록을 위에 그려진 것부터 훑어 이 자리에 글자를
    /// 그렸거나 무엇이든 칠한 첫 블록에서 고른다. 아무도 칠하지 않은 빈자리는 맨 위 블록의 것이다.
    ///
    /// 블록 배열은 문서 순서라 누름 판정과 같은 페인트 순서로 견준다 — 뒤에 놓인 본문이 글 앞으로 표에 가려져 있을 수 있다.
    func topmostUnitOrdinal(
        at point: CGPoint, in units: [HwpTextUnit], pageIndex: Int
    ) -> Int? {
        let contained = units.indices.filter { units[$0].rect.contains(point) }
        guard contained.count > 1 else { return contained.last }
        let byBlock = Dictionary(grouping: contained) { units[$0].blockIndex }
        let overlapping = AnyHwpBlock.paintOrdered(document.pages[pageIndex].blocks)
            .compactMap { index, block in byBlock[index].map { (block, $0) } }
            .reversed()
        for (block, ordinals) in overlapping {
            switch paint(of: block, ordinals: ordinals, in: units, at: point, pageIndex: pageIndex) {
            case let .text(ordinal):
                return ordinal
            case .covered:
                return ordinals.last
            case .clear:
                continue
            }
        }
        return overlapping.first?.1.last
    }

    /// 블록 하나가 어떤 자리에 마지막으로 그린 것
    private enum PointPaint {
        /// 이 단위의 글
        case text(Int)
        /// 글이 아닌 칠 — 아래를 가린다.
        case covered
        case clear
    }

    /// `block`의 그리기 명령을 차례로 보며 `point`에 남는 것을 찾는다. `ordinals`는 이 블록의 단위 가운데 점을 포함하는
    /// 것이다.
    private func paint(
        of block: AnyHwpBlock, ordinals: [Int], in units: [HwpTextUnit], at point: CGPoint,
        pageIndex: Int
    ) -> PointPaint {
        // 글이 있는 블록의 명령은 글꼴 해석기도 그림 저장소도 쓰지 않는다.
        HwpPaintListBuilder().paintCommands(for: block).reduce(.clear) { result, command in
            switch command {
            case let .drawText(attributed, origin, _):
                let drawn = ordinals.last {
                    units[$0].attributedString === attributed && units[$0].rect.origin == origin
                }
                return drawn.flatMap { ordinal in
                    drawnLines(pageIndex: pageIndex, unitOrdinal: ordinal)
                        .contains { $0.selectionRect.contains(point) } ? .text(ordinal) : nil
                } ?? result
            default:
                return command.covers(point) ? .covered : result
            }
        }
    }
}

private extension HwpPaintCommand {
    /// 이 점을 칠해 아래에 그려진 것을 가리는가
    func covers(_ point: CGPoint) -> Bool {
        switch self {
        case let .fillRect(rect, color):
            color.alpha > 0 && rect.contains(point)
        case let .drawPath(path, fill, _, _):
            (fill?.alpha ?? 0) > 0 && path.contains(point)
        case let .drawImage(_, rect), let .drawPlaceholder(rect, _):
            rect.contains(point)
        case let .drawImageReference(_, rect, _, clipRect):
            rect.contains(point) && clipRect?.contains(point) ?? true
        case .strokeRect, .drawText, .hyperlink:
            false
        }
    }
}
