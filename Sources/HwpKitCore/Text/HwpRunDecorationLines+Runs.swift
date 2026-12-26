import CoreGraphics
import CoreText
import Foundation

// MARK: - 장식이 따라가는 run의 범위

/// 장식 하나가 어느 run들에 걸쳐 어디서 시작해 어디서 끝나는지 — 렌더러와 글 선택이 함께 쓴다.
public extension HwpRunDecorationLines {
    static func attributes(of run: CTRun) -> [NSAttributedString.Key: Any] {
        CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
    }

    /// run 속성의 CTFont (CF 타입 검사 포함)
    static func runFont(_ attributes: [NSAttributedString.Key: Any]) -> CTFont? {
        guard let value = attributes[kCTFontAttributeName as NSAttributedString.Key],
              CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID()
        else { return nil }
        return (value as! CTFont) // swiftlint:disable:this force_cast
    }

    /// run의 타이포그래피 경계 (텍스트 공간, baseline 기준). 결합 부호나 오른쪽에서 왼쪽으로 가는 글의 자간이 좁으면 진행
    /// 폭이 음수라 거꾸로 간 자리다 (PR 리뷰).
    static func runBounds(of run: CTRun, lineOrigin: CGPoint) -> CGRect {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTRunGetTypographicBounds(
            run, CFRange(location: 0, length: 0), &ascent, &descent, &leading
        ))
        var position = CGPoint.zero
        if CTRunGetGlyphCount(run) > 0 {
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
        }
        // run 위치는 글꼴 매트릭스(장평) **적용 전** 좌표다 — 장평 50% run이 줄 24pt 자리에서
        // 시작하면 48pt로 읽힌다(실측). 렌더러가 `CTRunGetTextMatrix`로 글리프를 그리는 것과 같은
        // 매트릭스를 씌운다(`HwpDrawnTextLayoutHyperlinkRects`와 같은 사실). 줄 머리 run(0)과 장평
        // 100% run은 종전과 같다 — 자간(#260)으로 장평 글자열이 글자마다 run으로 갈리며 드러났다.
        position = position.applying(CTRunGetTextMatrix(run))
        return CGRect(
            x: lineOrigin.x + position.x,
            y: lineOrigin.y - descent,
            width: width,
            height: ascent + descent
        ).standardized
    }

    /// 줄 끝 글자의 장식 끝 (#260) — 없으면 nil.
    ///
    /// 한글은 줄의 마지막 글자에 자간을 주지 않는다(`HwpLetterSpacing.lineEnd`). CoreText의 run 경계는
    /// 그 글자의 자간을 품으므로, run 경계로 재는 음영·실선·선 모양 span·메모 괄호가 양수 자간이면 그
    /// 몫만큼 글자 뒤로(오른쪽 정렬 줄은 여백 밖으로) 뻗고 음수 자간이면 그만큼 모자라 오른쪽 정렬·양쪽
    /// 정렬 줄에서 여백 앞에서 끊긴다 — 조판은 그 글자의 자간 없는 전진량을 줄 끝에 맞췄다
    /// (`HwpLineBreaker.lineEndSpacingAligned`·`HwpWordJustification`). 그래서 마지막 글자 run의
    /// 장식 끝을 그 전진량 끝으로 옮긴다(`HwpLineEndEdge`).
    ///
    /// 자간은 속성 값이 아니라 **CoreText가 실제로 준 몫**으로 잰다 — 마지막 묶음(`lastClusterSpacing`)의
    /// 글리프들의 run 진행 폭 합에서 글꼴 진행 폭 합을 뺀다(장평 글꼴도 둘 다 행렬 적용 뒤 값이다, 실측).
    /// 문단이 CoreText 자간 상한
    /// (`HwpLetterSpacing.coreTextSpacingLengthLimit`)보다 길면 자간이 적용되지 않아 0이다. 줄이 공백
    /// 없이 그 글자로 끝날 때만 옮긴다 — 폭 0 run(문단·줄 끝 표식, 필드 끝·책갈피 같은 컨트롤 표식)
    /// 뒤의 시각상·논리상 마지막 run이 자간 표식(`hwp.letterSpacing`)을 지니고, 줄 끝 공백 폭이 0이거나
    /// (음수, 또는 컨트롤 표식에 막혀 매달리지 않은 양수) 그 자간과 같을(매달린 양수) 때다. 뒤에
    /// 빈칸이 오는 줄은 빈칸 밑 선까지 옮기게 되므로 그대로 둔다.
    static func lineEndEdge(
        of line: CTLine, runs: [CTRun], attributes: [[NSAttributedString.Key: Any]],
        lineOrigin: CGPoint
    ) -> HwpLineEndEdge? {
        // 줄마다 불리므로 run 폭은 끝에서부터 필요한 만큼만 잰다.
        let whole = CFRange(location: 0, length: 0)
        func isVisible(_ run: CTRun) -> Bool {
            CTRunGetTypographicBounds(run, whole, nil, nil, nil) > 0
        }
        guard let lastIndex = runs.lastIndex(where: isVisible) else { return nil }
        let last = runs[lastIndex]
        let count = CTRunGetGlyphCount(last)
        guard count > 0, !CTRunGetStatus(last).contains(.rightToLeft),
              attributes[lastIndex][HwpAttributedStringKey.letterSpacing] != nil,
              let font = runFont(attributes[lastIndex])
        else { return nil }
        let spacing = lastClusterSpacing(of: last, glyphCount: count, font: font)
        let trailing = CGFloat(CTLineGetTrailingWhitespaceWidth(line))
        guard abs(spacing) > 0.001, trailing < 0.01 || abs(spacing - trailing) < 0.01
        else { return nil }
        // 시각상 마지막 run이 논리상으로도 마지막 보이는 run이어야 한다 (양방향 줄).
        let location = CTRunGetStringRange(last).location
        guard !runs.contains(where: {
            CTRunGetStringRange($0).location > location && isVisible($0)
        }) else { return nil }
        let runMaxX = runBounds(of: last, lineOrigin: lineOrigin).maxX
        return HwpLineEndEdge(runMaxX: runMaxX, edge: runMaxX - spacing)
    }

    /// run 끝 묶음에 CoreText가 실제로 준 자간 — 마지막 글리프부터 거꾸로 결합 부호(글꼴 진행 폭 0)를
    /// 지나 기반 글리프까지, 그 글리프들의 run 진행 폭 합 − 글꼴 진행 폭 합.
    ///
    /// 마지막 글리프 하나만 보면 안 된다: CoreText는 묶음 자간을 묶음 끝에 싣되 결합 부호의 자리를
    /// 맞추느라 기반 글자의 진행 폭을 줄이고 그 몫을 부호의 진행 폭으로 옮긴다 (#260 리뷰 실측: Times New
    /// Roman 20pt 자간 −20% `abcx́`에서 `x` 10 → 7.715pt, 부호 0 → 0.285pt — 묶음 합은 자간 그대로 −2pt인데
    /// 부호만 재면 +0.285pt로 읽혀 장식 끝이 32.203 대신 29.918pt, +20%에서는 부호 4.285pt가 줄 끝 공백
    /// 2pt와 안 맞아 끝을 옮기지 못했다). run 진행 폭은 묶음째 **한 번에** 읽는다 — `CTRunGetAdvances`는
    /// 요청 범위 안 글리프에는 다음 글리프까지의 자리 차를 주지만 범위의 마지막 글리프에는 그 글리프 몫을
    /// 따로 주므로(`x`만 읽으면 10pt), run 끝까지 닿는 범위로 읽어야 합이 실제 몫이다 (실측).
    static func lastClusterSpacing(of run: CTRun, glyphCount count: Int, font: CTFont) -> CGFloat {
        var start = count - 1
        var nominalWidth: CGFloat = 0
        while start >= 0 {
            var glyph = CGGlyph()
            var nominal = CGSize.zero
            CTRunGetGlyphs(run, CFRange(location: start, length: 1), &glyph)
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &nominal, 1)
            nominalWidth += nominal.width
            if abs(nominal.width) > 0.001 || start == 0 {
                break
            }
            start -= 1
        }
        var advances = [CGSize](repeating: .zero, count: count - start)
        CTRunGetAdvances(run, CFRange(location: start, length: count - start), &advances)
        return advances.reduce(0) { $0 + $1.width } - nominalWidth
    }

    /// 선 모양(점선·파선·원형 점선·여러 줄·물결, #191)을 펼 **글자 모양 run**의 가로 범위 —
    /// 같은 글자 모양 id(`charShapeId`)의 잇닿은 CoreText run을 한 묶음으로 보고 묶음의
    /// 첫 run 자리에 합친 경계를, 나머지 자리에 nil을 둔다. 한글은 패턴을 글자 모양 run마다
    /// 새로 시작하고 그 안의 스크립트 슬롯 전환(한글↔라틴, CoreText가 run을 가르는 경계)은
    /// 이어 그린다 (2026-09-17 실측: "가나다 abc 라마" 한 글자 모양의 긴 점선이 한 위상으로
    /// 이어지고, 색만 다른 이웃 글자 모양 "ab"·"cd efgh"·" ij"는 각각 다시 시작). 묶는
    /// 열쇠가 글자 모양 id인 이유는 `msWordStrikethroughFonts`와 같다 — 속성 사전 전체 비교는
    /// 양쪽 정렬 자간·문단 끝 상자가 한 글자 모양을 가른다. 다만 같은 id 안에서도 선을
    /// 정하는 키(`sameLineShapeGroup` — 선 모양·유무·색·축척 크기·첨자 이동)가 다르면
    /// 따로 묶는다: 변경 추적 삭제 run은 글자 모양을 물려받고 색만 갈리고, 첨자 run은
    /// 취소선 자리가 달라 첫 run의 기하로 묶어 그리면 틀린다 (#191 리뷰). 각주·미주 참조
    /// 번호도 앞뒤 글자와 따로 묶는다 — 한글이 번호 앞뒤에서 무늬를 새로 시작한다 (#256). 슬롯마다 상대
    /// 크기가 다른 한 글자 모양도 한글 문서에서는 한 묶음이다 — 축척이 기본 크기라 슬롯이
    /// 바뀌어도 같고, 한글도 그 경계에서 위상을 잇는다 (#226, 한글 12.30 실측 2026-09-26: 기본
    /// 20pt·한글 슬롯 50%·라틴 100% "가나다라 abcdefg 마바사아"의 긴 점선 밑줄·취소선이 한 토막
    /// 5.64pt·주기 9.0pt로 슬롯 경계를 넘어 이어진다). 한글 2007 호환 문서도 같다 — 축척이
    /// 고정이라 슬롯과 무관하고, 한글도 같은 표본의 긴 점선·일점쇄선·원형 점선·물결을 한 위상
    /// (주기 3.84·6.24/1.92·3.0·3.0pt)으로 잇는다 (#227). MS 워드 호환 문서도 같다 — 축척이 줄
    /// 글자 상자(밑줄)·기본 크기(취소선)라 슬롯과 무관하고, 한글도 기본 20pt·한글 슬롯 50%·라틴
    /// 100% 한 글자 모양의 긴 점선·원형 점선 밑줄·취소선을 슬롯 경계에서 한 위상으로 잇는다
    /// (#244 실측 2026-09-30, 슬롯 글꼴이 Apple SD 산돌고딕 Neo·Menlo로 달라도 같다). id 없는 폴백
    /// run은 홀로 선다. 실선은 이 묶음을 쓰지 않고 run마다 그린다 (이어 붙인 사각형과
    /// 같은 결과). 선 모양 키를 실은 run이 하나도 없는 줄은 재지 않는다.
    static func lineShapeSpans(
        of runs: [CTRun], attributes runAttributes: [[NSAttributedString.Key: Any]]? = nil,
        lineOrigin: CGPoint, lineEnd: HwpLineEndEdge? = nil
    ) -> [CGRect?] {
        var spans: [CGRect?] = Array(repeating: nil, count: runs.count)
        let attributes = runAttributes ?? runs.map(attributes(of:))
        guard attributes.contains(where: {
            $0[HwpAttributedStringKey.underlineShape] != nil
                || $0[HwpAttributedStringKey.strikethroughShape] != nil
        }) else { return spans }
        var groupStart = 0
        for (index, run) in runs.enumerated() {
            var bounds = runBounds(of: run, lineOrigin: lineOrigin)
            // 줄 끝 글자의 무늬는 그 글자의 자간 없는 전진량에서 끝난다 (`lineEndEdge`).
            lineEnd?.adjust(&bounds)
            if index > 0, attributes[index][HwpAttributedStringKey.charShapeId] != nil,
               sameLineShapeGroup(attributes[groupStart], attributes[index]),
               let union = spans[groupStart]
            {
                spans[groupStart] = union.union(bounds)
            } else {
                groupStart = index
                spans[index] = bounds
            }
        }
        return spans
    }

    /// `lineShapeSpans`가 한 묶음으로 보는 두 run의 조건 — 글자 모양 id와 선을 정하는 키가
    /// 모두 같고 각주·미주 참조 번호 신원(`noteReferenceRunIdentity`)도 같다 (값 키는 수치 비교,
    /// 색은 `CFEqual`). 한글은 번호를 따로 된 글자 모양 run으로 그려 긴 점선 무늬가 번호 시작과
    /// 번호 뒤 글자 시작에서 새로 시작한다 (#256, 2026-10-06 한글 12.30 PDF 실측: 세 문서 갈래 모두). 축척 크기 키는 그 run의 축척이 실제로
    /// 기대는 값이다: 한글 문서·MS 워드 호환 문서는 글자 모양 기본 크기(`baseFontSize` — 슬롯
    /// 상대 크기와 무관, #226·#244; MS 워드 호환 밑줄의 줄 글자 상자는 줄마다 하나라 run을 가르지
    /// 않는다), 한글 2007 호환 문서는 고정 축척이라 기본 크기 키로 충분하고(#227), 기본 크기 키가
    /// 없는 문자열은 슬롯 상대 크기를 반영한 `spaceTargetSize`(그 문자열의 축척이 떨어지는 값 —
    /// `decorationBaseFontSize`).
    static func sameLineShapeGroup(
        _ lhs: [NSAttributedString.Key: Any], _ rhs: [NSAttributedString.Key: Any]
    ) -> Bool {
        var numberKeys: [NSAttributedString.Key] = [
            HwpAttributedStringKey.charShapeId,
            HwpAttributedStringKey.underlineShape, HwpAttributedStringKey.strikethroughShape,
            HwpAttributedStringKey.underlineStyle, HwpAttributedStringKey.underlineAboveStyle,
            HwpAttributedStringKey.strikethroughStyle,
            HwpAttributedStringKey.baseFontSize, HwpAttributedStringKey.scriptBaselineOffset,
            HwpAttributedStringKey.compatibleDocumentTarget,
        ]
        if shapeScaleFollowsSpaceTarget(lhs) || shapeScaleFollowsSpaceTarget(rhs) {
            numberKeys.append(HwpAttributedStringKey.spaceTargetSize)
        }
        for key in numberKeys where (lhs[key] as? NSNumber) != (rhs[key] as? NSNumber) {
            return false
        }
        // 각주·미주 참조 번호는 같은 글자 모양이어도 따로 선다 (#256) — 한글은 번호 앞뒤에서
        // 무늬를 새로 시작한다. 번호 run의 첨자 몫 키는 앞뒤 글자와 같으므로 위 키로는 갈리지 않는다.
        guard noteReferenceRunIdentity(lhs) == noteReferenceRunIdentity(rhs) else { return false }
        let colorKeys: [NSAttributedString.Key] = [
            HwpAttributedStringKey.underlineColor, HwpAttributedStringKey.strikethroughColor,
            kCTForegroundColorAttributeName as NSAttributedString.Key,
        ]
        for key in colorKeys {
            switch (lhs[key], rhs[key]) {
            case (nil, nil):
                continue
            case let (left?, right?):
                guard CFEqual(left as CFTypeRef, right as CFTypeRef) else { return false }
            default:
                return false
            }
        }
        return true
    }

    /// 각주·미주 참조 번호 run이 이루는 글자 모양 run의 신원 — 번호 run이면 그 번호 컨트롤의 순번
    /// (`controlIndex`), 아니면 nil. 한글은 번호를 앞뒤 글자와 같은 글자 모양이어도 **따로 된 글자
    /// 모양 run**으로 그린다 (#256, 2026-10-06 한글 12.30 PDF 실측): 긴 점선 취소선의 무늬가 번호
    /// 시작·번호 뒤 글자 시작에서 새로 시작하고 (세 문서 갈래 모두), MS 워드 호환 문서의 취소선
    /// 글꼴도 번호는 자기 글꼴, 번호 뒤 글자는 자기 첫 글리프 글꼴이다. 그래서 무늬 묶음
    /// (`sameLineShapeGroup`)과 취소선 글꼴 묶음(`msWordStrikethroughFonts`)이 글자 모양 id에 더해 이
    /// 값까지 같아야 묶는다 — 번호는 앞뒤 글자와 떨어지고, 한 번호가 슬롯·대체 글꼴로 갈린 run끼리는
    /// 묶이며, 붙은 두 번호는 순번이 달라 떨어진다. 마커 치환 run은 늘 순번을 싣는다
    /// (`HwpTextRunBuilder.appendControlMarker`) — 없으면 −1로 모든 번호가 한 신원이다.
    static func noteReferenceRunIdentity(_ attributes: [NSAttributedString.Key: Any]) -> NSNumber? {
        guard attributes[HwpAttributedStringKey.noteReferenceScale] != nil else { return nil }
        return attributes[HwpAttributedStringKey.controlIndex] as? NSNumber ?? NSNumber(value: -1)
    }

    /// 선 모양 축척이 `spaceTargetSize`(슬롯 상대 크기 반영)에 기대는 run인지 — 기본 크기 키가
    /// 없는 문자열(축척이 그 키로 떨어진다)뿐이다. 조판이 낸 run은 세 문서 갈래 모두 기본 크기
    /// 키를 싣고 축척이 그것(또는 줄·고정 값)이라 기대지 않는다 (#226·#227·#244).
    private static func shapeScaleFollowsSpaceTarget(
        _ attributes: [NSAttributedString.Key: Any]
    ) -> Bool {
        attributes[HwpAttributedStringKey.baseFontSize] == nil
    }

    /// MS 워드 호환 문서에서 run마다 취소선의 기준이 되는 글꼴 — 한글 문서 줄이면 전부
    /// nil. 한글은 취소선을 **글자 모양 run** 단위로 그 run의 첫 글리프 글꼴에 놓는다
    /// (2026-09-15 실측: 한글 슬롯 함초롬·라틴 슬롯 Apple SD인 run "Ag밑줄Ag한글"의
    /// 취소선이 전체가 Apple SD 자리 +0.2492em, 슬롯을 바꾼 run은 함초롬 자리 +0.2913em).
    /// 조판은 글자 모양 하나를 스크립트 슬롯마다 쪼개고 CoreText는 대체 글꼴 경계에서
    /// 또 쪼개므로, 같은 글자 모양 id(`HwpAttributedStringKey.charShapeId`)의 잇닿은 run을
    /// 한 글자 모양 run으로 묶어 첫 run의 글꼴을 함께 쓴다 — 안 묶으면 한 run 안에서
    /// 취소선이 글꼴마다 계단이 진다. 속성 사전 전체를 비교하지 않는 이유는 양쪽 정렬
    /// 자간(`kCTKernAttributeName`)·문단 끝 상자(`msWordParagraphEndBox`)가 한 글자 모양
    /// 안에서 달라지고, 글꼴만 다른 별개 글자 모양은 사전이 같아 보이기 때문이다
    /// (#187 리뷰). id 없는 폴백 모양 run은 홀로 선다.
    ///
    /// 각주·미주 참조 번호는 같은 글자 모양이어도 **따로 선다** (#256, `noteReferenceRunIdentity`)
    /// — 한글은 번호를 앞뒤 글자와 다른 글자 모양 run으로 그린다 (2026-10-06 실측: 한글 슬롯
    /// 함초롬바탕·라틴 슬롯 Apple SD 40pt `가나L` + 각주 + `AB`에서 `가나L`의 취소선은 함초롬
    /// 자리 +11.64pt, 번호 `15)`는 자기 글꼴 Apple SD 자리 +9.96pt, 번호 뒤 `AB`도 앞 묶음이 아니라
    /// 자기 첫 글리프 Apple SD 자리 +9.96pt; `가나K` + 각주 + `다라`에서 번호 뒤 `다라`는 번호 글꼴이
    /// 아니라 자기 첫 글리프 함초롬 자리 +11.64pt). 그래서 번호 run은 자기 글꼴로 새 묶음을 열고,
    /// 번호 뒤 글자는 같은 글자 모양이어도 다시 새 묶음이다.
    static func msWordStrikethroughFonts(
        of runs: [CTRun], attributes runAttributes: [[NSAttributedString.Key: Any]]? = nil
    ) -> [CTFont?] {
        var fonts: [CTFont?] = []
        var groupShape: NSNumber?
        var groupNote: NSNumber?
        var groupFont: CTFont?
        for attributes in runAttributes ?? runs.map(attributes(of:)) {
            guard HwpDrawnTextLayout.isMsWordCompatible(attributes) else {
                fonts.append(nil)
                groupShape = nil
                continue
            }
            let font = runFont(attributes)
            // 글자 모양 id(`charShapeId`)로 묶는다 — 속성 사전 전체를 비교하면 양쪽 정렬
            // 자간·문단 끝 상자처럼 글자 모양 안에서 달라지는 키가 run을 가르고, 크기·
            // 색이 같은 다른 글자 모양이 묶인다. id 없는 폴백 모양 run은 홀로 선다.
            let shape = attributes[HwpAttributedStringKey.charShapeId] as? NSNumber
            let note = noteReferenceRunIdentity(attributes)
            if let shape, let groupShape, shape == groupShape, note == groupNote {
                fonts.append(groupFont ?? font)
            } else {
                groupShape = shape
                groupNote = note
                groupFont = font
                fonts.append(font)
            }
        }
        return fonts
    }
}

/// 줄 끝 글자의 장식 끝 (#260, `HwpRunDecorationLines.lineEndEdge`) — 한글은 줄의 마지막 글자에
/// 자간을 주지 않으므로 그 글자의 음영·선은 자간 없는 전진량에서 끝난다. CoreText의 run 경계는
/// 그 글자의 자간을 품고 있어(양수면 그만큼 뒤로, 음수면 그만큼 앞에서 끝난다) 경계가 그 run의
/// 끝(`runMaxX`)과 같은 장식만 `edge`로 옮긴다 — 앞 run의 장식은 그대로다.
public struct HwpLineEndEdge: Equatable, Sendable {
    /// 마지막 글자 run의 경계 끝 (자간이 실린 진행 폭).
    public let runMaxX: CGFloat
    /// 장식이 끝나야 할 자리 (마지막 글자의 자간 없는 전진량 끝).
    public let edge: CGFloat

    /// `rect`의 오른쪽 끝이 마지막 글자 run의 끝이면 `edge`로 옮긴다 (자르거나 늘린다).
    public func adjust(_ rect: inout CGRect) {
        guard abs(rect.maxX - runMaxX) < 0.01 else { return }
        rect.size.width = max(0, edge - rect.minX)
    }
}
