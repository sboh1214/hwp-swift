import CoreHwp
import Foundation

/// 조판된 쪽과 그 세대. 쪽의 `==`는 글자 속성을 보지 않으므로 바뀐 쪽은 번호로 가린다.
struct HwpLaidOutPage: Sendable {
    let page: HwpPage
    /// 새로 조판할 때마다 커지는 번호. 같으면 같은 쪽이다.
    let serial: Int
}

/// 이어진 쪽들의 조판 결과. **지금 구역 배열**로 `origin`에서부터 조판한 것과 같다.
///
/// 편집이 오면 `split`이 바뀐 문단에 닿은 가운데를 버리고 앞뒤를 남긴다. 앞부분은 이어서
/// 조판할 출발점이 되고, 뒷부분은 새 조판이 같은 상태에 이르렀을 때 그대로 붙는다.
struct HwpLayoutSegment: Sendable {
    /// 시작 상태. nil이면 문서 처음이다.
    private(set) var origin: HwpPaginatorCheckpoint?
    /// `origin` 뒤의 상태들, 문서 순서.
    private(set) var checkpoints: [HwpPaginatorCheckpoint] = []
    /// `firstPage`부터의 쪽. 끝나지 않은 조각에서는 마지막 상태까지의 쪽이다.
    private(set) var pages: [HwpLaidOutPage] = []
    private(set) var outline: [HwpOutlineItem] = []
    private(set) var unsupported: [HwpUnsupportedElement] = []
    private(set) var outlineReachedLimit = false
    /// 문서 끝까지 조판했는가
    private(set) var isFinished = false

    init(origin: HwpPaginatorCheckpoint? = nil) {
        self.origin = origin
    }

    var firstPage: Int {
        origin?.pageCount ?? 0
    }

    /// 이 조각이 닿은 쪽 수 (문서 처음부터 센다).
    var pageEnd: Int {
        firstPage + pages.count
    }

    /// 이어서 조판할 상태. nil이면 문서 처음이다.
    var resumePoint: HwpPaginatorCheckpoint? {
        checkpoints.last ?? origin
    }

    /// `position`의 문단을 이미 지났는가.
    func hasPassed(_ position: HwpLayoutCursor?) -> Bool {
        guard let position else { return true }
        return isFinished || (resumePoint.map { $0.cursor > position } ?? false)
    }

    private var firstOutline: Int {
        origin?.outlineCount ?? 0
    }

    private var firstUnsupported: Int {
        origin?.unsupportedCount ?? 0
    }

    // MARK: 이어 붙이기

    mutating func append(_ advance: HwpPaginatorAdvance, pages newPages: [HwpLaidOutPage]) {
        checkpoints.append(contentsOf: advance.checkpoints)
        pages.append(contentsOf: newPages)
        outline.append(contentsOf: advance.outline)
        unsupported.append(contentsOf: advance.unsupported)
        outlineReachedLimit = advance.outlineReachedLimit
        isFinished = advance.end == .finished
    }

    /// `other`에서 `point`와 같은 상태의 자리.
    ///
    /// - Returns: `checkpoints`의 인덱스, 시작 상태이면 -1
    func position(equivalentTo point: HwpPaginatorCheckpoint) -> Int? {
        if let origin, origin.isEquivalent(to: point) {
            return -1
        }
        var index = checkpoints.partitioningIndex { $0.cursor >= point.cursor }
        while index < checkpoints.count, checkpoints[index].cursor == point.cursor {
            if checkpoints[index].isEquivalent(to: point) {
                return index
            }
            index += 1
        }
        return nil
    }

