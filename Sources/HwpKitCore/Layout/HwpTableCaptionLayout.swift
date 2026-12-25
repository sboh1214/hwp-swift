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
    /// 문단마다 글이 끝나는 자리 — 마지막 줄 상자의 아래. 저장된 줄 높이가 있으면 그것을 따른다.
    /// 대체 글꼴이 줄을 더 만들어도 한글이 보인 글을 가리지 않는다 (칸의 글도 같다).
    let contentBottoms: [CGFloat]
    /// 마지막 문단에서 가려진 줄에 놓인 컨트롤 서수.
    var hiddenControls: Set<Int> = []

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

    /// 높이가 `tableHeight`인 표나 표 조각 옆에 보이는 만큼만 남긴 캡션. 위·아래 캡션은 그대로다.
    ///
    /// 줄은 상자가 표 안에서 끝나야 남고, 첫 줄은 언제나 남는다. 개체는 가려진 첫 줄보다 위에서
    /// 시작하면 남는다. 잘린 캡션은 정렬과 무관하게 표 위쪽에서 시작한다.
    func fitting(tableHeight: CGFloat) -> HwpTableCaptionFrame {
        guard isBesideTable,
              let cut = contentBottoms.firstIndex(where: { $0 > tableHeight + 0.5 })
        else { return self }
        let (visible, hiddenTop) = Self.visibleLines(
            of: textbox.paragraphs[cut], above: tableHeight, keepsFirstLine: cut == 0
        )
        let bottom = visible.map { min(tableHeight, $0.rect.maxY) }
            ?? contentBottoms[..<cut].last ?? 0
        var clipped = HwpTextboxFrame(
            outerFrame: CGRect(
                x: 0, y: 0, width: textbox.outerFrame.width, height: max(0, bottom)
            ),
            paragraphs: textbox.paragraphs[..<cut] + [visible].compactMap { $0 },
            borderColor: textbox.borderColor,
            borderWidth: textbox.borderWidth,
            fillColor: textbox.fillColor,
            images: textbox.images.filter { $0.rect.minY < hiddenTop },
            shapes: textbox.shapes.filter { $0.rect.minY < hiddenTop }
        )
        clipped.hasBackground = textbox.hasBackground
        // 이미 잘린 문단을 더 자르면 앞서 가려진 컨트롤도 함께 남긴다.
        let alreadyHidden = cut == textbox.paragraphs.count - 1 ? hiddenControls : []
        return HwpTableCaptionFrame(
            direction: direction,
            textbox: clipped,
            rooms: rooms,
            originX: originX,
            verticalAlignment: .top,
            contentBottoms: contentBottoms[..<cut] + (visible == nil ? [] : [bottom]),
            hiddenControls: visible.map {
                alreadyHidden.union(Self.controls(in: textbox.paragraphs[cut]))
                    .subtracting(Self.controls(in: $0))
            } ?? []
        )
    }

    /// 문단 글에 놓인 컨트롤 서수.
    private static func controls(in paragraph: HwpLaidOutParagraph) -> Set<Int> {
        var controls: Set<Int> = []
        let text = paragraph.attributedString
        text.enumerateAttribute(
            HwpAttributedStringKey.controlIndex, in: NSRange(location: 0, length: text.length)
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
            contentBottoms: contentBottoms,
            hiddenControls: hiddenControls
        )
    }

    /// 줄 상자가 `limit` 위에서 끝나는 앞쪽 줄만 남긴 문단(남는 줄이 없으면 nil)과, 가려진 첫 줄의
    /// 위쪽.
    private static func visibleLines(
        of paragraph: HwpLaidOutParagraph, above limit: CGFloat, keepsFirstLine: Bool
    ) -> (paragraph: HwpLaidOutParagraph?, hiddenTop: CGFloat) {
        let lines = paragraph.frame.lines
        guard lines.count > 1 else {
            return keepsFirstLine
                ? (paragraph, paragraph.rect.maxY) : (nil, paragraph.rect.minY)
        }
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
            guard keepsFirstLine else { return (nil, top) }
            top += advances[0]
        }
        let kept = HwpTableSplitter.slicedParagraph(paragraph, at: top + 0.01)
        guard kept.bottom != nil else { return (kept.top, top) }
        return (kept.top.map(markedAsClipped), top)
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

/// 흐름에 놓는 표의 캡션 — 조각마다 비울 자리와 붙을 조각을 정한다. 나누지 않는 표는 조각이 하나다.
struct HwpTableSegmentCaption {
    enum Placement {
        /// 이 조각에 붙는다.
        case attached
        /// 이 조각 뒤에 따로 놓는다.
        case detached
        case absent
    }

    let direction: CoreHwp.HwpCaptionDirection?
    let rooms: HwpObjectAnchorGeometry.OuterMargins
    /// 조각에서 캡션 자리를 비우는가. 한글은 자리를 비우고 남은 높이에서 첫 행을 나눈다. 빈 단에
    /// 캡션과 한 줄(나누지 않는 표는 표 전체)이 함께 안 들어가면 비우지 않고 캡션을 따로 놓는다 —
    /// 비우면 행이 1pt씩 잘려 쪽이 끝없이 늘고, 표에 붙이면 행이나 캡션이 쪽 밖에 그려진다.
    let reservesRoom: Bool
    /// 표 위에 자리를 쓰는 캡션이 아직 안 놓였는가.
    var awaitsTop: Bool

