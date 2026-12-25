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
struct HwpTableCaptionFrame: Hashable {
    let direction: CoreHwp.HwpCaptionDirection
    /// 캡션 글. 영역은 글 폭과 글 높이다.
    let textbox: HwpTextboxFrame
    /// 캡션이 표 둘레에 더하는 자리 (간격 포함).
    let rooms: HwpObjectAnchorGeometry.OuterMargins
    /// 표 왼쪽에서 캡션 왼쪽까지.
    let originX: CGFloat
    let verticalAlignment: CoreHwp.HwpListHeaderVerticalAlignment

    /// 쪽을 넘겨 나뉜 표에서 첫 조각에 붙는 캡션인가. 아래 캡션만 마지막 조각에 붙는다.
    var isPlacedOnFirstSegment: Bool {
        direction != .bottom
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
            table: table.withoutCaption,
            controlInstanceId: controlInstanceId,
            paintsBehindText: paintsBehindText,
            zOrder: zOrder,
            sourceOrder: sourceOrder,
            controlIndex: controlIndex,
            paragraphId: paragraphId
        )
    }

    /// 이 표 옆에 놓이는 캡션. 표와 같은 겹침 순서를 쓴다.
    func captionTextbox(_ caption: HwpTableCaptionFrame?, sourceOrder: Int) -> HwpCellTextbox? {
        caption.map {
            HwpCellTextbox(
                rect: $0.rect(beside: rect),
                textbox: $0.textbox,
                paintsBehindText: paintsBehindText,
                zOrder: zOrder,
                sourceOrder: sourceOrder,
                controlInstanceId: controlInstanceId,
                controlIndex: controlIndex,
                paragraphId: paragraphId
            )
        }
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

    /// 캡션을 뺀 표 — 캡션은 표 옆의 다른 블록으로 그린다.
    var withoutCaption: HwpTableFrame {
        var copy = self
        copy.caption = nil
        return copy
    }
}

extension HwpTableLayout {
    /// 옆 캡션이 표의 왼쪽과 오른쪽에 쓰는 폭. 조판하지 않고 저장된 폭과 간격으로 정해진다.
    static func sideCaptionRooms(
        of table: CoreHwp.HwpTable
    ) -> HwpObjectAnchorGeometry.OuterMargins {
        guard let property = table.caption?.header.captionProperty else { return .zero }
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
        guard let caption = table.caption, !caption.paragraphArray.isEmpty else { return nil }
        let property = caption.header.captionProperty
        let margins = HwpObjectAnchorGeometry.OuterMargins(table.commonCtrlProperty)
        let gap = HwpUnits.points(fromHwpUnit16: property.gap)
        let isBeside = property.direction == .left || property.direction == .right
        let spansMargins = !isBeside && property.includesMargin
        let width = isBeside
            ? HwpUnits.points(fromHwpUnitU: property.width)
            : tableSize.width + (spansMargins ? margins.horizontal : 0)
        let (textbox, isCut) = captionTextbox(
            of: table, caption: caption, width: max(1, width),
            maximumHeight: isBeside ? tableSize.height : nil,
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
            originX = tableSize.width + gap
        }
        return HwpTableCaptionFrame(
            direction: property.direction,
            textbox: textbox,
            rooms: rooms,
            originX: originX,
            // 표보다 긴 캡션은 정렬과 무관하게 표 위쪽에서 시작한다.
            verticalAlignment: isCut
                ? .top : caption.header.propertyInfo.verticalAlignment ?? .top
        )
    }

    /// 캡션 글과, `maximumHeight`를 넘는 줄을 뺐는지.
    private func captionTextbox(
        of table: CoreHwp.HwpTable,
        caption: CoreHwp.HwpCaption,
        width: CGFloat,
        maximumHeight: CGFloat?,
        index: HwpIndex,
        sizeResolver: HwpObjectSizeResolver?,
        numbering: HwpNumberingScope.Container?
    ) -> (textbox: HwpTextboxFrame, isCut: Bool) {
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
        var bottom: CGFloat = 0
        var isCut = false
        for (offset, paragraph) in caption.paragraphArray.enumerated() {
            let scope = numbering?.paragraph(childIndex: firstChildIndex + offset)
            // 셀 문단과 같은 방식으로 잰다 — 저장된 줄 높이가 있으면 그것을 따른다.
            let measured = measurer.measure(paragraph, width: width, options: .init(
                controlReplacements: HwpTextRunBuilder.captionNumberReplacements(
                    in: paragraph, number: numbering?.captionNumber
                ),
                preferCachedHeight: true, addHalfSpacingBefore: true, number: scope?.number
            ))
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
                hyperlinkURL: paragraph.hyperlinkURL,
                heightIsMeasured: measured.cachedLineExtent == nil,
                path: scope?.path
            )
            let contentBottom = cursorY + measured.frame.totalHeight - measured.trailingGap
            if let maximumHeight, contentBottom > maximumHeight + 0.5 {
                isCut = true
                if let visible = Self.lines(
                    of: laidOut, above: maximumHeight, keepsFirstLine: paragraphs.isEmpty
                ) {
                    paragraphs.append(visible)
                    bottom = min(maximumHeight, visible.rect.maxY)
                }
                break
            }
            paragraphs.append(laidOut)
            let collected = collector.objects(
                in: paragraph, frame: measured.frame, paragraphRect: rect,
                firstSourceOrder: objects.count, numbering: scope
            )
            objects.images.append(contentsOf: collected.images)
            objects.shapes.append(contentsOf: collected.shapes)
            cursorY += measured.frame.totalHeight
            bottom = contentBottom
        }
        let textbox = HwpTextboxFrame(
            outerFrame: CGRect(x: 0, y: 0, width: width, height: max(0, bottom)),
            paragraphs: paragraphs,
            borderColor: nil,
            borderWidth: 0,
            fillColor: nil,
            images: objects.images,
            shapes: objects.shapes
        )
        return (textbox, isCut)
    }

    /// 줄 상자가 `limit` 위에서 끝나는 앞쪽 줄만 남긴 문단. 남는 줄이 없으면 nil.
    private static func lines(
        of paragraph: HwpLaidOutParagraph, above limit: CGFloat, keepsFirstLine: Bool
    ) -> HwpLaidOutParagraph? {
        let lines = paragraph.frame.lines
        guard lines.count > 1 else { return keepsFirstLine ? paragraph : nil }
        let advances = HwpTableSplitter.lineAdvances(of: paragraph)
        var count = 0
        var top = paragraph.rect.minY
        for (line, advance) in zip(lines, advances) {
            let lineBottom = top + HwpContainerContentExtent.lineBoxHeight(of: line)
            guard lineBottom <= limit + 0.5 else { break }
            top += advance
            count += 1
        }
        if count == 0 {
            guard keepsFirstLine else { return nil }
            top += advances[0]
        }
        return HwpTableSplitter.slicedParagraph(paragraph, at: top + 0.01).top
    }
}
