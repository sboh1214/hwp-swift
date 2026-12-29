import CoreGraphics
import Foundation

public enum HwpHitResult: Sendable, Hashable {
    case text(blockIndex: Int, characterIndex: Int?)
    case hyperlink(url: String, blockIndex: Int)
    case image(blockIndex: Int)
    case shape(blockIndex: Int)
    case table(blockIndex: Int, row: Int, col: Int)
    case footnote(blockIndex: Int, number: Int)
    case placeholder(blockIndex: Int, kind: HwpBlockKind)
}

public struct HwpHitTester {
    /// 글과 폭을 받아, 이미 조판해 둔 줄이 있으면 그 줄과 줄을 놓은 원점을 돌려준다.
    var laidOutLines: (NSAttributedString, CGFloat) -> (lines: [HwpDrawnLine], origin: CGPoint)? = { _, _ in nil }

    /// 거짓이면 컨테이너의 글은 보지 않고 개체와 칠만 본다.
    var seesText = true

    public init() {}

    public func hit(page: HwpPage, point: CGPoint) -> HwpHitResult? {
        // 위→아래 순으로 히트: 페인트 순서를 뒤집어 훑되, 반환 blockIndex는
        // 논리 배열 위치 그대로다 (선택 좌표와 정합). 프레임 위 글자 claim은 곧바로 답하지
        // 않고 들고 내려가 아래 블록의 답이 링크인지 본다 (`BlockAnswer.yielding`, #233).
        var yielding: HwpHitResult?
        // 캡션이 답하면 그 위에 그린 블록을 넓게 다시 본다 (`hitOverCaption`) — `aboveEnd`는 아직 다시 보지
        // 않은 블록의 끝이고 `settled`는 그 위에서 정해진 `yielding`이다.
        let blocks = AnyHwpBlock.paintOrdered(page.blocks)
        var aboveEnd = blocks.endIndex
        var settled: HwpHitResult?
        // 아무것도 칠하지 않은 블록(빈 칸이나 글의 빈 자리)의 답. 그 뒤에서 캡션이 답하면 버린다.
        var clearCell: HwpHitResult?
        // 이 점까지 그릴 수 있는 캡션이 있는 첫 블록의 자리. 겹친 블록마다 다시 찾지 않는다.
        lazy var firstCaption = blocks.firstIndex {
            $0.block.drawsCaption && hitEligibleFrame(for: $0.block).contains(point)
        } ?? blocks.endIndex
        for (position, (index, block)) in blocks.enumerated().reversed() {
            guard let answer = blockHit(
                block, index: index, at: point,
                isOverCaption: block.kind.holdsText && block.frame.contains(point) && firstCaption < position
            ) else { continue }
            if answer.isInCaption {
                switch hitOverCaption(blocks[(position + 1) ..< aboveEnd], under: settled, at: point) {
                case let .final(result, _)?:
                    return result
                case let .yielding(claim, _)?:
                    yielding = claim
                case nil, .clear?:
                    yielding = nil
                }
                aboveEnd = position
            }
            switch answer {
            case let .clear(claim):
                clearCell = clearCell ?? Self.resolve(claim, under: yielding)
            case .yielding(_, inCaption: false) where clearCell != nil:
                continue
            case let .yielding(claim, inCaption):
                yielding = yielding ?? claim
                guard inCaption else { continue }
                settled = yielding
                // 캡션의 솟은 글자가 빈 칸에 있거나 그 뒤로 비친다.
                guard clearCell != nil || block.kind == .table && block.frame.contains(point) else { continue }
                clearCell = yielding
            case let .final(result, inCaption):
                return (inCaption ? nil : clearCell) ?? Self.resolve(result, under: yielding)
            }
            if clearCell != nil {
                guard position > firstCaption else { return clearCell }
            }
        }
        return clearCell ?? yielding
    }

