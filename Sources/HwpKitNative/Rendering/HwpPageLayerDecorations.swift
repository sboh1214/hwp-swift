import CoreGraphics
import CoreHwp
import CoreText
import Foundation
import HwpKitCore
import QuartzCore

// MARK: - 글자 장식 (CT 미지원: 음영 배경/그림자/취소선, CTRunDraw 경로 밑줄)

extension HwpPageLayer {
    /// 줄 하나를 run 단위로 그린다: 음영 배경 → 글리프 (그림자/양각 포함) →
    /// 취소선/강조점. 글리프는 run 하나하나가 다르게 그려질 이유(그림자·양각·
    /// 글자 위치·한 줄 끝 표식)가 없으면 CTLineDraw 한 번으로, 있으면 run마다
    /// 그린다 (`drawRun`). 밑줄·취소선 같은 선은 어느 경로든 아래에서 직접 그린다.
    /// `endsParagraph`(`HwpDrawnLine.endsParagraph`)는 문단의 마지막 줄 — MS 워드 호환
    /// 문단 끝 상자가 이 줄에만 든다.
    func drawDecoratedLine(
        _ line: CTLine, origin: CGPoint, endsParagraph: Bool, in ctx: CGContext
    ) {
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty else { return }
        // run 속성 사전은 줄마다 run당 한 번만 꺼낸다 — CFDictionary를 Swift 사전으로 옮기는 비용이
        // 재드로 시간의 대부분이라, 장식 함수마다 다시 꺼내면 자간이 글자마다 run을 가르는 라틴
        // 글자열에서 재드로가 약 2.8배 느렸다 (#260 리뷰 실측: Helvetica 10pt −5% 밑줄 14문단 57.8 →
        // 149.7ms).
        let attributes = runs.map(HwpRunDecorationLines.attributes)

        // 음영·실선 장식은 줄마다 색별 **한 경로**로 칠한다 — run마다 따로 칠하면 소수 좌표에서
        // 맞닿은 사각형 사이에 안티에일리어싱 이음매가 남는다(같은 색 두 사각형이 경계 픽셀을
        // 반씩 덮으면 그 열이 25% 옅다). 자간(#260)이 글자마다 kern·tracking 값을 달리해 라틴 글자열이
        // 글자 하나씩 run으로 갈리면서 이음매가 글자마다 생기게 됐다.
        // 줄 끝 글자의 장식은 그 글자의 자간 없는 전진량에서 끝난다 (`HwpRunDecorationLines.lineEndEdge`).
        let lineEnd = HwpRunDecorationLines.lineEndEdge(
            of: line, runs: runs, attributes: attributes, lineOrigin: origin
        )
        var shades = SolidFillBatch(lineEnd: lineEnd)
        for (run, runAttributes) in zip(runs, attributes) {
            collectShade(run, attributes: runAttributes, lineOrigin: origin, into: &shades)
        }
        shades.fill(in: ctx)
        if attributes.contains(where: { $0[HwpAttributedStringKey.memoAnchorStroke] != nil }) {
            drawMemoAnchorBrackets(
                of: runs, attributes: attributes, lineOrigin: origin, lineEnd: lineEnd, in: ctx
            )
        }

        let needsPerRunDrawing = attributes.contains { attributes in
            attributes[HwpAttributedStringKey.shadowColor] != nil
                || attributes[HwpAttributedStringKey.reliefStyle] != nil
                || attributes[HwpAttributedStringKey.glyphBaselineOffset] != nil
                || attributes[HwpAttributedStringKey.lineBreak] != nil
        }
        if needsPerRunDrawing {
            for (run, runAttributes) in zip(runs, attributes) {
                drawRun(run, attributes: runAttributes, origin: origin, in: ctx)
            }
        } else {
            CTLineDraw(line, ctx)
        }

        // 장식은 글리프가 아니라 **줄 원점**을 기준으로 그린다 — `drawRun`이
        // `glyphBaselineOffset`(글자 위치·첨자)으로 글리프만 옮겨도 선은 제자리다.
        // 한글.app도 글자 위치에서는 그렇다 (2026-09-09 실측: `hh:offset` 50으로
        // 글리프가 5pt 내려가도 취소선·아래 밑줄·위 밑줄이 모두 같은 y에 남았다).
        // 첨자만 예외이고 선마다 다르다 (2026-09-15 실측, #179): 취소선·글자 가운데
        // 밑줄은 첨자로 옮겨진 베이스라인을 따라가고(`scriptBaselineOffset`), 글자
        // 아래·위 밑줄은 첨자에도 제자리다. 위치·두께의 크기 기준은 각 함수 주석에.
        //
        // 밑줄(글자 아래·위·삽입)은 세 문서 갈래 모두 **줄 단위**다 (#187·#226) — 줄마다 한
        // 번 푼 기준이 그 줄 모든 밑줄의 자리·두께를 정한다. 한글 문서·한글 2007 호환
        // 문서는 줄 상자 높이(밑줄 가장자리가 상자 바닥·상단에 붙는다)와 줄 글자의 기본 크기
        // 최댓값(두께·선 모양 축척), MS 워드 호환 문서는 글꼴 줄 상자다. 둘 다 세로 배치가
        // 쓰는 상자와 같은 값이다 (`HwpDrawnTextLayout.underlineReference(of:endsParagraph:)`).
        // 키 큰 글자처럼 취급 개체 줄에서 밑줄이 개체 하단에 남는 것(공공누리 실물)도 이
        // 상자 바닥 규칙의 한 경우다 — 종전의 원점 되돌림(`underlineReturnDrop`)을 대신한다.
        // 취소선은 run마다 자기 크기·글꼴이라 아래에서 따로 푼다.
        let underlineReference = HwpDrawnTextLayout.underlineReference(
            of: line, endsParagraph: endsParagraph
        )
        let strikethroughFonts = HwpRunDecorationLines.msWordStrikethroughFonts(of: runs, attributes: attributes)
        // 점선·물결 같은 선 모양(#191)은 글자 모양 run(같은 `charShapeId`의 잇닿은 run)
        // 단위로 패턴을 편다 — 그 묶음의 첫 run만 span을 받고 나머지는 nil이다.
        let shapeSpans = HwpRunDecorationLines.lineShapeSpans(
            of: runs, attributes: attributes, lineOrigin: origin, lineEnd: lineEnd
        )
        // 칠하는 차례는 run마다 그리던 종전 순서(글자 모양 선 → 강조점 → 삽입 밑줄 → 탭 채움)를
        // 지킨다 — 실선을 줄 끝에 한꺼번에 칠하면 강조점·탭 채움 위를 덮는다.
        var solidLines = SolidFillBatch(lineEnd: lineEnd)
        for (index, run) in runs.enumerated() {
            let decoration = RunDecoration(
                run: run, attributes: attributes[index], lineOrigin: origin,
                reference: underlineReference, shapeSpan: shapeSpans[index]
            )
            // 밑줄은 CT 대신 항상 직접 (CT 밑줄은 폰트 지표 위치·두께라 실물과 갈린다)
            drawUnderlineIfNeeded(decoration, solidLines: &solidLines, in: ctx)
            drawAboveUnderlineIfNeeded(decoration, solidLines: &solidLines, in: ctx)
            drawStrikethroughIfNeeded(
                decoration, msWordFont: strikethroughFonts[index], solidLines: &solidLines, in: ctx
            )
        }
        solidLines.fill(in: ctx)
        var insertLines = SolidFillBatch(lineEnd: lineEnd)
        for (index, run) in runs.enumerated() {
            drawEmphasisIfNeeded(run, attributes: attributes[index], lineOrigin: origin, in: ctx)
            drawTrackInsertUnderlineIfNeeded(
                RunDecoration(
                    run: run, attributes: attributes[index], lineOrigin: origin,
                    reference: underlineReference, shapeSpan: nil
                ),
                solidLines: &insertLines, in: ctx
            )
        }
        insertLines.fill(in: ctx)
        for (run, runAttributes) in zip(runs, attributes) {
            drawTabLeaderIfNeeded(run, attributes: runAttributes, lineOrigin: origin, in: ctx)
        }
    }

