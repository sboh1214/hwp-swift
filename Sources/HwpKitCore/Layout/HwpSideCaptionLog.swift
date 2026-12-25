import CoreHwp
import Foundation

/// 옆 캡션에서 실제로 보인 몫 — 탐색 목록이 가려진 책갈피를 빼는 데 쓴다.
///
/// 옆 캡션은 표보다 길면 잘리는데, 그 높이는 칸의 폭·쪽 나눔·셀 간격을 거친 조판의 결과다. 다시
/// 셈하면 조건 하나가 어긋날 때마다 목록이 그림과 갈리므로 조판한 자리에서 적는다. 같은 표를 다시
/// 조판하거나 나눠 놓으면 마지막에 적은 것이 남는다.
///
/// `HwpNumberingScope`가 나른다 — 칸과 각주 안의 표까지 내려가는 문맥이 그것뿐이다.
final class HwpSideCaptionLog {
    struct Visible {
        /// 글이 보이는 앞쪽 문단의 수.
        let paragraphCount: Int
        /// 보이는 마지막 문단에서 가려진 줄에 놓인 컨트롤 서수.
        let hiddenControls: Set<Int>
    }

    private var visible: [CoreHwp.HwpCaption: Visible] = [:]

    subscript(caption: CoreHwp.HwpCaption) -> Visible? {
        visible[caption]
    }

    /// 책갈피가 있는 옆 캡션만 적는다.
    func record(_ frame: HwpTableCaptionFrame, of caption: CoreHwp.HwpCaption) {
        guard frame.isBesideTable, caption.paragraphArray.contains(where: { paragraph in
            (paragraph.ctrlHeaderArray ?? []).contains {
                if case .bookmark = $0 { true } else { false }
            }
        }) else { return }
        visible[caption] = Visible(
            paragraphCount: frame.textbox.paragraphs.count, hiddenControls: frame.hiddenControls
        )
    }
}
