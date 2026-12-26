import CoreGraphics
import CoreHwp
import CoreText
import Foundation

// MARK: - 장식선 기하의 문서 갈래 (한글 문서 · 한글 2007 호환 · MS 워드 호환)

/// 밑줄·취소선의 세로 자리와 두께는 문서의 대상 프로그램(표 55)마다 다르다 —
/// 어느 run이 어느 기하를 받는지를 이 한 곳에서 가른다. 값 자체는
/// `HwpDecorationLineGeometry`에 있고, 그리기는 `HwpPageLayerDecorations`(HwpKitNative)가 한다. 글 선택(`HwpDrawnLineInk`)도
/// 여기서 같은 선을 받는다 — 칠한 자리를 따로 셈하면 보이는 밑줄을 눌러도 뒤의 글이 골라진다 (PR 리뷰).
///
/// 조판은 한글 문서가 아닌 문서의 **모든** run에
/// `HwpAttributedStringKey.compatibleDocumentTarget`을 싣는다
/// (`HwpTextRunBuilder`) — 표식 run도 허용 목록으로 같은 값을 갖는다.
///
/// **밑줄 세 종(글자 아래·글자 위·변경 추적 삽입)은 줄 단위다** (#187·#226) — 세 갈래 모두
/// 줄마다 한 번 푼 `HwpDecorationLineGeometry.UnderlineReference`에서 자리·두께를 잰다.
/// 취소선만 run 단위다.
public enum HwpRunDecorationLines {
    /// 음영 상자(글꼴 크기의 정사각형 높이)가 베이스라인 아래로 내려오는 몫 (라운드 7 실측, `HwpPageLayer.shadeBounds`)
    public static let shadeDescentRatio: CGFloat = 0.15

    /// 이 run이 한글 2007 호환 문서(표 55 대상 프로그램 1, `HWP200X`)의 것인지.
    /// 한글은 이 문서에서 장식선을 **크기와 무관한 고정 0.36pt**로 그리고 밑줄은 한글
    /// 문서와 같은 가장자리(줄 상자 바닥·상단)에 얹는다 (#210·#226). 훈민정음 호환·
    /// record 없음은 한글 문서와 같은 기하다.
    public static func isHwp2007Compatible(_ attributes: [NSAttributedString.Key: Any]) -> Bool {
        guard let raw = attributes[HwpAttributedStringKey.compatibleDocumentTarget] as? NSNumber
        else { return false }
        return raw.uint32Value == HwpCompatibleDocumentTarget.hwp200X.rawValue
    }

    /// 글자 아래 밑줄(변경 추적 삽입 밑줄 포함) 한 줄의 기하. MS 워드 호환 문서는
    /// `reference.msWordLineBox`(줄 상자)에서, 한글 문서·한글 2007 호환 문서는 줄 상자
    /// 높이(`underlineLineBoxHeight`)의 바닥에서 잰다 — 한 줄의 모든 밑줄이 같은 자리다.
    public static func underlineBelowLine(
        _ attributes: [NSAttributedString.Key: Any],
        reference: HwpDecorationLineGeometry.UnderlineReference
    ) -> HwpDecorationLineGeometry.Line {
        if let msWord = reference.msWordLineBox {
            return HwpDecorationLineGeometry.msWordUnderlineBelow(lineBox: msWord)
        }
        let lineBoxHeight = underlineLineBoxHeight(attributes, reference: reference)
        if isHwp2007Compatible(attributes) {
            return HwpDecorationLineGeometry.hwp200XUnderlineBelow(lineBoxHeight: lineBoxHeight)
        }
        return HwpDecorationLineGeometry.underlineBelow(
            lineBoxHeight: lineBoxHeight,
            thicknessFontSize: underlineThicknessFontSize(attributes, reference: reference)
        )
    }

