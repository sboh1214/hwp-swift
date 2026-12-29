import CoreGraphics
import Foundation

/// 칸의 문단이 아닌 내용 — 중첩 표·그림·도형·글상자. 종류마다 원래 배열을 함께 쓴다.
struct HwpTableCellObjects: Sendable, Hashable {
    /// 종류별 목록 — 개체가 있는 칸에만 둔다. 칸은 대부분 개체가 없는데, 칸마다 빈 목록 여럿을 들면 칸을 옮겨 담는
    /// 비용이 커진다.
    private final class Lists: Sendable, Hashable {
        let stackedTables: HwpTableCellObjectList<HwpNestedTableFrame>
        let overlayTables: HwpTableCellObjectList<HwpNestedTableFrame>
        let images: HwpTableCellObjectList<HwpCellImage>
        let shapes: HwpTableCellObjectList<HwpCellShape>
        let textboxes: HwpTableCellObjectList<HwpCellTextbox>

        init(
            _ stackedTables: HwpTableCellObjectList<HwpNestedTableFrame>,
            _ overlayTables: HwpTableCellObjectList<HwpNestedTableFrame>,
            _ images: HwpTableCellObjectList<HwpCellImage>,
            _ shapes: HwpTableCellObjectList<HwpCellShape>,
            _ textboxes: HwpTableCellObjectList<HwpCellTextbox>
        ) {
            self.stackedTables = stackedTables
            self.overlayTables = overlayTables
            self.images = images
            self.shapes = shapes
            self.textboxes = textboxes
        }

        static func == (lhs: Lists, rhs: Lists) -> Bool {
            lhs.stackedTables == rhs.stackedTables && lhs.overlayTables == rhs.overlayTables
                && lhs.images == rhs.images && lhs.shapes == rhs.shapes
                && lhs.textboxes == rhs.textboxes
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(stackedTables)
            hasher.combine(overlayTables)
            hasher.combine(images)
            hasher.combine(shapes)
            hasher.combine(textboxes)
        }
    }

    private let lists: Lists?

    init(
        stackedTables: HwpTableCellObjectList<HwpNestedTableFrame>,
        overlayTables: HwpTableCellObjectList<HwpNestedTableFrame>,
        images: HwpTableCellObjectList<HwpCellImage>,
        shapes: HwpTableCellObjectList<HwpCellShape>,
        textboxes: HwpTableCellObjectList<HwpCellTextbox>
    ) {
        let isEmpty = stackedTables.isEmpty && overlayTables.isEmpty && images.isEmpty
            && shapes.isEmpty && textboxes.isEmpty
        lists = isEmpty ? nil : Lists(stackedTables, overlayTables, images, shapes, textboxes)
    }

    init(
        nestedTables: [HwpNestedTableFrame] = [], images: [HwpCellImage] = [],
        shapes: [HwpCellShape] = [], textboxes: [HwpCellTextbox] = []
    ) {
        self.init(
            stackedTables: .init(nestedTables.filter { !$0.isOverlay }),
            overlayTables: .init(nestedTables.filter(\.isOverlay)),
            images: .init(images), shapes: .init(shapes), textboxes: .init(textboxes)
        )
    }

    var isEmpty: Bool {
        lists == nil
    }

    /// 문단 아래에 쌓은 중첩 표
    var stackedTables: HwpTableCellObjectList<HwpNestedTableFrame> {
        lists?.stackedTables ?? .init([])
    }

    /// 문단에 겹쳐 그리는 중첩 표
    var overlayTables: HwpTableCellObjectList<HwpNestedTableFrame> {
        lists?.overlayTables ?? .init([])
    }

    /// 중첩 표 모두 — 원래 순서
    var nestedTables: [HwpNestedTableFrame] {
        guard !overlayTables.isEmpty else { return stackedTables.array }
        return HwpTableCellObjectList(unordered: stackedTables.array + overlayTables.array).array
    }

    var images: HwpTableCellObjectList<HwpCellImage> {
        lists?.images ?? .init([])
    }

    var shapes: HwpTableCellObjectList<HwpCellShape> {
        lists?.shapes ?? .init([])
    }

