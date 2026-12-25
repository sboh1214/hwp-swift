import CoreGraphics
import Foundation

/// 칸 안 문단 목록.
///
/// 쪽 끝에서 가른 칸의 아래 조각은 원래 배열을 함께 쓰고 남은 자리와 옮긴 거리만 적는다. 아래 조각은 쪽마다 다시
/// 갈리므로, 그때마다 남은 문단을 베끼고 옮기면 문단 많은 칸이 쪽 수 × 문단 수만큼 든다 (PR 리뷰). 쪽에 실리는
/// 조각은 `HwpTableCellFrame.offsetBy(deltaY:)`가 제 문단만 담은 배열로 펴서, 남은 칸 전체를 붙들지 않는다.
struct HwpTableCellParagraphs: RandomAccessCollection, @unchecked Sendable {
    private let base: [HwpLaidOutParagraph]
    /// 첫 문단의 `base` 자리
    private var first = 0
    /// `base`의 문단을 옮긴 거리
    private var offset: CGFloat = 0
    /// 문단 안에서 갈랐으면 그 문단의 아래 조각 — 첫 문단을 대신한다. `offset`은 이미 들어 있다.
    private var head: HwpLaidOutParagraph?

    init(_ paragraphs: [HwpLaidOutParagraph]) {
        base = paragraphs
    }

    var startIndex: Int {
        0
    }

    var endIndex: Int {
        base.count - first
    }

    subscript(position: Int) -> HwpLaidOutParagraph {
        if position == 0, let head {
            return head
        }
        return base[first + position].offsetBy(deltaY: offset)
    }

    /// 옮긴 자리의 문단들. 가르지도 옮기지도 않았으면 베끼지 않는다.
    var array: [HwpLaidOutParagraph] {
        first == 0 && offset == 0 && head == nil ? base : Array(self)
    }

    /// 앞 문단 `count`개를 뺀 나머지. `head`가 있으면 그 첫 문단을 대신한다.
    func dropping(_ count: Int, head: HwpLaidOutParagraph? = nil) -> HwpTableCellParagraphs {
        var copy = self
        copy.first += count
        copy.head = head ?? (count == 0 ? self.head : nil)
        return copy
    }

    func offsetBy(deltaY: CGFloat) -> HwpTableCellParagraphs {
        var copy = self
        copy.offset += deltaY
        copy.head = head?.offsetBy(deltaY: deltaY)
        return copy
    }
}

extension HwpTableCellParagraphs: Hashable {
    static func == (lhs: HwpTableCellParagraphs, rhs: HwpTableCellParagraphs) -> Bool {
        lhs.elementsEqual(rhs)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(count)
        for paragraph in self {
            hasher.combine(paragraph)
        }
    }
}