    /// 글자 위 밑줄 한 줄의 기하 — 아래 밑줄과 같은 갈래 판정이고, 줄 상자의 상단에서 잰다.
    public static func underlineAboveLine(
        _ attributes: [NSAttributedString.Key: Any],
        reference: HwpDecorationLineGeometry.UnderlineReference
    ) -> HwpDecorationLineGeometry.Line {
        if let msWord = reference.msWordLineBox {
            return HwpDecorationLineGeometry.msWordUnderlineAbove(lineBox: msWord)
        }
        let lineBoxHeight = underlineLineBoxHeight(attributes, reference: reference)
        if isHwp2007Compatible(attributes) {
            return HwpDecorationLineGeometry.hwp200XUnderlineAbove(lineBoxHeight: lineBoxHeight)
        }
        return HwpDecorationLineGeometry.underlineAbove(
            lineBoxHeight: lineBoxHeight,
            thicknessFontSize: underlineThicknessFontSize(attributes, reference: reference)
        )
    }

    /// 밑줄 선 모양(점선·여러 줄·물결, #191)의 축척 — 한글 문서는 두께와 같은 줄 글자 기준
    /// 크기다 (#226 실측: 40pt 무장식 글자와 한 줄인 10pt 긴 점선은 한 토막 11.40pt = 40pt
    /// 몫, 여러 줄 띠·물결 진폭도 40pt 몫; 40pt 문단 끝 글자와 한 줄이면 2.88pt = 10pt 몫).
    /// 한글 2007 호환 문서는 크기와 무관한 고정 축척이다 (#227 실측: 5~100pt 전부, 크기가 섞인
    /// 줄·상대 크기 run에서도 긴 점선 2.40/1.44pt — `HwpLineShapeGeometry.Scale.hwp200XCharacterLine`).
    ///
    /// MS 워드 호환 문서는 **줄 글자 상자의 높이**(`HwpMsWordLineBox.cellHeight` × 1.3 — 줄의 글자
    /// run 상자들을 합친 줄 상자)다 (#244). 한글은 그 문서의 밑줄 무늬를 글자 크기가 아니라 그 줄의
    /// 글꼴 줄 상자로 잰다 — 한글 12.30 PDF 실측(2026-09-30): 글꼴 10종 × 8~100pt 원형 점선 아래·위
    /// 밑줄 732표본(문단 끝 글자·개체가 쌓이지 않은 줄)의 간격·경로 지름이 전부 한글 줄 캐시
    /// `vertsize`를 크기로 넣은 #239 장치 단위 규칙과 같다 (함초롬바탕 10pt 1692 → 간격 20u,
    /// HY울릉도M 10pt 1301 → 15u, Times New Roman
    /// 10pt 1152 → 15u, 함초롬바탕 80pt 13531 → 163u). 크기가 섞인 줄은 가장 큰 글자 run의 상자이고
    /// (함초롬바탕 10pt 밑줄 + 40pt 무장식 글자 → 40pt 상자 몫 80u, HY울릉도M 40pt 무장식 → 63u),
    /// **문단 끝 글자·글자처럼 취급 개체는 줄 상자를 키워도 이 크기에 들지 않는다** (40pt 문단 끝
    /// 글자·30pt 표와 한 줄인 10pt 밑줄은 20u) — 그래서 쌓인 줄 상자(`lineHeight`)가 아니라 글자
    /// 상자의 `cellHeight`에서 푼다. 크기는 글자 모양 기본 크기로 잰 상자다 (상대 크기 50%·200%,
    /// 위·아래 첨자 run 모두 기본 크기 상자 몫). 대시·여러 줄·물결도 같은 크기다 (40pt 함초롬바탕
    /// 긴 점선 161/96u — 상자 67.66pt의 무늬 두께 264HWPUNIT, #245). 우리 상자는 한글 줄 캐시의 반올림
    /// (글꼴마다 ±0.1%)을 재현하지 않아 732표본 중 10개가 점 단위 1u 작아 원 간격이 2~3u 좁다
    /// (`Sources/HwpKitCore/AGENTS.md`의 남은 격차). MS 워드 판정이 먼저다 — 두 호환 키는 한
    /// 문서에 함께 오지 않지만, 두께·자리를 고르는 `underlineBelowLine`과 같은 차례로 둔다.
    public static func underlineShapeScale(
        _ attributes: [NSAttributedString.Key: Any],
        reference: HwpDecorationLineGeometry.UnderlineReference
    ) -> HwpLineShapeGeometry.Scale {
        if let msWord = reference.msWordLineBox {
            return .characterLine(
                fontSize: msWord.cellHeight * HwpRenderTuning.Text.msWordLineHeightCellRatio
            )
        }
        if isHwp2007Compatible(attributes) {
            return .hwp200XCharacterLine
        }
        return .characterLine(
            fontSize: underlineThicknessFontSize(attributes, reference: reference)
        )
    }

