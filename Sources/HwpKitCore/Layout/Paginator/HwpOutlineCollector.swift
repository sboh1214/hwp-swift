import CoreHwp
import Foundation

/// 조판 중에 개요(제목) 문단과 책갈피를 모아 `HwpDocumentMetadata.outline`을
/// 만드는 수집기 (#77).
///
/// `HwpPaginator`가 문단 배치를 확정할 때마다 불린다 — 쪽 귀속이 조판의
/// 함수이므로 파서 단독으로는 만들 수 없고, 렌더 결과에서 사후 복원할 수도
/// 없다 (`HwpParaHeader.paraId`는 "unique ID"라는 doc-comment와 달리 실측이
/// 정반대다: 헌법주석 문단 14,660개의 distinct `paraId`가 2,020개뿐이고
/// `0x80000000` 한 값이 12,580회 나온다. `noori`는 문단 65개에 distinct
/// `paraId`가 2개다).
///
/// 본체(`HwpPaginator`)가 아니라 별도 파일에 두는 것은 관례이자 필수다 — swiftlint
/// `file_length` error가 700이라 기존 `Paginator/` 파일에 얹으면 Lint가
/// 떨어진다.
///
/// **중복 수집을 막는 것은 페이지네이션이 일회성이라는 기존 불변식이다** —
/// `HwpPaginator`는 `didFinishPagination`을 되돌리지 않고 재조판(줌·리사이즈·
/// 문서 교체)은 새 paginator를 만든다 (`HwpDocumentActor.buildDocument`가
/// 유일한 생성 지점). `collectedUnsupported`가 리셋 없이 성립하는 것과 같은
/// 근거이므로, 나중에 같은 인스턴스를 다시 조판하게 만든다면 그 둘을 **함께**
/// 비워야 한다 (가드: `HwpOutlineCollectorTests`의 반복 조판 테스트).
struct HwpOutlineCollector {
    /// paragraph-bearing 컨테이너의 단일 traversal 지점 주입
    /// (`HwpPaginator.childParagraphs(of:)` — unsupported walk/렌더 경로와 공유).
    /// 자식 문단이 **어떻게 그려지는가**의 문맥. 개체의 렌더 범위가 여기 달렸다.
    /// 축이 **둘**이다 — 케이스로 나열하면 조합이 빠진다 (각주 안 표 셀이 그
    /// 예다: 컨테이너가 그리지만 폴백은 없다).
    struct RenderContext {
        /// `HwpParagraphObjectCollector`가 이 자리의 개체를 콘텐츠로 그리는가.
        let containerDraws: Bool
        /// 그 수집기가 건너뛴 것을 **흐름 경로가 받는가**. 각주는 아니다 —
        /// `.footnote` 케이스가 `appendNestedControlBlocks`를 부르지 않는다.
        var hasFlowFallback: Bool
        /// 이 자리의 각주가 쪽에 실리는가. 표 캡션 속 각주만 아니다.
        var drawsNotes = true

        /// 앞의 둘이 다 아니면 이 아래로는 아무것도 그려지지 않는다.
        var drawsAnything: Bool {
            containerDraws || hasFlowFallback
        }

        /// 본문 흐름 — 개체는 첫 글상자 컴포넌트의 텍스트만 그려지고, 중첩
        /// 컨트롤은 `appendNestedControlBlocks`가 전 컴포넌트에서 방출한다.
        static let flow = RenderContext(containerDraws: false, hasFlowFallback: true)
        /// 표 셀 — 수집기가 그리고, 건너뛴 것은 흐름이 받는다.
        static let tableCell = RenderContext(containerDraws: true, hasFlowFallback: true)
        /// 각주·미주 — 수집기가 그리지만 건너뛴 것은 아무도 안 그린다.
        static let note = RenderContext(containerDraws: true, hasFlowFallback: false)
        /// 각주 안에서 컨테이너 수집기의 사정권을 벗어난 자리 (각주 안 글상자의
        /// 문단) — `HwpTextboxLayout`이 안쪽 컨테이너를 수집하지 않아 아무것도
        /// 그려지지 않는다.
        static let undrawn = RenderContext(containerDraws: false, hasFlowFallback: false)

