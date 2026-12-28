import CoreGraphics
import Foundation

/// 칸 안에 세로로 놓인 내용 하나 — 문단이나 개체.
protocol HwpTableCellContent: Hashable {
    func offsetBy(deltaY: CGFloat) -> Self
    /// 나누기 전 내용을 붙들지 않는 사본
    var settled: Self { get }
    /// `lift`가 이 내용을 더 올리는 거리
    func rise(by lift: HwpTableCellLineLift) -> CGFloat
}

extension HwpTableCellContent {
    var settled: Self {
        self
    }

    func rise(by _: HwpTableCellLineLift) -> CGFloat {
        0
    }
}

extension HwpLaidOutParagraph: HwpTableCellContent {}

/// 칸 안 문단 목록
typealias HwpTableCellParagraphs = HwpTableCellContentList<HwpLaidOutParagraph>

/// 칸 안 내용(문단이나 한 종류의 개체) 목록.
///
/// 쪽 끝에서 가른 칸의 아래 조각은 원래 배열을 함께 쓰고 남은 자리와 옮긴 거리만 적는다. 아래 조각은 쪽마다 다시
/// 갈리므로, 그때마다 남은 내용을 베끼고 옮기면 내용이 많은 칸이 쪽 수 × 내용 수만큼 든다 (PR 리뷰). 쪽에 실리는
/// 조각은 `HwpTableCellFrame.offsetBy(deltaY:)`가 제 내용만 담은 배열로 펴서, 남은 칸 전체를 붙들지 않는다.
struct HwpTableCellContentList<Element: HwpTableCellContent>: RandomAccessCollection,
    @unchecked Sendable
{
    private var base: [Element]
    /// `base`에서 남은 첫 자리
    private var first = 0
    /// `base`의 내용을 옮긴 거리
    private var offset: CGFloat = 0
    /// `base`의 남은 내용 앞에 오는 것들 — 문단 안에서 갈랐으면 그 문단의 아래 조각, 쪽 끝에 걸려 보낸 개체들.
    /// `offset`과 `lift`는 이미 들어 있다.
    private var head: [Element] = []
    /// 갈린 문단의 줄 안 개체를 `offset`보다 더 올린 거리
    private var lift: HwpTableCellLineLift?
    /// `base`의 각 자리부터 끝까지를 한데 본 값 (개체만, `HwpTableCellObjectList.indexed(by:)`)
    private var extents: [HwpTableCellObjectExtent] = []
    /// 문단이 위에서부터 차례로 놓였는가. 한 번 재면 나머지도 물려받는다 (`HwpTableCellParagraphs.checkingOrder`).
    private(set) var isInOrder: Bool?
    /// 차례대로 놓이지 않았으면, `base`의 각 자리부터 끝까지의 문단이 차지하는 범위
    private var scatteredExtents: [HwpTableCellParagraphExtent] = []

    init(_ elements: [Element]) {
        base = elements
    }

    var startIndex: Int {
        0
    }

    var endIndex: Int {
        head.count + base.count - first
    }

    subscript(position: Int) -> Element {
        guard position >= head.count else { return head[position] }
        let element = base[first + position - head.count]
        return element.offsetBy(deltaY: offset - (lift.map(element.rise(by:)) ?? 0))
    }

    /// 옮긴 자리의 내용. 가르지도 옮기지도 않았으면 베끼지 않는다.
    var array: [Element] {
        first == 0 && offset == 0 && head.isEmpty && lift == nil ? base : Array(self)
    }

    /// 앞의 `count`개를 뺀 나머지. `head`가 있으면 남은 첫 내용을 대신한다.
    func dropping(_ count: Int, head: Element? = nil) -> HwpTableCellContentList {
        if let head {
            return dropping(count + 1).prepending([head])
        }
        var copy = self
        copy.first += Swift.max(0, count - self.head.count)
        copy.head = Array(self.head.dropFirst(count))
        return copy
    }

    /// 앞에 따로 든 내용의 수 — 그 뒤는 `base`의 차례 그대로다.
    var leadingCount: Int {
        head.count
    }

    /// 앞에 `elements`를 둔 목록
    func prepending(_ elements: [Element]) -> HwpTableCellContentList {
        var copy = self
        copy.head = elements + head
        return copy
    }

    /// `position`번째부터 이어지는, `belongs`가 참인 내용의 끝. `base`의 내용은 앞에서부터 참인 것이 이어져 있어야
    /// 한다 (이분 탐색).
    func end(from position: Int, while belongs: (Element) -> Bool) -> Int {
        var lower = position
        while lower < head.count {
            guard belongs(self[lower]) else { return lower }
            lower += 1
        }
        var upper = count
        while lower < upper {
            let middle = (lower + upper) / 2
            if belongs(self[middle]) {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    func offsetBy(deltaY: CGFloat) -> HwpTableCellContentList {
        var copy = self
        copy.offset += deltaY
        copy.head = head.map { $0.offsetBy(deltaY: deltaY) }
        return copy
    }

    /// 갈린 문단의 줄 안 개체를 더 올린 목록
    func lifting(_ lift: HwpTableCellLineLift?) -> HwpTableCellContentList {
        guard let lift else { return self }
        var copy = self
        copy.head = head.map { $0.offsetBy(deltaY: -$0.rise(by: lift)) }
        copy.lift = lift.adding(self.lift)
        return copy
    }

    /// 제 내용만 담은 배열로 편 사본
    var flattened: HwpTableCellContentList {
        HwpTableCellContentList(array.map(\.settled))
    }
}

extension HwpTableCellContentList: Hashable {
    static func == (lhs: HwpTableCellContentList, rhs: HwpTableCellContentList) -> Bool {
        lhs.elementsEqual(rhs)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(count)
        for element in self {
            hasher.combine(element)
        }
    }
}

extension HwpTableCellContentList where Element == HwpLaidOutParagraph {
    /// `isInOrder`를 잰 목록. 음수 문단 간격은 문단을 앞 문단 위에 겹치거나 그보다 위에 놓는다.
    func checkingOrder() -> HwpTableCellParagraphs {
        guard isInOrder == nil else { return self }
        var bottom = -CGFloat.greatestFiniteMagnitude
        let isInOrder = allSatisfy { paragraph in
            defer { bottom = Swift.max(bottom, paragraph.rect.maxY) }
            return paragraph.rect.minY >= bottom - 0.5
        }
        var copy = isInOrder ? self : HwpTableCellParagraphs(array)
        copy.isInOrder = isInOrder
        if !isInOrder {
            var extent = HwpTableCellParagraphExtent()
            copy.scatteredExtents = copy.base.reversed().map { paragraph in
                extent.add(paragraph)
                return extent
            }.reversed()
        }
        return copy
    }

    /// `limit`보다 위에서 시작하는 문단들의 줄 자리를 미리 잰 목록 (`HwpLaidOutParagraph.measuredForCuts`).
    ///
    /// 차례대로 놓인 문단은 그 앞쪽만 재어 따로 든다(`head`) — 여러 쪽에 걸친 칸은 조각마다 다시 재는데, 그때마다 남은
    /// 문단을 모두 훑거나 함께 쓰는 배열을 베끼면 쪽 수 × 문단 수가 든다 (PR 리뷰).
    func measuringLines(above limit: CGFloat) -> HwpTableCellParagraphs {
        if isInOrder == true {
            let end = end(from: 0) { $0.rect.minY < limit }
            return end == 0 ? self : dropping(end).prepending(self[..<end].map(\.measuredForCuts))
        }
        var copy = self
        copy.head = head.map { $0.rect.minY < limit ? $0.measuredForCuts : $0 }
        for index in base.indices[first...] where base[index].rect.minY + offset < limit {
            copy.base[index] = base[index].measuredForCuts
        }
        return copy
    }

    /// 차례대로 놓이지 않은 칸의 남은 문단이 차지하는 범위. 차례대로거나 아직 재지 않았으면 nil — 첫 문단의 상단부터
    /// 마지막 줄 상자까지다.
    var scatteredExtent: HwpTableCellParagraphExtent? {
        guard isInOrder == false, !isEmpty else { return nil }
        var extent = HwpTableCellParagraphExtent()
        if scatteredExtents.indices.contains(first) {
            extent = scatteredExtents[first]
            extent.top += offset
            extent.bottom += offset
        }
        head.forEach { extent.add($0) }
        return extent
    }
}

/// 문단들이 차지하는 세로 범위 — 가장 높은 상단과 가장 낮은 마지막 줄 상자
struct HwpTableCellParagraphExtent {
    var top = CGFloat.greatestFiniteMagnitude
    var bottom = -CGFloat.greatestFiniteMagnitude

    mutating func add(_ paragraph: HwpLaidOutParagraph) {
        top = min(top, paragraph.rect.minY)
        bottom = max(bottom, paragraph.lastLineBottom)
    }
}

// MARK: - 남은 개체를 한데 보기

extension HwpTableCellContentList where Element: HwpTableCellObject {
    /// 뒤를 한데 본 값을 갖춘 목록. 값은 배열과 함께 조각마다 물려받는다.
    init(
        indexing objects: [(element: Element, place: HwpUncutCellObject)],
        placement: HwpTableCellContentPlacement
    ) {
        self.init(objects.map(\.element))
        var extent = HwpTableCellObjectExtent()
        extents = objects.reversed().map { object in
            extent.add(object.place, placement: placement)
            return extent
        }.reversed()
    }

    /// 따로 든 개체(`head`)가 남은 것에 견줘 많은가
    var hasManyLeading: Bool {
        head.count * 4 > count
    }

    /// `index`번째부터 끝까지를 한데 본 값. 하나씩 봐야 하면 nil.
    func rest(from index: Int) -> HwpTableCellObjectExtent? {
        let position = first + index - head.count
        guard index >= head.count, extents.count == base.count, position < extents.count else {
            return nil
        }
        return extents[position].offsetBy(deltaY: offset, lift: lift)
    }
}
