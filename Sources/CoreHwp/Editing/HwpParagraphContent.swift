import Foundation

/// 편집 중인 문단 하나의 포맷 중립 표현.
///
/// 두 포맷의 코덱(`HwpParagraphSourceCodec`)이 원본 바이트를 이 값으로 풀고
/// 다시 바이트로 되쓴다. 손대지 않은 원자는 원본 바이트를 그대로 들고 다니므로
/// **풀었다가 바로 되쓴 결과는 원본과 같아야 한다** — 코덱의 `content(of:)`가 그
/// 등식을 검사해, 되쓸 수 없는 구조의 문단은 편집하지 않고 거부한다.
///
/// 오프셋은 모두 WCHAR 스트림 위치이고 문단 끝 문자(13)는 원자로 담지 않는다.
struct HwpParagraphContent: Sendable {
    /// 같은 글자 모양이 적용되는 원본 구간 하나.
    ///
    /// 이웃한 두 구간의 모양이 같아도 합치지 않는다 — 원본이 그렇게 나눠 저장한
    /// 경계라 합치면 손대지 않은 부분까지 바뀐다.
    struct Run: Sendable, Equatable {
        /// 글자 모양 오프셋 (`HwpIdMappings.charShapeArray` 인덱스)
        var charShapeId: Int
        /// HWPX 원본 `<hp:run …>` 여는 태그 바이트 (self-closing이면 `/`를 뺀 꼴이 아니라
        /// 원본 그대로). HWP이거나 새 구간이면 nil. 모양을 바꾼 구간은 원본 태그를 물려받고
        /// 코덱이 `charPrIDRef`만 고쳐 쓴다.
        var openTag: Data?
        /// 원본에 있던 구간인가. 편집으로 생긴 구간만 이웃과 합친다.
        var isOriginal = true
        /// 구간이 하나도 없는 HWPX 빈 문단에 읽기 경로가 가정하는 구간인가. 글자가 들어오거나 모양이
        /// 바뀌기 전에는 쓰지 않는다.
        var isImplied = false
    }

    /// 문단 텍스트의 최소 편집 단위. 쪼갤 수 없다.
    struct Atom: Sendable, Equatable {
        enum Kind: Sendable, Equatable {
            /// 유니코드 스칼라 하나 (폭 1, 보충 평면은 2)
            case text
            /// 강제 줄 나눔 (10)
            case lineBreak
            /// 탭 (9, 폭 8)
            case tab
            /// 폭 1의 나머지 특수 문자 (24 하이픈·30 묶음 빈칸·31 고정폭 빈칸 등)
            case symbol
            /// 구역 정의 (`secd`) — 지울 수 없다
            case sectionDefinition
            /// 단 정의 (`cold`) — 구역 첫 문단의 것은 지울 수 없다
            case columnDefinition
            /// 필드 시작 (3) — 짝이 되는 끝과 함께만 지운다
            case fieldBegin
            /// 필드 끝 (4) — `ctrlHeaderArray` 슬롯이 없다
            case fieldEnd
            /// 그 밖의 extended 제어 문자 (표·그림·각주·책갈피 등)
            case object
            /// 슬롯 없는 그 밖의 inline 제어 문자
            case inlineControl
            /// 폭 0 자리 표식 — HWPX의 빈 run·빈 `hp:t`. 바이트 없이 `run`·`textGroup`이
            /// 원본에 있었다는 사실만 나른다.
            case marker
            /// 폭 0 구간의 시작 (HWPX 형광펜 등). 연관 값은 이 구간을 닫는 XML이다.
            case rangeBegin(closing: Data)
            /// 폭 0 구간의 끝
            case rangeEnd
            /// 그 밖의 폭 0 요소 (HWPX `titleMark` 등). 지우지 않고 자리만 옮긴다.
            case point
        }