        /// 이 자리에 놓인 표의 캡션 — 글상자와 표는 흐름이 그리고(`HwpTableLayout.captionFrame`은
        /// 글과 그림·도형만 그린다), 각주는 쪽에 싣지 않는다.
        var tableCaption: RenderContext {
            RenderContext(
                containerDraws: false, hasFlowFallback: hasFlowFallback, drawsNotes: false
            )
        }
    }

    /// 순회가 내려온 깊이. 조판의 네 카운터를 따라 센다.
    struct Depth {
        /// 표가 아닌 컨테이너.
        var container = 0
        /// `HwpTableLayout`이 한 번에 조판하는 표 안의 표.
        var table = 0
        /// 흐름 (`appendNestedControlBlocks`) — 표와 컨테이너를 가리지 않는다.
        var flow = 0
        /// 각주 수집 (`HwpFootnoteCoordinator.collectFootnotes`) — 흐름에 놓인 표마다 처음부터 센다.
        var note = 0

        /// 각주와 미주는 어느 칸에 달려도 따로 조판되어, 그 안의 표는 깊이를 처음부터 센다.
        func descending(into ctrl: CoreHwp.HwpCtrlId) -> Depth {
            switch ctrl {
            case .table:
                Depth(container: container, table: table + 1, flow: flow + 1, note: note + 1)
            case .footnote, .endnote:
                Depth(container: container + 1, table: 0, flow: flow + 1, note: note + 1)
            default:
                Depth(container: container + 1, table: table, flow: flow + 1, note: note + 1)
            }
        }
    }

    /// 자식 문단 하나.
    struct ChildParagraph {
        let paragraph: CoreHwp.HwpParagraph
        /// 문서에서 이 문단의 자리.
        let scope: HwpNumberingScope?
        /// 이 문단의 **텍스트가 그려지는가**. false면 직접 앵커는 내지 않고
        /// 자식 컨트롤만 따라 내려간다 — 흐름 개체의 둘째 이후 컴포넌트가 그렇다
        /// (텍스트는 안 그려지는데 그 안 중첩 표·글상자는 방출된다).
        let rendersText: Bool
        /// 가려진 줄에 놓인 컨트롤 서수 (표보다 긴 옆 캡션).
        var hiddenControls: Set<Int> = []
        /// 부모 컨트롤의 종류만으로 정해지지 않는 문맥 (표 캡션). 없으면 `childContext(of:in:)`다.
        var context: RenderContext?
    }

    typealias ChildParagraphs = (
        CoreHwp.HwpCtrlId, RenderContext, HwpNumberingScope.Container?
    ) -> [ChildParagraph]

    /// 컨테이너 안 컨테이너 재귀 상한 — 렌더·진단 walk와 같은 값을 쓴다.
    /// **표는 이 한도를 타지 않는다** — `HwpTableLayout.maximumNestingDepth`가
    /// 따로 있고 렌더·진단이 그것을 쓰므로 수집기도 같이 가른다
    /// (`collectBookmarks`).
    static let maximumContainerDepth = HwpPaginator.maximumContainerDepth

    /// 목록 항목 수 상한. 페이지 상한(`HwpPaginator.maximumDocumentPages`)과 같은
    /// 성격의 방어다 — 항목마다 최대 `titleCharacterLimit`짜리 문자열이 metadata에
    /// 상주하므로, 병적 입력이 목록만으로 메모리를 고갈시키지 못하게 자른다.
    /// **페이지 상한이 이것을 대신하지 못한다**: 0-높이 문단은 쪽을 늘리지 않고도
    /// 무한히 이어질 수 있다. 실측 최대는 헌법주석의 1,944개이므로 10배 여유를
    /// 두고 자른다. 항목 하나의 상한은 `titleCharacterLimit`(200자)이 아니라
    /// `titleUnitCeiling`이다 — grapheme 하나가 임의로 길 수 있어 200자가
    /// byte 상한이 되지 못한다 (최악 20,000 × 6,400 단위).
    static let maximumDocumentItems = 20000

