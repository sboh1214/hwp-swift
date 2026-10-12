import Foundation

/// HWP face name → ordered fallback candidate family names.
///
/// 조회는 원문 이름 우선, 없으면 정규화한 이름 (`-`/`#` 접두 제거 + 공백 제거)으로
/// 재시도한다 — 실제 저장본의 "-윤고딕120", "#태명조", "신명 태명조" 같은 변형을
/// 흡수한다 (`candidates(forFaceName:)`).
public struct HwpFontMap: Sendable, Hashable {
    public let entries: [String: [String]]
    /// 정규화한 키 → 후보 (원문 키 조회 실패 시 폴백)
    private let normalizedEntries: [String: [String]]
    /// 기본 맵에서 실측한 기호 항목의 대체 목록. 호출자가 만든 맵에는 적용하지 않는다.
    private let symbolEntries: [String: [String]]

    public init(entries: [String: [String]]) {
        self.init(entries: entries, symbolEntries: [:])
    }

    private init(entries: [String: [String]], symbolEntries: [String: [String]]) {
        self.entries = entries
        var normalized: [String: [String]] = [:]
        for (key, value) in entries {
            normalized[Self.normalize(key)] = value
        }
        normalizedEntries = normalized
        self.symbolEntries = symbolEntries
    }

    /// faceName의 공통 폴백 후보 (원문 → 정규화 순서로 조회, 없으면 빈 배열).
    /// 기본 맵의 언어 항목별 실측 대체는 resolver의 내부 조회에서 반영한다.
    public func candidates(forFaceName faceName: String) -> [String] {
        if let exact = entries[faceName] {
            return exact
        }
        return normalizedEntries[Self.normalize(faceName)] ?? []
    }

    /// 원본 폰트 조회가 실패했을 때 쓸 언어 항목별 대체 후보.
    func candidates(forFaceName faceName: String, script: HwpScript) -> [String] {
        if script == .symbol, let candidates = symbolEntries[Self.normalize(faceName)] {
            return candidates
        }
        return candidates(forFaceName: faceName)
    }

    /// `-`/`#` 접두와 공백을 제거한 조회용 이름
    public static func normalize(_ faceName: String) -> String {
        var name = faceName.trimmingCharacters(in: .whitespaces)
        while let first = name.first, first == "-" || first == "#" {
            name.removeFirst()
        }
        return name.replacingOccurrences(of: " ", with: "")
    }

    /// 명조 (바탕) 계열 폴백
    private static let serif = ["AppleMyungjo", "Nanum Myeongjo", "HCR Batang"]
    /// 고딕 (돋움) 계열 폴백 — family 표시명이라야 CT 매칭이 된다
    private static let gothic = ["Apple SD Gothic Neo", "Nanum Gothic"]
    /// 한컴바탕 계열 (함초롬바탕과 동계)
    private static let hancomBatang = ["HCR Batang", "Nanum Myeongjo", "AppleMyungjo"]
    /// CJK 송체 (명조 계열이되 한자 커버리지가 목적인 확장 페이스)
    private static let cjkSong = ["Songti SC", "STSong", "HCR Batang", "AppleMyungjo"]