    /// 장식 함수 하나가 run 하나를 그릴 때 나르는 값 — run과 그 속성 사전(줄마다 한 번 꺼낸 것),
    /// 줄 원점, 줄의 밑줄 기준, 선 모양 span(묶음의 첫 run만 값이 있다).
    struct RunDecoration {
        let run: CTRun
        let attributes: [NSAttributedString.Key: Any]
        let lineOrigin: CGPoint
        let reference: HwpDecorationLineGeometry.UnderlineReference
        let shapeSpan: CGRect?
    }

    /// 탭 전진 구간의 점선 리더 (legacy 목차 실물: 가운데점 '……' 연속)
    func drawTabLeaderIfNeeded(
        _ run: CTRun, attributes: [NSAttributedString.Key: Any], lineOrigin: CGPoint,
        in ctx: CGContext
    ) {
        // 그리는지는 조판과 함께 묻는다 — 점선만 있는 줄도 보이는 줄이다.
        guard let span = HwpTabLeader.span(of: run, attributes: attributes) else { return }
        let minX = lineOrigin.x + span.start
        let maxX = minX + span.width
        let color = attributes[kCTForegroundColorAttributeName as NSAttributedString.Key]
        setDecorationFillColor(color, in: ctx)
        // 실물 리더 실측 (legacy 목차): x-height 중간 높이
        let dotY = lineOrigin.y + span.fontSize * 0.16
        let (radius, spacing) = (span.radius, span.spacing)
        var x = minX + spacing / 2
        while x < maxX - radius {
            ctx.fillEllipse(in: CGRect(
                x: x - radius, y: dotY - radius,
                width: radius * 2, height: radius * 2
            ))
            x += spacing
        }
    }