    /// 밑줄 선 모양의 여러 줄 띠·물결 자리 — 한글 문서·한글 2007 호환 문서는 밑줄 종류대로
    /// (글자 아래 밑줄은 줄 상자 바닥 근처에서 아래로, 글자 위 밑줄은 줄 상자 상단 근처에서 위로),
    /// MS 워드 호환 문서는 두 밑줄 모두 **취소선처럼 단선 중심에 가운데 맞춘다** (#244).
    /// 한글 12.30 PDF 실측(2026-09-30, 글꼴 5종 × 10·20·40·80pt): 2중선·가는+굵은·굵은+가는·
    /// 3중선 밑줄의 띠가 실선 밑줄 중심을 가운데로 두고(함초롬바탕 40pt 2중선 −3.84~+3.84pt), 물결의
    /// 위 평탄이 그 중심 위 ⌊r/2⌋ + ⌈3w/2⌉u다(같은 크기 −6.74pt — #252 장치 단위 기하,
    /// `HwpLineShapeGeometry+DeviceBands.swift`). 아래·위 밑줄이 같은 무늬다 (build 6523 글꼴 4종 ×
    /// 4크기 × 6모양 × 세 종류 288표본의 부속선 두께·물결 모양이 모두 같다). 원형 점선·대시는 가운데
    /// 띠라 자리가 같다.
    public static func underlineShapePlacement(
        _ placement: HwpLineShapeGeometry.Placement,
        reference: HwpDecorationLineGeometry.UnderlineReference
    ) -> HwpLineShapeGeometry.Placement {
        reference.msWordLineBox != nil ? .strikethrough : placement
    }

