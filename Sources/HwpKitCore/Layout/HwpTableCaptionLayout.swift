import CoreGraphics
import CoreHwp
import Foundation

/// 표 캡션의 조판 결과 — 테두리 없는 글상자 하나와 표에 대한 자리.
///
/// 한컴오피스 한글 12.30(macOS)의 규칙이다 (합성 HWPX 실측):
/// - 위·아래 캡션은 표 폭으로 조판해 표 왼쪽에 맞추고, 표 위나 아래에 (글 높이 + 간격)만큼
///   자리를 낸다. 글 높이는 첫 문단의 위 간격부터 마지막 줄 상자의 아래까지다.
/// - '바깥 여백 포함'이면 폭이 표 폭 + 좌우 바깥 여백이고 왼쪽 여백만큼 왼쪽에서 시작한다.
/// - 옆 캡션은 저장된 폭으로 조판해 (폭 + 간격)만큼 표 옆자리를 쓴다. 표보다 길어도 표의 자리는
///   높아지지 않고, 넘친 줄은 보이지 않는다. 세로 정렬은 표 높이가 기준이다.
/// - 바탕이 없다. 칸의 색이나 뒤에 놓인 것이 글 사이로 비친다.
struct HwpTableCaptionFrame: Hashable {
    let direction: CoreHwp.HwpCaptionDirection
    /// 캡션 글. 영역은 글 폭과 글 높이다.
    let textbox: HwpTextboxFrame
    /// 캡션이 표 둘레에 더하는 자리 (간격 포함).
    let rooms: HwpObjectAnchorGeometry.OuterMargins
    /// 표 왼쪽에서 캡션 왼쪽까지.
    let originX: CGFloat
    let verticalAlignment: CoreHwp.HwpListHeaderVerticalAlignment
    /// 문단마다 줄의 자리. 어느 줄까지 보이는지를 이것으로 정한다. 저장된 줄이 있으면 그것이다 —
    /// 대체 글꼴이 줄을 다르게 나눠도 한글이 보인 글이 보인다 (높이를 저장본에서 읽는 것과 같다).
    let lines: [[Line]]
    /// 글자처럼 놓인 개체의 `sourceOrder` → 그 개체를 놓은 글자.
    let inlineObjects: [Int: InlineMarker]
    /// 마지막 문단에서 가려진 줄에 놓인 컨트롤 서수.
    var hiddenControls: Set<Int> = []
    /// 본문 표를 감싼 링크. 캡션 전체가 그 링크다. 칸에 든 표의 것은 `HwpNestedTableFrame.wrapperURL`이다.
    var wrapperURL: String?

    struct InlineMarker: Hashable {
        /// 문단의 서수.
        let paragraph: Int
        /// 그 문단의 컨트롤 서수.
        let controlIndex: Int
    }

    struct Line: Hashable {
        /// 줄 상자의 위와 아래 (캡션 좌표).
        let top: CGFloat
        let bottom: CGFloat
        /// 이 줄이 끝나는 조판 문자열 자리.
        let textEnd: Int
    }

    /// 표보다 앞에 읽는 캡션인가. 그리는 순서가 곧 선택·복사·검색·낭독 순서다.
    var precedesTable: Bool {
        direction == .top || direction == .left
    }

    var isBesideTable: Bool {
        direction == .left || direction == .right
    }

    /// `tableRect`에 놓인 표의 캡션 영역.
    func rect(beside tableRect: CGRect) -> CGRect {
        let size = textbox.outerFrame.size
        let slack = max(0, tableRect.height - size.height)
        let y: CGFloat = switch direction {
        case .top: tableRect.minY - rooms.top
        case .bottom: tableRect.maxY + rooms.bottom - size.height
        case .left, .right:
            switch verticalAlignment {
            case .top: tableRect.minY
            case .center: tableRect.minY + slack / 2
            case .bottom: tableRect.minY + slack
            }
        }
        return CGRect(origin: CGPoint(x: tableRect.minX + originX, y: y), size: size)
    }

    /// `tableRect`에 놓인 표에 붙일 글.
    func textbox(beside tableRect: CGRect) -> HwpTextboxFrame {
        guard isBesideTable else { return textbox }
        var placed = textbox
        placed.tableBottom = tableRect.maxY - rect(beside: tableRect).minY
        return placed
    }