    /// 인스턴스 상한 (기본 = 전역 상한) — 테스트가 초과 경로를 작은 문서로
    /// 재현할 수 있게 재정의를 허용한다 (`HwpPaginator.maximumPages`와 같은 관례).
    var maximumItems = HwpOutlineCollector.maximumDocumentItems

    /// 상한에 걸려 **버린 항목이 있는가**. 목록만 보면 완전한 것과 구별되지
    /// 않으므로 공개한다 (`HwpDocumentMetadata.isOutlineTruncated`) — 검색이
    /// `.truncated`를 내는 것과 같은 이유다. 책갈피는 이제 미지원 목록에도
    /// 안 뜨므로 이 신호가 없으면 유실이 어디에도 안 남는다.
    private(set) var didReachItemLimit = false

    /// 제목·책갈피 이름 수집의 **안전판** (UTF-16 단위). 상한
    /// (`titleCharacterLimit`)은 Character(grapheme) 단위라 UTF-16 배수로
    /// **근사할 수 없다** — ZWJ 시퀀스는 grapheme당 4단위를 훌쩍 넘어서
    /// (가족 이모지 11단위) 종전의 4배 컷은 상한에 한참 못 미치는 자리에서
    /// 끊었다 (이모지 100자 제목이 72자로). 그래서 이 값은 상한이 아니라
    /// **병적으로 긴 입력에서 O(입력 길이) 문자열을 만들지 않기 위한 것**이고,
    /// 표시 상한은 `collapsedWhitespace`의 Character prefix가 건다.
    ///
    /// **두 경로가 모두 이 천장을 지나야 한다.** 책갈피 이름은 Character 상한이
    /// 못 묶는다 — 기반 문자 하나에 결합 문자를 붙이면 128KB가 1자로 세어진다.
    ///
    /// 어떤 값을 골라도 grapheme 하나가 이보다 길면 (결합 문자를 무한히 붙일 수
    /// 있다) 결과가 상한보다 짧아진다 — O(1) 경계와 양립 불가한 한계이고, 그때도
    /// 결과는 원문의 접두다.
    static let titleUnitCeiling = HwpOutlineItem.titleCharacterLimit * 32

    private let index: HwpIndex

    /// 수집 결과 (문서 순서). `ordinal`은 이 배열의 인덱스와 같다.
    private(set) var items: [HwpOutlineItem] = []
    /// 이어 조판할 때 앞 쪽들이 이미 모은 항목 수 — 그만큼 서수가 밀리고 상한이 줄어든다.
    private var precedingItemCount = 0

    /// 앞 쪽들의 항목까지 센 수.
    var totalItemCount: Int {
        precedingItemCount + items.count
    }

    /// 이어 조판의 시작 상태. 앞 쪽들의 항목은 편집 세션이 갖고 있어 수만 받는다.
    mutating func resume(precedingItemCount: Int, didReachItemLimit: Bool) {
        items = []
        self.precedingItemCount = precedingItemCount
        self.didReachItemLimit = didReachItemLimit
    }

    /// 스타일 이름 → 수준 메모 (`paraStyleId` 키, **nil도 캐시**). 스타일 이름은
    /// 최대 65,535 UTF-16 단위(STYLE 레코드의 길이 필드가 WORD)라 문단마다
    /// trim + 소문자 사본을 뜨면 이름 길이 × 문단 수로 증폭한다 — 개요가 아닌
    /// 문단은 두 이름을 **모두** 훑으므로 (`??`가 왼쪽 nil에서 오른쪽을 평가한다)
    /// 문단당 4벌이고, 그 nil이 가장 흔한 경로라 nil을 캐시하지 않으면 방어가
    /// 성립하지 않는다. 키가 `UInt8`이라 항목은 최대 256개다.
    private var styleLevelCache: [UInt8: Int?] = [:]
    /// 캐시 미스로 실제 이름을 훑은 횟수 — 테스트 전용 관측점.
    private(set) var styleParseCount = 0

    init(index: HwpIndex) {
        self.index = index
    }