    var textboxes: HwpTableCellObjectList<HwpCellTextbox> {
        lists?.textboxes ?? .init([])
    }

    func offsetBy(deltaY: CGFloat) -> HwpTableCellObjects {
        guard let lists else { return self }
        return HwpTableCellObjects(
            stackedTables: lists.stackedTables.offsetBy(deltaY: deltaY),
            overlayTables: lists.overlayTables.offsetBy(deltaY: deltaY),
            images: lists.images.offsetBy(deltaY: deltaY),
            shapes: lists.shapes.offsetBy(deltaY: deltaY),
            textboxes: lists.textboxes.offsetBy(deltaY: deltaY)
        )
    }

    /// 제 개체만 담은 배열로 편 사본 (`HwpTableCellObjectList.flattened`)
    var flattened: HwpTableCellObjects {
        guard let lists else { return self }
        return HwpTableCellObjects(
            stackedTables: lists.stackedTables.flattened,
            overlayTables: lists.overlayTables.flattened,
            images: lists.images.flattened, shapes: lists.shapes.flattened,
            textboxes: lists.textboxes.flattened
        )
    }

    /// 가를 차례로 늘어놓은 사본 (`HwpTableCellObjectList.indexed(by:)`)
    func indexed(by reader: inout HwpTableCellObjectReader) -> HwpTableCellObjects {
        guard let lists else { return self }
        return HwpTableCellObjects(
            stackedTables: lists.stackedTables.indexed(by: &reader),
            overlayTables: lists.overlayTables.indexed(by: &reader),
            images: lists.images.indexed(by: &reader), shapes: lists.shapes.indexed(by: &reader),
            textboxes: lists.textboxes.indexed(by: &reader)
        )
    }

    /// 목록을 새로 만든 사본 — 문단 번호가 바뀐 칸에서는 물려받은 차례와 한데 본 값이 낡는다. 중첩 표의 앵커 문단은
    /// `renumber`로 고쳐 적는다.
    func relisted(
        renumber: (HwpNestedTableFrame) -> HwpNestedTableFrame
    ) -> HwpTableCellObjects {
        guard let lists else { return self }
        return HwpTableCellObjects(
            stackedTables: .init(lists.stackedTables.array.map(renumber)),
            overlayTables: .init(lists.overlayTables.array.map(renumber)),
            images: .init(lists.images.array), shapes: .init(lists.shapes.array),
            textboxes: .init(lists.textboxes.array)
        )
    }

    /// 개체들의 가장 낮은 바닥
    func bottoms(by reader: inout HwpTableCellObjectReader) -> HwpTableCellObjectBottoms {
        guard let lists else { return HwpTableCellObjectBottoms() }
        var bottoms = reader.bottoms(of: lists.stackedTables)
        bottoms.add(reader.bottoms(of: lists.overlayTables))
        bottoms.add(reader.bottoms(of: lists.images))
        bottoms.add(reader.bottoms(of: lists.shapes))
        bottoms.add(reader.bottoms(of: lists.textboxes))
        return bottoms
    }

    /// `index`번째 문단의 줄에 놓인 개체들의 가장 낮은 그려진 바닥. 없으면 음의 최댓값이다. 가를 차례로 늘어놓은 목록만 본다.
    func drawnLineBottom(
        ofParagraph index: Int, by reader: inout HwpTableCellObjectReader
    ) -> CGFloat {
        guard let lists else { return -.greatestFiniteMagnitude }
        return max(
            reader.drawnLineBottom(ofParagraph: index, in: lists.images.lined),
            reader.drawnLineBottom(ofParagraph: index, in: lists.shapes.lined),
            reader.drawnLineBottom(ofParagraph: index, in: lists.textboxes.lined)
        )
    }
}

// MARK: - 개체 하나