    /// 높이가 `tableHeight`인 표나 표 조각 옆에 보이는 만큼만 남긴 캡션. 위·아래 캡션은 그대로다.
    ///
    /// 줄은 상자가 표 안에서 끝나야 남고, 첫 줄은 언제나 남는다. 그 줄이 표 아래로 나가도 자리를 비우지 않는다 —
    /// 한글은 표의 아래 끝에서 자르고 쪽을 고를 때 캡션의 높이를 세지 않는다. 글자처럼 놓인 개체는 그 글자와 함께
    /// 남고, 떠 있는 개체는 가려진 첫 줄보다 위에서 시작하면 남는다. 잘린 캡션은 정렬과 무관하게 표
    /// 위쪽에서 시작한다.
    func fitting(tableHeight: CGFloat) -> HwpTableCaptionFrame {
        guard isBesideTable, let hidden = firstHiddenLine(below: tableHeight) else { return self }
        let paragraph = textbox.paragraphs[hidden.paragraph]
        let visible = hidden.line == 0
            ? nil : Self.clipped(paragraph, to: lines[hidden.paragraph][..<hidden.line])?
            .recordingLinesOutsideRect()
        let keptLines = lines[..<hidden.paragraph]
            + (visible == nil ? [] : [Array(lines[hidden.paragraph][..<hidden.line])])
        let hiddenTop = lines[hidden.paragraph][hidden.line].top
        let visibleControls = visible.map { Self.controls(in: $0) } ?? []
        let shifts = visible.map { Self.inlineObjectShifts(from: paragraph, to: $0) } ?? [:]
        func moved(_ rect: CGRect, sourceOrder: Int) -> CGRect {
            guard let marker = inlineObjects[sourceOrder], marker.paragraph == hidden.paragraph,
                  let shift = shifts[marker.controlIndex]
            else { return rect }
            return rect.offsetBy(dx: shift.dx, dy: shift.dy)
        }
        func isVisible(_ rect: CGRect, sourceOrder: Int) -> Bool {
            guard let marker = inlineObjects[sourceOrder] else { return rect.minY < hiddenTop }
            return marker.paragraph == hidden.paragraph
                ? visibleControls.contains(marker.controlIndex) : marker.paragraph < hidden.paragraph
        }
        var clipped = HwpTextboxFrame(
            outerFrame: CGRect(
                x: 0, y: 0, width: textbox.outerFrame.width,
                height: max(0, keptLines.last?.last?.bottom ?? 0)
            ),
            paragraphs: textbox.paragraphs[..<hidden.paragraph] + [visible].compactMap { $0 },
            borderColor: textbox.borderColor,
            borderWidth: textbox.borderWidth,
            fillColor: textbox.fillColor,
            images: textbox.images.filter { isVisible($0.rect, sourceOrder: $0.sourceOrder) }
                .map { $0.withRect(moved($0.rect, sourceOrder: $0.sourceOrder)) },
            shapes: textbox.shapes.filter { isVisible($0.rect, sourceOrder: $0.sourceOrder) }
                .map { $0.withRect(moved($0.rect, sourceOrder: $0.sourceOrder)) }
        )
        clipped.hasBackground = textbox.hasBackground
        // 이미 잘린 문단을 더 자르면 앞서 가려진 컨트롤도 함께 남긴다.
        let alreadyHidden = hidden.paragraph == lines.count - 1 ? hiddenControls : []
        return HwpTableCaptionFrame(
            direction: direction,
            textbox: clipped,
            rooms: rooms,
            originX: originX,
            verticalAlignment: .top,
            lines: Array(keptLines),
            inlineObjects: inlineObjects,
            hiddenControls: visible == nil
                ? [] : alreadyHidden.union(Self.controls(in: paragraph)).subtracting(visibleControls),
            wrapperURL: wrapperURL
        )
    }

    /// 상자가 `limit` 아래로 나가는 첫 줄. 캡션의 첫 줄은 나가도 보이므로 그 다음 줄이다. 한글은 표 아래 1pt 남짓까지 글자를
    /// 그리므로(12.30 실측) 0.5pt 안으로 나간 줄은 보인다고 본다.
    private func firstHiddenLine(below limit: CGFloat) -> (paragraph: Int, line: Int)? {
        for (paragraph, paragraphLines) in lines.enumerated() {
            for (line, box) in paragraphLines.enumerated()
                where box.bottom > limit + 0.5 && (paragraph, line) != (0, 0)
            {
                return (paragraph, line)
            }
        }
        return nil
    }