    /// 문단 하나를 수집한다.
    ///
    /// - Parameters:
    ///   - paragraph: 방금 배치를 마친 본문 문단.
    ///   - headingPage: 개요 항목에 쓸 **1-기반** 쪽 — 문단이 **시작한** 쪽이다.
    ///     배치 후 값을 쓰면 쪽 경계를 걸친 제목이 뒷쪽으로 밀린다.
    ///   - bookmarkPage: 책갈피 항목에 쓸 **1-기반** 쪽 — 앵커가 **놓인** 쪽이다
    ///     (진단 `walkUnsupported`와 같은 기준).
    ///   - maximumPage: 문서에 남을 수 있는 마지막 쪽 (`HwpPaginator.maximumPages`).
    ///     **두 쪽 값을 각자 검사한다** — 하나로 묶으면 상한 쪽에서 시작해 다음
    ///     쪽으로 걸치는 제목이 버려진다: 배치 도중 `cacheCurrentPage`가 이미
    ///     상한을 채워 `bookmarkPage`는 밀려나지만 `headingPage`는 그대로
    ///     유효하다 (그 쪽은 캐시됐다).
    ///   - scope: 문서에서 `paragraph`의 자리. 순회가 컨테이너마다 이어 붙여 넘긴다.
    ///   - childParagraphs: 컨테이너 순회 주입.
    mutating func collect(
        from paragraph: CoreHwp.HwpParagraph,
        headingPage: Int,
        bookmarkPage: Int,
        maximumPage: Int,
        scope: HwpNumberingScope? = nil,
        childParagraphs: ChildParagraphs
    ) {
        if headingPage <= maximumPage {
            collectHeading(from: paragraph, page: headingPage)
        }
        guard bookmarkPage <= maximumPage, let ctrls = paragraph.ctrlHeaderArray else { return }
        collectBookmarks(
            ctrls: ctrls,
            page: bookmarkPage,
            depth: Depth(),
            context: .flow,
            scope: scope,
            rendersText: true,
            childParagraphs: childParagraphs
        )
    }
}

// MARK: - 개요 문단

private extension HwpOutlineCollector {
    /// 개요 문단을 수집한다. 수준을 얻는 경로는 **둘이고 상시 병행**이다.
    ///
    /// ① 문단 머리 모양 종류가 개요(1)면 문단 수준 비트(표 44 bit 25-27).
    /// ② 아니면 스타일 이름 `개요 N` / `Outline N`.
    ///
    /// ②가 대안이 아니라 병행 경로인 이유는 비트 폭이 아니다 — `개요 8` 이상
    /// 스타일은 문단 머리 모양이 개요로 설정돼 있지 않아 (`headingType == 0`)
    /// **①로는 원리적으로 잡히지 않는다** (헌법주석 실측: 스타일 `개요 8`·
    /// `개요 9`가 둘 다 paraShape #24를 가리키고 그 raw는 `0x180`이다).
    ///
    /// 여기서 수집하는 것과 라벨 전치(#154, `appendNumberingHeading`)·미지원 신고
    /// (`collectUnsupportedNumberingHeading` — 번호를 만들지 못한 문단만)는 서로
    /// 독립이다. 탐색 대상으로 승격시키는 것이 라벨을 그리거나 신고를 거두는
    /// 것은 아니고, 같은 문단이 탐색 목록과 신고에 함께 뜰 수 있다.
    ///
    /// **문단 모양의 `numberingOrBulletId`는 여기서도, 그 진단에서도 보지 않는다**
    /// — 실문서 개요 paraShape의 그 값은 전 픽스처에서 0이다 (헌법주석의 개요 문단
    /// 1,944개가 쓰는 shape 전부 0). 그 값에 걸면 1,944개 중 0개가 수집되고
    /// 사이드바가 조용히 빈다. 진단은 `HwpNumberingHeadingReference`가 구역 정의의
    /// `numberParaShapeId`로 개요 정의를 푼다 (#152).
    ///
    /// **대상은 최상위 본문 문단뿐이다** — 표 셀·글상자·각주 **안**의 개요
    /// 문단은 목록에 넣지 않는다 (호출자가 그 문단으로 이 함수를 부르지 않는다).
    /// 문서의 목차는 본문 흐름의 제목 계층이지 개체 안 텍스트가 아니고, 실측도
    /// 그쪽을 가리킨다: 헌법주석의 개요 문단 1,944개는 전부 최상위 본문 문단이고,
    /// `noori`의 개요 문단 4개는 전부 표 셀 안이라 목차 항목이 아니다.
    /// 책갈피는 반대다 — 앵커라 어디에 놓이든 목적지이므로 본문 컨테이너를
    /// 재귀한다 (`collectBookmarks`).
    mutating func collectHeading(from paragraph: CoreHwp.HwpParagraph, page: Int) {
        guard let level = headingLevel(of: paragraph) else { return }
        let title = Self.normalizedTitle(of: paragraph)
        guard !title.isEmpty else { return }
        append(kind: .heading, title: title, level: level, page: page)
    }