    /// run 하나를 그림자/양각 설정과 함께 그린다
    func drawRun(
        _ run: CTRun, attributes: [NSAttributedString.Key: Any], origin: CGPoint, in ctx: CGContext
    ) {
        // 한 줄 끝(10) run은 줄 나눔만 하고 글리프는 그리지 않는다 (#146) — 한컴
        // 번들의 HY 계열 폰트는 U+000A에 잉크 있는 글리프(진행 폭 1em)를 가져,
        // 그대로 그리면 Shift+Enter 자리마다 조판 부호가 보인다. 장식은 조판이
        // 이미 떼어 냈으므로 (`HwpTextRunBuilder.appendLineBreak`) 글리프만 건너뛴다.
        guard attributes[HwpAttributedStringKey.lineBreak] == nil else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        // CTRunDraw는 run의 텍스트 매트릭스를 **적용하지 않는다** — 조판이 장평
        // (`faceScaleX`)과 기울임 근사를 CTFont 매트릭스로 싣고 CoreText가 그것을
        // run 텍스트 매트릭스로 옮겨 두는데, CTLineDraw는 그 매트릭스로 그리고
        // CTRunDraw는 컨텍스트의 텍스트 매트릭스를 그대로 쓴다. 안 맞추면 장평 95%
        // 줄이 이 경로에서만 5% 넓게 그려진다 (legacy 각주 실측: 잉크 +8.5%).
        // 텍스트 매트릭스는 그래픽 상태에 들지 않으므로 restoreGState가 되돌리지
        // 않는다 — 다음 CTLineDraw를 위해 직접 항등으로 돌린다.
        ctx.textMatrix = CTRunGetTextMatrix(run)
        defer { ctx.textMatrix = .identity }
        var origin = origin
        if let shift = (attributes[HwpAttributedStringKey.glyphBaselineOffset] as? NSNumber) {
            // 글자 위치 (표 33): 줄 배치는 그대로, 글리프만 세로 이동
            origin.y += CGFloat(shift.doubleValue)
        }
        if attributes[HwpAttributedStringKey.reliefStyle] is NSNumber {
            drawReliefRun(run, attributes: attributes, origin: origin, in: ctx)
            return
        }
        if let shadowColor = attributes[HwpAttributedStringKey.shadowColor] {
            // swiftlint:disable:next force_cast
            let shadow = shadowColor as! CGColor
            // setShadow는 base space 기준이라 오프셋 방향이 뒤틀린다
            // (라운드 8 실측: 왼쪽으로 출력) — 사본을 직접 그린다.
            // run은 kCTForegroundColorFromContext — 컨텍스트 fill 색.
            ctx.setFillColor(shadow)
            drawCopies(of: run, attributes: attributes, origin: origin, in: ctx)
            let face = attributes[kCTForegroundColorAttributeName as NSAttributedString.Key]
            // swiftlint:disable:next force_cast
            ctx.setFillColor(face.map { $0 as! CGColor } ?? CGColor(gray: 0, alpha: 1))
        }
        ctx.textPosition = origin
        CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
    }

