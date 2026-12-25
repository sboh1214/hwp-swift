import CoreHwp
import Foundation

/// 편집 뒤 다시 조판해 달라는 요청.
package struct HwpRelayoutRequest: Sendable {
    /// 한 구역에서 연속한 최상위 문단을 바꾼 기록.
    ///
    /// 여럿이면 순서대로 적용한 것으로 읽는다 — 뒤 기록의 번호는 앞 기록을 적용한 뒤의 번호다.
    /// 앞서 보낸 요청의 구역에서 이 요청의 구역까지 바뀐 것을 모두 담아야 한다.
    /// 표 셀·글상자 안을 고쳤으면 그것을 품은 최상위 문단을 적는다. 뒤 문단의 줄 캐시를 지우거나
    /// 되살린 것은 적지 않아도 된다 — 세션이 찾아낸다.
    package struct Change: Hashable, Sendable {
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

    /// 요청마다 커지는 번호. 갱신이 어느 편집까지 반영했는지 알려 준다.
    package var revision: Int
    /// 편집을 모두 반영한 구역 전체. 값이 저장소를 나눠 쓰므로 통째로 넘겨도 싸다.
    package var sections: [CoreHwp.HwpSection]
    /// 글자·문단 모양 표가 바뀌었을 때만 준다.
    package var index: HwpIndex?
    package var changes: [Change]

    package init(
        revision: Int, sections: [CoreHwp.HwpSection], index: HwpIndex? = nil, changes: [Change]
    ) {
        self.revision = revision
        self.sections = sections
        self.index = index
        self.changes = changes
    }
}

/// 조판이 진행되며 나오는 문서의 새 모습.
package struct HwpLayoutUpdate: Sendable {
    /// 반영된 마지막 요청의 번호. 첫 조판은 0이다.
    package let revision: Int
    /// 지금 보여 줄 문서. 아직 다시 조판하지 않은 쪽은 이전 모습이고, 모든 쪽이 확정될 때까지
    /// `metadata.isComplete`가 false다. 미지원 요소는 확정된 문서에만 싣는다.
    package let document: HwpDocument
    /// `revision`의 문단 번호. 문서 전체를 훑어야 나오므로 조판이 구한 것을 나눠 쓴다.
    package let numbering: HwpParagraphNumbering
    /// 직전에 내보낸 갱신과 달라졌을 수 있는 쪽들. 갱신을 건너뛰면 그 몫을 합쳐서 봐야 한다.
    package let changedPages: IndexSet
    /// `revision`의 구역 배열로 조판한 쪽들. 나머지는 이전 모습이라 블록에 새겨진 문단 번호도
    /// 옛것이다 — 문단이 늘거나 줄었으면 그 쪽의 클릭을 그대로 문단 번호로 쓰면 안 된다.
    package let settledPages: IndexSet
    /// `settledPages` 가운데 앞에서부터 확정된 것이 아니라 어림잡은 쪽들. 앞쪽이 확정되면 다른 쪽으로
    /// 밀릴 수 있다.
    package let provisionalPages: IndexSet
    /// 첫 바뀐 문단이 놓인 쪽. 첫 조판이거나 아직 그 쪽에 이르지 못했으면 nil이다.
    package let editedPageIndex: Int?
    /// 문단 기준 진행률 (0...1)
    package let progress: Double

    package var pages: [HwpPage] {
        document.pages
    }

    package var isComplete: Bool {
        document.metadata.isComplete
    }
}

/// 조판 요청이 끝난 까닭.
package enum HwpLayoutOutcome: Hashable, Sendable {
    /// 모든 쪽이 확정됐다.
    case completed
    /// 새 요청이 이어받았다.
    case superseded
    /// Task가 취소됐다. 다음 요청이나 `layoutAll`이 남은 쪽을 이어 간다.
    case cancelled
}