    /// 취소선(글자 가운데 밑줄·변경 추적 삭제선 포함) 한 줄의 기하 — 밑줄과 달리 세
    /// 갈래 모두 **run 단위**다. `fontSize`는 run 글꼴 크기(첨자면 줄어든 크기)이고,
    /// 세 갈래 모두 글자 모양 기본 크기를 쓴다 (슬롯 상대 크기는 곱하지 않는다 —
    /// #187·#210·#226 실측: 기본 40pt·상대 크기 50% run의 취소선 +14.04pt, 기본 20pt·상대
    /// 크기 50% 위 첨자는 옮겨진 베이스라인 위 4.44pt ≈ 0.35 × 20 × 0.6357). 첨자 run이면 그
    /// 높이를 줄인다 — 한글 문서·한글 2007 호환 문서는 `scriptStrikethroughScale`(89/140 ≈ 0.6357,
    /// #258)을, MS 워드 호환 문서는 그보다 큰 `msWordScriptStrikethroughScale`(0.696, #248)을
    /// 곱한다. 둘 다 첨자 글리프 축소 비율(0.64)이 아니다 — 세 갈래가 같은 첨자 판정(run 글꼴
    /// 크기 ÷ 축소 전 크기 < 0.99)을 쓴다. 각주·미주 참조 번호의 축소는 첨자가 아니다 — 호출자가
    /// `strikethroughRunFontSize`로 무른 크기를 넘긴다 (#256).
    public static func strikethroughLine(
        _ attributes: [NSAttributedString.Key: Any], msWordFont: CTFont?, fontSize size: CGFloat
    ) -> HwpDecorationLineGeometry.Line {
        let baseSize = decorationBaseFontSize(attributes)
        // 첨자 판정은 축소 비율이 1보다 확실히 작은지로 한다 — 첨자 축소는 0.64배라 0.99
        // 아래이고 (참조 번호의 0.75배는 `strikethroughRunFontSize`가 미리 무른다), 보통 run의
        // 글꼴 크기와 축소 전 크기는 같은 값에서 나오지만 부동소수 비교로 1을 가르면 미세
        // 오차에 보통 run이 첨자 자리로 떨어질 수 있다.
        let isScript = size / max(preScriptFontSize(attributes), 0.01) < 0.99
        if let msWordFont {
            // 첨자 run은 한글이 같은 글꼴·기본 크기 보통 글자 취소선 높이의 0.696배에 그린다
            // (#248, 한글 12.30 PDF 실측: 글꼴 10종 × 8~100pt × 위·아래 첨자 360표본).
            let boxSize = isScript
                ? baseSize * HwpRenderTuning.Text.msWordScriptStrikethroughScale
                : baseSize
            return HwpDecorationLineGeometry.msWordStrikethrough(
                runBox: HwpMsWordLineBox.metrics(of: msWordFont).scaled(by: boxSize),
                thicknessFontSize: baseSize
            )
        }
        // 한글 문서·한글 2007 호환 문서의 첨자 run은 보통 글자 취소선 높이의 89/140배다 (#258,
        // 한글 12.30 PDF 실측: 두 갈래 × 8~250pt 1,324표본이 ⌊89 × 기본 크기(HWPUNIT) ÷ 400⌋ —
        // 기본 40pt 위 첨자는 옮겨진 베이스라인 위 8.90pt, 실측 8.88).
        let strikeSize = isScript
            ? baseSize * HwpRenderTuning.Text.scriptStrikethroughScale
            : baseSize
        if isHwp2007Compatible(attributes) {
            return HwpDecorationLineGeometry.hwp200XStrikethrough(fontSize: strikeSize)
        }
        return HwpDecorationLineGeometry.strikethrough(
            fontSize: strikeSize, thicknessFontSize: baseSize
        )
    }

    /// 취소선 자리가 보는 run 글꼴 크기 — 각주·미주 참조 번호 run이면 번호가 글리프에 건 축소
    /// (`HwpAttributedStringKey.noteReferenceScale`, 0.75배)를 무른다 (#256). `strikethroughLine`은
    /// run 글꼴 크기 ÷ 첨자 축소 전 크기로 첨자를 판정하므로, 무르지 않으면 번호가 첨자로 읽혀 선이
    /// 첨자 자리(한글 문서·한글 2007 호환 문서는 보통 높이의 89/140배, MS 워드 호환 문서는 0.696배)로
    /// 간다. 한글은 번호 선을 번호가 놓인 글자 모양의 자리에 그린다 (2026-10-06 한글 12.30 PDF 실측: 한글
    /// 문서 20pt 본문 +6.96pt = 번호 선, 종전 우리 +9.45pt). 위 첨자 글자 모양 안의 번호는 무른 뒤에도
    /// 첨자 축소(0.64)가 남아 그 첨자의 선 자리가 된다 — 한글도 40pt 위 첨자 run 안 번호의 선을 그
    /// 첨자 선과 같은 +26.52pt에 그린다 (#258: 100·200pt도 그 첨자 선과 같은 +66.24·+132.48pt).
    public static func strikethroughRunFontSize(_ attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        let size = runFont(attributes).map(CTFontGetSize) ?? 10
        guard let scale = attributes[HwpAttributedStringKey.noteReferenceScale] as? NSNumber,
              scale.doubleValue > 0
        else { return size }
        return size / CGFloat(scale.doubleValue)
    }