/// 칸의 문단이 아닌 내용 하나가 어느 조각에 딸리는지 가르는 자리.
struct HwpTableCellObjectAnchor {
    let top: CGFloat
    /// 딸린 줄 — 줄 안 개체는 제 줄(`HwpTableCellContentPlacement.linePosition(of:)`)이고, 겹침 개체와 겹쳐 그리는
    /// 중첩 표는 앵커 문단의 첫 줄, 쌓인 중첩 표는 앵커 문단의 줄들 뒤다. nil이면 그려진 상단(`top`)으로 가린다.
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
    /// 앞 조각에서 잘라 이은 줄 안 그림인가 (`HwpTableCellContentPlacement.isLineRemainder`)
    var isLineRemainder = false
    /// 그려진 상단
    let drawnTop: CGFloat
    /// 쪽보다 큰 행을 그 자리에서 자를 때(`HwpTableCellForcedCut`) 절단선과 견주는 자리 — 절단선이 여기거나 이보다
    /// 위면 통째로 아래 조각에 간다. 그림은 보이는 상단, 잘라 그릴 수 없는 도형·글상자는 가운데다.
    let cutTop: CGFloat
}

protocol HwpTableCellObject: HwpTableCellContent {
    var sourceOrder: Int { get }
    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject
    /// `cutY`의 위와 아래에 보이는 몫 — 적어도 하나는 있다. 잘라 그릴 수 없는 개체면 nil.
    func portions(at cutY: CGFloat) -> (top: Self?, bottom: Self?)?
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

    func portions(at _: CGFloat) -> (top: Self?, bottom: Self?)? {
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
                top: anchorTop, line: reader.placement.anchorPosition(of: self)
            ),
            bottom: contentBottom, drawnBottom: contentBottom, overlaps: isOverlay,
            drawnTop: rect.minY, cutTop: rect.minY
        )
    }

    var detached: HwpNestedTableFrame {
        var copy = self
        copy.overlay?.paragraph = nil
        copy.overlay?.offsetY = 0
        copy.stackedParagraph = nil
        return copy
    }
}

extension HwpCellImage: HwpTableCellObject {
    func offsetBy(deltaY: CGFloat) -> HwpCellImage {
        offsetBy(deltaX: 0, deltaY: deltaY)
    }

    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject {
        reader.object(drawnIn: visibleRect, order: sourceOrder, cutTop: visibleRect.minY)
    }

    /// 0.5pt도 안 보이는 쪽에는 두지 않는다. 두 쪽 다 그렇게 얇으면 가운데가 있는 쪽에 통째로 둔다 — 버리면 그림이
    /// 문서에서 사라진다 (PR 리뷰).
    func portions(at cutY: CGFloat) -> (top: HwpCellImage?, bottom: HwpCellImage?)? {
        let bands = HwpTableSplitter.splitRect(visibleRect, at: cutY)
        let top = HwpTableSplitter.clippedImage(self, band: bands.top)
        let bottom = HwpTableSplitter.clippedImage(self, band: bands.bottom)
        guard top == nil, bottom == nil else { return (top, bottom) }
        return visibleRect.midY < cutY ? (self, nil) : (nil, self)
    }
}

extension HwpCellShape: HwpTableCellObject {
    func offsetBy(deltaY: CGFloat) -> HwpCellShape {
        withRect(rect.offsetBy(dx: 0, dy: deltaY))
    }

    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject {
        reader.object(drawnIn: rect, order: sourceOrder, cutTop: rect.midY)
    }
}

extension HwpCellTextbox: HwpTableCellObject {
    func offsetBy(deltaY: CGFloat) -> HwpCellTextbox {
        withRect(rect.offsetBy(dx: 0, dy: deltaY))
    }