    /// 블록 하나의 판정 — nil이면 이 블록은 그 점을 갖지 않아 아래 블록으로 내려간다.
    /// `isOverCaption`은 그 점의 아래에 캡션이 놓였는가다.
    func blockHit(
        _ block: AnyHwpBlock, index: Int, at point: CGPoint, isOverCaption: Bool
    ) -> BlockAnswer? {
        if !block.frame.contains(point) {
            // frame 밖에도 그려지는 가시 영역이 있으면 기각 전에 링크 rect와 **칠**로
            // 확인한다 — 페인트가 그린 링크는 눌려야 하고(#4, #94), 그려진 글자·자손은
            // 링크가 없어도 그 블록이 claim한다 (R53).
            guard hitEligibleFrame(for: block).contains(point) else { return nil }
            let layers = containerLayerHit(block: block, point: point)
            // 캡션의 솟은 글자뿐이면 글자 claim처럼 앞 블록의 링크에 양보한다.
            if case let .raised(url) = layers {
                return raisedClaim(url, of: block, index: index, at: point)
            }
            // 각주는 가림까지 살려 판정한다 — `.occluded`를 nil로 접어 아래
            // 블록으로 내려가면 그 개체 밑에 숨은 링크가 열린다 (R45 #3).
            if case let .footnote(footnote) = block.payload {
                switch layers {
                case let .found(url, inCaption):
                    return .final(.hyperlink(url: url, blockIndex: index), inCaption: inCaption)
                case .occluded(inCaption: true):
                    return .final(ownHit(for: block, index: index, at: point), inCaption: true)
                case .occluded, .raisedCellText:
                    return footnoteClaim(footnote, of: block, index: index, at: point)
                case .miss, .raised:
                    // 자격 영역은 bounding box라 투명한 틈까지 든다 — 그 틈은
                    // 아래 블록 몫이지만 **칠해진 자손 위**라면 각주가 claim
                    // 한다 (R53). `containerHit`은 링크와 불투명 채움만 알아
                    // 링크 없는 문단·안 채운 셀에 `.miss`를 주는데, 그대로
                    // 통과시키면 보이는 각주 글자를 눌렀는데 아래 본문의 무관한
                    // 링크가 열린다 — frame **안**에서 같은 텍스트가
                    // `.footnote`가 되는 것과 답이 같아야 한다.
                    guard paintsContent(
                        footnote, origin: block.frame.origin, at: point
                    ) else { return nil }
                    return footnoteClaim(footnote, of: block, index: index, at: point)
                }
            }
            if let url = hyperlinkURL(for: block, layers: layers, at: point) {
                return .final(.hyperlink(url: url, blockIndex: index), inCaption: layers.isInCaption)
            }
            // 표의 **칸막이**는 프레임 밖도 claim한다 — 셀 테두리는 모서리에 중심을 둬 바깥
            // 절반이 표 프레임 밖이고(#191), 그 선 위의 탭이 그냥 내려가면 위 문단의 링크가
            // 열린다 (R54 `자격 ⊇ 칠`). 프레임 밖으로 넘친 자식 개체(그림·도형·글상자)의
            // 가림(`containerLayerHit`의 `.occluded`)과 글상자 블록 자신의 테두리 바깥 절반은
            // 표 캡션을 덮을 때만 claim한다 (`hitOverCaption`) — 각주 갈래(R45 #3)와 비대칭인 기존
            // 격차로 #191 밖이다 (R60·R63은 **이 블록의** 링크 폴백을 막는 근거이지 아래 블록 링크가
            // 열려도 된다는 뜻이 아니다).
            if tableBorderPaints(block, at: point) {
                return .final(ownHit(for: block, index: index, at: point), inCaption: layers.isInCaption)
            }
            // 표 캡션은 프레임 밖에서도 칠한 자리를 갖는다 — 캡션 폭보다 넓은 그림이 표 밖의 본문을
            // 덮을 수 있다. 같은 표의 다른 글이 그 캡션을 덮었어도 그렇다.
            if case .occluded = layers, layers.isInCaption || nestedCaptionPaints(in: block, at: point) {
                return .final(ownHit(for: block, index: index, at: point), inCaption: true)
            }
            // 프레임 밖이라도 **이 블록의 글자가 칠해진 자리**면 링크가 없어도 이 블록이
            // claim한다 (R53의 텍스트 축, #200 리뷰 2차): slight-overflow·글자 위치로
            // 프레임 밖에 그려진 전경 글자 위의 탭이 그냥 내려가면 그 밑에 숨은 뒤
            // 블록의 링크가 열린다 — 프레임 **안**에서 같은 글자가 `.text`가 되는 것과
            // 답이 같아야 한다. 판정은 `textPaints`(줄 상자·옮겨진 밴드)라 자격 영역의
            // 빈 띠는 종전대로 아래 블록 몫이다. 프레임 **위**로 솟은 글자는 앞 블록의 링크 줄
            // 띠에 진다 (`textClaim`, #233).
            guard let plain = HwpBlockContentWalker.plainText(of: block),
                  Self.mayPaintOutsideFrame(plain, frame: block.frame, at: point),
                  textPaints(plain, in: block.frame, at: point)
            else { return nil }
            return textClaim(ownHit(for: block, index: index, at: point), of: block, at: point)
        }
        let layers = containerLayerHit(block: block, point: point)
        var isCaption = false
        if case let .textbox(textbox) = block.payload {
            isCaption = !textbox.paintsBackground
        }
        // 빈 칸이나 각주나 캡션에 든 캡션의 솟은 글자도 같다. 표를 감싼 링크는 표의 자리 전체의 것이다.
        if case let .raised(url) = layers, isCaption || block.kind == .table || block.kind == .footnote,
           url != nil || blockLevelURL(for: block, at: point) == nil
        {
            return raisedClaim(url, of: block, index: index, at: point)
        }
        if let url = hyperlinkURL(for: block, layers: layers, at: point) {
            return .final(
                .hyperlink(url: url, blockIndex: index), inCaption: isCaption || layers.isInCaption
            )
        }
        // 바탕이 없는 글상자(표 캡션)는 글과 개체가 있는 자리만 갖는다 — 빈 자리는 비치는 아래
        // 블록 몫이다.
        if isCaption {
            guard case .occluded = layers else { return nil }
        }
        let claim = ownHit(for: block, index: index, at: point)
        return isUnpainted(block, layers: layers, at: point, isOverCaption: isOverCaption)
            ? .clear(claim) : .final(claim, inCaption: layers.isInCaption)
    }