    /// 취소선 선 모양의 축척 — 한글 문서와 MS 워드 호환 문서는 두께와 같은 run의 글자 모양 기본
    /// 크기다 (#226·#244). 한글 2007 호환 문서는 밑줄(`underlineShapeScale`)과 같은 고정 축척이다
    /// (#227 실측: 위 첨자·상대 크기 50%·200% run의 취소선 무늬도 크기와 무관).
    ///
    /// MS 워드 호환 문서의 취소선은 밑줄과 달리 글꼴 상자가 아니라 글자 크기를 따른다 — #239·#244
    /// 실측: 글꼴 10종 × 8~100pt 원형 점선 취소선 180표본이 전부 글자 크기의 장치 단위 규칙과 같다
    /// (함초롬바탕·HY울릉도M·Times New Roman 10pt 모두 간격 13u). 그 크기는 run 글꼴 크기가 아니라
    /// **글자 모양 기본 크기**다 (2026-09-30 실측: 기본 20pt·상대 크기 50% run의 원형 점선 간격 25u·
    /// 긴 점선 47/28u = 20pt 몫, 기본 10pt·200% run은 13u = 10pt 몫, 기본 20pt 위·아래 첨자 run도 25u
    /// = 축소 전 20pt 몫) — 종전의 첨자 축소 전 run 크기(`preScriptFontSize`)는 슬롯 상대 크기를
    /// 곱해 상대 크기 run에서 갈렸다.
    public static func strikethroughShapeScale(
        _ attributes: [NSAttributedString.Key: Any]
    ) -> HwpLineShapeGeometry.Scale {
        if isHwp2007Compatible(attributes) {
            return .hwp200XCharacterLine
        }
        return .characterLine(fontSize: decorationBaseFontSize(attributes))
    }

    /// 밑줄 자리의 기준인 줄 상자 높이 — 줄에 글자 크기를 가진 것이 하나도 없으면(0) 그리는
    /// run의 기본 크기로 떨어진다.
    private static func underlineLineBoxHeight(
        _ attributes: [NSAttributedString.Key: Any],
        reference: HwpDecorationLineGeometry.UnderlineReference
    ) -> CGFloat {
        reference.lineBoxHeight > 0 ? reference.lineBoxHeight : decorationBaseFontSize(attributes)
    }

    /// 밑줄 두께의 기준 크기 — 줄 글자의 기본 크기 최댓값. 글자가 없는 줄(표식·마커 run만
    /// 있는 줄)이면 그리는 run의 기본 크기로 떨어진다.
    private static func underlineThicknessFontSize(
        _ attributes: [NSAttributedString.Key: Any],
        reference: HwpDecorationLineGeometry.UnderlineReference
    ) -> CGFloat {
        reference.textFontSize > 0 ? reference.textFontSize : decorationBaseFontSize(attributes)
    }

