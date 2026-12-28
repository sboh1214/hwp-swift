import CoreGraphics
import Foundation

/// 칸 안 한 종류의 개체 목록.
///
/// 처음 가를 때 줄에 딸린 것과 그려진 상단으로 가르는 것을 따로, 저마다 아래로 가는 차례(줄 순서·위에서부터)로
/// 늘어놓는다. 그러면 조각마다 위에 남는 것만 하나씩 보고 나머지는 통째로 넘긴다 — 원래 순서대로 두면 앞 문단에 걸고
/// 아래로 내려 놓은 개체들이 목록의 앞을 막아 쪽마다 모두 다시 훑는다 (PR 리뷰). 밖으로는 언제나 원래 순서로 낸다.
struct HwpTableCellObjectList<Element: HwpTableCellObject>: @unchecked Sendable {
    /// 줄에 딸린 것들. 아직 가르지 않은 목록이면 비어 있다.
    private(set) var lined = HwpTableCellContentList<Element>([])
    /// 그려진 상단으로 가르는 것들. 아직 가르지 않은 목록이면 모든 개체다.
    private(set) var placed: HwpTableCellContentList<Element>
    /// 가를 차례로 늘어놓은 목록인가
    private var isIndexed = false

    init(_ elements: [Element]) {
        placed = .init(elements)
    }

    /// 순서가 섞인 개체들을 원래 순서로 담은 목록
    init(unordered elements: [Element]) {
        placed = .init(Self.inSourceOrder(elements))
    }

    private static func inSourceOrder(_ elements: [Element]) -> [Element] {
        elements.sorted { $0.sourceOrder < $1.sourceOrder }
    }

    var isEmpty: Bool {
        lined.isEmpty && placed.isEmpty
    }

    /// 옮긴 자리의 개체들 — 원래 순서
    var array: [Element] {
        isIndexed ? Self.inSourceOrder(lined.array + placed.array) : placed.array
    }

    func offsetBy(deltaY: CGFloat) -> HwpTableCellObjectList {
        replacing(lined: lined.offsetBy(deltaY: deltaY), placed: placed.offsetBy(deltaY: deltaY))
    }

    /// 갈린 문단의 줄 안 개체를 더 올린 목록 (`HwpTableCellContentList.lifting`)
    func lifting(_ lift: HwpTableCellLineLift?) -> HwpTableCellObjectList {
        replacing(lined: lined.lifting(lift), placed: placed.lifting(lift))
    }

    func replacing(
        lined: HwpTableCellContentList<Element>, placed: HwpTableCellContentList<Element>
    ) -> HwpTableCellObjectList {
        var copy = self
        copy.lined = lined
        copy.placed = placed
        return copy
    }

    /// 제 개체만 담은 배열로 편 사본
    var flattened: HwpTableCellObjectList {
        HwpTableCellObjectList(array.map(\.settled))
    }

    /// 가를 차례로 늘어놓고 뒤를 한데 본 값을 갖춘 목록. 칸을 처음 가를 때 한 번 만들고, 쪽 끝에 걸려 보낸 개체가
    /// 남은 것에 견줘 많아졌을 때만 다시 만든다.
    func indexed(by reader: inout HwpTableCellObjectReader) -> HwpTableCellObjectList {
        guard !isIndexed || placed.hasManyLeading else { return self }
        var copy = self
        copy.isIndexed = true
        let objects = placed.map { (element: $0, place: $0.uncut(in: &reader)) }
        if !isIndexed {
            let anchored = objects.compactMap { object in
                object.place.anchor.line.map { (line: $0, object: object) }
            }
            copy.lined = .init(
                indexing: anchored.sorted {
                    ($0.line, $0.object.place.cutTop) < ($1.line, $1.object.place.cutTop)
                }.map(\.object),
                placement: reader.placement
            )
        }
        copy.placed = .init(
            indexing: objects.filter { isIndexed || $0.place.anchor.line == nil }
                .sorted {
                    ($0.place.anchor.top, $0.place.cutTop) < ($1.place.anchor.top, $1.place.cutTop)
                },
            placement: reader.placement
        )
        return copy
    }
}

extension HwpTableCellObjectList: Hashable {
    static func == (lhs: HwpTableCellObjectList, rhs: HwpTableCellObjectList) -> Bool {
        lhs.array == rhs.array
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(array)
    }
}

/// 개체 여럿을 한데 본 값 — 조각마다 남은 개체를 모두 다시 훑지 않게 한다.
struct HwpTableCellObjectExtent {
    /// 한 문단의 줄 안 개체들
    struct Lines {
        /// 나누기 전 칸에서 그 문단의 순번
        let paragraph: Int
        /// 그려진 가장 낮은 바닥
        var drawnBottom: CGFloat
        /// 칸의 높이에 드는 가장 낮은 바닥 (`HwpUncutCellObject.bottom`)
        fileprivate var bottom: CGFloat
        /// 가장 높은 그려진 상단
        fileprivate var drawnTop: CGFloat
        /// 가장 높은 `HwpUncutCellObject.cutTop`
        fileprivate var cutTop: CGFloat
    }