    /// 본체 뒤의 사본들 — 텍스트 공간은 y-up이므로 시각적 아래(+dy)는 -y다.
    private func drawCopies(
        of run: CTRun, attributes: [NSAttributedString.Key: Any], origin: CGPoint, in ctx: CGContext
    ) {
        for offset in HwpGlyphAdornments.copyOffsets(of: attributes) {
            ctx.textPosition = CGPoint(x: origin.x + offset.dx, y: origin.y - offset.dy)
            CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
        }
    }

    /// 양각 (1)/음각 (2): 밝은/어두운 오프셋 사본 뒤 원래 색 글리프.
    /// run은 kCTForegroundColorFromContext라 컨텍스트 fill 색으로 그려진다.
    func drawReliefRun(
        _ run: CTRun,
        attributes: [NSAttributedString.Key: Any],
        origin: CGPoint,
        in ctx: CGContext
    ) {
        // 실물 (CharShapeProperty 라운드 2 재실측): 본체는 원래 글자색
        // (거의 검정)이고, 회색 고스트가 한쪽에 붙는다 (`HwpGlyphAdornments.copyOffsets`).
        ctx.setFillColor(CGColor(gray: 0.62, alpha: 1))
        drawCopies(of: run, attributes: attributes, origin: origin, in: ctx)
        let face = attributes[HwpAttributedStringKey.reliefFaceColor]
        setDecorationFillColor(face, in: ctx)
        ctx.textPosition = origin
        CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
    }

    /// 강조점: 글리프 위 가운데 작은 점 (공백 폭 글리프는 건너뜀)
    func drawEmphasisIfNeeded(
        _ run: CTRun, attributes: [NSAttributedString.Key: Any], lineOrigin: CGPoint,
        in ctx: CGContext
    ) {
        let dots = HwpGlyphAdornments.emphasisDots(of: run, attributes: attributes, lineOrigin: lineOrigin)
        guard !dots.isEmpty else { return }
        let color = attributes[kCTForegroundColorAttributeName as NSAttributedString.Key]
        setDecorationFillColor(color, in: ctx)
        for dot in dots {
            ctx.fillEllipse(in: dot)
        }
    }