    /// 문단 글의 `end` 앞에 놓인 컨트롤 서수.
    private static func controls(
        in paragraph: HwpLaidOutParagraph, before end: Int = .max
    ) -> Set<Int> {
        var controls: Set<Int> = []
        let text = paragraph.attributedString
        text.enumerateAttribute(
            HwpAttributedStringKey.controlIndex,
            in: NSRange(location: 0, length: min(end, text.length))
        ) { value, _, _ in
            if let number = value as? NSNumber {
                controls.insert(number.intValue)
            }
        }
        return controls
    }

    /// 문단만 바꾼 사본 (반복 제목 클론 표식).
    func mappingParagraphs(
        _ transform: (HwpLaidOutParagraph) -> HwpLaidOutParagraph
    ) -> HwpTableCaptionFrame {
        HwpTableCaptionFrame(
            direction: direction,
            textbox: textbox.withParagraphs(textbox.paragraphs.map(transform)),
            rooms: rooms,
            originX: originX,
            verticalAlignment: verticalAlignment,
            lines: lines,
            inlineObjects: inlineObjects,
            hiddenControls: hiddenControls
        )
    }

    /// 앞쪽 줄들만 남긴 문단. 글은 마지막 줄이 끝나는 자리에서 자른다 — 저장된 줄의 끝은 우리 줄의
    /// 가운데일 수 있다.
    private static func clipped(
        _ paragraph: HwpLaidOutParagraph, to lines: ArraySlice<Line>
    ) -> HwpLaidOutParagraph? {
        guard let last = lines.last else { return nil }
        guard last.textEnd < paragraph.attributedString.length else { return paragraph }
        let controls = controls(in: paragraph, before: last.textEnd)
        let kept = paragraph.frame.lines.compactMap { line -> HwpLineFrame? in
            let range = NSIntersectionRange(
                line.attributedRange, NSRange(location: 0, length: last.textEnd)
            )
            guard range.length > 0 else { return nil }
            return HwpLineFrame(
                origin: line.origin,
                width: line.width,
                baseline: line.baseline,
                attributedRange: range,
                inlineAnchors: line.inlineAnchors.filter { controls.contains($0.controlIndex) },
                boxHeight: line.boxHeight,
                objectBaselineRatio: line.objectBaselineRatio
            )
        }
        guard !kept.isEmpty else { return nil }
        let clipped = markedAsClipped(HwpTableSplitter.paragraphFragment(
            of: paragraph,
            lines: kept[...],
            rect: CGRect(
                x: paragraph.rect.minX, y: paragraph.rect.minY,
                width: paragraph.rect.width, height: max(0, last.bottom - paragraph.rect.minY)
            ),
            heightIsMeasured: paragraph.heightIsMeasured, isCaption: true
        ))
        // 우리 줄의 가운데서 잘랐으면 남은 글로 줄을 다시 잰다 — 가운데·오른쪽 정렬의 짧아진 줄은 옮겨 간다.
        let endsWithLine = paragraph.frame.lines.contains {
            NSMaxRange($0.attributedRange) == last.textEnd
        }
        let measured = endsWithLine ? clipped.frame.lines : HwpParagraphLayout().layout(
            attributedString: clipped.attributedString, paraShape: CoreHwp.HwpParaShape(),
            columnWidth: clipped.rect.width
        ).lines
        // 뒷줄이 없어지면 남은 줄이 살짝 넘치는 한 줄로 그려지기도 한다. 개체도 그 줄에 놓는다.
        return clipped.withLines(HwpParagraphLayout.fragmentLineFramesAsDrawn(
            measured, fragment: clipped.attributedString, columnWidth: clipped.rect.width
        )).movingInlineAnchorsToDrawnLines()
    }

