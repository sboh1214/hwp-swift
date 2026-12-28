/// 옆 캡션에서 실제로 보인 몫 — 탐색 목록이 가려진 책갈피를 빼는 데 쓴다. 표를 끝까지 못 놓아 그리지 않은 아래
/// 캡션도 적는다. 캡션이 놓인 쪽도 적어, 캡션에 든 것을 알리는 진단이 그 쪽을 가리키게 한다. 조판한 캡션은 모두 적는다 —
/// 그리지 않는 칸에 든 표의 캡션은 조판하지 않으므로 거기 든 쪽 장식을 가려낼 수 있다.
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

    /// 캡션 하나에 대해 적은 것. 조판한 자리와 놓은 자리가 따로 적는다.
    struct Entry: Hashable {
        var visible: Visible?
        /// 놓인 쪽 (1부터).
        var page: Int?
        var isLaidOut = false

        fileprivate mutating func merge(_ other: Entry) {
            visible = other.visible ?? visible
            page = other.page ?? page
            isLaidOut = isLaidOut || other.isLaidOut
        }
    }

    /// 표 → 그 캡션에 대해 적은 것.
    typealias Entries = [HwpCaptionNumbers.Owner: Entry]

    /// 최상위 문단 → 그 안의 표 → 적은 것.
    private var recorded: [HwpParagraphKey: Entries] = [:]
    /// `capturing`이 도는 동안 적힌 것.
    private var captured: Entries?

    subscript(table: HwpCaptionNumbers.Owner) -> Entry? {
        recorded[table.host.paragraph]?[table]
    }

    /// 최상위 문단 하나에 든 표들의 기록. 그 문단에서 이어 조판하는 쪽에 넘긴다.
    func entries(in paragraph: HwpParagraphKey) -> Entries {
        recorded[paragraph] ?? [:]
    }

    /// `entries(in:)`를 되돌린다. 앞 문단이 늘거나 줄면 같은 문단의 번호가 달라진다.
    func restore(_ entries: Entries, in paragraph: HwpParagraphKey) {
        for (owner, entry) in entries {
            var owner = owner
            owner.host = HwpParagraphPath(paragraph: paragraph, steps: owner.host.steps)
            recorded[paragraph, default: [:]][owner, default: Entry()].merge(entry)
        }
    }

    func record(_ frame: HwpTableCaptionFrame, of table: HwpCaptionNumbers.Owner) {
        record(Entry(visible: frame.isBesideTable ? Visible(
            paragraphCount: frame.textbox.paragraphs.count, hiddenControls: frame.hiddenControls
        ) : nil, isLaidOut: true), of: table)
    }

    func recordMissing(of table: HwpCaptionNumbers.Owner) {
        record(Entry(visible: Visible(paragraphCount: 0, hiddenControls: [])), of: table)
    }

    func recordPage(_ page: Int, of table: HwpCaptionNumbers.Owner) {
        record(Entry(page: page), of: table)
    }

    private func record(_ entry: Entry, of table: HwpCaptionNumbers.Owner) {
        recorded[table.host.paragraph, default: [:]][table, default: Entry()].merge(entry)
        captured?[table, default: Entry()].merge(entry)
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
