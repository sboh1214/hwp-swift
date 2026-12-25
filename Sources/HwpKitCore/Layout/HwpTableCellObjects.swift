import CoreGraphics
import Foundation

/// 칸의 문단이 아닌 내용 — 중첩 표·그림·도형·글상자. 종류마다 원래 배열을 함께 쓴다.
struct HwpTableCellObjects: Sendable, Hashable {
    var nestedTables: HwpTableCellContentList<HwpNestedTableFrame>
    var images: HwpTableCellContentList<HwpCellImage>
    var shapes: HwpTableCellContentList<HwpCellShape>
    var textboxes: HwpTableCellContentList<HwpCellTextbox>

    init(
        nestedTables: [HwpNestedTableFrame] = [], images: [HwpCellImage] = [],
        shapes: [HwpCellShape] = [], textboxes: [HwpCellTextbox] = []
    ) {
        self.nestedTables = .init(nestedTables)
        self.images = .init(images)
        self.shapes = .init(shapes)
        self.textboxes = .init(textboxes)
    }

    func offsetBy(deltaY: CGFloat) -> HwpTableCellObjects {
        var copy = self
        copy.nestedTables = nestedTables.offsetBy(deltaY: deltaY)
        copy.images = images.offsetBy(deltaY: deltaY)
        copy.shapes = shapes.offsetBy(deltaY: deltaY)
        copy.textboxes = textboxes.offsetBy(deltaY: deltaY)
        return copy
    }

    /// 제 개체만 담은 배열로 편 사본 (`HwpTableCellContentList.flattened`)
    var flattened: HwpTableCellObjects {
        var copy = self
        copy.nestedTables = nestedTables.flattened
        copy.images = images.flattened
        copy.shapes = shapes.flattened
        copy.textboxes = textboxes.flattened
        return copy
    }

    /// 남은 개체를 한데 본 값을 갖춘 사본 (`HwpTableCellContentList.indexed(by:)`)
    func indexed(by reader: inout HwpTableCellObjectReader) -> HwpTableCellObjects {
        var copy = self
        copy.nestedTables = nestedTables.indexed(by: &reader)
        copy.images = images.indexed(by: &reader)
        copy.shapes = shapes.indexed(by: &reader)
        copy.textboxes = textboxes.indexed(by: &reader)
        return copy
    }

    /// 개체들의 가장 낮은 바닥 — 칸이 담지 않는 겹침 개체까지 센다.
    func bottom(by reader: inout HwpTableCellObjectReader) -> CGFloat {
        max(
            reader.bottoms(of: nestedTables).all, reader.bottoms(of: images).all,
            reader.bottoms(of: shapes).all, reader.bottoms(of: textboxes).all
        )
    }

    /// 첫 문단에 든 줄 안 개체만 `distance`만큼 올린 사본. 문단 안에서 가르면 그 개체들은 따로 들려 있다
    /// (`HwpTableCellCut.movesAll`).
    func liftingFirstParagraph(
        by distance: CGFloat, placement: HwpTableCellContentPlacement
    ) -> HwpTableCellObjects {
        guard distance > 0 else { return self }
        func lifted<Object: HwpTableCellObject>(_ object: Object) -> Object {
            placement.linePosition(of: object.sourceOrder)?.paragraph == 0
                ? object.offsetBy(deltaY: -distance) : object
        }
        var copy = self
        copy.images = images.mappingHead(lifted)
        copy.shapes = shapes.mappingHead(lifted)
        copy.textboxes = textboxes.mappingHead(lifted)
        return copy
    }
}

// MARK: - 개체 하나

/// 칸의 문단이 아닌 내용 하나가 어느 조각에 딸리는지 가르는 자리.
struct HwpTableCellObjectAnchor {
    let top: CGFloat
    /// 줄 안 개체면 그 줄 (`HwpTableCellContentPlacement.linePosition(of:)`)
    var line: HwpTableCellContentPlacement.LinePosition?
}

/// 칸의 문단이 아닌 내용 하나의 자리 — 쪽 끝에서 가르지 않는다.
struct HwpUncutCellObject {
    let anchor: HwpTableCellObjectAnchor
    /// 조각의 높이에 드는 바닥. 줄이 문단 상자 밖에 그려지는 문단의 줄 안 개체는 문단 바닥까지다 — 저장본이 적은
    /// 문단 높이가 정본이다.
    let bottom: CGFloat
    /// 그려진 바닥
    let drawnBottom: CGFloat
    /// 뒤 문단과 나란히 놓이는가 (겹쳐 그리는 중첩 표)
    var overlaps = false
    /// 칸이 담지 않는가 (`HwpTableCellContentPlacement.freeOverlays`)
    var isFree = false
}

protocol HwpTableCellObject: HwpTableCellContent {
    var sourceOrder: Int { get }
    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject
}