    /// 변경 추적 삽입 밑줄 — 일반 '글자 아래' 밑줄과 **같은 자리·같은 두께**를 빨강으로
    /// 그린다 (#187 실측: 한글 문서 13개 글꼴·MS 워드 호환 문서 32개 글꼴 전부 삽입
    /// 밑줄 = 일반 밑줄). 종전(#176)의 전용 상수 −0.26em·0.064em은 `track-changes`
    /// 실물(MS 워드 호환 문서)의 함초롬돋움 값이었고, 그 값은 이제 호환 문서의 글꼴
    /// 지표 기하(`msWord`)가 낸다. 한글 2007 호환 문서에서도 일반 밑줄과 같은
    /// 고정 0.36pt 선이다 (#210 실측: 삽입 밑줄 −4.92pt = 일반 밑줄, 삭제선 +11.16pt ≒
    /// 일반 취소선 +11.04pt — 쪽이 0.8배로 줄어 글리프가 31.68pt로 찍힌 표본).
    /// 자리도 일반 밑줄처럼 **줄 단위**다 (#226 실측: 10pt 삽입 글자가 40pt 무장식 글자와 한
    /// 줄이면 −6.75pt·두께 1.5pt(40pt 몫), 40pt 문단 끝 글자와 한 줄이면 −6.15pt·10pt 두께,
    /// 같은 줄의 일반 밑줄과 같은 y — 0.8배 축소 쪽 좌표를 되돌린 값).
    func drawTrackInsertUnderlineIfNeeded(
        _ decoration: RunDecoration, solidLines: inout SolidFillBatch, in ctx: CGContext
    ) {
        guard let stroke = HwpRunDecorationLines.insertUnderline(
            of: decoration.attributes, reference: decoration.reference
        ) else { return }
        fillLine(
            decoration, stroke: stroke,
            color: decoration.attributes[HwpAttributedStringKey.trackInsertUnderline],
            solidLines: &solidLines, in: ctx
        )
    }