    /// `position` 뒤의 결과를 붙인다. 지금 상태가 그 자리의 상태와 같아야 한다.
    ///
    /// 탐색 항목과 미지원 요소의 수는 상태가 같아도 다를 수 있어 (앞에서 책갈피가 늘었다) 그
    /// 차만큼 밀어 붙인다. 그 결과가 항목 상한을 넘으면 처음부터 조판한 것과 달라지므로 붙이지
    /// 않는다.
    ///
    /// - Returns: 붙였는가
    mutating func splice(
        _ other: HwpLayoutSegment, after position: Int, maximumOutlineItems: Int
    ) -> Bool {
        guard let point = position < 0 ? other.origin : other.checkpoints[position],
              let current = resumePoint
        else { return false }
        let outlineShift = current.outlineCount - point.outlineCount
        let unsupportedShift = current.unsupportedCount - point.unsupportedCount
        let newItems = other.outline[(point.outlineCount - other.firstOutline)...]
        guard outlineShift == 0
            || (!other.outlineReachedLimit
                && firstOutline + outline.count + newItems.count <= maximumOutlineItems)
        else { return false }
        checkpoints.append(contentsOf: other.checkpoints[(position + 1)...].map { checkpoint in
            var moved = checkpoint
            moved.outlineCount += outlineShift
            moved.unsupportedCount += unsupportedShift
            return moved
        })
        pages.append(contentsOf: other.pages[(point.pageCount - other.firstPage)...])
        outline.append(contentsOf: newItems.map { $0.renumbered(by: outlineShift) })
        unsupported.append(
            contentsOf: other.unsupported[(point.unsupportedCount - other.firstUnsupported)...]
        )
        outlineReachedLimit = other.outlineReachedLimit
        isFinished = other.isFinished
        return true
    }

    // MARK: 가르기

    /// `invalidation`이 쓸 수 없게 만드는 상태들, 문서 순서.
    func checkpoints(touchedBy invalidation: HwpLayoutInvalidation) -> [HwpPaginatorCheckpoint] {
        let start = checkpoints.partitioningIndex {
            !$0.isValid(whenChangedFrom: invalidation.start)
        }
        let end = checkpoints.partitioningIndex { $0.cursor >= invalidation.end }
        guard start < end else { return [] }
        return checkpoints[start ..< end].filter { !$0.isEditPoint }
    }

    /// `invalidation` 앞에서 끝나는 앞부분. 하나도 못 남기면 nil이다.
    func leading(before invalidation: HwpLayoutInvalidation) -> HwpLayoutSegment? {
        if let origin, !origin.isValid(whenChangedFrom: invalidation.start) {
            return nil
        }
        let count = checkpoints.partitioningIndex {
            !$0.isValid(whenChangedFrom: invalidation.start)
        }
        guard count > 0 || origin != nil else { return HwpLayoutSegment() }
        var leading = self
        leading.checkpoints = Array(checkpoints.prefix(count))
        guard let last = leading.resumePoint else { return nil }
        leading.pages = Array(pages.prefix(last.pageCount - firstPage))
        leading.outline = Array(outline.prefix(last.outlineCount - firstOutline))
        leading.unsupported = Array(unsupported.prefix(last.unsupportedCount - firstUnsupported))
        leading.outlineReachedLimit = last.state.outlineReachedLimit
        leading.isFinished = false
        return leading
    }

    /// `invalidation` 뒤에서 시작하는 뒷부분. 쪽이 하나도 없으면 nil이다.
    func trailing(after invalidation: HwpLayoutInvalidation) -> HwpLayoutSegment? {
        if let origin, origin.cursor >= invalidation.end {
            return pages.isEmpty ? nil : self
        }
        let index = checkpoints.partitioningIndex { $0.cursor >= invalidation.end }
        guard index < checkpoints.count else { return nil }
        let start = checkpoints[index]
        var trailing = self
        trailing.origin = start
        trailing.checkpoints = Array(checkpoints[(index + 1)...])
        trailing.pages = Array(pages[(start.pageCount - firstPage)...])
        trailing.outline = Array(outline[(start.outlineCount - firstOutline)...])
        trailing.unsupported = Array(unsupported[(start.unsupportedCount - firstUnsupported)...])
        return trailing.pages.isEmpty ? nil : trailing
    }

    /// 앞서 고친 문단 앞의 상태들을 버린다. 이어 조판할 마지막 것만 쓸모가 있다 — 남겨 두면 한
    /// 문단에 글자를 칠 때마다 같은 자리의 상태가 하나씩 쌓인다.
    mutating func dropStaleEditPoints() {
        guard let last = checkpoints.popLast() else { return }
        checkpoints.removeAll { $0.isEditPoint || $0.cursor == last.cursor && !$0.isRetry }
        checkpoints.append(last)
    }
}

extension HwpOutlineItem {
    func renumbered(by shift: Int) -> HwpOutlineItem {
        guard shift != 0 else { return self }
        return HwpOutlineItem(
            kind: kind, title: title, level: level, pageNumber: pageNumber, ordinal: ordinal + shift
        )
    }
}

extension Array {
    /// 앞은 모두 거짓, 뒤는 모두 참일 때 처음으로 참인 자리.
    func partitioningIndex(where belongsToSecond: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = low + (high - low) / 2
            if belongsToSecond(self[middle]) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}
