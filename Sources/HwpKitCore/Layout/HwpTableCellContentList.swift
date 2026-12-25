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
    private let base: [Element]
    /// `base`에서 남은 첫 자리
    private var first = 0
    /// `base`의 내용을 옮긴 거리
    private var offset: CGFloat = 0
    /// `base`의 남은 내용 앞에 오는 것들 — 문단 안에서 갈랐으면 그 문단의 아래 조각, 갈린 자리에서 순서가 섞인
    /// 개체들. `offset`과 `lift`는 이미 들어 있다.
    private var head: [Element] = []
    /// 갈린 문단의 줄 안 개체를 `offset`보다 더 올린 거리
    private var lift: HwpTableCellLineLift?
    /// `base`의 각 자리부터 끝까지를 한데 본 값 (개체만, `indexed(by:)`)
    private var extents: [HwpTableCellObjectExtent] = []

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
        head.map { dropping(count + 1, keeping: [$0]) } ?? dropping(count, keeping: [])
    }

    /// 앞의 `count`개를 `kept`로 바꾼 목록.
    func dropping(_ count: Int, keeping kept: [Element]) -> HwpTableCellContentList {
        var copy = self
        copy.first += Swift.max(0, count - head.count)
        copy.head = kept + head.dropFirst(count)
        return copy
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

// MARK: - 남은 개체를 한데 보기

extension HwpTableCellContentList where Element: HwpTableCellObject {
    /// 남은 개체를 한데 본 값을 갖춘 목록. 값은 배열과 함께 물려받으므로 칸을 처음 가를 때 한 번 만들고, 따로 든
    /// 개체(`head`)가 남은 것에 견줘 많아졌을 때만 다시 만든다.
    func indexed(by reader: inout HwpTableCellObjectReader) -> HwpTableCellContentList {
        guard extents.count != base.count || head.count * 4 > count else { return self }
        var copy = flattened
        var extent = HwpTableCellObjectExtent()
        copy.extents = copy.base.reversed().map { element in
            extent.add(element.uncut(in: &reader), placement: reader.placement)
            return extent
        }.reversed()
        return copy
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