    /// 장식선의 기준 크기 — run 글꼴 크기가 아니라 **글자 모양의 기본 크기**
    /// (`hwp.baseFontSize`, 슬롯 상대 크기·첨자 축소 전)다. 세 문서 갈래가 같다 — 한글
    /// 문서와 한글 2007 호환 문서는 em 비율에, MS 워드 호환 문서는 글꼴 상자(em)에 이
    /// 크기를 곱한다. 한글 12.30 실측: 한글 문서에서 기본 40pt·상대 크기 50%인 run의 밑줄이
    /// −6.84pt·1.56pt, 취소선 +14.04pt (#226 — 20pt 자리라면 −3.40·0.80·+7.00이다), 한글
    /// 2007 호환 문서는 −6.24pt·+13.92pt (#210). MS 워드 호환 문서(2026-09-16, PR 리뷰)는 한
    /// 글자 모양 안에서 한글 슬롯 50%·라틴 100%로 갈라도 (함초롬 20pt `가나` + Helvetica
    /// 40pt `Ag`) 밑줄이 함초롬 40pt 상자 자리·두께 그대로고 (−10.3pt·2.64pt, 슬롯 50% 상자로
    /// 재면 −4.3pt), 취소선도 첫 글리프 글꼴 × 40pt (+11.64pt, 20pt 기준이면 +5.84)다. 밑줄은
    /// 줄 단위라 대개 줄의 기준(`HwpDecorationLineGeometry.UnderlineReference`)을 쓰고, 이 값은
    /// 취소선과 줄 기준이 비었을 때의 폴백이다. 표식 run은 허용 목록이 `baseFontSize`를 남겨
    /// 같은 값을 갖고, 키가 없는 합성 문자열은 첨자 축소 전 크기(`preScriptFontSize` —
    /// `spaceTargetSize`, 그것도 없으면 run 글꼴 크기)로 떨어진다.
    public static func decorationBaseFontSize(_ attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        if let base = attributes[HwpAttributedStringKey.baseFontSize] as? NSNumber,
           base.doubleValue > 0
        {
            return CGFloat(base.doubleValue)
        }
        return preScriptFontSize(attributes)
    }

    /// 첨자 축소 전 글자 크기 (pt). 조판이 모든 run에 싣는 `spaceTargetSize`가
    /// 그 값이고, 없으면 run 글꼴 크기로 떨어진다.
    public static func preScriptFontSize(_ attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        if let size = attributes[HwpAttributedStringKey.spaceTargetSize] as? NSNumber {
            return CGFloat(size.doubleValue)
        }
        return runFont(attributes).map(CTFontGetSize) ?? 10
    }

    /// 첨자로 옮겨진 베이스라인의 이동량 (pt, 양수 = 위, #179). 글자 위치 몫은 들어
    /// 있지 않다 — 그 몫까지 합한 `glyphBaselineOffset`을 쓰면 글자 위치만 준 run의
    /// 선까지 따라 움직여 한글과 갈린다.
    private static func scriptBaselineShift(_ attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        (attributes[HwpAttributedStringKey.scriptBaselineOffset] as? NSNumber)
            .map { CGFloat($0.doubleValue) } ?? 0
    }

    /// 조판이 실은 선 모양 키 (`HwpBorderType.rawValue`) — 없거나 모르는 값이면 실선
    public static func lineShape(_ value: Any?) -> HwpBorderType {
        guard let raw = (value as? NSNumber)?.intValue else { return .line }
        return HwpBorderType(rawValue: raw) ?? .line
    }
}

// MARK: - run에 긋는 선

public extension HwpRunDecorationLines {
    /// run에 긋는 선 하나 — 렌더러는 이대로 그리고, 글 선택은 이 자리를 칠해진 곳으로 센다.
    struct Stroke: Equatable, Sendable {
        /// 베이스라인에서 잰 자리와 두께 (`baselineShift`는 들지 않는다)
        public let line: HwpDecorationLineGeometry.Line
        /// 선이 따라가는 첨자의 이동 (pt, 양수 = 위) — 취소선만 따라간다.
        public let baselineShift: CGFloat
        public let shape: HwpBorderType
        /// 여러 줄 띠·물결의 자리
        public let placement: HwpLineShapeGeometry.Placement
        public let scale: HwpLineShapeGeometry.Scale

        /// 폭 `width`에 펼 선 모양의 입력
        public func shapedLine(width: CGFloat) -> HwpLineShapeGeometry.Line {
            HwpLineShapeGeometry.Line(
                shape: shape, length: width, thickness: line.thickness, scale: scale,
                placement: placement
            )
        }