    /// 1-기반 개요 수준 (해당 없으면 nil).
    mutating func headingLevel(of paragraph: CoreHwp.HwpParagraph) -> Int? {
        let paraShape = index.paraShape(id: UInt32(paragraph.paraHeader.paraShapeId))
        if let paraShape, paraShape.property1Info.headingTypeRawValue == 1 {
            // 저장값이 0-기반이므로 사람이 읽는 수준은 +1이다.
            return Int(paraShape.property1Info.headingLevelRawValue) + 1
        }
        return styleOutlineLevel(of: paragraph)
    }

    /// 스타일 이름 폴백 — `개요 N` / `Outline N`의 N (1-기반).
    /// 결과는 `styleLevelCache`에 메모한다 (nil 포함 — 근거는 그 선언부).
    mutating func styleOutlineLevel(of paragraph: CoreHwp.HwpParagraph) -> Int? {
        let styleId = paragraph.paraHeader.paraStyleId
        if let cached = styleLevelCache[styleId] {
            return cached
        }
        styleParseCount += 1
        let level = index.style(id: UInt32(styleId)).flatMap { style in
            Self.outlineLevel(inStyleName: style.styleLocalName)
                // 영문 이름 프로퍼티는 저장소의 오타를 그대로 쓴다 (public API라 유지).
                ?? Self.outlineLevel(inStyleName: style.styelEnglishName)
        }
        styleLevelCache[styleId] = level
        return level
    }

    /// `개요 3` · `Outline 3` · `개요3` → 3. 그 외에는 nil.
    /// 결과는 `HwpOutlineItem.maximumLevel`로 클램프된다 (아래 이유).
    ///
    /// 이름 규약의 근거는 `HwpIdMappings`의 빈 문서 기본 스타일 배열
    /// (`개요 1`~`개요 10` / `Outline 1`~`Outline 10`)이고, 실제 픽스처들도
    /// 자기 STYLE 레코드에 같은 이름을 갖는다.
    static func outlineLevel(inStyleName name: String) -> Int? {
        // 접두 판정과 자릿수 추출을 **같은 문자열**(소문자화본) 위에서 한다 —
        // 원본에서 자르면 대소문자 변환이 길이를 바꾸는 문자에서 어긋난다.
        let normalized = name.trimmingCharacters(in: .whitespaces).lowercased()
        let prefixes = ["개요", "outline"]
        guard let prefix = prefixes.first(where: { normalized.hasPrefix($0) }) else {
            return nil
        }
        let digits = normalized
            .dropFirst(prefix.count)
            .trimmingCharacters(in: .whitespaces)
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber)
        else { return nil }
        // `Int`를 넘는 자릿수는 **클램프**다 — nil로 두면 제목이 목록에서 조용히
        // 사라져 "상한을 넘으면 거부가 아니라 클램프"라는 정책과 어긋난다.
        // (앞자리 0은 `Int`가 알아서 흡수한다 — 실측: "0…01" → 1.)
        guard let level = Int(digits) else { return HwpOutlineItem.maximumLevel }
        guard level >= 1 else { return nil }
        return min(level, HwpOutlineItem.maximumLevel)
    }
}

// MARK: - 책갈피

