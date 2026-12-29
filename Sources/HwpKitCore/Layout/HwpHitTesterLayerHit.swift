import CoreGraphics
import Foundation

extension HwpHitTester {
    /// 개체 층을 페인트 역순으로 훑은 결과. `inCaption`은 표 캡션이 낸 답인지다.
    enum LayerHit {
        case found(String, inCaption: Bool)
        /// 링크 없는 **불투명** 층이 그 지점을 덮고 있다 — 아래 층 탐색을 멈춘다.
        /// 보이는 개체를 눌렀는데 그 밑에 숨은 링크가 열리면 안 된다 (R42 #2).
        case occluded(inCaption: Bool)
        /// 캡션의 위로 솟은 글자만 그 지점에 있다(링크면 그 URL) — 글자가 뒤 블록의 프레임 위로 솟았을
        /// 때(`textClaim`)처럼 아래 층의 링크에는 지고 나머지에는 이긴다.
        case raised(String?)
        /// 안쪽 표 위로 솟은 칸의 글이 그 지점에 있다(`isRaisedCellText`) — 아래에 놓인 캡션의 링크에만 지고 나머지는
        /// `occluded`처럼 가린다. 캡션이 다른 평면이나 다른 칸에 있어도 그렇다.
        case raisedCellText(inCaption: Bool)
        case miss

        /// 블록 밖에서 볼 답. 블록 안에서 캡션의 링크를 못 만난 솟은 칸의 글은 가린 것이다.
        var settled: LayerHit {
            if case let .raisedCellText(inCaption) = self { .occluded(inCaption: inCaption) } else { self }
        }

        var isInCaption: Bool {
            switch self {
            case let .found(_, inCaption), let .occluded(inCaption), let .raisedCellText(inCaption): inCaption
            case .raised: true
            case .miss: false
            }
        }

        /// 이 지점에서 열 링크.
        var url: String? {
            switch self {
            case let .found(url, _): url
            case let .raised(url): url
            case .occluded, .raisedCellText, .miss: nil
            }
        }

        /// 표 캡션이 낸 답으로 바꾼 것.
        var markedInCaption: LayerHit {
            switch self {
            case let .found(url, _): .found(url, inCaption: true)
            case .occluded: .occluded(inCaption: true)
            case .raisedCellText: .raisedCellText(inCaption: true)
            case .raised, .miss: self
            }
        }

        /// 위층의 답이 `upper`일 때 이 층까지 본 답. `upper`가 솟은 글자가 아니면 이 층의 답이다. 이 층이 링크
        /// 없이 덮었으면 더 아래의 링크는 보이지 않으므로 솟은 글자의 답으로 정해진다.
        func under(_ upper: LayerHit) -> LayerHit {
            switch (upper, self) {
            case let (.raised(url), .occluded), let (.raised(url), .raisedCellText):
                url.map { .found($0, inCaption: true) } ?? markedInCaption
            case let (.raisedCellText, .raised(url?)):
                .found(url, inCaption: true)
            case let (.raisedCellText(inCaption), .found(_, inCaption: false)),
                 let (.raisedCellText(inCaption), .occluded):
                .occluded(inCaption: inCaption)
            case (.raised, .raised), (.raised, .miss), (.raisedCellText, .raised), (.raisedCellText, .miss),
                 (.raisedCellText, .raisedCellText):
                upper
            default:
                self
            }
        }

        /// 이 층이 답하지 않거나 솟은 글자뿐이면 바로 아래층 `lower`까지 본 답.
        func above(_ lower: @autoclosure () -> LayerHit) -> LayerHit {
            switch self {
            case .found, .occluded: self
            case .raised, .raisedCellText, .miss: lower().under(self)
            }
        }
    }

    /// 표 캡션이 답한 점에서 그 위에 그린 블록들(`above`, 그리는 순서)의 답. `blockHit`이 답하지 않는 자리도
    /// 블록이 제 프레임 밖에 그린 것(`overflowHit`)이 있으면 그 블록이 캡션을 가린다. 캡션이 답할 때만 이렇게
    /// 보므로 캡션이 없는 문서의 누르기는 달라지지 않는다. `upper`는 더 위에서 양보 중인 글자 claim이다.
    func hitOverCaption(
        _ above: ArraySlice<(index: Int, block: AnyHwpBlock)>, under upper: HwpHitResult?, at point: CGPoint
    ) -> BlockAnswer? {
        var yielding = upper
        for (index, block) in above.reversed() {
            var answer = blockHit(block, index: index, at: point, isOverCaption: true)
            if case .clear = answer {
                answer = nil
            }
            switch answer ?? overflowHit(block, index: index, at: point) {
            case nil, .clear?:
                continue
            case let .yielding(claim, _)?:
                yielding = yielding ?? claim
            case let .final(result, _)?:
                return .final(Self.resolve(result, under: yielding))
            }
        }
        return yielding.map { .yielding($0) }
    }