    /// 캡션의 솟은 글자(`LayerHit.raised`)의 claim.
    private func raisedClaim(
        _ url: String?, of block: AnyHwpBlock, index: Int, at point: CGPoint
    ) -> BlockAnswer {
        .yielding(
            url.map { .hyperlink(url: $0, blockIndex: index) } ?? ownHit(for: block, index: index, at: point),
            inCaption: true
        )
    }

    /// 페이지 좌표의 점을 페이로드 자신의 좌표계로 옮긴다 — `ContentLayer`의
    /// 커버리지 판정이 페이로드 rect 기준이라 walker가 준 페이지 rect로 되돌린다.
    static func payloadPoint(
        _ point: CGPoint, page: CGRect, payload: CGRect
    ) -> CGPoint {
        CGPoint(
            x: point.x - page.minX + payload.minX,
            y: point.y - page.minY + payload.minY
        )
    }

    /// 개체 층을 **페인트 역순**(위→아래)으로 훑는다. 글상자는 그 안도 같은
    /// 컨테이너 규약으로 재귀한다 — 글상자 안 전경 그림·도형이 그 글상자 문단
    /// **뒤에** 그려지므로 (`textboxCommands`) 안쪽 링크를 덮을 수 있다 (R43 #4).
    private func layerHit(
        _ layers: [HwpBlockContentWalker.ContentLayer],
        wrappedBy paragraphs: [HwpLaidOutParagraph],
        at point: CGPoint
    ) -> LayerHit {
        var raised = LayerHit.miss
        for layer in layers.reversed() {
            let hit = layerHit(layer, wrappedBy: paragraphs, under: raised, at: point)
            switch hit {
            case .found:
                return hit.under(raised)
            case .occluded:
                guard isRaisedCellText(layer, at: point) else { return hit }
                raised = .raisedCellText(inCaption: hit.isInCaption)
            case .miss, .raised, .raisedCellText:
                raised = hit
            }
        }
        return raised
    }

    /// 층 하나와 그 위에서 솟은 글자(`raised`)까지 본 답.
    private func layerHit(
        _ layer: HwpBlockContentWalker.ContentLayer,
        wrappedBy paragraphs: [HwpLaidOutParagraph], under raised: LayerHit,
        at point: CGPoint
    ) -> LayerHit {
        // 안쪽부터 본다 (위에 그려진 것이 이긴다). 자손이 가렸다고 바로
        // 반환하지 않고 미뤄, 이 층을 **감싼** 링크를
        // 먼저 확인한다 — 채운 셀을 가진 표나 자손이 가린 글상자를 `%hlk`가
        // 감싸면 그 링크가 열려야 한다 (R50 #2).
        let inner: LayerHit
        var isCaption = false
        switch layer {
        case let .nestedTable(nested):
            inner = tableHit(nested.table, at: CGPoint(
                x: point.x - nested.rect.minX, y: point.y - nested.rect.minY
            ))
        case let .textbox(textbox):
            isCaption = !textbox.textbox.paintsBackground
            inner = containerHit(
                paragraphs: textbox.textbox.paragraphs,
                images: textbox.textbox.images,
                shapes: textbox.textbox.shapes,
                textboxes: [], nestedTables: [],
                isCaption: isCaption,
                at: CGPoint(
                    x: point.x - textbox.rect.minX,
                    y: point.y - textbox.rect.minY
                )
            )
        case .image, .shape:
            inner = .miss
        }
        if case .found = inner {
            return inner
        }
        // **감싼 링크는 개체 rect 전체의 것**이다 (R60) — 방출이 그 rect로
        // 내므로 속 빈 도형의 안쪽처럼 칠하지 않은 자리도 이 개체의 링크다.
        // 반대로 **rect 밖은 아니다** (R62): 자손이 부모를 넘어 그려 `.occluded`
        // 를 돌려줘도 방출은 부모 rect까지만 링크를 내므로, 그 밖에서 부모
        // URL을 열면 paint list에 없는 링크가 된다. 자손 순회는 그대로 무제한.
        // 구제 대상은 `controlIndex` 가 일치하는 링크뿐이라 (R49/R50 #1) 옆의
        // 다른 링크를 덮었을 뿐인 경우는 여전히 살아나지 않는다.
        if layer.rect.contains(point),
           let url = layer.wrapperURL ?? HwpDrawnTextLayout.wrapperHyperlinkURL(
               in: paragraphs,
               paragraphId: layer.paragraphId,
               controlIndex: layer.linkIndex
           )
        {
            return .found(url, inCaption: isCaption)
        }
        switch inner {
        case .occluded, .raisedCellText: return inner.under(raised)
        case .found, .raised, .miss: break
        }
        // 링크가 없으면 종전대로 **칠한 자리만** 가림으로 접는다 (R54 ①) —
        // 투명한 안쪽은 아래 블록 몫이다.
        let seen = inner.under(raised)
        return layer.paints(point) ? LayerHit.occluded(inCaption: isCaption).under(seen) : seen
    }