    /// 문단 `old`를 잘라 `new`로 만들면서 글자처럼 놓인 개체가 옮겨 간 거리 (컨트롤 서수별).
    private static func inlineObjectShifts(
        from old: HwpLaidOutParagraph, to new: HwpLaidOutParagraph
    ) -> [Int: CGVector] {
        func origins(in paragraph: HwpLaidOutParagraph) -> [Int: CGPoint] {
            var origins: [Int: CGPoint] = [:]
            for line in paragraph.frame.lines {
                for anchor in line.inlineAnchors where origins[anchor.controlIndex] == nil {
                    origins[anchor.controlIndex] = HwpObjectAnchorGeometry.inlineAnchorOrigin(
                        paragraphOrigin: paragraph.rect.origin, line: line, anchor: anchor
                    )
                }
            }
            return origins
        }
        let before = origins(in: old)
        return origins(in: new).reduce(into: [:]) { shifts, item in
            guard let origin = before[item.key] else { return }
            shifts[item.key] = CGVector(
                dx: item.value.x - origin.x, dy: item.value.y - origin.y
            )
        }
    }

    /// 뒷줄을 그리지 않는 문단에 표식을 단다 — 다음 쪽으로 이어지는 조각과 달리 복사가 다음 글을
    /// 붙여 읽으면 안 된다 (`HwpAttributedStringKey.clippedParagraph`).
    private static func markedAsClipped(_ paragraph: HwpLaidOutParagraph) -> HwpLaidOutParagraph {
        let attributed = NSMutableAttributedString(attributedString: paragraph.attributedString)
        attributed.addAttribute(
            HwpAttributedStringKey.clippedParagraph, value: NSNumber(value: true),
            range: NSRange(location: 0, length: attributed.length)
        )
        return HwpLaidOutParagraph(
            attributedString: attributed,
            frame: paragraph.frame,
            rect: paragraph.rect,
            paragraphId: paragraph.paragraphId,
            hyperlinkURL: paragraph.hyperlinkURL,
            heightIsMeasured: paragraph.heightIsMeasured,
            path: paragraph.path
        )
    }
}

extension HwpTableCaptionFrame {
    /// 우리가 나눈 줄의 자리. `bottom`은 마지막 줄 상자의 아래다. 저장된 높이를 따르는 문단은 우리 줄이 더
    /// 많아도 그 높이를 넘지 않은 것으로 본다. 우리가 잰 문단에서는 큰 개체가 든 줄이 마지막 줄보다 아래로
    /// 내려갈 수 있다(고정 줄 간격).
    static func measuredLines(of paragraph: HwpLaidOutParagraph, bottom: CGFloat) -> [Line] {
        let limit = paragraph.heightIsMeasured ? .greatestFiniteMagnitude : bottom
        var top = paragraph.rect.minY
        var lines: [Line] = []
        for (line, advance) in zip(
            paragraph.frame.lines, HwpTableSplitter.lineAdvances(of: paragraph)
        ) {
            lines.append(Line(
                top: top,
                bottom: min(limit, top + HwpContainerContentExtent.lineBoxHeight(of: line)),
                textEnd: NSMaxRange(line.attributedRange)
            ))
            top += advance
        }
        // 빈 문단은 줄 프레임이 없다.
        let last = lines.popLast()
        lines.append(Line(
            top: last?.top ?? top, bottom: bottom, textEnd: paragraph.attributedString.length
        ))
        return lines
    }
}

private extension HwpParagraphMeasurer {
    /// 저장된 줄의 자리. 저장된 높이를 쓰지 않은 문단과, 줄의 시작이 글과 안 맞는 문단은 nil이다.
    func savedLines(
        of paragraph: CoreHwp.HwpParagraph, laidOut: HwpLaidOutParagraph, bottom: CGFloat,
        options: Options
    ) -> [HwpTableCaptionFrame.Line]? {
        let segments = paragraph.paraLineSeg.paraLineSegInternalArray
        guard !laidOut.heightIsMeasured, let first = segments.first else { return nil }
        let length = laidOut.attributedString.length
        let map = HwpTextSourceMap(
            paragraph: paragraph,
            builder: HwpTextRunBuilder(
                index: index, fontResolver: fontResolver, sizeResolver: sizeResolver,
                attributeCache: attributeCache
            ),
            controlReplacements: options.controlReplacements, number: options.number
        )
        let ends = segments.dropFirst().map {
            map.outputOffset(forWchar: Int($0.textStartingIndex))
        } + [length]
        guard map.outputLength == length, zip([0] + ends, ends).allSatisfy(<) else { return nil }
        return zip(segments, ends).map { segment, end in
            let top = laidOut.rect.minY + HwpUnits.points(
                fromHwpUnit: Int32(clamping: Int(segment.lineLocation) - Int(first.lineLocation))
            )
            return HwpTableCaptionFrame.Line(
                top: top,
                bottom: end == length ? bottom : top + HwpUnits.points(fromHwpUnit: segment.lineHeight),
                textEnd: end
            )
        }
    }
}