private extension HwpOutlineCollector {
    /// 본문에 놓인 책갈피 컨트롤을 수집한다.
    ///
    /// **머리말/꼬리말은 뺀다** — 검색(`role == .body`)과 같은 스코프 규약이다.
    /// 쪽마다 다시 그려지는 크롬의 앵커는 "그 쪽으로 간다"의 목적지가 될 수
    /// 없고, 목록에 한 번만 실려도 어느 쪽을 가리키는지 정의되지 않는다.
    /// 각주·표 셀·글상자·중첩 표는 포함한다 (모델을 걷는 것이라 여러 쪽에
    /// 걸친 표에서도 셀은 한 번만 순회된다 — 중복 수집이 생기지 않는다).
    mutating func collectBookmarks(
        ctrls: [CoreHwp.HwpCtrlId],
        page: Int,
        depth: Depth,
        context: RenderContext,
        scope: HwpNumberingScope?,
        rendersText: Bool,
        hiddenControls: Set<Int> = [],
        childParagraphs: ChildParagraphs
    ) {
        for (index, ctrl) in ctrls.enumerated() {
            // 텍스트가 안 그려지는 문단의 앵커는 누를 자리가 없다 — 그래도 자식
            // 컨트롤 순회는 이어 간다 (그쪽은 따로 방출될 수 있다).
            if rendersText, !hiddenControls.contains(index), case let .bookmark(control) = ctrl {
                appendBookmark(control, page: page)
            }
            guard !Self.isPageChrome(ctrl) else { continue }
            // 표는 컨테이너 카운터가 아니라 **자체 한도**를 탄다 — 진단
            // (`walkUnsupported`)이 표를 컨테이너 가드에서 빼는 것과 같은
            // 술어여야 한다. 균일한 컨테이너 한도로 막으면 `HwpTableLayout`이
            // 자기 카운터로 조판한 depth 3 표의 셀 앵커가 **조용히** 빠진다
            // (렌더에서 빠진 것이 없으니 진단도 안 뜬다).
            let isTable = Self.isTable(ctrl)
            var depth = depth
            if isTable {
                // 컨테이너가 그리지 않는 자리(캡션·글상자)의 표는 흐름에 새로 놓여 조판이 깊이를 처음부터
                // 센다 (`appendTableBlocks`).
                if !context.containerDraws {
                    (depth.table, depth.note) = (0, 0)
                }
                guard depth.table <= HwpTableLayout.maximumNestingDepth else { continue }
            } else {
                // 경계는 "이 컨트롤이 렌더되는가"다. depth d 컨트롤은 d ≤ 상한일 때
                // 레이아웃되고 (`appendNestedControlBlocks`가 `depth < 상한`에서
                // 자식 방출을 멈추므로 상한 depth 컨트롤까지는 도달한다) 그
                // **자기 문단**은 `HwpTextboxLayout`이 그린다. `<`로 두면 그려진
                // 최심 글상자의 문단을 방문하지 않아 그 안 앵커가 조용히 빠진다
                // (실측: 4겹 글상자의 가장 안쪽 텍스트는 렌더되는데 목록은 비었다).
                guard depth.container <= Self.maximumContainerDepth else { continue }
                // 거두지 않은 각주는 쪽에 실리지 않는다.
                guard !Self.isNote(ctrl) || depth.note <= HwpFootnoteCoordinator.maximumDepth
                else { continue }
            }
            // 표 셀·각주 안 개체는 `HwpParagraphObjectCollector`가 전 컴포넌트를
            // 그린다 — 그 문맥을 자식에게 알려야 순회 범위가 렌더와 같아진다.
            let nestedContext = Self.childContext(of: ctrl, in: context)
            // 흐름은 컨테이너와 표를 가리지 않고 한 카운터로 내려간다 (`appendNestedControlBlocks`).
            let flowReachesChildren = depth.flow < Self.maximumContainerDepth
            for child in childParagraphs(ctrl, context, scope?.container(controlIndex: index)) {
                guard let nestedCtrls = child.paragraph.ctrlHeaderArray else { continue }
                var context = child.context ?? nestedContext
                context.hasFlowFallback = context.hasFlowFallback && flowReachesChildren
                // 표는 **컨테이너 카운터를 올리지 않는다**. 셀 안 개체는 흐름
                // 방출(`appendNestedControlBlocks`)이 아니라 `HwpTableLayout`이
                // 셀 콘텐츠로 그리므로 그 한도의 적용 대상이 아니다 — 함께
                // 올리면 표 3겹 안 글상자가 `depth == 3`에 걸려, 그려진 글상자의
                // 책갈피가 조용히 빠진다 (실측: 셀 페이로드에 textbox가 있는데
                // 목록은 비었다).
                collectBookmarks(
                    ctrls: nestedCtrls,
                    page: page,
                    depth: depth.descending(into: ctrl),
                    context: context,
                    scope: child.scope,
                    rendersText: child.rendersText,
                    hiddenControls: child.hiddenControls,
                    childParagraphs: childParagraphs
                )
            }
        }
    }