    /// 블록이 제 프레임 밖에 그린 글이나 개체의 claim. 링크가 없고 프레임 위로 솟은 글자뿐이면 양보한다 (`textClaim`).
    private func overflowHit(_ block: AnyHwpBlock, index: Int, at point: CGPoint) -> BlockAnswer? {
        let local = CGPoint(x: point.x - block.frame.minX, y: point.y - block.frame.minY)
        let isPainted: Bool
        switch block.payload {
        case let .shape(geometry):
            isPainted = geometry.paints(local)
        case let .image(image):
            isPainted = Self.strokeBounds(
                block.frame, borderWidth: image.borderColor == nil ? 0 : image.borderWidth
            ).contains(point)
        case .table, .textbox, .footnote:
            return containerOverflowHit(block, index: index, at: point)
        case nil:
            // 저장된 줄보다 여러 줄로 나뉜 문단은 프레임 아래로, 단보다 넓은 글자는 옆으로 이어진다.
            // 얼마나 나가는지는 조판해야 알므로, 점보다 아래에서 시작하는 문단은 재지 않는다.
            guard let plain = HwpBlockContentWalker.plainText(of: block),
                  Self.textBounds(block.frame, of: plain).minY <= point.y,
                  textPaints(plain, in: block.frame, at: point, overhang: block.linesOutsideFrame)
            else { return nil }
            guard local.y >= 0
                || hyperlinkURL(for: block, layers: .miss, at: point, overhang: block.linesOutsideFrame) != nil
            else {
                return textClaim(ownHit(for: block, index: index, at: point), of: block, at: point)
            }
            isPainted = true
        default:
            isPainted = false
        }
        guard isPainted else { return nil }
        let url = hyperlinkURL(for: block, layers: .miss, at: point, overhang: block.linesOutsideFrame)
        return .final(
            url.map { .hyperlink(url: $0, blockIndex: index) } ?? ownHit(for: block, index: index, at: point)
        )
    }

    private func containerOverflowHit(
        _ block: AnyHwpBlock, index: Int, at point: CGPoint
    ) -> BlockAnswer? {
        guard overflowBounds(of: block).contains(point) else { return nil }
        switch containerLayerHit(block: block, point: point) {
        case let .found(url, _):
            return .final(.hyperlink(url: url, blockIndex: index))
        case .occluded:
            var objects = self
            objects.seesText = false
            let claim = ownHit(for: block, index: index, at: point)
            // 글만 가렸으면 앞에 놓인 캡션의 링크에 질 수 있다. 링크가 걸린 개체도 덮은 것이다.
            guard case .miss = objects.containerLayerHit(block: block, point: point) else {
                return .final(claim)
            }
            return textClaim(claim, of: block, at: point)
        case .raised, .raisedCellText, .miss:
            // 테두리는 프레임의 변에 중심을 둬 바깥 절반이 프레임 밖이다.
            guard case let .textbox(textbox) = block.payload, textbox.paintsBackground,
                  Self.strokeBounds(block.frame, borderWidth: textbox.effectiveBorderWidth).contains(point)
            else { return nil }
            return .final(ownHit(for: block, index: index, at: point))
        }
    }

    /// 층이 점에 낸 가림이 안쪽 표 위로 솟은 칸의 글뿐인가. 그런 글은 본문의 표에서처럼(`textClaim`) 앞에 놓인 캡션의
    /// 링크에 진다.
    func isRaisedCellText(_ layer: HwpBlockContentWalker.ContentLayer, at point: CGPoint) -> Bool {
        guard case let .nestedTable(nested) = layer, point.y < nested.rect.minY else { return false }
        var objects = self
        objects.seesText = false
        guard case .miss = objects.tableHit(nested.table, at: CGPoint(
            x: point.x - nested.rect.minX, y: point.y - nested.rect.minY
        )) else { return false }
        return true
    }

    /// `hitEligibleFrame`에, 저장된 줄보다 여러 줄로 나뉜 문단이 아래로 나간 자리를 더한 것.
    private func overflowBounds(of block: AnyHwpBlock) -> CGRect {
        var bounds = hitEligibleFrame(for: block)
        func add(_ paragraphs: [HwpLaidOutParagraph], origin: CGPoint) {
            for paragraph in paragraphs {
                let outside = paragraph.linesOutsideRect
                guard outside.width > 0 || outside.height > 0 else { continue }
                bounds = bounds.union(Self.textBounds(
                    paragraph.rect.offsetBy(dx: origin.x, dy: origin.y),
                    of: paragraph.attributedString, overhang: outside
                ))
            }
        }
        func add(_ textboxes: [HwpCellTextbox], _ tables: [HwpNestedTableFrame], origin: CGPoint) {
            for textbox in textboxes {
                add(textbox.textbox.paragraphs, origin: CGPoint(
                    x: origin.x + textbox.rect.minX, y: origin.y + textbox.rect.minY
                ))
            }
            for nested in tables {
                add(nested.table, origin: CGPoint(
                    x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
                ))
            }
        }
        func add(_ table: HwpTableFrame, origin: CGPoint) {
            for cell in table.rows.lazy.flatMap(\.cells) {
                add(cell.paragraphs, origin: origin)
                add(cell.textboxes, cell.nestedTables, origin: origin)
            }
        }
        switch block.payload {
        case let .table(table):
            add(table, origin: block.frame.origin)
        case let .textbox(textbox):
            add(textbox.paragraphs, origin: block.frame.origin)
        case let .footnote(footnote):
            add(footnote.paragraphs, origin: block.frame.origin)
            add(footnote.textboxes, footnote.nestedTables, origin: block.frame.origin)
        default:
            break
        }
        return bounds
    }
}

extension AnyHwpBlock {
    /// 이 블록이 표 캡션이거나, 캡션이 있는 표를 담았는가.
    var drawsCaption: Bool {
        switch payload {
        case let .table(table): table.holdsCaption
        case let .textbox(textbox): !textbox.paintsBackground
        case let .footnote(footnote): footnote.nestedTables.contains(where: \.table.holdsCaption)
        default: false
        }
    }
}