    /// 필드 스팬 하이퍼링크(%hlk)를 링크 텍스트의 링크 rect(줄 클릭 띠)에서만 히트한다 —
    /// 앞뒤 평문·다중 링크가 첫 URL로 뭉개지지 않는다 (#2). 필드 속성이 있는
    /// 블록은 링크 밖에서 nil (블록/컨테이너 폴백 금지); 없으면 종전 폴백.
    /// `overhang`은 블록의 줄이 프레임 밖으로 더 나간 만큼이다 (`textPaints`).
    func hyperlinkURL(
        for block: AnyHwpBlock, layers: LayerHit, at point: CGPoint, overhang: CGSize = .zero
    ) -> String? {
        // 컨테이너는 층이 겹치므로 히트가 **페인트 역순**이어야 한다. 아래 walkText
        // 스캔은 페인트 **정순**이라 덮인 스팬 링크를 먼저 잡아 층 인식 조회에 닿지도
        // 못한다 (R42 #1). **각주 전용이 아니다** (R64): 표 셀·글상자도 같은 층을
        // 가지므로 payload가 있는 컨테이너 셋을 모두 그 조회 한 곳에 맡긴다 — 안쪽
        // `spanAwareHyperlinkURL`이 문단마다 스팬 우선 규칙을 그대로 지키고,
        // 블록-레벨 폴백의 게이트(R61)가 스팬 있는 블록의 전체-rect 폴백도 막는다.
        // payload가 없는 조각 블록(`.text`·분할된 표/글상자 — 현재 파지네이터가 내는 것은
        // 수식 `.textbox`뿐)은 그대로 스캔을 탄다.
        switch block.payload {
        case .footnote, .table, .textbox:
            // 층 조회가 **먼저** 이기고, 실패했을 때만 블록-레벨 계약으로 떨어진다 (R59).
            return layers.url ?? blockLevelURL(for: block, at: point)
        default:
            break
        }
        var hasFieldSpans = false
        var fieldURL: String?
        HwpBlockContentWalker.walkText(block: block) { attributed, rect, _ in
            let regions = HwpDrawnTextLayout.hyperlinkRegions(
                attributedString: attributed, origin: rect.origin, lineWidth: rect.width
            )
            if !regions.isEmpty {
                hasFieldSpans = true
            }
            if fieldURL == nil {
                fieldURL = regions.first { $0.rect.contains(point) }?.url
            }
        }
        if let fieldURL {
            return fieldURL
        }
        if hasFieldSpans {
            // 블록 자체(전체-rect)의 폴백만 금지한다 — 컨테이너 문단은 문단
            // 단위 span-aware 순회가 스팬 문단의 rect 폴백을 각자 차단하므로,
            // 스팬 없는 이웃 문단의 폴백 링크는 여전히 히트된다 (R38 #4).
            // 셀 글상자 전용 통로 (R31 #1) 는 필요 없어졌다 — containerHit이
            // 컨테이너를 재귀로 훑는다. 되살리면 가림 (`.occluded`) 으로 nil이 된
            // 지점에서 덮인 링크가 다시 열린다 (R43).
            return layers.url
        }
        // 컨테이너도 **안쪽이 먼저**다 (R62) — 블록 링크를 앞에 두면 셀·글상자 문단의
        // 링크가 프레임 전체 URL에 뭉개져 방출된 적 없는 URL이 열린다.
        return layers.url ?? blockLevelURL(for: block, at: point, overhang: overhang)
    }

