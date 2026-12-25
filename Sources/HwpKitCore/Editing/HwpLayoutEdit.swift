import CoreHwp
import Foundation

/// 한 구역의 편집을 하나로 합친 구간.
struct HwpSectionEdit: Hashable, Sendable {
    var section: Int
    var first: Int
    var oldCount: Int
    var newCount: Int

    var delta: Int {
        newCount - oldCount
    }

    /// 이어서 적용한 편집까지 덮는 구간.
    mutating func merge(_ next: HwpRelayoutRequest.Change) {
        let start = min(first, next.firstParagraph)
        let end = max(first + newCount, next.firstParagraph + next.oldCount)
        let oldEnd = end - delta
        first = start
        oldCount = oldEnd - start
        newCount = end + next.newCount - next.oldCount - start
    }
}

/// 이전 결과를 버려야 하는 문단 구간 `start ..< end`. `end`부터는 문단의 값도, 구역 안
/// 번호도 그대로다.
struct HwpLayoutInvalidation: Hashable, Sendable {
    var start: HwpLayoutCursor
    var end: HwpLayoutCursor
}

enum HwpLayoutEdit {
    /// 요청을 구역별로 합친다. 문단 수와 맞지 않는 요청은 믿지 않고 그 구역을 통째로 바뀐 것으로
    /// 본다. 기록에 없는데 문단 수가 달라진 구역도 그렇고, 없는 구역을 적은 기록은 어디가
    /// 바뀌었는지 말해 주지 않으므로 모든 구역을 그렇게 본다.
    ///
    /// - Precondition: 두 배열의 구역 수가 같다.
    static func sectionEdits(
        _ changes: [HwpRelayoutRequest.Change],
        from old: [CoreHwp.HwpSection],
        to new: [CoreHwp.HwpSection]
    ) -> [HwpSectionEdit] {
        var bySection: [Int: HwpSectionEdit] = [:]
        var malformed = Set(new.indices.filter {
            old[$0].paragraph.count != new[$0].paragraph.count
        }).subtracting(changes.map(\.section))
        for change in changes {
            guard new.indices.contains(change.section) else {
                malformed.formUnion(new.indices)
                continue
            }
            guard isPlausible(change) else {
                malformed.insert(change.section)
                continue
            }
            if var edit = bySection[change.section] {
                edit.merge(change)
                bySection[change.section] = edit
            } else {
                bySection[change.section] = HwpSectionEdit(
                    section: change.section, first: change.firstParagraph,
                    oldCount: change.oldCount, newCount: change.newCount
                )
            }
        }
        return Set(bySection.keys).union(malformed).sorted().map { section in
            let oldTotal = old[section].paragraph.count
            let newTotal = new[section].paragraph.count
            if let edit = bySection[section], !malformed.contains(section),
               edit.first >= 0, edit.oldCount >= 0, edit.newCount >= 0,
               edit.first + edit.oldCount <= oldTotal, edit.first + edit.newCount <= newTotal,
               edit.delta == newTotal - oldTotal
            {
                return edit
            }
            return HwpSectionEdit(section: section, first: 0, oldCount: oldTotal, newCount: newTotal)
        }
    }

    /// 뒤의 덧셈이 넘치지 않을 만큼 작은 값인가.
    private static func isPlausible(_ change: HwpRelayoutRequest.Change) -> Bool {
        let limit = 1 << 32
        return [change.firstParagraph, change.oldCount, change.newCount].allSatisfy {
            (0 ... limit).contains($0)
        }
    }

    /// 편집 구간과, 그 뒤에서 줄 캐시가 달라진 문단까지 버린다.
    ///
    /// 편집기는 고친 문단부터 구역 끝까지 줄 캐시를 지우고 실행 취소는 되살린다. 절대 캐시
    /// 모드에서는 캐시가 문단의 자리를 정하므로 그 문단들도 바뀐 것이다. 문단이 늘거나 줄면 뒤
    /// 문단의 번호가 밀리고 블록에 그 번호가 새겨져 있어 구역 끝까지 버린다.
    static func invalidation(
        of edit: HwpSectionEdit,
        from old: [CoreHwp.HwpSection],
        to new: [CoreHwp.HwpSection]
    ) -> HwpLayoutInvalidation {
        let start = HwpLayoutCursor(section: edit.section, paragraph: edit.first)
        let nextSection = HwpLayoutCursor(section: edit.section + 1, paragraph: 0)
        let paragraphs = new[edit.section].paragraph
        let oldParagraphs = old[edit.section].paragraph
        var end = edit.first + edit.newCount
        guard edit.delta == 0 else {
            return HwpLayoutInvalidation(start: start, end: nextSection)
        }
        var index = paragraphs.count - 1
        while index >= end {
            let cache = paragraphs[index].paraLineSeg.paraLineSegInternalArray
            if cache != oldParagraphs[index].paraLineSeg.paraLineSegInternalArray {
                end = index + 1
                break
            }
            index -= 1
        }
        return HwpLayoutInvalidation(
            start: start,
            end: end >= paragraphs.count
                ? nextSection : HwpLayoutCursor(section: edit.section, paragraph: end)
        )
    }
}
