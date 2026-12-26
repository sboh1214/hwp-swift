/// 옆 캡션에서 실제로 보인 몫 — 탐색 목록이 가려진 책갈피를 빼는 데 쓴다. 표를 끝까지 못 놓아 그리지 않은 아래
/// 캡션도 적는다.
///
/// 옆 캡션은 표보다 길면 잘리는데, 그 높이는 칸의 폭·쪽 나눔·셀 간격을 거친 조판의 결과다. 다시
/// 셈하면 조건 하나가 어긋날 때마다 목록이 그림과 갈리므로 조판한 자리에서 적는다. 같은 표를 다시
/// 조판하거나 나눠 놓으면 마지막에 적은 것이 남는다.
///
/// 열쇠는 표의 자리다 — 내용이 같은 표도 놓인 쪽에 따라 보이는 몫이 다르다. `HwpNumberingScope`가
/// 나른다. 칸과 각주 안의 표까지 내려가는 문맥이 그것뿐이다.
final class HwpSideCaptionLog {
    struct Visible: Hashable {
        /// 글이 보이는 앞쪽 문단의 수.
        let paragraphCount: Int
        /// 보이는 마지막 문단에서 가려진 줄에 놓인 컨트롤 서수.
        let hiddenControls: Set<Int>
    }

    /// 표 → 보인 몫.
    typealias Entries = [HwpCaptionNumbers.Owner: Visible]

    /// 최상위 문단 → 그 안의 표 → 보인 몫.
    private var visible: [HwpParagraphKey: Entries] = [:]
    /// `capturing`이 도는 동안 적힌 것.
    private var captured: Entries?

    subscript(table: HwpCaptionNumbers.Owner) -> Visible? {
        visible[table.host.paragraph]?[table]
    }

    /// 최상위 문단 하나에 든 표들의 기록. 그 문단에서 이어 조판하는 쪽에 넘긴다.
    func entries(in paragraph: HwpParagraphKey) -> Entries {
        visible[paragraph] ?? [:]
    }

    /// `entries(in:)`를 되돌린다. 앞 문단이 늘거나 줄면 같은 문단의 번호가 달라진다.
    func restore(_ entries: Entries, in paragraph: HwpParagraphKey) {
        for (owner, part) in entries {
            var owner = owner
            owner.host = HwpParagraphPath(paragraph: paragraph, steps: owner.host.steps)
            visible[paragraph, default: [:]][owner] = part
        }
    }

    func record(_ frame: HwpTableCaptionFrame, of table: HwpCaptionNumbers.Owner) {
        record(Visible(
            paragraphCount: frame.textbox.paragraphs.count, hiddenControls: frame.hiddenControls
        ), of: table)
    }

    func recordMissing(of table: HwpCaptionNumbers.Owner) {
        record(Visible(paragraphCount: 0, hiddenControls: []), of: table)
    }

    private func record(_ part: Visible, of table: HwpCaptionNumbers.Owner) {
        visible[table.host.paragraph, default: [:]][table] = part
        captured?[table] = part
    }

    /// `layout`이 돌려준 것과, 그동안 적힌 기록.
    func capturing<Result>(_ layout: () -> Result) -> (result: Result, entries: Entries) {
        let outer = captured
        captured = [:]
        let result = layout()
        let entries = captured ?? [:]
        captured = outer?.merging(entries) { $1 }
        return (result, entries)
    }
}