    /// 블록 프레임 전체에 걸리는 링크 — **방출과 같은 게이트**를 통과할 때만 (R61/R62).
    ///
    /// 방출은 안쪽(문단·감싼 개체) 링크를 하나라도 내면 블록 링크를 내지 않는다
    /// (`appendHyperlinkCommands`의 `!emitted`). 히트가 그때도 폴백하면 paint list에
    /// 없는 URL이 열린다 — 각주뿐 아니라 표·글상자도 같은 계약이다.
    ///
    /// 게이트는 **영역이기도 하다** (R63): 방출은 이 폴백을 `block.frame`으로만 내는데
    /// 컨테이너 자격은 넘쳐 그린 자손까지 넓으므로 (R62), 그 띠에서 폴백하면 방출된 적
    /// 없는 URL이 열린다. `.text`의 넘침 띠는 반대다 — 거기 넘친 것은 다른 개체가 아니라
    /// **블록 자신의 글자**라 그 링크가 열려야 한다 (#4).
    ///
    /// 그래서 `.text`는 프레임 **밖**에서 "정말 그 글자가 거기 칠해졌는가"를 확인하고
    /// 폴백한다 (#197 리뷰). 자격 영역은 가로 넘침뿐 아니라 세로로도 넓으므로
    /// (글자 위치가 옮긴 글리프 + 캐시보다 큰 대체 폰트 여유, `hitEligibleFrame`),
    /// 위치를 안 보면 **빈 띠에서 이웃 블록의 링크가 열린다** — 실측: 10pt 링크 블록을
    /// y=100·116에 두면 위쪽 글자 위 y=107 탭이 아래쪽 URL을 열었다. 프레임 **안**은
    /// 종전대로 조판 없이 통과시킨다 (R55의 탭당 framesetting 방지).
    private func blockLevelURL(
        for block: AnyHwpBlock, at point: CGPoint, overhang: CGSize = .zero
    ) -> String? {
        let hasInnerLink: Bool
        switch block.payload {
        case let .footnote(footnote): hasInnerLink = footnote.hasHyperlink
        case let .table(table): hasInnerLink = table.hasHyperlink
        // 표 캡션을 감싼 링크는 안의 링크와 함께 낸다 — 칸에 든 표의 캡션과 같다.
        case let .textbox(textbox): hasInnerLink = textbox.paintsBackground && textbox.hasHyperlink
        default: return nonContainerBlockLevelURL(for: block, at: point, overhang: overhang)
        }
        guard block.frame.contains(point) else { return nil }
        return hasInnerLink ? nil : block.hyperlinkURL
    }

    /// 컨테이너가 **아닌** 블록(`.text`·`.image`·`.shape`·payload 없는 것 전부)의 폴백.
    ///
    /// 프레임 안은 종전대로 통과시키고, **밖**에서는 방출 영역과 맞춘다 — 블록-레벨 링크의
    /// 방출은 `HwpPaintListBuilder`가 `.hyperlink(rect: block.frame, …)` 하나로만 내므로
    /// (R63) 프레임 밖에서 그대로 폴백하면 paint list에 없는 URL이 열린다. 자격 영역은
    /// 그보다 넓다: `.text`는 가로 넘침과 글자 위치가 옮긴 글리프 때문에, 그 밖은
    /// 테두리 stroke 띠 때문에 (`paintedRects`).
    ///
    /// 그래서 텍스트로 그려지는 블록(`HwpBlockContentWalker.plainText` — 자격·방출과 같은
    /// 술어)만 **실제로 그 자리에 글자가 칠해졌는지**(`textPaints`)를 보고 폴백한다 — 거기
    /// 넘친 것은 다른 개체가 아니라 블록 자신의 글자이기 때문이다 (#4). 글자가 없는 종류는
    /// 프레임에서 멈춘다.
    private func nonContainerBlockLevelURL(
        for block: AnyHwpBlock, at point: CGPoint, overhang: CGSize
    ) -> String? {
        guard let url = block.hyperlinkURL else { return nil }
        guard !block.frame.contains(point) else { return url }
        guard let attributed = HwpBlockContentWalker.plainText(of: block) else { return nil }
        return textPaints(attributed, in: block.frame, at: point, overhang: overhang) ? url : nil
    }

    /// 표 블록의 셀 칠(채움 ∪ 칸막이, 중첩 표 포함 — `HwpTableFrame.paints`)이 페이지 좌표 점을
    /// 덮는가. 프레임 밖 판정에서는 셀 채움이 프레임 안이라 칸막이 띠만 남는다.
    private func tableBorderPaints(_ block: AnyHwpBlock, at point: CGPoint) -> Bool {
        guard case let .table(tableFrame) = block.payload else { return false }
        return tableFrame.paints(
            CGPoint(x: point.x - block.frame.minX, y: point.y - block.frame.minY)
        )
    }