    /// 취소선 — 밑줄 종류 '글자 가운데'(표 35 값 2)와 변경 추적 삭제선도 이 선을
    /// 공유한다 (CT 미지원 — 항상 직접).
    ///
    /// 첨자 run에서는 **첨자로 옮겨진 베이스라인**(`scriptBaselineOffset`)을 기준으로
    /// 보통 글자 취소선 높이의 89/140배 위에 그린다 — 한글이 그렇게 그린다 (2026-09-15
    /// 실측 #179, 함초롬바탕·Apple SD 동일: 10pt 위 첨자 글리프가 4.32pt 올라간
    /// 표본에서 선은 원래 베이스라인 위 6.60pt = 4.32 + 2.28(장치 0.12pt 양자화,
    /// 첨자 단독 표본의 올림은 4.44), 아래 첨자가 1.20pt 내려가면 1.08pt = −1.20 + 2.28;
    /// 글자 가운데 밑줄도 같은 자리; 배율은 #258의 8~250pt 실측). 글자 위치(`hh:offset`)로 옮겨진 몫은 따라가지
    /// 않는다 — 첨자와 글자 위치를 함께 준 run에서도 선은 첨자 몫만 옮겨진 자리
    /// (위 첨자 + 위치 50에서 6.72pt)에 남는다. 종전에는 이동 없이 원래 베이스라인 위
    /// 0.35 × 축소 크기에 그려 위 첨자 글리프 아래·아래 첨자 글리프 위로 벗어났다.
    /// 변경 추적 삭제선도 같은 경로·같은 자리다 (#258 실측: 60~250pt 위·아래 첨자).
    ///
    /// 각주·미주 참조 번호는 첨자가 아니다 (#256) — 번호 글리프의 축소(0.75배)·올림(0.21 × 설정
    /// 크기)은 선이 따라가지 않고, 번호가 놓인 글자 모양의 자리·두께 그대로다 (한글 12.30 실측: 세
    /// 문서 갈래 × 10~80pt에서 번호 선 = 본문 선; 위 첨자 글자 모양 안의 번호는 그 첨자 선).
    /// 조판이 번호의 올림을 첨자 몫 키에 싣지 않고, 크기는 `strikethroughRunFontSize`가 무른다.
    ///
    /// 두께는 **첨자 축소 전 기본 크기**의 장치 단위 획이다 (#252) — 한글은 첨자 run의 선도
    /// 본문과 같은 폭으로 그린다 (같은 실측: 10pt 첨자 선 0.36pt = 본문과 같음, 축소 크기
    /// 6.36pt 기준이면 0.24pt; #252 실측: 기본 80pt 위·아래 첨자 run의 세 선 모두 26u = 3.12pt).
    ///
    /// 자리·두께의 크기는 세 문서 갈래 모두 run 글꼴 크기가 아니라 **글자 모양 기본 크기**
    /// (`decorationBaseFontSize`, 슬롯 상대 크기 무관)다 — 첨자 run의 자리는 거기에 한글
    /// 문서·한글 2007 호환 문서는 `scriptStrikethroughScale`(89/140, #258)을, MS 워드 호환 문서는
    /// `msWordScriptStrikethroughScale`(0.696, #248)을 곱하고 두께는 그대로 둔다 (갈래별 산식은
    /// `strikethroughLine`). 한글 문서 실측(#226): 기본 40pt·상대 크기 50% run의 취소선
    /// +14.04pt·1.56pt, 기본 20pt·상대 크기 50% 위 첨자는 옮겨진 베이스라인 위 4.44pt(20pt 몫).
    /// `msWordFont`는 MS 워드 호환 문서에서 이 run의 취소선 기준 글꼴(`msWordStrikethroughFonts`)
    /// — 한글 문서면 nil이고 글자 크기 비례로 그린다. 그 글꼴의 상자에 곱하는 크기도 같은 기본
    /// 크기다 (한글 실측: 한글 50%·라틴 100%로 갈린 글자 모양 run의 취소선이 한 줄, 자리는
    /// 첫 글리프 글꼴 × 40pt, 두께 1.56pt = 40pt의 획 13u). 슬롯마다 글꼴 크기가 달라
    /// CoreText가 쪼갠 run을 run 크기로 곱하면 한 글자 모양 안에서 취소선이 계단이 진다 (PR
    /// 리뷰).
    ///
    /// 한글 2007 호환 문서(#210)에서는 중심이 한글 문서와 같은 0.35 × 기준 크기이고
    /// 두께만 고정 0.36pt다 — 갈래 판정은 `strikethroughLine`에 있다.
    func drawStrikethroughIfNeeded(
        _ decoration: RunDecoration,
        msWordFont: CTFont?,
        solidLines: inout SolidFillBatch,
        in ctx: CGContext
    ) {
        let attributes = decoration.attributes
        // 한글 문서에서는 글꼴 지표가 아니라 글자 크기에 비례해 그린다 (#136 실측) —
        // 폰트의 x-height 절반은 라틴 취소선 위치라 한글 글리프에서 낮게 보였다.
        // MS 워드 호환 문서(#187)에서는 run 자신의 글꼴 지표(줄 상자 베이스라인 높이 × 0.23, #257)다 —
        // 밑줄과 달리 줄 단위가 아니라 run 단위이고, 두께는 두 갈래 모두 글자 모양 기본
        // 크기의 장치 단위 획이다 (#176·#252 실측: 5~100pt에서 밑줄·취소선이 같은 폭). 변경 추적 삭제선도
        // 같은 경로다 (`track-changes` 실물의 +0.29em = 함초롬돋움의 호환 문서 값).
        guard let stroke = HwpRunDecorationLines.strikethrough(of: attributes, msWordFont: msWordFont)
        else { return }
        fillLine(
            decoration, stroke: stroke,
            color: attributes[HwpAttributedStringKey.strikethroughColor]
                ?? attributes[kCTForegroundColorAttributeName as NSAttributedString.Key],
            solidLines: &solidLines, in: ctx
        )
    }