    static func isPageChrome(_ ctrl: CoreHwp.HwpCtrlId) -> Bool {
        switch ctrl {
        case .header, .footer:
            true
        default:
            false
        }
    }

    /// 이 컨트롤의 **자식 문단이 놓이는 문맥**. 표 셀과 각주는 둘 다 수집기가
    /// 콘텐츠를 그리지만 **흐름 폴백 유무가 다르다** — 각주는
    /// `appendNestedControlBlocks`를 부르지 않아 수집기가 건너뛴 개체를 아무도
    /// 그리지 않는다. 글상자·도형은 흐름이다.
    static func childContext(
        of ctrl: CoreHwp.HwpCtrlId,
        in current: RenderContext
    ) -> RenderContext {
        // 각주는 **어디에 있든** `HwpFootnoteCoordinator`가 따로 걷어 그린다 —
        // 안 그려지는 자리 안에 있어도 그 각주 자체는 렌더된다 (실측: 각주 안
        // 글상자 속 각주 텍스트가 렌더에 있다).
        if case .footnote = ctrl {
            return .note
        }
        if case .endnote = ctrl {
            return .note
        }
        // 아무것도 안 그려지는 자리의 자손은 계속 안 그려진다.
        guard current.drawsAnything else {
            var undrawn = RenderContext.undrawn
            undrawn.drawsNotes = current.drawsNotes
            return undrawn
        }
        // 각주 안 표는 실제로 그려지지만(`collectsTables: true`, #94) 그 셀에도
        // **흐름 폴백은 없다** — 폴백 축을 그대로 물려준다.
        if case .table = ctrl {
            return RenderContext(
                containerDraws: true, hasFlowFallback: current.hasFlowFallback,
                drawsNotes: current.drawsNotes
            )
        }
        return RenderContext(
            containerDraws: false, hasFlowFallback: current.hasFlowFallback,
            drawsNotes: current.drawsNotes
        )
    }

    static func isNote(_ ctrl: CoreHwp.HwpCtrlId) -> Bool {
        switch ctrl {
        case .footnote, .endnote: true
        default: false
        }
    }

    static func isTable(_ ctrl: CoreHwp.HwpCtrlId) -> Bool {
        if case .table = ctrl {
            true
        } else {
            false
        }
    }

    mutating func appendBookmark(_ control: CoreHwp.HwpOtherControl, page: Int) {
        // 책갈피 이름도 제목과 **같은 천장**을 지난다 — `collapsedWhitespace`의
        // 상한은 Character 수라, 기반 문자 하나에 결합 문자가 수만 개 붙은 이름은
        // grapheme 하나로 세어져 128KB가 통째로 metadata에 상주한다.
        let name = Self.collapsedWhitespace(Self.ceilinged(control.bookmarkInfo?.name ?? ""))
        guard !name.isEmpty else { return }
        append(kind: .bookmark, title: name, level: nil, page: page)
    }
}

// MARK: - 공통

private extension HwpOutlineCollector {
    mutating func append(kind: HwpOutlineItem.Kind, title: String, level: Int?, page: Int) {
        // 상한 검사는 **여기**여야 한다 — 항목을 실제로 담는 지점이라야 플래그가
        // "버린 것이 있다"를 뜻한다. 앞단(개요 아님·빈 제목)에서 검사하면 담을
        // 것이 없던 문단까지 절단으로 신고한다.
        guard totalItemCount < maximumItems else {
            didReachItemLimit = true
            return
        }
        items.append(HwpOutlineItem(
            kind: kind,
            title: title,
            level: level,
            // 조판 카운터가 0을 낼 일은 없지만 공개 값이라 하한을 고정한다.
            pageNumber: max(1, page),
            ordinal: totalItemCount
        ))
    }

