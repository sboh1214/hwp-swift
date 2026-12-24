import Foundation

/// 본문 문단 하나 또는 표 셀 안 문단 하나의 주소.
///
/// `HwpParaHeader.paraId`는 문서 안에서 고유하지 않으므로 (실문서에서 0과
/// 0x80000000이 반복된다) 편집기는 언제나 위치로 문단을 가리킨다.
package struct HwpEditPath: Hashable, Sendable {
    /// 표 하나를 지나 셀 안 문단으로 내려가는 한 단계.
    package struct Step: Hashable, Sendable {
        /// 품은 문단의 `ctrlHeaderArray` 인덱스 (extended 제어 문자의 서수)
        package var control: Int
        /// `HwpTable.cellArray` 인덱스
        package var cell: Int
        /// 셀의 `paragraphArray` 인덱스
        package var paragraph: Int

        package init(control: Int, cell: Int, paragraph: Int) {
            self.control = control
            self.cell = cell
            self.paragraph = paragraph
        }
    }

    package var section: Int
    /// 구역 최상위 문단 인덱스
    package var paragraph: Int
    /// 비어 있으면 본문 문단, 아니면 표 셀 안 문단
    package var steps: [Step]

    package init(section: Int, paragraph: Int, steps: [Step] = []) {
        self.section = section
        self.paragraph = paragraph
        self.steps = steps
    }

    /// 이 문단이 든 목록(구역 본문 또는 셀) 안에서의 인덱스.
    package var indexInList: Int {
        get { steps.last?.paragraph ?? paragraph }
        set {
            if steps.isEmpty {
                paragraph = newValue
            } else {
                steps[steps.count - 1].paragraph = newValue
            }
        }
    }

    /// 같은 목록의 다른 문단.
    package func sibling(at index: Int) -> HwpEditPath {
        var path = self
        path.indexInList = index
        return path
    }

    /// 두 문단이 같은 목록(같은 구역 본문 또는 같은 셀)에 있는가.
    package func isInSameList(as other: HwpEditPath) -> Bool {
        sibling(at: 0) == other.sibling(at: 0)
    }
}

/// 문단 안의 캐럿 자리. `offset`은 WCHAR 스트림 위치다 — 글자는 UTF-16 단위당
/// 1, inline·extended 제어 문자는 8을 차지하고, 문단 끝(13) 앞이 마지막 자리다.
package struct HwpEditPosition: Hashable, Sendable {
    package var path: HwpEditPath
    package var offset: Int

    package init(path: HwpEditPath, offset: Int) {
        self.path = path
        self.offset = offset
    }
}

/// 문서 순서로 정규화된 선택 구간. 양 끝이 같으면 캐럿이다.
package struct HwpEditRange: Hashable, Sendable {
    package var start: HwpEditPosition
    package var end: HwpEditPosition

    package init(start: HwpEditPosition, end: HwpEditPosition) {
        self.start = start
        self.end = end
    }

    package init(caret: HwpEditPosition) {
        start = caret
        end = caret
    }

    package var isEmpty: Bool {
        start == end
    }
}