    /// 표의 칸이나 각주에 든 안쪽 표의 캡션이 점을 칠했는가. 다른 내용에 덮였어도 그렇다.
    private func nestedCaptionPaints(in block: AnyHwpBlock, at point: CGPoint) -> Bool {
        let local = CGPoint(x: point.x - block.frame.minX, y: point.y - block.frame.minY)
        return switch block.payload {
        case let .table(table):
            table.rows.lazy.flatMap(\.cells).contains { nestedCaptionPaints(in: $0.nestedTables, at: local) }
        case let .footnote(footnote):
            nestedCaptionPaints(in: footnote.nestedTables, at: local)
        default:
            false
        }
    }

    /// 칸이나 각주에 든 안쪽 표의 캡션이 점을 칠했는가.
    private func nestedCaptionPaints(in tables: [HwpNestedTableFrame], at point: CGPoint) -> Bool {
        tables.contains { nested in
            // 캡션의 링크를 칸의 글이 가렸을 수 있으므로, 링크가 열리는지가 아니라 칠했는지를 본다.
            if let caption = nested.caption, paintsContent(of: caption.textbox, at: CGPoint(
                x: point.x - caption.rect.minX, y: point.y - caption.rect.minY
            )) {
                return true
            }
            let local = CGPoint(x: point.x - nested.rect.minX, y: point.y - nested.rect.minY)
            return nested.table.rows.lazy.flatMap(\.cells)
                .contains { nestedCaptionPaints(in: $0.nestedTables, at: local) }
        }
    }

    /// 점이 든 셀의 (행, 열) — 칸 밖으로 넘친 안쪽 캡션이 점을 칠했으면 거기에 내용을 마지막에 그린 셀이다. 셀 안이 아니면 그 점을 제 변으로 칠한 셀(테두리 띠, 그 셀 안 중첩 표의
    /// 칠 포함 — `paintsWithOwnEdges`; 이은 실선의 사슬 띠로 고르면 바깥 테두리 위 점이 사슬 첫 칸으로
    /// 간다, #246), 그것도 없으면 칠한 셀(claim 판정 `HwpTableFrame.paints`와 같은 분해), 표
    /// 밖이면 거기에 내용을 마지막에 그린 셀, 그것도 없으면 (0, 0).
    func tableGridPosition(block: AnyHwpBlock, point: CGPoint) -> (row: Int, col: Int) {
        guard case let .table(tableFrame) = block.payload else { return (0, 0) }
        let localPoint = CGPoint(
            x: point.x - block.frame.minX,
            y: point.y - block.frame.minY
        )
        let cells = tableFrame.rows.flatMap(\.cells)
        if cells.contains(where: { nestedCaptionPaints(in: $0.nestedTables, at: localPoint) }),
           let cell = cells.last(where: { hasContent($0, at: localPoint) })
        {
            return (cell.row, cell.column)
        }
        if let cell = cells.first(where: { $0.cellFrame.contains(localPoint) }) {
            return (cell.row, cell.column)
        }
        let painted = cells.first { $0.paintsWithOwnEdges(localPoint) }
            ?? cells.first { $0.paintsIncludingNestedTables(localPoint) }
            ?? (block.frame.contains(point) ? nil : cells.last { hasContent($0, at: localPoint) })
        return painted.map { ($0.row, $0.column) } ?? (0, 0)
    }

    /// 칸의 글이나 개체, 안쪽 표가 점에 있는가.
    private func hasContent(_ cell: HwpTableCellFrame, at point: CGPoint) -> Bool {
        if case .miss = cellContentHit(cell, at: point) {
            return false
        }
        return true
    }

    /// 컨테이너 블록(표·글상자·각주)의 층 히트 — 페이지 좌표 점을 블록-로컬로 옮겨 훑는다
    func containerLayerHit(block: AnyHwpBlock, point: CGPoint) -> LayerHit {
        let localPoint = CGPoint(x: point.x - block.frame.minX, y: point.y - block.frame.minY)
        let hit = switch block.payload {
        case let .table(tableFrame):
            tableHit(tableFrame, at: localPoint)
        case let .textbox(textbox):
            containerHit(
                paragraphs: textbox.paragraphs,
                images: textbox.images, shapes: textbox.shapes,
                textboxes: [], nestedTables: [],
                isCaption: !textbox.paintsBackground, at: localPoint
            )
        case let .footnote(footnote):
            containerHit(
                paragraphs: footnote.paragraphs, listEnds: footnote.isNoteEnd,
                images: footnote.images, shapes: footnote.shapes,
                textboxes: footnote.textboxes,
                nestedTables: footnote.nestedTables, at: localPoint
            )
        default:
            LayerHit.miss
        }
        return hit.settled
    }