    /// CTRunDraw 경로에서 밑줄 '글자 아래'를 직접 그린다 (CTLineDraw만 밑줄을 지원).
    ///
    /// **줄 단위다** (#226): 선의 위 가장자리가 그 줄 상자의 바닥(베이스라인 아래 0.15 × 줄
    /// 상자 높이)에 붙고, 두께는 줄 글자의 기본 크기 최댓값의 장치 단위 획이다 (#252) — 한
    /// 크기만 있는 줄이면 중심 약 −0.17em(10pt −1.68pt; #176 실측 — 네 글꼴·13개 크기). 폰트
    /// `underlinePosition`(−0.075em)은 한글 글리프 잉크를 관통하므로 쓰지 않는다. 같은
    /// 줄의 40pt 무장식 글자·문단 끝 글자·한 줄 끝·책갈피·글자처럼 취급 개체가 줄 상자를
    /// 키우면 10pt 밑줄도 그 상자 바닥으로 내려간다 (한글 12.30 실측: −6.12~−6.84pt). 키 큰
    /// 개체 줄에서 밑줄이 개체 하단에 남는 것(공공누리 실물)도 이 규칙이다 — 개체가 상자를
    /// 정한 줄의 상자 바닥이 곧 개체 바깥 상자(개체 + 바깥 여백)의 아랫변이라 종전의 원점
    /// 되돌림이 따로 필요 없다 (그
    /// 되돌림은 상자 바닥 몫을 run 크기 × 0.17에 한 번 더 더해 10pt 글자에서 1.5pt 낮았다).
    ///
    /// 크기는 **첨자로 줄기 전 기본 크기**이고 첨자 이동은 따라가지 않는다 — 위쪽 밑줄과
    /// 같은 규칙이다 (2026-09-15 실측 #179: 10pt 위/아래 첨자 run의 밑줄이 둘 다 원래
    /// 베이스라인 아래 1.68pt = 10pt의 0.17배, 두께 0.36pt에 남는다; 글자 위치 50을 함께
    /// 줘도 같은 자리. #226: 기본 40pt 위 첨자 run이 든 줄은 40pt 상자·두께).
    ///
    /// MS 워드 호환 문서(#187)에서는 줄 상자(`reference.msWordLineBox`)로 줄 전체가 한 자리·한
    /// 두께이고, 한글 2007 호환 문서(#210)에서는 같은 상자 바닥에 위 가장자리를 맞춘 고정
    /// 0.36pt 선이다 — `HwpDecorationLineGeometry`·`underlineBelowLine` 참조.
    func drawUnderlineIfNeeded(
        _ decoration: RunDecoration, solidLines: inout SolidFillBatch, in ctx: CGContext
    ) {
        fillUnderline(decoration, placement: .underlineBelow, solidLines: &solidLines, in: ctx)
    }

    /// 밑줄 '글자 위'(표 33 값 3) — 선의 아래 가장자리가 줄 상자의 **상단**(베이스라인 위
    /// 0.85 × 줄 상자 높이)에 붙는다. 한 크기만 있는 줄이면 중심 +0.87em (#136 실측).
    /// 아래 밑줄과 같은 줄 단위 규칙이다 (#226 실측: 10pt 위 밑줄이 40pt 문단 끝 글자·한 줄
    /// 끝·책갈피·그림·표와 한 줄이면 +34.20pt·0.36pt, 40pt 무장식 글자와 한 줄이면 두께 기준도
    /// 40pt라 +34.68pt·1.56pt, 바깥 여백 위 7pt를 준 20pt 그림(상자 30pt) 줄은 +25.68pt — 개체가
    /// 상자를 정한 줄에서는 개체 바깥 상자(개체 + 바깥 여백)의 윗변에 붙는다).
    ///
    /// 크기는 **첨자로 줄기 전 기본 크기**이고 첨자 이동도 따라가지 않는다. 한글은 첨자
    /// run에서 이 선을 기본 크기·원래 베이스라인에 그린다 (2026-09-09 실측: 9.96 → 6.36pt로
    /// 줄어든 첨자 글리프에서도 선이 원래 베이스라인 위 8.76pt = 10pt의 0.87배 자리에
    /// 그대로 남는다; 2026-09-15 #179 실측에서 아래 첨자·글자 위치 동반도 같다). 같은 줄의
    /// 취소선만 첨자로 옮겨진 베이스라인 + 줄어든 높이를 따르므로
    /// (`drawStrikethroughIfNeeded`) 기준이 다르다.
    ///
    /// MS 워드 호환 문서(#187)에서는 아래쪽 밑줄과 같은 줄 상자의 `ascent` 위에 같은
    /// 두께로 놓인다 (한글 실측: 함초롬 무장식 run 뒤 Apple SD 위 밑줄 run이 함초롬
    /// 자리 +1.0991em). 한글 2007 호환 문서(#210)에서는 같은 상자 상단에 아래 가장자리를
    /// 맞춘 고정 0.36pt 선이다.
    func drawAboveUnderlineIfNeeded(
        _ decoration: RunDecoration, solidLines: inout SolidFillBatch, in ctx: CGContext
    ) {
        fillUnderline(decoration, placement: .underlineAbove, solidLines: &solidLines, in: ctx)
    }