extension HwpNestedTableFrame: HwpTableCellObject {
    func offsetBy(deltaY: CGFloat) -> HwpNestedTableFrame {
        withRect(rect.offsetBy(dx: 0, dy: deltaY))
    }

    func uncut(in _: inout HwpTableCellObjectReader) -> HwpUncutCellObject {
        HwpUncutCellObject(
            anchor: HwpTableCellObjectAnchor(top: anchorTop), bottom: contentBottom,
            drawnBottom: contentBottom, overlaps: isOverlay
        )
    }
}

extension HwpCellImage: HwpTableCellObject {
    func offsetBy(deltaY: CGFloat) -> HwpCellImage {
        offsetBy(deltaX: 0, deltaY: deltaY)
    }

    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject {
        reader.object(drawnIn: visibleRect, order: sourceOrder)
    }
}

extension HwpCellShape: HwpTableCellObject {
    func offsetBy(deltaY: CGFloat) -> HwpCellShape {
        withRect(rect.offsetBy(dx: 0, dy: deltaY))
    }

    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject {
        reader.object(drawnIn: rect, order: sourceOrder)
    }
}

extension HwpCellTextbox: HwpTableCellObject {
    func offsetBy(deltaY: CGFloat) -> HwpCellTextbox {
        withRect(rect.offsetBy(dx: 0, dy: deltaY))
    }

    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject {
        reader.object(drawnIn: rect, order: sourceOrder)
    }
}

/// 칸 하나의 개체들이 딸린 자리와 바닥을 읽는다.
struct HwpTableCellObjectReader {
    let paragraphs: HwpTableCellParagraphs
    let placement: HwpTableCellContentPlacement
    /// 줄이 상자 밖에 그려지는 문단의 바닥 — 줄 안 개체가 있는 문단만 한 번씩 잰다.
    private var ends: [Int: CGFloat] = [:]

    init(_ cell: HwpTableCellFrame) {
        paragraphs = cell.paragraphList
        placement = cell.contentPlacement
    }

    /// 그려진 개체의 자리 — 칸이 담지 않는 겹침 개체는 앵커 문단의 상단에, 나머지는 그려진 상단에 딸린다.
    mutating func object(drawnIn rect: CGRect, order: Int) -> HwpUncutCellObject {
        let free = placement.freeOverlays[order]
        let line = placement.linePosition(of: order)
        return HwpUncutCellObject(
            anchor: HwpTableCellObjectAnchor(top: rect.minY - (free ?? 0), line: line),
            bottom: min(rect.maxY, line.map { end(of: $0.paragraph) } ?? rect.maxY),
            drawnBottom: rect.maxY, isFree: free != nil
        )
    }

    private mutating func end(of index: Int) -> CGFloat {
        if let end = ends[index] {
            return end
        }
        let end = paragraphs.indices ~= index && paragraphs[index].overrunsCache
            ? paragraphs[index].textBottom : .greatestFiniteMagnitude
        ends[index] = end
        return end
    }

    /// `list`의 가장 낮은 바닥 — 칸이 담는 것들(`held`)과 담지 않는 것까지(`all`).
    mutating func bottoms(
        of list: HwpTableCellContentList<some HwpTableCellObject>
    ) -> (held: CGFloat, all: CGFloat) {
        var extent = HwpTableCellObjectExtent()
        for index in list.indices {
            if let rest = list.rest(from: index) {
                return (max(extent.heldBottom, rest.heldBottom), max(extent.bottom, rest.bottom))
            }
            extent.add(list[index].uncut(in: &self), placement: placement)
        }
        return (extent.heldBottom, extent.bottom)
    }
}

/// 개체 여럿을 한데 본 값 — 조각마다 남은 개체를 모두 다시 훑지 않게 한다.
struct HwpTableCellObjectExtent {
    /// 줄 안 개체가 아닌 것들이 딸린 가장 높은 자리
    private(set) var anchorTop = CGFloat.greatestFiniteMagnitude
    /// 줄 안 개체들의 가장 앞 줄 — 나누기 전 칸에서의 자리
    private(set) var line: HwpTableCellContentPlacement.LinePosition?
    /// 칸이 담는 것들의 가장 낮은 바닥
    private(set) var heldBottom = -CGFloat.greatestFiniteMagnitude
    /// 칸이 담지 않는 것까지 센 가장 낮은 바닥
    private(set) var bottom = -CGFloat.greatestFiniteMagnitude

    mutating func add(_ object: HwpUncutCellObject, placement: HwpTableCellContentPlacement) {
        if let owner = object.anchor.line.map(placement.undroppedPosition) {
            line = min(line ?? owner, owner)
        } else {
            anchorTop = min(anchorTop, object.anchor.top)
        }
        bottom = max(bottom, object.bottom)
        if !object.isFree {
            heldBottom = max(heldBottom, object.bottom)
        }
    }

    func offsetBy(deltaY: CGFloat) -> HwpTableCellObjectExtent {
        var copy = self
        copy.anchorTop += deltaY
        copy.heldBottom += deltaY
        copy.bottom += deltaY
        return copy
    }
}