extension HwpLaidOutParagraph {
    /// 줄만 바꾼 사본.
    func withLines(_ lines: [HwpLineFrame]) -> HwpLaidOutParagraph {
        HwpLaidOutParagraph(
            attributedString: attributedString,
            frame: HwpParagraphFrame(totalHeight: frame.totalHeight, lines: lines),
            rect: rect,
            paragraphId: paragraphId,
            hyperlinkURL: hyperlinkURL,
            heightIsMeasured: heightIsMeasured,
            path: path
        )
    }

    /// 우리 줄이 `rect` 옆과 아래로 나가는 만큼. `rect`는 저장된 줄이나 마지막 줄에서 끝나므로, 우리 줄이 더
    /// 많거나 큰 개체가 든 줄이 있으면 글자가 그 아래에 그려진다. 들여 쓰고 남은 폭보다 넓은 글자는 옆으로 나간다.
    var linesOutsideRect: CGSize {
        let top = frame.lines.first?.origin.y ?? 0
        let bottom = frame.lines.map {
            $0.origin.y - top + HwpContainerContentExtent.lineBoxHeight(of: $0)
        }.max() ?? 0
        let beside = frame.lines.map { max($0.origin.x + $0.width - rect.width, -$0.origin.x) }.max() ?? 0
        return CGSize(width: max(0, beside), height: max(0, bottom - rect.height))
    }
}

private extension HwpLaidOutParagraph {
    /// `linesOutsideRect`를 글에 적는다 (`HwpAttributedStringKey.linesBelowRect`, `linesBesideRect`).
    func recordingLinesOutsideRect() -> HwpLaidOutParagraph {
        let outside = linesOutsideRect
        let overhangs = [
            (HwpAttributedStringKey.linesBelowRect, outside.height),
            (HwpAttributedStringKey.linesBesideRect, outside.width),
        ]
        let whole = NSRange(location: 0, length: attributedString.length)
        guard whole.length > 0, overhangs.contains(where: { key, overhang in
            overhang > 0 || attributedString.attribute(key, at: 0, effectiveRange: nil) != nil
        }) else { return self }
        let marked = NSMutableAttributedString(attributedString: attributedString)
        for (key, overhang) in overhangs {
            marked.addAttribute(key, value: NSNumber(value: Double(overhang)), range: whole)
        }
        return HwpLaidOutParagraph(
            attributedString: marked, frame: frame, rect: rect, paragraphId: paragraphId,
            hyperlinkURL: hyperlinkURL, heightIsMeasured: heightIsMeasured, path: path
        )
    }
}

extension HwpNestedTableFrame {
    /// 컨테이너(표 셀·각주) 안의 표. `boxOrigin`은 캡션 자리까지 담은 상자의 왼쪽 위다.
    init(
        boxOrigin: CGPoint, table: HwpTableFrame, controlInstanceId: UInt32,
        paintsBehindText: Bool = false, zOrder: Int32 = 0, sourceOrder: Int = 0,
        controlIndex: Int, paragraphId: UInt32
    ) {
        let rooms = table.captionRooms
        self.init(
            rect: CGRect(
                origin: CGPoint(x: boxOrigin.x + rooms.left, y: boxOrigin.y + rooms.top),
                size: table.outerFrame.size
            ),
            table: table,
            controlInstanceId: controlInstanceId,
            paintsBehindText: paintsBehindText,
            zOrder: zOrder,
            sourceOrder: sourceOrder,
            controlIndex: controlIndex,
            paragraphId: paragraphId
        )
    }

    /// 캡션이 있는 표를 감싼 링크를 문단에서 표로 옮긴다. `links`는 표가 놓인 문단 하나의 링크다 — 저장된 문단
    /// 번호는 흔히 겹친다. 링크가 없는 표가 다른 문단의 링크를 열지 않게 다시 찾지 않는다고 적는다.
    func resolvingCaptionLink(in links: [HwpWrapperLinkKey: String]) -> HwpNestedTableFrame {
        guard table.caption != nil else { return self }
        var resolved = withWrapperURL(links[HwpWrapperLinkKey(
            paragraphId: paragraphId, controlIndex: controlIndex
        )])
        resolved.isLinkResolved = true
        return resolved
    }