    func uncut(in reader: inout HwpTableCellObjectReader) -> HwpUncutCellObject {
        reader.object(drawnIn: rect, order: sourceOrder, cutTop: rect.midY)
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
    /// 아래로 가는 첫 줄 — 문단 안에서 갈랐으면 그 문단의 줄이고, 글을 위에 두고 그 아래에 쌓인 표부터 보내면 그 표다.
    let line: HwpTableCellContentPlacement.LinePosition
    /// 문단 안에서 갈랐으면, 아래로 가는 첫 줄이 **그려진** 자리. 저장본 줄 캐시가 우리 줄들보다 낮으면
    /// `start`는 그 비율로 줄인 자리라 이보다 위다.
    var firstLine: CGFloat?

    /// 위 조각에 두고 오는 문단 수와, 그 다음 문단에서 두고 오는 줄 수
    var dropped: (paragraphs: Int, lines: Int) {
        line.stackedTable == nil ? (line.paragraph, line.line) : (max(0, line.paragraph + 1), 0)
    }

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
    /// 본다 — 줄 간격이 글자보다 좁으면 다음 줄이 시작하는 자리보다 아래까지 그려진다. 딸린 문단을 아는 중첩 표도 그렇다 —
    /// 뒤 문단이 음수 문단 간격으로 그 옆에 올라와 있을 수 있다.
    func isCrossed(by object: HwpUncutCellObject, cutY: CGFloat) -> Bool {
        guard !object.isFree else { return false }
        if object.isInLine {
            let isCut = firstLine != nil && object.anchor.line?.paragraph == line.paragraph
            return (isCut ? object.drawnBottom : object.bottom) > cutY + 0.5
        }
        let isAnchored = object.overlaps || object.anchor.line != nil
        return object.bottom > (isAnchored ? cutY : min(start, cutY)) + 0.5
    }
}

/// 칸의 개체를 가른 자리에서 위·아래 조각에 나눈다. 아래로 가는 것은 갈린 자리 가까이만 하나씩 본다.
///
/// `sendsCrossing`이면 쪽 끝에 걸린 떠 있는 개체도 아래로 보낸다 — 한글 12.30 실측 (2026-12-26): 쪽보다 큰 개체가
/// 붙은 병합 칸은 글을 위 조각에 두고 개체만 다음 단 조각의 맨 위에 놓는다. 이미 이어진 조각의 맨 위에 있는 개체는
/// 다시 넘기지 않는다: 그림은 `HwpTableCellForcedCut`처럼 잘라 이어 그리고, 자를 수 없는 도형·글상자는 한글처럼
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
    /// 위에 남는 개체 가운데 가른 자리에 걸친 것이 있는가. 걸친 개체를 보내지 않을 때는 그것으로 이 칸을 못 가르므로
    /// (`HwpTableCellPieces.startsAboveCut`) 하나라도 찾으면 더 나누지 않는다 — 다 나누면 버릴 내용을 쪽마다 모두 훑는다.
    private(set) var straddles = false
    private let sendsCrossing: Bool
    /// 쪽 끝에서 잘려 위·아래 조각에 모두 실리는 개체의 수
    private(set) var slicedCount = 0
    /// 통째로 넘기지 못하고 하나씩 아래로 옮긴 개체의 수
    private(set) var movedCount = 0