    /// 컨테이너(각주·표 셀·글상자) 하나를 **페인트 역순**으로 훑는다.
    ///
    /// 페인트 순서는 글 뒤로 개체 → 문단 텍스트 → 나머지 개체 → 안쪽 표이므로
    /// (`walkFootnote`/`walkTable`) 역순은 그 반대다. 컨테이너마다 이 함수 하나를
    /// 재귀로 쓰는 이유는 R39~R43이 전부 "히트가 페인트의 어느 겹을 안 따라갔다"
    /// 였기 때문이다 — 겹마다 따로 구현하면 다음 겹에서 또 갈린다.
    ///
    /// 링크 조회는 층 rect로 미리 거르지 않는다 (자손이 컨테이너를 넘어 그려질 수
    /// 있다, R41 #2). **가림 판정만** 실제 칠한 영역을 본다 (R43).
    func containerHit(
        paragraphs: [HwpLaidOutParagraph], listEnds: Bool = true,
        images: [HwpCellImage],
        shapes: [HwpCellShape],
        textboxes: [HwpCellTextbox],
        nestedTables: [HwpNestedTableFrame],
        isCaption: Bool = false,
        at point: CGPoint
    ) -> LayerHit {
        // 표도 같은 평면·정렬에 합류한다 (R47 #1) — 따로 앞세우면 글 뒤로 표를
        // 최상단으로 보게 돼 페인트와 갈린다.
        let layers = HwpBlockContentWalker.layersInPaintOrder(
            images: images, shapes: shapes, textboxes: textboxes, nestedTables: nestedTables
        )
        // 링크 없는 전경 글자도 **칠해진 것**이다 — 그 위의 탭이 글 뒤로 개체의
        // 링크를 열면 페인트 역순 규약이 깨진다 (R54). 줄 사이 여백·짧은 줄의 빈
        // 오른쪽은 아무것도 안 칠하므로 그대로 뒤 층으로 내려간다.
        let hit = layerHit(layers.inFrontOfText, wrappedBy: paragraphs, at: point).above(
            textHit(paragraphs, listEnds: listEnds, isCaption: isCaption, at: point).above(
                layerHit(layers.behindText, wrappedBy: paragraphs, at: point)
            )
        )
        return isCaption ? hit.markedInCaption : hit
    }

    /// 표를 셀 단위로 훑는다. 셀 안은 같은 컨테이너 규약이고, **채운 셀은 아래를
    /// 가린다** — 페인터가 `fillRect`로 칠하므로 (R43 #5) 링크가 없다고 통과시키면
    /// 그 아래 문단 링크가 열린다.
    ///
    /// 두 단계다 — 페인터(`HwpTableCommandBuffer`)가 표 하나를 **모든 셀 채움 → 모든 셀
    /// 테두리 → 셀 내용**(셀 순서, 중첩 표는 자기 셀 내용의 끝) 순으로 내므로 (#191 리뷰) 역순은
    /// ① 모든 셀의 내용을 셀 역순으로 → ② 어느 셀이든 채움 ∪ 칸막이(`cell.paints`)다. 셀마다
    /// 내용 → 칠을 섞어 보면 앞 셀에서 뒤 셀 자리로 넘친 개체(R44 #2)가 뒤 셀 채움 위에 그려졌는데
    /// 히트는 뒤 셀 채움에서 멈춘다.
    func tableHit(_ table: HwpTableFrame, at point: CGPoint) -> LayerHit {
        // 셀 프레임으로 **미리 거르지 않는다** — 셀 문단·자식이 자기 셀을 넘어
        // 그려질 수 있고 (R44 #2) 자격 영역(`footnoteContentFrame`)은 그 자리를
        // 이미 인정한다. `cellFrame`은 **셀 채움 가림 판정에만** 쓴다.
        let cells = table.rows.flatMap(\.cells)
        var raised = LayerHit.miss
        for cell in cells.reversed() {
            let hit = cellContentHit(cell, at: point)
            switch hit {
            case .miss, .raised, .raisedCellText:
                raised = hit.under(raised)
            case .found, .occluded:
                return hit.under(raised)
            }
        }
        // 채움뿐 아니라 **칸막이**도 칠이다 (R55) — 안 채운 셀의 테두리 선 위를 눌렀는데
        // 아래 블록 링크가 열리면 안 된다
        return cells.contains { $0.paints(point) }
            ? LayerHit.occluded(inCaption: false).under(raised) : raised
    }

