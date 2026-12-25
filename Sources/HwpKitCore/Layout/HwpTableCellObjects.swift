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

    var isEmpty: Bool {
        nestedTables.isEmpty && images.isEmpty && shapes.isEmpty && textboxes.isEmpty
    }

    /// 개체들의 가장 낮은 바닥 — 칸이 담지 않는 겹침 개체까지 센다.
    func bottom(by reader: inout HwpTableCellObjectReader) -> CGFloat {
        max(
            reader.bottoms(of: nestedTables).all, reader.bottoms(of: images).all,
            reader.bottoms(of: shapes).all, reader.bottoms(of: textboxes).all
        )
    }
}

// MARK: - 개체 하나

/// 칸의 문단이 아닌 내용 하나가 어느 조각에 딸리는지 가르는 자리.
struct HwpTableCellObjectAnchor {
    let top: CGFloat
    /// 딸린 줄 — 줄 안 개체는 제 줄(`HwpTableCellContentPlacement.linePosition(of:)`)이고, 겹침 개체와 겹쳐 그리는
    /// 중첩 표는 앵커 문단의 첫 줄이다. nil이면 그려진 상단(`top`)으로 가린다.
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
    /// 줄에 놓인 개체인가
    var isInLine = false
    /// 뒤 문단과 나란히 놓이는가 (겹쳐 그리는 중첩 표)
    var overlaps = false
    /// 칸이 담지 않는가 (`HwpTableCellContentPlacement.freeOverlays`)
    var isFree = false
}

protocol HwpTableCellObject: HwpTableCellContent {
    var sourceOrder: Int { get }
    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject
    /// `cutY`에서 자른 두 몫. 잘라 그릴 수 없는 개체면 nil.
    func sliced(at cutY: CGFloat) -> (top: Self, bottom: Self)?
    /// 앵커 문단을 두고 저만 옮길 사본 — 그려진 상단이 곧 딸린 자리다.
    var detached: Self { get }
}

extension HwpTableCellObject {
    var detached: Self {
        self
    }

    func rise(by lift: HwpTableCellLineLift) -> CGFloat {
        lift.applies(to: sourceOrder) ? lift.distance : 0
    }

    func sliced(at _: CGFloat) -> (top: Self, bottom: Self)? {
        nil
    }
}

extension HwpNestedTableFrame: HwpTableCellObject {
    func offsetBy(deltaY: CGFloat) -> HwpNestedTableFrame {
        withRect(rect.offsetBy(dx: 0, dy: deltaY))
    }

    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject {
        HwpUncutCellObject(
            anchor: HwpTableCellObjectAnchor(
                top: anchorTop,
                line: overlay?.paragraph.map(reader.placement.firstLine(ofParagraph:))
            ),
            bottom: contentBottom, drawnBottom: contentBottom, overlaps: isOverlay
        )
    }

    var detached: HwpNestedTableFrame {
        var copy = self
        copy.overlay?.paragraph = nil
        copy.overlay?.offsetY = 0
        return copy
    }
}

extension HwpCellImage: HwpTableCellObject {
    func offsetBy(deltaY: CGFloat) -> HwpCellImage {
        offsetBy(deltaX: 0, deltaY: deltaY)
    }

    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject {
        reader.object(drawnIn: visibleRect, order: sourceOrder)
    }