    /// `minimumTableHeight`는 한 단에 캡션과 함께 놓을 표의 가장 낮은 높이다.
    init(of frame: HwpTableFrame, minimumTableHeight: CGFloat, columnHeight: CGFloat) {
        direction = frame.caption?.direction
        rooms = frame.captionRooms
        reservesRoom = rooms.vertical + minimumTableHeight <= columnHeight
        awaitsTop = rooms.top > 0
    }

    init(splitting frame: HwpTableFrame, columnHeight: CGFloat) {
        self.init(
            of: frame, minimumTableHeight: HwpTableSplitter.minimumSliceHeight(frame.rows[...]),
            columnHeight: columnHeight
        )
    }

    /// 다음 조각에서 비워 둘 높이. 어느 조각이 마지막일지는 행을 채운 뒤에야 알 수 있어 아래 캡션
    /// 자리는 조각마다 비운다.
    var reservedRoom: CGFloat {
        continuedRoom + (reservesRoom && awaitsTop ? rooms.top : 0)
    }

    /// 첫 조각 뒤의 조각에서 비워 둘 높이.
    var continuedRoom: CGFloat {
        reservesRoom ? rooms.bottom : 0
    }

    /// `reservedRoom`은 이 조각이 실제로 비운 높이다.
    func placement(isFirst: Bool, isLast: Bool, reservedRoom: CGFloat) -> Placement {
        switch direction {
        case .top where isFirst && (rooms.top == 0 || awaitsTop): .attached
        case .left where isFirst, .right where isFirst: .attached
        case .bottom where isLast: rooms.bottom > 0 && reservedRoom == 0 ? .detached : .attached
        default: .absent
        }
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

    /// 이 표에 붙은 캡션 — 표와 같은 컨테이너 좌표의 글상자다. 표를 옮기거나 나누는 쪽이 캡션을 따로
    /// 챙기지 않도록 표에서 셈한다.
    var caption: HwpCellTextbox? {
        table.caption.map {
            HwpCellTextbox(
                rect: $0.rect(beside: rect),
                textbox: $0.textbox,
                paintsBehindText: paintsBehindText,
                zOrder: zOrder,
                sourceOrder: sourceOrder,
                controlInstanceId: controlInstanceId,
                controlIndex: controlIndex,
                paragraphId: paragraphId,
                wrapperURL: wrapperURL
            )
        }
    }

    var readsCaptionFirst: Bool {
        table.caption?.precedesTable == true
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
        // 문단이 없는 캡션은 그리지 않으므로 자리도 비우지 않는다 (`captionFrame`).
        guard let caption = table.caption, !caption.paragraphArray.isEmpty else { return .zero }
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
        guard let caption = table.caption, !caption.paragraphArray.isEmpty else { return nil }
        let property = caption.header.captionProperty
        let margins = HwpObjectAnchorGeometry.OuterMargins(table.commonCtrlProperty)
        let gap = HwpUnits.points(fromHwpUnit16: property.gap)
        let isBeside = property.direction == .left || property.direction == .right
        let spansMargins = !isBeside && property.includesMargin
        let width = isBeside
            ? HwpUnits.points(fromHwpUnitU: property.width)
            : tableSize.width + (spansMargins ? margins.horizontal : 0)
        let (textbox, contentBottoms) = captionTextbox(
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
        let frame = HwpTableCaptionFrame(
            direction: property.direction,
            textbox: textbox,
            rooms: rooms,
            originX: originX,
            verticalAlignment: caption.header.propertyInfo.verticalAlignment ?? .top,
            contentBottoms: contentBottoms
        ).fitting(tableHeight: tableSize.height)
        numbering?.sideCaptions?.record(frame, of: caption)
        return frame
    }

    /// 캡션 글과 문단마다 글이 끝나는 자리. `maximumHeight`를 넘긴 문단 뒤는 조판하지 않는다.
    private func captionTextbox(
        of table: CoreHwp.HwpTable,
        caption: CoreHwp.HwpCaption,
        width: CGFloat,
        maximumHeight: CGFloat?,
        index: HwpIndex,
        sizeResolver: HwpObjectSizeResolver?,
        numbering: HwpNumberingScope.Container?
    ) -> (textbox: HwpTextboxFrame, contentBottoms: [CGFloat]) {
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
        var contentBottoms: [CGFloat] = []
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
            paragraphs.append(HwpLaidOutParagraph(
                attributedString: measured.attributed,
                frame: measured.frame,
                rect: rect,
                paragraphId: paragraph.paraHeader.paraId,
                hyperlinkURL: paragraph.hyperlinkURL,
                heightIsMeasured: measured.cachedLineExtent == nil,
                path: scope?.path
            ))
            let collected = collector.objects(
                in: paragraph, frame: measured.frame, paragraphRect: rect,
                firstSourceOrder: objects.count, numbering: scope
            )
            objects.images.append(contentsOf: collected.images)
            objects.shapes.append(contentsOf: collected.shapes)
            cursorY += measured.frame.totalHeight
            let bottom = cursorY - measured.trailingGap
            contentBottoms.append(bottom)
            if let maximumHeight, bottom > maximumHeight + 0.5 {
                break
            }
        }
        var textbox = HwpTextboxFrame(
            outerFrame: CGRect(
                x: 0, y: 0, width: width, height: max(0, contentBottoms.last ?? 0)
            ),
            paragraphs: paragraphs,
            borderColor: nil,
            borderWidth: 0,
            fillColor: nil,
            images: objects.images,
            shapes: objects.shapes
        )
        textbox.hasBackground = false
        return (textbox, contentBottoms)
    }
}