    /// 줄에 딸리지 않은 것들의 가장 높은 상단
    private(set) var anchorTop = CGFloat.greatestFiniteMagnitude
    /// 줄에 딸린 것들의 가장 앞 줄 — 나누기 전 칸에서의 자리
    private(set) var line: HwpTableCellContentPlacement.LinePosition?
    /// 줄 안 개체가 있는 첫 문단의 것들. 그 문단 안에서 가르면 나머지 내용과 다르게 옮겨지고
    /// (`HwpTableCellLineLift`) 문단 바닥까지의 거리도 바뀌어, 바닥을 따로 들고 있다가 물을 때 견준다.
    private(set) var lines: Lines?
    /// 나머지 가운데 칸이 담는 것들의 가장 낮은 바닥
    private(set) var heldBottom = -CGFloat.greatestFiniteMagnitude
    /// 나머지의, 칸이 담지 않는 것까지 센 가장 낮은 바닥
    private(set) var bottom = -CGFloat.greatestFiniteMagnitude
    /// 나머지의 가장 낮은 그려진 바닥 (`HwpUncutCellObject.drawnBottom`)
    private var restDrawnBottom = -CGFloat.greatestFiniteMagnitude
    /// 앞 조각에서 잘라 이은 줄 안 그림이 있는가
    private(set) var holdsLineRemainder = false
    /// 겹쳐 그리는 중첩 표들인가 (`HwpUncutCellObject.overlaps`)
    private(set) var overlaps = false
    /// 겹쳐 그리는 중첩 표들의 가장 높은 앵커 문단 상단
    private(set) var overlayAnchorTop = CGFloat.greatestFiniteMagnitude
    /// 칸이 담지 않는 겹침 개체들의 가장 앞 앵커 문단 — 나누기 전 칸에서의 순번
    private(set) var freeParagraph = Int.max
    /// 나머지 가운데 칸이 담는 것들의 가장 높은 그려진 상단
    private var restDrawnTop = CGFloat.greatestFiniteMagnitude
    /// 나머지 가운데 칸이 담는 것들의 가장 높은 `HwpUncutCellObject.cutTop`
    private var restCutTop = CGFloat.greatestFiniteMagnitude

    /// 칸이 담는 것들의 가장 높은 그려진 상단
    var drawnTop: CGFloat {
        min(restDrawnTop, lines?.drawnTop ?? .greatestFiniteMagnitude)
    }

    /// 가장 낮은 그려진 바닥
    var drawnBottom: CGFloat {
        max(restDrawnBottom, lines?.drawnBottom ?? -.greatestFiniteMagnitude)
    }

    /// 칸이 담는 것들의 가장 높은 `HwpUncutCellObject.cutTop`
    var cutTop: CGFloat {
        min(restCutTop, lines?.cutTop ?? .greatestFiniteMagnitude)
    }

    mutating func add(_ object: HwpUncutCellObject, placement: HwpTableCellContentPlacement) {
        holdsLineRemainder = holdsLineRemainder || object.isLineRemainder
        if object.overlaps {
            overlaps = true
            overlayAnchorTop = min(overlayAnchorTop, object.anchor.top)
        }
        let owner = object.anchor.line.map(placement.undroppedPosition)
        if let owner {
            line = min(line ?? owner, owner)
        } else {
            anchorTop = min(anchorTop, object.anchor.top)
        }
        guard object.isInLine, let owner, owner.paragraph <= lines?.paragraph ?? .max else {
            bottom = max(bottom, object.bottom)
            restDrawnBottom = max(restDrawnBottom, object.drawnBottom)
            if object.isFree {
                freeParagraph = min(freeParagraph, owner?.paragraph ?? .min)
            } else {
                heldBottom = max(heldBottom, object.bottom)
                restDrawnTop = min(restDrawnTop, object.drawnTop)
                restCutTop = min(restCutTop, object.cutTop)
            }
            return
        }
        var own = Lines(
            paragraph: owner.paragraph, drawnBottom: object.drawnBottom, bottom: object.bottom,
            drawnTop: object.drawnTop, cutTop: object.cutTop
        )
        if let lines, lines.paragraph == owner.paragraph {
            own.drawnBottom = max(own.drawnBottom, lines.drawnBottom)
            own.bottom = max(own.bottom, lines.bottom)
            own.drawnTop = min(own.drawnTop, lines.drawnTop)
            own.cutTop = min(own.cutTop, lines.cutTop)
        } else if let lines {
            restDrawnTop = min(restDrawnTop, lines.drawnTop)
            restCutTop = min(restCutTop, lines.cutTop)
            bottom = max(bottom, lines.bottom)
            restDrawnBottom = max(restDrawnBottom, lines.drawnBottom)
            heldBottom = max(heldBottom, lines.bottom)
        }
        lines = own
    }

    /// `deltaY`만큼 옮긴 값 — `lift`가 든 문단의 줄 안 개체는 그만큼 더 올린다.
    func offsetBy(deltaY: CGFloat, lift: HwpTableCellLineLift?) -> HwpTableCellObjectExtent {
        var copy = self
        copy.anchorTop += deltaY
        copy.overlayAnchorTop += deltaY
        copy.heldBottom += deltaY
        copy.bottom += deltaY
        copy.restDrawnBottom += deltaY
        copy.restDrawnTop += deltaY
        copy.restCutTop += deltaY
        if let lines {
            let rise = lift?.line.paragraph == lines.paragraph ? lift?.distance ?? 0 : 0
            copy.lines?.drawnBottom += deltaY - rise
            copy.lines?.bottom += deltaY - rise
            copy.lines?.drawnTop += deltaY - rise
            copy.lines?.cutTop += deltaY - rise
        }
        return copy
    }
}