    /// 셀 하나의 **내용** 층(중첩 표 → 개체·문단) — 채움·칸막이는 `tableHit`의 둘째 단계
    private func cellContentHit(_ cell: HwpTableCellFrame, at point: CGPoint) -> LayerHit {
        // 셀 안 표는 다른 내용과 겹칠 수 있는 것만 **평면 정렬에 넣는다** (R48,
        // `ordersWithObjects`). 셀 페인터(`walkListedTable`)가 나머지 표를 모든 개체
        // **뒤에** 그리므로, 그 순서를 그대로 따라 최상단으로 먼저 훑는다. 모든 표를
        // 정렬에 넣는 각주(R47 #1)와 갈린다.
        layerHit(
            cell.nestedTables.filter { !HwpBlockContentWalker.ordersWithObjects($0) }
                .flatMap(HwpBlockContentWalker.nestedTableLayers),
            wrappedBy: cell.paragraphs, at: point
        ).above(containerHit(
            paragraphs: cell.paragraphs,
            images: cell.images, shapes: cell.shapes, textboxes: cell.textboxes,
            nestedTables: cell.nestedTables.filter(HwpBlockContentWalker.ordersWithObjects),
            at: point
        ))
    }
}

extension HwpHitTester {
    /// 컨테이너의 글이 이 점에 내는 답.
    private func textHit(
        _ paragraphs: [HwpLaidOutParagraph], listEnds: Bool, isCaption: Bool, at point: CGPoint
    ) -> LayerHit {
        guard seesText else { return .miss }
        if isCaption {
            guard let hit = lastParagraphHit(paragraphs, at: point) else { return .miss }
            return point.y < 0 ? .raised(hit.url) : hit
        }
        if let url = spanAwareHyperlinkURL(in: paragraphs, listEnds: listEnds, at: point) {
            return .found(url, inCaption: false)
        }
        return paragraphsPaint(paragraphs, at: point) ? .occluded(inCaption: false) : .miss
    }

    /// 문단 목록에서 링크를 찾는다 — 필드 스팬이 있으면 **스팬 링크 rect에서만**,
    /// 없으면 문단 rect 폴백 (R38 #4, 루트 규약 "하이퍼링크 방출은 스팬 우선").
    /// `listEnds`면 마지막 문단의 마지막 줄 클릭 띠가 줄 상자에서 끝난다 (#233, 방출의
    /// `walkListedText`와 같은 판정 — 각주는 문단마다 블록이라 `HwpFootnoteBlock.isNoteEnd`).
    private func spanAwareHyperlinkURL(
        in paragraphs: [HwpLaidOutParagraph], listEnds: Bool, at point: CGPoint
    ) -> String? {
        for (index, paragraph) in paragraphs.enumerated() {
            if let url = hyperlinkURL(
                of: paragraph, isLast: index == paragraphs.count - 1 && listEnds, at: point
            ) {
                return url
            }
        }
        return nil
    }

    /// 문단 하나의 링크.
    private func hyperlinkURL(
        of paragraph: HwpLaidOutParagraph, isLast: Bool, at point: CGPoint
    ) -> String? {
        let regions = HwpDrawnTextLayout.hyperlinkRegions(
            attributedString: paragraph.attributedString,
            origin: paragraph.rect.origin,
            lineWidth: paragraph.rect.width,
            listEnd: isLast ? .end : .followed
        )
        guard regions.isEmpty else {
            return regions.first { $0.rect.contains(point) }?.url
        }
        return paragraph.rect.contains(point) ? paragraph.hyperlinkURL : nil
    }

    /// 캡션에서 이 점에 가장 나중에 그린 문단의 답. 저장된 줄보다 여러 줄로 나뉜 문단은 다음 문단에 겹쳐 그려진다.
    /// 문단의 위로 솟은 글자는 종전대로 앞 문단의 링크 줄 띠에 진다 (#233). 링크가 아닌 앞 글에는 이긴다.
    private func lastParagraphHit(
        _ paragraphs: [HwpLaidOutParagraph], at point: CGPoint
    ) -> LayerHit? {
        var raised: LayerHit?
        for (index, paragraph) in paragraphs.enumerated().reversed() {
            let url = hyperlinkURL(of: paragraph, isLast: index == paragraphs.count - 1, at: point)
            guard url != nil || paragraphsPaint([paragraph], at: point) else { continue }
            let hit = url.map { LayerHit.found($0, inCaption: true) } ?? .occluded(inCaption: true)
            if paragraph.rect.minY > point.y {
                raised = raised ?? hit
            } else {
                return url == nil ? raised ?? hit : hit
            }
        }
        return raised
    }
}
