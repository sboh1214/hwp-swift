import CoreGraphics
import Foundation

/// 개체 여럿의 가장 낮은 바닥
struct HwpTableCellObjectBottoms {
    /// 칸이 담는 것들
    private(set) var held = -CGFloat.greatestFiniteMagnitude
    /// 칸이 담지 않는 겹침 개체까지
    private(set) var all = -CGFloat.greatestFiniteMagnitude
    /// 그려진 바닥 (`HwpUncutCellObject.drawnBottom`)
    private(set) var drawn = -CGFloat.greatestFiniteMagnitude

    mutating func add(_ object: HwpUncutCellObject) {
        all = max(all, object.bottom)
        drawn = max(drawn, object.drawnBottom)
        if !object.isFree {
            held = max(held, object.bottom)
        }
    }

    /// `lines`는 `extent`의 첫 문단에 놓인 줄 안 개체들의, 칸의 높이에 드는 바닥이다.
    mutating func add(_ extent: HwpTableCellObjectExtent, lines: CGFloat) {
        held = max(held, lines, extent.heldBottom)
        all = max(all, lines, extent.bottom)
        drawn = max(drawn, extent.drawnBottom)
    }

    mutating func add(_ other: HwpTableCellObjectBottoms) {
        held = max(held, other.held)
        all = max(all, other.all)
        drawn = max(drawn, other.drawn)
    }
}

/// 칸 하나의 개체들이 딸린 자리와 바닥을 읽는다.
struct HwpTableCellObjectReader {
    let paragraphs: HwpTableCellParagraphs
    let placement: HwpTableCellContentPlacement
    /// 칸 내용이 시작하는 자리. 이어진 조각은 앞 문단의 개체가 첫 문단보다 위에 놓일 수 있다.
    let contentTop: CGFloat
    /// 줄이 상자 밖에 그려지는 문단의 바닥 — 줄 안 개체가 있는 문단만 한 번씩 잰다.
    private var ends: [Int: CGFloat] = [:]

    init(_ cell: HwpTableCellFrame) {
        paragraphs = cell.paragraphList
        placement = cell.contentPlacement
        let top = cell.cellFrame.minY + placement.leadingMargin
        contentTop = paragraphs.first.map { first in
            first.rect.minY - first.spacingBefore <= top + 0.5 ? first.rect.minY : top
        } ?? top
    }

    /// 그려진 개체의 자리 — 줄 안 개체는 제 줄에, 칸이 담지 않는 겹침 개체는 앵커 문단에, 나머지는 그려진 상단에
    /// 딸린다.
    mutating func object(
        drawnIn rect: CGRect, order: Int, cutTop: CGFloat
    ) -> HwpUncutCellObject {
        let overlay = placement.overlayPosition(of: order)
        let line = placement.linePosition(of: order)
        return HwpUncutCellObject(
            anchor: HwpTableCellObjectAnchor(top: rect.minY, line: line ?? overlay),
            bottom: min(rect.maxY, line.map { end(of: $0.paragraph) } ?? rect.maxY),
            drawnBottom: rect.maxY, isInLine: line != nil, isFree: overlay != nil,
            isLineRemainder: line == nil && placement.isLineRemainder(order),
            drawnTop: rect.minY, cutTop: cutTop
        )
    }

    /// `index`번째 문단의 줄 안 개체가 칸의 높이에 드는 끝
    private mutating func end(of index: Int) -> CGFloat {
        if let end = ends[index] {
            return end
        }
        let end = paragraphs.indices ~= index && paragraphs[index].overrunsCache
            ? paragraphs[index].lastLineBottom : .greatestFiniteMagnitude
        ends[index] = end
        return end
    }

    /// `list`의 가장 낮은 바닥
    mutating func bottoms(
        of list: HwpTableCellObjectList<some HwpTableCellObject>
    ) -> HwpTableCellObjectBottoms {
        var bottoms = bottoms(of: list.lined)
        bottoms.add(self.bottoms(of: list.placed))
        return bottoms
    }

    private mutating func bottoms(
        of list: HwpTableCellContentList<some HwpTableCellObject>
    ) -> HwpTableCellObjectBottoms {
        var bottoms = HwpTableCellObjectBottoms()
        for index in list.indices {
            if let rest = list.rest(from: index) {
                bottoms.add(rest, lines: rest.lines.map {
                    min($0.drawnBottom, end(of: placement.firstLine(ofParagraph: $0.paragraph).paragraph))
                } ?? -.greatestFiniteMagnitude)
                return bottoms
            }
            bottoms.add(list[index].uncut(in: &self))
        }
        return bottoms
    }

    /// 줄 차례로 늘어선 `list`에서 `index`번째 문단의 줄에 놓인 것들의 가장 낮은 그려진 바닥. 없으면 음의 최댓값이다.
    mutating func drawnLineBottom(
        ofParagraph index: Int, in list: HwpTableCellContentList<some HwpTableCellObject>
    ) -> CGFloat {
        func paragraph(of order: Int) -> Int {
            (placement.linePosition(of: order) ?? placement.overlayPosition(of: order))?.paragraph ?? -1
        }
        let whole = placement.undroppedPosition(.init(paragraph: index, line: 0)).paragraph
        var bottom = -CGFloat.greatestFiniteMagnitude
        for position in list.end(from: 0, while: { paragraph(of: $0.sourceOrder) < index }) ..< list.count {
            if let rest = list.rest(from: position) {
                return max(bottom, rest.lines.flatMap { $0.paragraph == whole ? $0.drawnBottom : nil } ?? bottom)
            }
            let object = list[position]
            guard paragraph(of: object.sourceOrder) == index else { break }
            let place = object.uncut(in: &self)
            bottom = max(bottom, place.isInLine ? place.drawnBottom : bottom)
        }
        return bottom
    }
}