    func sliced(at cutY: CGFloat) -> (top: HwpCellImage, bottom: HwpCellImage)? {
        let bands = HwpTableSplitter.splitRect(visibleRect, at: cutY)
        guard let top = HwpTableSplitter.clippedImage(self, band: bands.top),
              let bottom = HwpTableSplitter.clippedImage(self, band: bands.bottom)
        else { return nil }
        return (top, bottom)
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
    /// 칸 내용이 시작하는 자리. 이어진 조각은 앞 문단의 개체가 첫 문단보다 위에 놓일 수 있다.
    let contentTop: CGFloat
    /// 줄이 상자 밖에 그려지는 문단의 바닥 — 줄 안 개체가 있는 문단만 한 번씩 잰다.
    private var ends: [Int: CGFloat] = [:]

    init(_ cell: HwpTableCellFrame) {
        paragraphs = cell.paragraphList
        placement = cell.contentPlacement
        let top = cell.cellFrame.minY + placement.topMargin
        contentTop = paragraphs.first.map { first in
            first.rect.minY - first.spacingBefore <= top + 0.5 ? first.rect.minY : top
        } ?? top
    }

    /// 그려진 개체의 자리 — 줄 안 개체는 제 줄에, 칸이 담지 않는 겹침 개체는 앵커 문단에, 나머지는 그려진 상단에
    /// 딸린다.
    mutating func object(drawnIn rect: CGRect, order: Int) -> HwpUncutCellObject {
        let overlay = placement.overlayPosition(of: order)
        let line = placement.linePosition(of: order)
        return HwpUncutCellObject(
            anchor: HwpTableCellObjectAnchor(top: rect.minY, line: line ?? overlay),
            bottom: min(rect.maxY, line.map { end(of: $0.paragraph) } ?? rect.maxY),
            drawnBottom: rect.maxY, isInLine: line != nil, isFree: overlay != nil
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

    /// `list`의 가장 낮은 바닥 — 칸이 담는 것들(`held`)과 담지 않는 것까지(`all`).
    mutating func bottoms(
        of list: HwpTableCellContentList<some HwpTableCellObject>
    ) -> (held: CGFloat, all: CGFloat) {
        var held = -CGFloat.greatestFiniteMagnitude
        var all = -CGFloat.greatestFiniteMagnitude
        for index in list.indices {
            if let rest = list.rest(from: index) {
                let line = rest.lines.map {
                    min($0.drawnBottom, end(of: placement.firstLine(ofParagraph: $0.paragraph).paragraph))
                } ?? -CGFloat.greatestFiniteMagnitude
                return (max(held, line, rest.heldBottom), max(all, line, rest.bottom))
            }
            let object = list[index].uncut(in: &self)
            all = max(all, object.bottom)
            if !object.isFree {
                held = max(held, object.bottom)
            }
        }
        return (held, all)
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

    mutating func add(_ object: HwpUncutCellObject, placement: HwpTableCellContentPlacement) {
        let owner = object.anchor.line.map(placement.undroppedPosition)
        if let owner {
            line = min(line ?? owner, owner)
        } else {
            anchorTop = min(anchorTop, object.anchor.top)
        }
        guard object.isInLine, let owner, owner.paragraph <= lines?.paragraph ?? .max else {
            bottom = max(bottom, object.bottom)
            if !object.isFree {
                heldBottom = max(heldBottom, object.bottom)
            }
            return
        }
        var own = Lines(
            paragraph: owner.paragraph, drawnBottom: object.drawnBottom, bottom: object.bottom
        )
        if let lines, lines.paragraph == owner.paragraph {
            own.drawnBottom = max(own.drawnBottom, lines.drawnBottom)
            own.bottom = max(own.bottom, lines.bottom)
        } else if let lines {
            bottom = max(bottom, lines.bottom)
            heldBottom = max(heldBottom, lines.bottom)
        }
        lines = own
    }

    /// `deltaY`만큼 옮긴 값 — `lift`가 든 문단의 줄 안 개체는 그만큼 더 올린다.
    func offsetBy(deltaY: CGFloat, lift: HwpTableCellLineLift?) -> HwpTableCellObjectExtent {
        var copy = self
        copy.anchorTop += deltaY
        copy.heldBottom += deltaY
        copy.bottom += deltaY
        if let lines {
            let rise = lift?.line.paragraph == lines.paragraph ? lift?.distance ?? 0 : 0
            copy.lines?.drawnBottom += deltaY - rise
            copy.lines?.bottom += deltaY - rise
        }
        return copy
    }
}

/// 갈린 문단의 남은 줄 안 개체를 나머지 내용보다 더 올리는 거리.
///
/// 저장본 줄 캐시가 우리 줄들보다 낮은 문단은 아래 조각의 줄이 그려진 간격대로 올라오고 나머지 내용은 캐시의 비율로
/// 올라온다. 그런 문단이 길고 줄마다 그림이 있으면, 조각마다 남은 그림을 옮겨 두는 것이 쪽 수 × 그림 수가 된다
/// (PR 리뷰) — 거리만 적고 꺼낼 때 옮긴다.
struct HwpTableCellLineLift {
    /// 아래 조각의 첫 줄 — 나누기 전 칸에서의 자리. 그 문단의 이 줄부터가 대상이다.
    let line: HwpTableCellContentPlacement.LinePosition
    /// 줄 안 개체들의 줄 (`HwpTableCellContentPlacement.lineObjects`)
    let lineObjects: [Int: HwpTableCellContentPlacement.LinePosition]
    private(set) var distance: CGFloat

    /// `cut`에서 가른 칸의 것. 줄이 나머지 내용과 함께 옮겨지면 nil.
    init?(_ cut: HwpTableCellCut, placement: HwpTableCellContentPlacement) {
        guard cut.lineLift > 0 else { return nil }
        line = placement.undroppedPosition(cut.line)
        lineObjects = placement.lineObjects
        distance = cut.lineLift
    }

    func applies(to order: Int) -> Bool {
        lineObjects[order].map { $0 >= line && $0.paragraph == line.paragraph } ?? false
    }

    /// 앞서 `other`만큼 올린 것에 이어 올린 거리. 다른 문단의 것은 앞 조각에 다 실렸다.
    func adding(_ other: HwpTableCellLineLift?) -> HwpTableCellLineLift {
        guard let other, other.line.paragraph == line.paragraph else { return self }
        var copy = self
        copy.distance += other.distance
        return copy
    }
}

// MARK: - 가르기

/// 칸 내용을 가른 자리 (정렬을 걷은 좌표).
struct HwpTableCellCut {
    /// 아래로 가는 내용이 시작하는 자리
    private(set) var start: CGFloat
    /// 아래로 가는 첫 줄 — 문단 안에서 갈랐으면 그 문단의 줄이다.
    let line: HwpTableCellContentPlacement.LinePosition
    /// 문단 안에서 갈랐으면, 아래로 가는 첫 줄이 **그려진** 자리. 저장본 줄 캐시가 우리 줄들보다 낮으면
    /// `start`는 그 비율로 줄인 자리라 이보다 위다.
    var firstLine: CGFloat?

    /// 가른 문단의 줄 안 개체를 줄과 함께 옮기려면 나머지 내용보다 더 올려야 하는 양
    var lineLift: CGFloat {
        firstLine.map { $0 - start } ?? 0
    }

    /// 아래 내용이 `start`에서 시작하는 사본 — 그 뒤 내용과의 거리는 그대로 둔다.
    func starting(at start: CGFloat) -> HwpTableCellCut {
        var copy = self
        copy.firstLine = firstLine.map { $0 - self.start + start }
        copy.start = start
        return copy
    }

    /// 아래로 가는가. 줄에 딸린 개체는 그 줄을 따라간다.
    func moves(_ anchor: HwpTableCellObjectAnchor) -> Bool {
        anchor.line.map { $0 >= line } ?? (anchor.top >= start - 0.5)
    }

    /// 모두 아래로 가는가.
    func movesAll(
        _ extent: HwpTableCellObjectExtent, placement: HwpTableCellContentPlacement
    ) -> Bool {
        extent.anchorTop >= start - 0.5
            && extent.line.map { $0 >= placement.undroppedPosition(line) } ?? true
    }

    /// 위에 남는 `object`가 가른 자리나 쪽 끝(`cutY`)을 넘는가. 줄 안 개체는 제 줄이 이미 들어갔으므로 쪽 끝만
    /// 본다 — 줄 간격이 글자보다 좁으면 다음 줄이 시작하는 자리보다 아래까지 그려진다.
    func isCrossed(by object: HwpUncutCellObject, cutY: CGFloat) -> Bool {
        guard !object.isFree else { return false }
        if object.isInLine {
            let isCut = firstLine != nil && object.anchor.line?.paragraph == line.paragraph
            return (isCut ? object.drawnBottom : object.bottom) > cutY + 0.5
        }
        return object.bottom > (object.overlaps ? cutY : min(start, cutY)) + 0.5
    }
}

/// 칸의 개체를 가른 자리에서 위·아래 조각에 나눈다. 아래로 가는 것은 갈린 자리 가까이만 하나씩 본다.
///
/// `sendsCrossing`이면 쪽 끝에 걸린 떠 있는 개체도 아래로 보낸다 — 한글 12.30 실측 (2026-12-26): 쪽보다 큰 개체가
/// 붙은 병합 칸은 글을 위 조각에 두고 개체만 다음 단 조각의 맨 위에 놓는다. 이미 이어진 조각의 맨 위에 있는 개체는
/// 다시 넘기지 않는다: 그림은 `HwpTableSplitter.splitCell`처럼 잘라 이어 그리고, 자를 수 없는 도형·글상자는 한글처럼
/// 넘치게 둔다. 조각의 첫 줄에 놓인 그림도 자르고, 뒤 글은 그 나머지 아래에 잇는다.
struct HwpTableCellObjectDivider {
    /// 가른 자리. 글이 모두 위에 남아도 아래로 가는 개체가 있으면 그 개체의 상단에서 가른다.
    private(set) var cut: HwpTableCellCut?
    let cutY: CGFloat
    /// 글을 가른 자리
    private let textCut: HwpTableCellCut?
    /// 가른 문단의 줄 안 개체를 더 올리는 거리
    private let lift: HwpTableCellLineLift?
    private var reader: HwpTableCellObjectReader
    /// 걸친 개체를 아래로 보낼 때, 그 개체들을 아래 내용의 시작 자리로 옮기는 거리. 보내지 않으면 nil.
    private var sending: CGFloat?
    /// 첫 줄의 그림을 쪽 끝에서 자르는가 — 그러면 아래 내용은 그 나머지부터다.
    private var slicesLine = false
    private(set) var top = HwpTableCellObjects()
    private(set) var bottom = HwpTableCellObjects()
    /// 아래로 가는, 칸이 담는 개체들의 가장 낮은 바닥
    private(set) var bottomExtent = -CGFloat.greatestFiniteMagnitude
    /// 위에 남는 개체 가운데 가른 자리에 걸친 것이 있는가
    private(set) var straddles = false

    init(
        _ objects: HwpTableCellObjects, reader: HwpTableCellObjectReader, cut: HwpTableCellCut?,
        cutY: CGFloat, sendsCrossing: Bool = false
    ) {
        self.cut = cut
        textCut = cut
        lift = cut.flatMap { HwpTableCellLineLift($0, placement: reader.placement) }
        self.cutY = cutY
        self.reader = reader
        if sendsCrossing {
            let start = min(
                crossingTop(of: objects.nestedTables), crossingTop(of: objects.images),
                crossingTop(of: objects.shapes), crossingTop(of: objects.textboxes)
            )
            if start < .greatestFiniteMagnitude {
                var cut = cut ?? HwpTableCellCut(
                    start: start, line: .init(paragraph: reader.paragraphs.count, line: 0)
                )
                if slicesLine {
                    cut = cut.starting(at: cutY)
                }
                self.cut = cut
                sending = cut.start - start
            }
        }
        (top.nestedTables, bottom.nestedTables) = divided(objects.nestedTables)
        (top.images, bottom.images) = divided(objects.images)
        (top.shapes, bottom.shapes) = divided(objects.shapes)
        (top.textboxes, bottom.textboxes) = divided(objects.textboxes)
    }

    private mutating func divided<Object: HwpTableCellObject>(
        _ list: HwpTableCellContentList<Object>
    ) -> (HwpTableCellContentList<Object>, HwpTableCellContentList<Object>) {
        guard textCut != nil || sending != nil else {
            straddles = straddles || reader.bottoms(of: list).held > cutY + 0.5
            return (list, .init([]))
        }
        var kept: [Object] = []
        var moved: [Object] = []
        var index = 0
        while index < list.count, !movesAll(of: list, from: index) {
            let object = list[index]
            let place = object.uncut(in: &reader)
            if textCut?.moves(place.anchor) ?? false {
                moved.append(object)
            } else if let sending, let share = crossing(object, at: place) {
                kept += share.kept.map { [$0] } ?? []
                moved.append(share.isInLine ? share.sent : share.sent.offsetBy(deltaY: sending))
            } else {
                kept.append(object)
                straddles = straddles || textCut?.isCrossed(by: place, cutY: cutY) ?? false
            }
            index += 1
        }
        let rest = list.dropping(index, keeping: moved).lifting(lift)
        bottomExtent = max(bottomExtent, reader.bottoms(of: rest).held)
        return (.init(kept), rest)
    }

    /// `index`번째부터의 개체가 모두 글을 따라 아래로 가는가.
    private func movesAll(
        of list: HwpTableCellContentList<some HwpTableCellObject>, from index: Int
    ) -> Bool {
        guard let textCut, let rest = list.rest(from: index) else { return false }
        return textCut.movesAll(rest, placement: reader.placement)
    }

    /// 쪽 끝에 걸린, 아래로 보낼 떠 있는 개체들의 가장 높은 상단
    private mutating func crossingTop(
        of list: HwpTableCellContentList<some HwpTableCellObject>
    ) -> CGFloat {
        var top = CGFloat.greatestFiniteMagnitude
        for index in list.indices {
            if movesAll(of: list, from: index) {
                break
            }
            let place = list[index].uncut(in: &reader)
            if !(textCut?.moves(place.anchor) ?? false),
               let share = crossing(list[index], at: place)
            {
                slicesLine = slicesLine || share.isInLine
                top = min(top, share.isInLine ? cutY : share.sent.uncut(in: &reader).anchor.top)
            }
        }
        return top
    }

    /// 쪽 끝에 걸린 개체에서 위에 남길 몫과 아래로 보낼 몫
    private struct Share<Object> {
        var kept: Object?
        let sent: Object
        /// 줄에 놓인 그림의 나머지 — 뒤 글과 나란히 놓지 않는다.
        var isInLine = false
    }

    /// 쪽 끝에 걸린 개체의 몫. 아래로 보낼 것이 없으면 nil.
    private mutating func crossing<Object: HwpTableCellObject>(
        _ object: Object, at place: HwpUncutCellObject
    ) -> Share<Object>? {
        guard !place.isFree, place.bottom > cutY + 0.5 else { return nil }
        let isContinuation = reader.placement.isContinuation
        let isInLine = place.isInLine || reader.placement.isLineRemainder(object.sourceOrder)
        if isInLine {
            guard isContinuation,
                  !place.isInLine || place.anchor.line == .init(paragraph: 0, line: 0)
            else { return nil }
        } else {
            let detached = object.detached
            guard isContinuation,
                  detached.uncut(in: &reader).anchor.top <= reader.contentTop + 0.5
            else { return Share(sent: detached) }
        }
        return object.sliced(at: cutY).map {
            Share(kept: $0.top, sent: $0.bottom, isInLine: isInLine)
        }
    }
}