// MARK: - 가르기

/// 칸 내용을 가른 자리 (정렬을 걷은 좌표).
struct HwpTableCellCut {
    /// 아래로 가는 내용이 시작하는 자리
    let start: CGFloat
    /// 아래로 가는 첫 줄 — 문단 안에서 갈랐으면 그 문단의 줄이다.
    let line: HwpTableCellContentPlacement.LinePosition
    /// 문단 안에서 갈랐으면, 아래로 가는 첫 줄이 **그려진** 자리. 저장본 줄 캐시가 우리 줄들보다 낮으면
    /// `start`는 그 비율로 줄인 자리라 이보다 위다.
    var firstLine: CGFloat?

    /// 가른 문단의 줄 안 개체를 줄과 함께 옮기려면 나머지 내용보다 더 올려야 하는 양
    var lineLift: CGFloat {
        firstLine.map { $0 - start } ?? 0
    }

    /// 아래로 가는가. 줄 안 개체는 제 줄을 따라간다.
    func moves(_ anchor: HwpTableCellObjectAnchor) -> Bool {
        anchor.line.map { $0 >= line } ?? (anchor.top >= start - 0.5)
    }

    /// 모두 아래로 가는가. 가른 문단의 줄 안 개체는 줄과 함께 따로 옮기고(`lineLift`) 바닥도 다시 재야 하므로 그
    /// 뒤 문단부터만 한데 본다.
    func movesAll(
        _ extent: HwpTableCellObjectExtent, placement: HwpTableCellContentPlacement
    ) -> Bool {
        let whole = placement.undroppedPosition(
            .init(paragraph: line.paragraph + (line.line > 0 ? 1 : 0), line: 0)
        )
        return extent.anchorTop >= start - 0.5 && extent.line.map { $0 >= whole } ?? true
    }

    /// 위에 남는 `object`가 가른 자리나 쪽 끝(`cutY`)을 넘는가. 줄 안 개체는 제 줄이 이미 들어갔으므로 쪽 끝만
    /// 본다 — 줄 간격이 글자보다 좁으면 다음 줄이 시작하는 자리보다 아래까지 그려진다.
    func isCrossed(by object: HwpUncutCellObject, cutY: CGFloat) -> Bool {
        guard !object.isFree else { return false }
        if let owner = object.anchor.line {
            let isCut = firstLine != nil && owner.paragraph == line.paragraph
            return (isCut ? object.drawnBottom : object.bottom) > cutY + 0.5
        }
        return object.bottom > (object.overlaps ? cutY : min(start, cutY)) + 0.5
    }
}

/// 칸의 개체를 가른 자리에서 위·아래 조각에 나눈다. 아래로 가는 것은 갈린 자리 가까이만 하나씩 본다.
struct HwpTableCellObjectDivider {
    let cut: HwpTableCellCut?
    let cutY: CGFloat
    private var reader: HwpTableCellObjectReader
    private(set) var top = HwpTableCellObjects()
    private(set) var bottom = HwpTableCellObjects()
    /// 아래로 가는, 칸이 담는 개체들의 가장 낮은 바닥
    private(set) var bottomExtent = -CGFloat.greatestFiniteMagnitude
    /// 위에 남는 개체 가운데 가른 자리에 걸친 것이 있는가
    private(set) var straddles = false

    init(
        _ objects: HwpTableCellObjects, reader: HwpTableCellObjectReader, cut: HwpTableCellCut?,
        cutY: CGFloat
    ) {
        self.cut = cut
        self.cutY = cutY
        self.reader = reader
        (top.nestedTables, bottom.nestedTables) = divided(objects.nestedTables)
        (top.images, bottom.images) = divided(objects.images)
        (top.shapes, bottom.shapes) = divided(objects.shapes)
        (top.textboxes, bottom.textboxes) = divided(objects.textboxes)
    }

    private mutating func divided<Object: HwpTableCellObject>(
        _ list: HwpTableCellContentList<Object>
    ) -> (HwpTableCellContentList<Object>, HwpTableCellContentList<Object>) {
        guard let cut else {
            straddles = straddles || reader.bottoms(of: list).held > cutY + 0.5
            return (list, .init([]))
        }
        var kept: [Object] = []
        var moved: [Object] = []
        var index = 0
        while index < list.count {
            if let rest = list.rest(from: index),
               cut.movesAll(rest, placement: reader.placement)
            {
                break
            }
            let object = list[index]
            let place = object.uncut(in: &reader)
            if cut.moves(place.anchor) {
                moved.append(object)
            } else {
                kept.append(object)
                straddles = straddles || cut.isCrossed(by: place, cutY: cutY)
            }
            index += 1
        }
        let rest = list.dropping(index, keeping: moved)
        bottomExtent = max(bottomExtent, reader.bottoms(of: rest).held)
        return (.init(kept), rest)
    }
}