    /// 문단 → 목록에 보일 한 줄 평문.
    ///
    /// `HwpSelectionGeometry.strippingControlMarkers`를 쓸 수 없다 — 그쪽 입력은
    /// **이미 조판된 `NSAttributedString`의 부분 문자열**이라 `U+FFFC` 하나만
    /// 지우면 되지만, 수집 시점 입력은 `CoreHwp.HwpParagraph`다. Selection 타입에
    /// 얹힌 유틸을 Layout이 끌어 쓰는 모양도 곤란하다.
    ///
    /// 규칙: 탭(9)·줄바꿈(10)·문단 끝(13)·묶음 빈칸(30)·고정폭 빈칸(31)은 공백,
    /// 그 밖의 컨트롤 문자(inline/extended payload를 가진 개체·필드 마커)는 제거,
    /// 나머지 텍스트는 그대로. UTF-16 코드 단위로 모아 한 번에 문자열을 만들어
    /// 서로게이트 쌍이 쪼개지지 않게 한다.
    static func normalizedTitle(of paragraph: CoreHwp.HwpParagraph) -> String {
        collapsedWhitespace(String(decoding: titleUnits(of: paragraph), as: UTF16.self))
    }

    /// UTF-16 천장으로 자른다 — `unicodeScalars`로 모으므로 대리 쌍이 쪼개지지
    /// 않는다 (제목 수집이 `titleUnitCeiling`에서 하는 보장과 같다).
    static func ceilinged(_ text: String) -> String {
        guard text.utf16.count > titleUnitCeiling else { return text }
        var units = 0
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let width = UTF16.width(scalar)
            guard units + width <= titleUnitCeiling else { break }
            units += width
            scalars.append(scalar)
        }
        return String(scalars)
    }

    /// 연속 공백을 하나로 접고 양끝을 다듬은 뒤 상한으로 자른다.
    /// 자른 결과가 평문의 **접두**로 남도록 말줄임표를 붙이지 않는다.
    static func collapsedWhitespace(_ text: String) -> String {
        let collapsed = text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard collapsed.count > HwpOutlineItem.titleCharacterLimit else { return collapsed }
        return String(collapsed.prefix(HwpOutlineItem.titleCharacterLimit))
    }
}

extension HwpOutlineCollector {
    /// 문단 → 제목으로 쓸 UTF-16 코드 단위 (천장까지). 결과 길이는 언제나
    /// `titleUnitCeiling + 1` 이하다 — 테스트가 그 경계를 직접 재도록
    /// `normalizedTitle`에서 갈라 두었다 (반환값은 이미 200자로 접혀 있어
    /// 밖에서는 이 상한을 관측할 수 없다).
    static func titleUnits(of paragraph: CoreHwp.HwpParagraph) -> [UInt16] {
        var units: [UInt16] = []
        for character in paragraph.paraText?.charArray ?? [] {
            let unit: UInt16
            switch character.value {
            case 9, 10, 13, 30, 31:
                unit = 32
            default:
                guard character.type == .char, character.value >= 32 else { continue }
                unit = character.value
            }
            guard units.count < titleUnitCeiling else {
                // 천장에서 끊되 **대리 쌍 중간은 피한다** — 끊으면
                // `String(decoding:)`이 U+FFFD로 복구해 "원문의 접두" 계약이
                // 깨진다. 짝이 되는 하위 대리일 때만 하나 더 받는다:
                // "상위 대리가 아닐 때까지 미룬다"로 두면 상위 대리만 이어지는
                // 조작 입력에서 조건이 영영 참이 되지 않아 천장이 무력해진다.
                if UTF16.isLeadSurrogate(units[units.count - 1]),
                   UTF16.isTrailSurrogate(unit)
                {
                    units.append(unit)
                }
                break
            }
            units.append(unit)
        }
        return units
    }
}
