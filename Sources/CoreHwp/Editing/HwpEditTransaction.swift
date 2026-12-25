import Foundation

/// 실행 취소 한 단계. 바뀐 문단 묶음의 앞뒤 상태를 함께 담아 양방향으로 되돌릴 수 있다.
struct HwpEditTransaction: Sendable {
    /// 구역 하나에서 연속한 최상위 문단을 바꾼 기록. 셀을 고쳐도 표를 품은 본문 문단이 바뀐다.
    struct Splice: Sendable {
        var section: Int
        var index: Int
        var oldSources: [Data]
        var newSources: [Data]
        var oldModels: [HwpParagraph]
        var newModels: [HwpParagraph]
        /// 이 편집이 줄 캐시를 새로 지운 뒤쪽 문단들의 원래 모델. 이미 지워져 있었으면 비어 있다.
        var clearedTail: [HwpParagraph]
        var oldCacheLimit: Int
        var newCacheLimit: Int
        var oldRevision: Int
        var newRevision: Int
    }

    /// 뒤에 더한 모양과 그 모델.
    struct Shapes: Sendable, Equatable {
        var sources = HwpAppendedShapes()
        var charShapes: [HwpCharShape] = []
        var paraShapes: [HwpParaShape] = []
    }

    var splices: [Splice]
    var oldShapes: Shapes
    var newShapes: Shapes
    var oldSelection: HwpEditRange
    var newSelection: HwpEditRange
    var kind: HwpEditKind
    var oldState: Int
    var newState: Int

    /// 바로 이어진 입력을 한 단계로 합친다. 같은 문단을 이어서 고친 경우만 합쳐진다.
    func merged(with next: HwpEditTransaction) -> HwpEditTransaction? {
        guard kind == .typing, next.kind == .typing,
              newSelection == next.oldSelection, next.oldSelection.isEmpty,
              splices.count == 1, next.splices.count == 1,
              let first = splices.first, let second = next.splices.first,
              first.section == second.section, first.index == second.index,
              first.newSources.count == second.oldSources.count,
              second.clearedTail.isEmpty
        else {
            return nil
        }
        var splice = first
        splice.newSources = second.newSources
        splice.newModels = second.newModels
        splice.newCacheLimit = second.newCacheLimit
        splice.newRevision = second.newRevision
        var result = self
        result.splices = [splice]
        result.newShapes = next.newShapes
        result.newSelection = next.newSelection
        result.newState = next.newState
        return result
    }
}

/// 실행 취소를 묶는 기준.
package enum HwpEditKind: Hashable, Sendable {
    /// 이어서 친 글자는 한 번에 취소된다.
    case typing
    /// 언제나 자기만의 단계가 된다.
    case command
}

/// 편집 한 번이 바꾼 본문 문단 구간. 조판이 어디부터 다시 할지 정하는 데 쓴다.
package struct HwpParagraphChange: Hashable, Sendable {
    package var section: Int
    package var firstParagraph: Int
    package var oldCount: Int
    package var newCount: Int

    package init(section: Int, firstParagraph: Int, oldCount: Int, newCount: Int) {
        self.section = section
        self.firstParagraph = firstParagraph
        self.oldCount = oldCount
        self.newCount = newCount
    }
}

/// 편집 명령의 결과.
package struct HwpEditOutcome: Sendable {
    package var changes: [HwpParagraphChange]
    /// 글자·문단 모양 표가 달라졌는가. 달라졌으면 모양 번호로 캐시한 값을 버려야 한다.
    package var changesShapes: Bool
    /// 편집 뒤의 캐럿 또는 선택
    package var selection: HwpEditRange

    package init(changes: [HwpParagraphChange], changesShapes: Bool, selection: HwpEditRange) {
        self.changes = changes
        self.changesShapes = changesShapes
        self.selection = selection
    }
}