    /// 이 표에 붙은 캡션 — 표와 같은 컨테이너 좌표의 글상자다. 표를 옮기거나 나누는 쪽이 캡션을 따로
    /// 챙기지 않도록 표에서 셈한다.
    var caption: HwpCellTextbox? {
        table.caption.map {
            var caption = HwpCellTextbox(
                rect: $0.rect(beside: rect),
                textbox: $0.textbox(beside: rect),
                paintsBehindText: paintsBehindText,
                zOrder: zOrder,
                sourceOrder: sourceOrder,
                controlInstanceId: controlInstanceId,
                controlIndex: controlIndex,
                paragraphId: paragraphId,
                wrapperURL: wrapperURL
            )
            caption.isLinkResolved = isLinkResolved
            return caption
        }
    }

    var readsCaptionFirst: Bool {
        table.caption?.precedesTable == true
    }

    /// 표나 캡션, 그것을 감싼 필드가 하이퍼링크를 품는가.
    var hasHyperlink: Bool {
        wrapperURL != nil || table.hasHyperlink || table.caption?.textbox.hasHyperlink == true
    }

    /// 캡션 자리까지 담은 상자.
    var boxRect: CGRect {
        let rooms = table.captionRooms
        return CGRect(
            x: rect.minX - rooms.left, y: rect.minY - rooms.top,
            width: rect.width + rooms.horizontal, height: rect.height + rooms.vertical
        )
    }
}

extension HwpTableFrame {
    var captionRooms: HwpObjectAnchorGeometry.OuterMargins {
        caption?.rooms ?? .zero
    }

    /// 표와 캡션 자리를 함께 담은 상자의 크기. 한글은 이 상자를 개체로 보고 정렬하고 줄에 싣는다.
    func boxSize(tableHeight: CGFloat) -> CGSize {
        CGSize(
            width: outerFrame.width + captionRooms.horizontal,
            height: tableHeight + captionRooms.vertical
        )
    }

    /// 캡션을 `url`로 감싼 표.
    func linkingCaption(to url: String?) -> HwpTableFrame {
        guard let url, caption != nil else { return self }
        var copy = self
        copy.caption?.wrapperURL = url
        return copy
    }

    /// 캡션을 뺀 표 — 캡션은 표 옆의 다른 블록으로 그린다.
    var withoutCaption: HwpTableFrame {
        var copy = self
        copy.caption = nil
        return copy
    }
}

extension HwpTableLayout {
    /// 그려지는 캡션. 문단이 없는 캡션과, 격자가 없어 그리지 않는 표의 캡션은 자리도 비우지 않는다.
    static func drawnCaption(of table: CoreHwp.HwpTable) -> CoreHwp.HwpCaption? {
        guard let caption = table.caption, !caption.paragraphArray.isEmpty, grid(of: table) != nil
        else { return nil }
        return caption
    }

    /// 옆 캡션이 있는 표인가. 폭과 간격이 0이면 자리를 쓰지 않아 `sideCaptionRooms`로는 알 수 없다.
    static func hasSideCaption(_ table: CoreHwp.HwpTable) -> Bool {
        guard let caption = drawnCaption(of: table) else { return false }
        let direction = caption.header.captionProperty.direction
        return direction == .left || direction == .right
    }

    /// 옆 캡션이 표의 왼쪽과 오른쪽에 쓰는 폭. 조판하지 않고 저장된 폭과 간격으로 정해진다.
    static func sideCaptionRooms(
        of table: CoreHwp.HwpTable
    ) -> HwpObjectAnchorGeometry.OuterMargins {
        guard let caption = drawnCaption(of: table) else { return .zero }
        let property = caption.header.captionProperty
        let width = HwpUnits.points(fromHwpUnitU: property.width)
        let room = max(0, width + HwpUnits.points(fromHwpUnit16: property.gap))
        return switch property.direction {
        case .left: .init(left: room)
        case .right: .init(right: room)
        case .top, .bottom: .zero
        }
    }