    /// 밑줄 한 줄 — 자리·두께는 `placement`(글자 아래·위)와 줄의 기준 `reference`에서 푼다
    /// (`underlineBelowLine`·`underlineAboveLine`). 색은 글자 모양의 밑줄 색, 없으면 글자 색.
    /// 모양은 `underlineShape`(글자 아래·위 공용, 없으면 실선)이고 축척은
    /// `underlineShapeScale`, 여러 줄 띠·물결 자리는 `underlineShapePlacement`다 (MS 워드 호환
    /// 문서는 두 밑줄 모두 취소선처럼 단선 중심에 가운데, #244).
    private func fillUnderline(
        _ decoration: RunDecoration,
        placement: HwpLineShapeGeometry.Placement,
        solidLines: inout SolidFillBatch,
        in ctx: CGContext
    ) {
        let attributes = decoration.attributes
        guard let stroke = HwpRunDecorationLines.underline(
            placement, of: attributes, reference: decoration.reference
        ) else { return }
        fillLine(
            decoration, stroke: stroke,
            color: attributes[HwpAttributedStringKey.underlineColor]
                ?? attributes[kCTForegroundColorAttributeName as NSAttributedString.Key],
            solidLines: &solidLines, in: ctx
        )
    }

    /// 장식선 한 줄 — 원점은 줄 원점에 첨자 이동(`stroke.baselineShift` — 취소선만)을 더한 자리이고, `line.center`는 그
    /// 기준 세로 위치 (양수 = 위), `line.thickness`는 두께 (pt). 실선은 run 폭의 사각형을 중심 기준으로 위아래 반씩
    /// 나눠 채우고, 그 밖의 모양(#191)은 `fillShapedLine`이 글자 모양 run의 폭에 경로를 편다.
    func fillLine(
        _ decoration: RunDecoration,
        stroke: HwpRunDecorationLines.Stroke,
        color: Any?,
        solidLines: inout SolidFillBatch,
        in ctx: CGContext
    ) {
        let line = stroke.line
        let lineOrigin = CGPoint(
            x: decoration.lineOrigin.x, y: decoration.lineOrigin.y + stroke.baselineShift
        )
        guard stroke.shape != .line else {
            // 실선은 줄의 색별 경로에 모아 한 번에 칠한다 (`SolidFillBatch` — 이음매 없음).
            let bounds = HwpRunDecorationLines.runBounds(of: decoration.run, lineOrigin: lineOrigin)
            solidLines.add(CGRect(
                x: bounds.minX,
                y: lineOrigin.y + line.center - line.thickness / 2,
                width: bounds.width,
                height: line.thickness
            ), color: color)
            return
        }
        setDecorationFillColor(color, in: ctx)
        fillShapedLine(stroke, lineOrigin: lineOrigin, span: decoration.shapeSpan, in: ctx)
    }

    func setDecorationFillColor(_ color: Any?, in ctx: CGContext) {
        if let color {
            ctx.setFillColor(color as! CGColor) // swiftlint:disable:this force_cast
        } else {
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        }
    }
}