        /// 폭 `width`에 그은 선이 칠하는 세로 범위 (베이스라인 위가 양수) — 그리지 않는 선이면 nil이다.
        func extent(width: CGFloat) -> ClosedRange<CGFloat>? {
            let center = baselineShift + line.center
            guard shape != .line else {
                return center - line.thickness / 2 ... center + line.thickness / 2
            }
            return HwpLineShapeGeometry.crossExtent(of: shapedLine(width: width))
                .map { center - $0.upperBound ... center - $0.lowerBound }
        }

        /// 글자 모양 run의 범위 `span`에 편 선 모양이 칠하는 상자 (쪽 좌표) — 실선이면 nil이다.
        func bounds(over span: CGRect, baseline: CGFloat) -> CGRect? {
            guard shape != .line, let cross = extent(width: span.width),
                  let along = HwpLineShapeGeometry.alongExtent(of: shapedLine(width: span.width))
            else { return nil }
            return CGRect(
                x: span.minX + along.lowerBound, y: baseline - cross.upperBound,
                width: along.upperBound - along.lowerBound,
                height: cross.upperBound - cross.lowerBound
            )
        }
    }

    /// 글자 아래(`.underlineBelow`)·위(`.underlineAbove`) 밑줄 — 그런 밑줄이 없는 run이면 nil
    static func underline(
        _ placement: HwpLineShapeGeometry.Placement, of attributes: [NSAttributedString.Key: Any],
        reference: HwpDecorationLineGeometry.UnderlineReference
    ) -> Stroke? {
        let isAbove = placement == .underlineAbove
        let key = isAbove
            ? HwpAttributedStringKey.underlineAboveStyle : HwpAttributedStringKey.underlineStyle
        guard attributes[key] != nil else { return nil }
        return Stroke(
            line: isAbove
                ? underlineAboveLine(attributes, reference: reference)
                : underlineBelowLine(attributes, reference: reference),
            baselineShift: 0,
            shape: lineShape(attributes[HwpAttributedStringKey.underlineShape]),
            placement: underlineShapePlacement(placement, reference: reference),
            scale: underlineShapeScale(attributes, reference: reference)
        )
    }

    /// 변경 추적 삽입 밑줄 — 표시선에는 선 모양이 없다: 늘 실선이다.
    static func insertUnderline(
        of attributes: [NSAttributedString.Key: Any],
        reference: HwpDecorationLineGeometry.UnderlineReference
    ) -> Stroke? {
        guard attributes[HwpAttributedStringKey.trackInsertUnderline] != nil else { return nil }
        return Stroke(
            line: underlineBelowLine(attributes, reference: reference), baselineShift: 0,
            shape: .line, placement: .underlineBelow,
            scale: underlineShapeScale(attributes, reference: reference)
        )
    }

    /// 취소선(글자 가운데 밑줄·변경 추적 삭제선 포함). `msWordFont`는 MS 워드 호환 문서에서 이 run의 기준 글꼴이다.
    static func strikethrough(
        of attributes: [NSAttributedString.Key: Any], msWordFont: CTFont?
    ) -> Stroke? {
        guard attributes[HwpAttributedStringKey.strikethroughStyle] != nil else { return nil }
        return Stroke(
            line: strikethroughLine(
                attributes, msWordFont: msWordFont, fontSize: strikethroughRunFontSize(attributes)
            ),
            baselineShift: scriptBaselineShift(attributes),
            shape: lineShape(attributes[HwpAttributedStringKey.strikethroughShape]),
            placement: .strikethrough, scale: strikethroughShapeScale(attributes)
        )
    }

    /// run에 긋는 선 전부
    internal static func strokes(
        of attributes: [NSAttributedString.Key: Any],
        reference: HwpDecorationLineGeometry.UnderlineReference, msWordFont: CTFont?
    ) -> [Stroke] {
        [
            underline(.underlineBelow, of: attributes, reference: reference),
            underline(.underlineAbove, of: attributes, reference: reference),
            strikethrough(of: attributes, msWordFont: msWordFont),
            insertUnderline(of: attributes, reference: reference),
        ].compactMap { $0 }
    }
}