    /// 표의 캡션을 조판한다. `tableSize`는 캡션을 뺀 표의 크기다.
    func captionFrame(
        of table: CoreHwp.HwpTable,
        tableSize: CGSize,
        index: HwpIndex,
        sizeResolver: HwpObjectSizeResolver?,
        numbering: HwpNumberingScope.Container?
    ) -> HwpTableCaptionFrame? {
        guard let caption = Self.drawnCaption(of: table) else { return nil }
        let property = caption.header.captionProperty
        let margins = HwpObjectAnchorGeometry.OuterMargins(table.commonCtrlProperty)
        let gap = HwpUnits.points(fromHwpUnit16: property.gap)
        let isBeside = property.direction == .left || property.direction == .right
        let spansMargins = !isBeside && property.includesMargin
        let width = isBeside
            ? HwpUnits.points(fromHwpUnitU: property.width)
            : tableSize.width + (spansMargins ? margins.horizontal : 0)
        let (textbox, lines, inlineObjects) = captionTextbox(
            of: table, caption: caption, width: max(1, width),
            index: index, sizeResolver: sizeResolver, numbering: numbering
        )
        let room = max(0, textbox.outerFrame.height + gap)
        var rooms = Self.sideCaptionRooms(of: table)
        let originX: CGFloat
        switch property.direction {
        case .top:
            rooms.top = room
            originX = spansMargins ? -margins.left : 0
        case .bottom:
            rooms.bottom = room
            originX = spansMargins ? -margins.left : 0
        case .left:
            originX = -rooms.left
        case .right:
            // 비우는 자리(`rooms`)가 0에서 멈추듯 캡션도 표의 가장자리에서 멈춘다.
            originX = tableSize.width + max(gap, -width)
        }
        let frame = HwpTableCaptionFrame(
            direction: property.direction,
            textbox: textbox,
            rooms: rooms,
            originX: originX,
            verticalAlignment: caption.header.propertyInfo.verticalAlignment ?? .top,
            lines: lines,
            inlineObjects: inlineObjects
        ).fitting(tableHeight: tableSize.height)
        numbering?.recordSideCaption(frame)
        return frame
    }