    init(
        _ objects: HwpTableCellObjects, reader: HwpTableCellObjectReader, cut: HwpTableCellCut?,
        cutY: CGFloat, sendsCrossing: Bool = false
    ) {
        self.cut = cut
        self.sendsCrossing = sendsCrossing
        textCut = cut
        lift = cut.flatMap { HwpTableCellLineLift($0, placement: reader.placement) }
        self.cutY = cutY
        self.reader = reader
        guard !objects.isEmpty else { return }
        if sendsCrossing {
            let start = min(
                crossingTop(of: objects.stackedTables), crossingTop(of: objects.overlayTables),
                crossingTop(of: objects.images), crossingTop(of: objects.shapes),
                crossingTop(of: objects.textboxes)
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
        let stackedTables = divided(objects.stackedTables)
        let overlayTables = divided(objects.overlayTables)
        let images = divided(objects.images)
        let shapes = divided(objects.shapes)
        let textboxes = divided(objects.textboxes)
        top = HwpTableCellObjects(
            stackedTables: stackedTables.top, overlayTables: overlayTables.top,
            images: images.top, shapes: shapes.top, textboxes: textboxes.top
        )
        bottom = HwpTableCellObjects(
            stackedTables: stackedTables.bottom, overlayTables: overlayTables.bottom,
            images: images.bottom, shapes: shapes.bottom, textboxes: textboxes.bottom
        )
    }

    /// 이 칸을 못 가르는 것이 정해졌는가
    private var isBlocked: Bool {
        straddles && !sendsCrossing
    }

    private mutating func divided<Object: HwpTableCellObject>(
        _ list: HwpTableCellObjectList<Object>
    ) -> (top: HwpTableCellObjectList<Object>, bottom: HwpTableCellObjectList<Object>) {
        guard !isBlocked else { return (.init([]), .init([])) }
        guard textCut != nil || sending != nil else {
            straddles = straddles || reader.bottoms(of: list).held > cutY + 0.5
            return (list, .init([]))
        }
        let lined = division(of: list.lined)
        let placed = division(of: list.placed)
        movedCount += lined.moved.count + placed.moved.count
        // 걸쳐서 보낸 개체는 줄에 딸렸던 것이라도 이제 그려진 자리로 가른다.
        let rest = list.replacing(
            lined: lined.rest, placed: placed.rest.prepending(lined.moved + placed.moved)
        ).lifting(lift)
        bottomExtent = max(bottomExtent, reader.bottoms(of: rest).held)
        return (.init(unordered: lined.kept + placed.kept), rest)
    }

    /// 아래로 가는 차례로 늘어선 `list`에서 위에 남는 것과 하나씩 아래로 옮긴 것, 통째로 아래로 가는 나머지
    private mutating func division<Object: HwpTableCellObject>(
        of list: HwpTableCellContentList<Object>
    ) -> (kept: [Object], moved: [Object], rest: HwpTableCellContentList<Object>) {
        var kept: [Object] = []
        var moved: [Object] = []
        for index in list.indices {
            guard !isBlocked else { break }
            if tail(of: list, from: index) != nil {
                let rest = list.dropping(index)
                return (
                    kept, moved, textCut == nil ? rest.offsetBy(deltaY: sending ?? 0) : rest
                )
            }
            let object = list[index]
            let place = object.uncut(in: &reader)
            if textCut?.moves(place.anchor) ?? false {
                moved.append(object)
            } else if let sending, let share = crossing(object, at: place) {
                if let piece = share.kept {
                    kept.append(piece)
                    slicedCount += 1
                }
                moved.append(share.isInLine ? share.sent : share.sent.offsetBy(deltaY: sending))
            } else {
                kept.append(object)
                straddles = straddles || textCut?.isCrossed(by: place, cutY: cutY) ?? false
            }
        }
        return (kept, moved, .init([]))
    }

    /// `index`번째부터의 개체가 모두 아래로 가면 그것들을 한데 본 값 — 글을 따라가거나, 글이 모두 위에 남는
    /// 조각에서는 쪽 끝보다 아래에 놓여 모두 걸친다(`crossing`).
    private func tail(
        of list: HwpTableCellContentList<some HwpTableCellObject>, from index: Int
    ) -> HwpTableCellObjectExtent? {
        guard let rest = list.rest(from: index) else { return nil }
        let moves = textCut?.movesAll(rest, placement: reader.placement)
            ?? (rest.line == nil && !rest.holdsLineRemainder
                && rest.anchorTop > max(cutY, reader.contentTop) + 0.5)
        return moves ? rest : nil
    }

    private mutating func crossingTop(
        of list: HwpTableCellObjectList<some HwpTableCellObject>
    ) -> CGFloat {
        min(crossingTop(of: list.lined), crossingTop(of: list.placed))
    }

    /// 쪽 끝에 걸린, 아래로 보낼 떠 있는 개체들의 가장 높은 상단
    private mutating func crossingTop(
        of list: HwpTableCellContentList<some HwpTableCellObject>
    ) -> CGFloat {
        var top = CGFloat.greatestFiniteMagnitude
        for index in list.indices {
            if let rest = tail(of: list, from: index) {
                return textCut == nil ? min(top, rest.anchorTop) : top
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
        guard !place.isFree, (place.isInLine ? place.drawnBottom : place.bottom) > cutY + 0.5
        else { return nil }
        let isContinuation = reader.placement.isContinuation
        let isInLine = place.isInLine || place.isLineRemainder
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
        // 위 여백 때문에 온통(0.5pt도 안 보이게) 쪽 끝 아래에 있는 개체는 자를 수 없는 것이라도 보낸다 (PR 리뷰).
        guard place.anchor.top < cutY - 0.5 else { return Share(sent: object, isInLine: isInLine) }
        guard let portions = object.portions(at: cutY), let sent = portions.bottom else { return nil }
        return Share(kept: portions.top, sent: sent, isInLine: isInLine)
    }
}