        /// 원본에서 온 바이트. 새로 넣은 원자는 `.none`이고 코덱이 합성한다.
        enum Source: Sendable, Equatable {
            case none
            /// HWPX: 이 원자의 XML 바이트 (글자면 이스케이프된 그대로)
            case xml(Data)
            /// HWP inline 제어 문자의 14바이트 payload
            case inline(payload: Data)
            /// HWP extended 제어 문자의 14바이트 payload + CTRL_HEADER 서브트리 레코드 바이트
            case extended(payload: Data, record: Data)
        }

        var kind: Kind
        /// 글자면 스칼라 값(짝 없는 대리 코드 포함), 제어 문자면 코드. 폭 0이면 0.
        var value: UInt32
        /// WCHAR 폭 — 0, 1, 2, 8
        var width: Int
        var source: Source
        /// `runs` 인덱스
        var run: Int
        /// HWPX에서 같은 `hp:t` 안에 이어 붙는 원자들의 묶음 번호. `hp:t` 밖이거나
        /// HWP면 nil. 번호가 같은 이웃은 한 `hp:t`로 되쓴다.
        var textGroup: Int?
        /// 문단 뒤에 붙는 원본 묶음(`trailingGroups`) 하나를 소유하는가 (HWP 메모 필드).
        /// 원자가 지워지거나 옮겨지면 묶음도 함께 움직인다.
        var ownsTrailingGroup = false

        /// `ctrlHeaderArray` 슬롯을 차지하는가.
        var occupiesControlSlot: Bool {
            switch kind {
            case .sectionDefinition, .columnDefinition, .fieldBegin, .object:
                true
            case .text, .lineBreak, .tab, .symbol, .fieldEnd, .inlineControl,
                 .marker, .rangeBegin, .rangeEnd, .point:
                false
            }
        }
    }

    /// PARA_RANGE_TAG 항목 하나 (HWP). 끝은 배타적이다.
    struct RangeTag: Sendable, Equatable {
        var start: Int
        var end: Int
        var tag: UInt32
    }

    /// 문단 머리 원본: HWP는 PARA_HEADER payload, HWPX는 `<hp:p …>` 여는 태그 바이트.
    /// 개수·마스크·모양 번호 같은 파생 값은 코덱이 되쓸 때 다시 계산한다.
    var header: Data
    var paraShapeId: Int
    var runs: [Run]
    var atoms: [Atom]
    /// 문단 끝 문자(13)의 글자 모양 구간. 빈 문단에서는 이 구간이 유일한 모양이다.
    var endRun: Int
    var rangeTags: [RangeTag] = []
    /// 줄 캐시 원본 (HWP PARA_LINE_SEG payload / HWPX `hp:linesegarray` 요소). 편집하면
    /// 버린다 — 남기면 한글이 옛 줄 자리에 새 글자를 그려 글자가 겹친다.
    var lineCache: Data?
    /// 본문 뒤에 붙는 원본 (HWP 메모 그룹 레코드). `ownsTrailingGroup`인 원자의 순서대로
    /// 하나씩이며 개수가 언제나 같다 — 원본에서 다르면 코덱이 거부한다.
    var trailingGroups: [Data] = []
    /// 원자와 묶음의 짝이 확실한가. HWP는 순서 말고 짝의 근거가 없어, 메모가 둘 이상이면 일부만
    /// 지우거나 다른 문단으로 옮길 때 엉뚱한 메모가 따라갈 수 있다.
    var hasReliableGroupOrder = true
    /// HWP: PARA_HEADER 레코드의 level. HWPX: 0.
    var level: Int = 0
    /// HWPX `hp:t` 묶음 번호 → 원본 여는 태그 바이트 (`<hp:t>`가 아닐 때만).
    var textGroupOpenTags: [Int: Data] = [:]

    /// 문단 끝 문자를 뺀 WCHAR 길이.
    var length: Int {
        atoms.reduce(0) { $0 + $1.width }
    }
}