    /// 캡션 글과, 문단마다 줄의 자리와, 글자처럼 놓인 개체의 문단. 가려질 문단도 조판한다 — 거기 달린
    /// 개체가 위로 올라와 보일 수 있다.
    private func captionTextbox(
        of table: CoreHwp.HwpTable,
        caption: CoreHwp.HwpCaption,
        width: CGFloat,
        index: HwpIndex,
        sizeResolver: HwpObjectSizeResolver?,
        numbering: HwpNumberingScope.Container?
    ) -> (
        HwpTextboxFrame, lines: [[HwpTableCaptionFrame.Line]],
        inlineObjects: [Int: HwpTableCaptionFrame.InlineMarker]
    ) {
        let resolver = sizeResolver?.withParagraphWidth(width)
        let measurer = HwpParagraphMeasurer(
            index: index, fontResolver: fontResolver, sizeResolver: resolver,
            attributeCache: attributeCache
        )
        let collector = HwpParagraphObjectCollector(
            index: index, fontResolver: fontResolver, sizeResolver: resolver,
            collectsTextboxes: false, attributeCache: attributeCache
        )
        let firstChildIndex = HwpNumberingScope.captionChildOffset(of: table)
        var paragraphs: [HwpLaidOutParagraph] = []
        var objects = HwpParagraphObjectCollector.Objects()
        var cursorY: CGFloat = 0
        // 칸처럼, 떠 있는 개체가 글 아래로 나오면 캡션도 거기까지다. 옆 캡션은 표보다 길어도 자리를 비우지 않는다.
        var floatingBottom: CGFloat = 0
        let direction = caption.header.captionProperty.direction
        let holdsFloatingObjects = direction == .top || direction == .bottom
        var lines: [[HwpTableCaptionFrame.Line]] = []
        var inlineObjects: [Int: HwpTableCaptionFrame.InlineMarker] = [:]
        for (offset, paragraph) in caption.paragraphArray.enumerated() {
            let scope = numbering?.paragraph(childIndex: firstChildIndex + offset)
            // 셀 문단과 같은 방식으로 잰다 — 저장된 줄 높이가 있으면 그것을 따른다.
            let replacements = HwpTextRunBuilder.captionNumberReplacements(
                in: paragraph, number: numbering?.captionNumber
            )
            // 번호가 저장할 때와 달라졌으면 저장된 줄은 다른 글의 것이다. 줄이 늘면 높이가 모자라고, 줄이 갈리는
            // 자리가 달라지면 옆 캡션이 보일 글까지 자른다. 문단 번호는 저장된 값이 없어 견줄 수 없으므로 늘 다시 잰다.
            let options = HwpParagraphMeasurer.Options(
                controlReplacements: replacements,
                preferCachedHeight: (scope?.number?.text ?? "").isEmpty
                    && replacements == HwpTextRunBuilder.captionNumberReplacements(in: paragraph, number: nil),
                rejectsLinesShorterThanObjects: true, addHalfSpacingBefore: true, number: scope?.number
            )
            let measured = measurer.measure(paragraph, width: width, options: options)
            let spacingBefore = halfSpacingBefore(of: paragraph, index: index)
            let rect = CGRect(
                x: 0, y: cursorY + spacingBefore,
                width: width, height: measured.frame.totalHeight - spacingBefore
            )
            let laidOut = HwpLaidOutParagraph(
                attributedString: measured.attributed,
                frame: measured.frame,
                rect: rect,
                paragraphId: paragraph.paraHeader.paraId,
                // 떠 있는 개체만 감싼 링크는 글에 폭이 없어, 문단에 남기면 캡션 전체로 번진다.
                hyperlinkURL: HwpDrawnTextLayout.hasHyperlinkSpan(measured.attributed)
                    ? nil : paragraph.hyperlinkURL,
                heightIsMeasured: measured.cachedLineExtent == nil,
                path: scope?.path
            ).movingInlineAnchorsToDrawnLines()
            paragraphs.append(laidOut.recordingLinesOutsideRect())
            let collected = collector.objects(
                in: paragraph, frame: laidOut.frame, paragraphRect: rect,
                firstSourceOrder: objects.nextSourceOrder, numbering: scope
            )
            objects.nextSourceOrder = collected.nextSourceOrder
            if holdsFloatingObjects { floatingBottom = max(floatingBottom, collected.floatingBottom ?? 0) }
            for (order, controlIndex) in collected.images.map({ ($0.sourceOrder, $0.controlIndex) })
                + collected.shapes.map({ ($0.sourceOrder, $0.controlIndex) })
                where collected.inlineControls.contains(controlIndex)
            {
                inlineObjects[order] = .init(paragraph: offset, controlIndex: controlIndex)
            }
            let resolved = Self.resolvingWrapperURLs(of: collected, in: laidOut)
            objects.images += resolved.images
            objects.shapes += resolved.shapes
            cursorY += measured.frame.totalHeight
            let bottom = cursorY - measured.trailingGap
            lines.append(
                measurer.savedLines(of: paragraph, laidOut: laidOut, bottom: bottom, options: options)
                    ?? HwpTableCaptionFrame.measuredLines(of: laidOut, bottom: bottom)
            )
        }
        var textbox = HwpTextboxFrame(
            outerFrame: CGRect(
                x: 0, y: 0, width: width, height: max(floatingBottom, lines.last?.last?.bottom ?? 0)
            ),
            paragraphs: paragraphs,
            borderColor: nil,
            borderWidth: 0,
            fillColor: nil,
            images: objects.images,
            shapes: objects.shapes
        )
        textbox.hasBackground = false
        return (textbox, lines, inlineObjects)
    }

    /// 개체를 감싼 링크를 문단에서 개체로 옮긴다 — 문단이 가려져도 링크가 남는다. 저장된 문단 번호는 흔히
    /// 겹치므로 문단마다 찾고, 링크가 없는 개체가 다른 문단의 링크를 열지 않게 찾는 열쇠도 지운다.
    private static func resolvingWrapperURLs(
        of collected: HwpParagraphObjectCollector.Objects, in paragraph: HwpLaidOutParagraph
    ) -> (images: [HwpCellImage], shapes: [HwpCellShape]) {
        guard !collected.images.isEmpty || !collected.shapes.isEmpty else { return ([], []) }
        let links = HwpDrawnTextLayout.wrapperHyperlinkIndex(in: [paragraph])
        func link(_ controlIndex: Int) -> String? {
            links[HwpWrapperLinkKey(
                paragraphId: paragraph.paragraphId, controlIndex: controlIndex
            )]
        }
        return (
            collected.images.map {
                var image = $0.withWrapperURL(link($0.controlIndex))
                image.isLinkResolved = true
                return image
            },
            collected.shapes.map {
                var shape = $0.withWrapperURL(link($0.controlIndex))
                shape.isLinkResolved = true
                return shape
            }
        )
    }
}