    public static let `default` = HwpFontMap(entries: [
        "함초롬바탕": hancomBatang,
        "함초롬돋움": ["HCR Dotum", "Nanum Gothic", "Apple SD Gothic Neo"],
        "한컴바탕": hancomBatang,
        // 확장 페이스는 한글 바탕이 아니라 한자 커버리지용 송체다 — 문서 자신이
        // FaceName.defaultFaceName 에 기반 폰트를 "FZSong_Superfont"로 적어 두고
        // (legacy-common-control-property 픽스처 전 슬롯), 한컴 번들도 그 파일로
        // 해석한다. 한컴 폰트를 끈 기본 경로에서는 시스템 송체로 내려간다.
        "한컴바탕확장": ["FZSong_Superfont"] + cjkSong,
        "HY신명조": ["HYSMyeongJo-Medium", "AppleMyungjo"],
        // HWP가 face 이름을 로마자로 저장한 변형 — 한글 이름과 같은 계열로 보낸다.
        // 매핑이 없으면 script 폴백 (한글 슬롯 = 고딕)으로 떨어져 명조가 고딕이 된다.
        "HY Sinmyeongjo": ["HYSMyeongJo-Medium", "AppleMyungjo"],
        "Myeongjo": serif,
        "HY견고딕": ["HYGothic", "Apple SD Gothic Neo"],
        "HY헤드라인M": ["HYHeadLine M"] + gothic,
        "HY울릉도M": ["HYwulM"] + gothic,
        "바탕": ["Batang", "AppleMyungjo"],
        "Batang": ["Batang", "AppleMyungjo"],
        "바탕체": ["BatangChe", "Batang", "AppleMyungjo"],
        "굴림": ["Gulim", "Apple SD Gothic Neo"],
        "Gulim": ["Gulim", "Apple SD Gothic Neo"],
        // 고정폭 페이스 — 굴림과 짝을 맞춘다 (바탕/바탕체와 같은 형태)
        "굴림체": ["GulimChe", "Gulim", "Apple SD Gothic Neo"],
        // 시스템 폰트의 한글 표시명 — 원문 이름 조회가 실패해도 같은 폰트로 간다
        "Apple SD 산돌고딕 Neo": ["Apple SD Gothic Neo"],
        "돋움": ["Dotum", "Apple SD Gothic Neo"],
        "Dotum": ["Dotum", "Apple SD Gothic Neo"],
        "궁서": ["Gungsuh", "GungSeo", "AppleMyungjo"],
        "Gungsuh": ["Gungsuh", "GungSeo", "AppleMyungjo"],
        "명조": serif,
        "휴먼명조": serif,
        "한양신명조": serif,
        "한양신명조V": serif,
        "한양중고딕": gothic,
        "한양해서": ["GungSeo", "AppleMyungjo"],
        "신명태명조": serif,
        "신명견명조": serif,
        "신명조간자": serif,
        "신명조약자": serif,
        "신명중고딕": gothic,
        "신명디나루": gothic,
        "태명조": serif,
        "중고딕": gothic,
        "견명조": serif,
        "윤고딕": gothic,
        "윤고딕120": gothic,
        "HCI Poppy": ["Apple SD Gothic Neo"],
        "Times New Roman": ["Times New Roman", "Times"],
        // 한컴 수식 전용 폰트 — 세리프 수학체 근사
        "HancomEQN": ["Times New Roman", "Times", "AppleMyungjo"],
        "Arial": ["Arial", "Helvetica"],
        "Courier New": ["Courier New", "Menlo"],
        "Symbol": ["Symbol", "AppleSymbols"],
        "MS 명조": ["MS Mincho", "AppleMyungjo"],
        "MS 고딕": ["MS Gothic", "Apple SD Gothic Neo"],
        "Nanum Gothic": ["Nanum Gothic", "Apple SD Gothic Neo"],
    ], symbolEntries: [
        // noori의 본문 □는 한양신명조 기호 항목이고, 한글 12.30 PDF는 HCRBatang
        // 15pt의 11.6 × 11.4pt 잉크를 쓴다 (#261). AppleMyungjo는 6.8 × 6.7pt라
        // 분류를 바로잡으면 종전보다 작아진다. 한글/다른 항목의 명조 대체는 유지한다.
        // resolver는 이 목록보다 원본 시스템/한컴 번들 폰트를 먼저 조회한다.
        "한양신명조": hancomBatang,
        // legacy 각주의 「」·①·Ⅰ 등 384자는 바탕 기호 항목이며, 한글 PDF는
        // Haansoft-Batang을 쓴다 (#261). 원본 Batang 별칭도 먼저 보존하고,
        // 번들 opt-in이 꺼져 있으면 종전 라틴 대체와 같은 함초롬으로 내려간다.
        "바탕": ["Batang", "한컴바탕"] + hancomBatang,
    ])
}
