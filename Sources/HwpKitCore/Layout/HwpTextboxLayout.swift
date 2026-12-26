import CoreGraphics
import CoreHwp
import Foundation

public struct HwpTextboxFrame: @unchecked Sendable, Hashable {
    /// 블록-로컬 좌표계 (origin 0,0)의 글상자 영역
    public let outerFrame: CGRect
    /// 글상자 안 문단 (텍스트 + 지오메트리 + paraId)
    public let paragraphs: [HwpLaidOutParagraph]
    public let borderColor: HwpRGBColor?
    public let borderWidth: CGFloat
    public let fillColor: HwpRGBColor?
    /// 글상자 안 그림 (블록-로컬 rect, R29 #1)
    public let images: [HwpCellImage]
    /// 글상자 안 도형 (블록-로컬 rect, R29 #1)
    public let shapes: [HwpCellShape]
    /// 채우기(`fillColor`)가 없을 때 흰 바탕을 칠하는가. 글상자는 칠하고, 표 캡션은 글과 개체만
    /// 그려 밑에 놓인 것이 비친다.
    var hasBackground = true
    /// 옆 캡션이 붙은 표의 아래 끝 (이 글상자의 좌표). 그 아래로 나간 것은 그리지만 배치가 자리를 비우지 않는다.
    var tableBottom: CGFloat?

    public init(
        outerFrame: CGRect,
        paragraphs: [HwpLaidOutParagraph],
        borderColor: HwpRGBColor?,
        borderWidth: CGFloat,
        fillColor: HwpRGBColor?,
        images: [HwpCellImage] = [],
        shapes: [HwpCellShape] = []
    ) {
        self.outerFrame = outerFrame
        self.paragraphs = paragraphs
        self.borderColor = borderColor
        self.borderWidth = borderWidth
        self.fillColor = fillColor
        self.images = images
        self.shapes = shapes
    }

    /// 문단만 바꾼 사본 — 반복 머리행 클론 표식을 다는 경로가 쓴다 (#75 리뷰 8차).
    /// 손으로 재구성하면 테두리·채움·개체 필드를 떨어뜨린다 (R52와 같은 이유로
    /// 관례가 아니라 타입으로 막는다).
    public func withParagraphs(_ paragraphs: [HwpLaidOutParagraph]) -> HwpTextboxFrame {
        var copy = HwpTextboxFrame(
            outerFrame: outerFrame,
            paragraphs: paragraphs,
            borderColor: borderColor,
            borderWidth: borderWidth,
            fillColor: fillColor,
            images: images,
            shapes: shapes
        )
        copy.hasBackground = hasBackground
        copy.tableBottom = tableBottom
        return copy
    }

    /// 글과 개체 밑을 불투명하게 칠하는가 — 페인터와 가림·claim 판정이 함께 쓴다.
    var paintsBackground: Bool {
        fillColor != nil || hasBackground
    }

    /// 이 글상자나 그 안의 개체가 칠하는 `rect`에서 배치가 비우는 만큼. `top`은 같은 좌표에서 글상자의 위 끝이다.
    func reservedPart(of rect: CGRect, top: CGFloat) -> CGRect {
        guard let tableBottom, rect.maxY > top + tableBottom else { return rect }
        guard rect.minY < top + tableBottom else { return .null }
        var reserved = rect
        reserved.size.height = top + tableBottom - rect.minY
        return reserved
    }

    /// 하위 호환: 문단 지오메트리만 필요할 때
    public var paragraphFrames: [HwpParagraphFrame] {
        paragraphs.map(\.frame)
    }
}

public struct HwpTextboxLayout {
    private let fontResolver: HwpFontResolver
    /// 글상자 문단이 본문과 같은 글자 모양 속성 캐시를 쓰게 한다 (소유는 `HwpPaginator`).
    private let attributeCache: HwpTextAttributeCache?

    public init(fontResolver: HwpFontResolver = HwpFontResolver()) {
        self.init(fontResolver: fontResolver, attributeCache: nil)
    }

    /// 캐시를 주입하는 모듈 내부용 init (`HwpTextAttributeCache` 참조).
    init(fontResolver: HwpFontResolver, attributeCache: HwpTextAttributeCache?) {
        self.fontResolver = fontResolver
        self.attributeCache = attributeCache
    }

    /// gso 컨트롤의 글상자를 레이아웃한다.
    public func layout(
        textbox: CoreHwp.HwpGenShapeObject,
        width: CGFloat,
        index: HwpIndex
    ) -> HwpTextboxFrame? {
        layout(
            components: textbox.shapeComponentArray,
            commonProperty: textbox.commonCtrlProperty,
            fallbackWidth: width,
            index: index
        )
    }

    /// 글상자 리스트를 가진 첫 개체 요소를 찾아 레이아웃한다.
    /// 텍스트 wrap 폭은 개체 폭에서 글상자 텍스트 여백 (표 90)을 뺀 값이다.
    /// 실제로 그려지는 글상자 컴포넌트 — 텍스트를 가진 **첫** 컴포넌트 하나뿐이다
    /// (묶음 개체의 둘째 이후 컴포넌트 텍스트는 렌더되지 않는다 — 남은 한계다).
    /// 탐색 목록 순회(`HwpPaginator.outlineChildParagraphs`)가 **같은 술어**를
    /// 써야 목록이 그려지지 않은 텍스트의 앵커로 안내하지 않는다.
    static func renderedTextboxComponent(
        of components: [CoreHwp.HwpShapeComponent]
    ) -> CoreHwp.HwpShapeComponent? {
        renderedTextboxComponentIndex(of: components).map { components[$0] }
    }

    /// 위와 같은 술어의 **인덱스** 형태 — 순회가 "몇 번째가 그려지는가"를
    /// 알아야 나머지 컴포넌트를 자식만 따라가는 대상으로 가를 수 있다.
    static func renderedTextboxComponentIndex(
        of components: [CoreHwp.HwpShapeComponent]
    ) -> Int? {
        components.firstIndex(where: { !$0.textBoxListArray.isEmpty })
    }

    public func layout(
        components: [CoreHwp.HwpShapeComponent],
        commonProperty: CoreHwp.HwpCommonCtrlProperty,
        fallbackWidth: CGFloat,
        index: HwpIndex,
        sizeResolver: HwpObjectSizeResolver? = nil
    ) -> HwpTextboxFrame? {
        layout(
            components: components, commonProperty: commonProperty,
            fallbackWidth: fallbackWidth, index: index, sizeResolver: sizeResolver,
            numbering: nil
        )
    }

    /// 글상자 문단의 문단 번호·개요 번호 열쇠(#158)까지 받는 모듈 내부용 레이아웃.
    /// `numbering`은 이 개체 컨트롤을 품은 문단의 열쇠에서 내려온 것이고, 글상자
    /// 문단의 자식 서수는 개체 요소 → 리스트 → 문단 순으로 펼친 평면 서수다
    /// (`HwpPaginator.childParagraphSequence`). `childOffset`은 `components`가 개체의
    /// 일부(컨테이너 수집기가 요소 하나씩 넘길 때)일 때 그 앞 요소들의 글상자 문단
    /// 수다. 공개 진입점은 열쇠 없이(라벨 없이) 조판한다.
    func layout(
        components: [CoreHwp.HwpShapeComponent],
        commonProperty: CoreHwp.HwpCommonCtrlProperty,
        fallbackWidth: CGFloat,
        index: HwpIndex,
        sizeResolver: HwpObjectSizeResolver? = nil,
        numbering: HwpNumberingScope.Container?,
        childOffset: Int = 0
    ) -> HwpTextboxFrame? {
        guard let componentIndex = Self.renderedTextboxComponentIndex(of: components)
        else { return nil }
        let component = components[componentIndex]
        let firstChildIndex = childOffset + HwpNumberingScope.textboxChildOffset(
            components: components, componentIndex: componentIndex
        )

        let info = commonProperty.propertyInfo
        let outerWidth = HwpObjectSizeResolver.width(
            commonProperty.width,
            basis: info.widthRelativeTo,
            resolver: sizeResolver
        )
        let outerHeight = HwpObjectSizeResolver.height(
            commonProperty.height,
            basis: info.heightRelativeTo,
            resolver: sizeResolver
        )
        let resolvedWidth = outerWidth > 0 ? outerWidth : fallbackWidth

        let insets = textInsets(of: component)
        let wrapWidth = max(1, resolvedWidth - insets.left - insets.right)
        var contents = laidOutContents(
            of: component,
            insets: insets,
            wrapWidth: wrapWidth,
            index: index,
            sizeResolver: sizeResolver,
            numbering: numbering,
            firstChildIndex: firstChildIndex
        )

        // 콘텐츠 하단은 문단뿐 아니라 그림/도형 자식의 extent도 포함해야
        // 한다 — 문단만 보면 slack이 과대돼 세로 정렬이 자식을 글상자 밖으로
        // 민다 (표 셀 verticallyAligned와 동일 규약, R34 #2). 문단은 마지막 줄
        // **상자** 아래까지다 — 줄 간격 여분·아래 간격은 범위 밖 (#193,
        // `HwpContainerContentExtent`).
        let contentBottom = ([contents.paragraphContentBottom].compactMap { $0 }
            + contents.images.map(\.rect.maxY)
            + contents.shapes.map(\.rect.maxY))
            .max() ?? insets.top
        let contentHeight = contentBottom + insets.bottom
        let resolvedHeight = max(outerHeight, contentHeight)

        contents = verticallyAligned(
            contents,
            component: component,
            slack: max(0, resolvedHeight - contentHeight)
        )

        let appearance = appearance(of: component)

        return HwpTextboxFrame(
            outerFrame: CGRect(x: 0, y: 0, width: resolvedWidth, height: max(0, resolvedHeight)),
            paragraphs: contents.paragraphs,
            borderColor: appearance.borderColor,
            borderWidth: appearance.borderWidth,
            fillColor: appearance.fillColor,
            images: contents.images,
            shapes: contents.shapes
        )
    }

    /// laidOutContents 결과 묶음 (문단 + 문단에 붙은 그림/도형)
    private struct LaidOutTextboxContents {
        var paragraphs: [HwpLaidOutParagraph] = []
        var images: [HwpCellImage] = []
        var shapes: [HwpCellShape] = []
        /// 마지막 문단의 마지막 줄 상자 아래 (#193) — 문단이 없으면 nil.
        var paragraphContentBottom: CGFloat?
    }

    /// 글상자 리스트의 문단들을 위에서 아래로 순차 배치하고 (블록-로컬 rect),
    /// 문단에 붙은 개체 컨트롤을 글상자 콘텐츠로 수집한다 (R29 #1 —
    /// 글상자 안 글상자는 재귀를 막기 위해 수집하지 않는다).
    private func laidOutContents(
        of component: CoreHwp.HwpShapeComponent,
        insets: TextInsets,
        wrapWidth: CGFloat,
        index: HwpIndex,
        sizeResolver: HwpObjectSizeResolver?,
        numbering: HwpNumberingScope.Container?,
        firstChildIndex: Int
    ) -> LaidOutTextboxContents {
        // 글상자는 라인 캐시 높이를 쓰지 않는다 — CT 측정 그대로 (픽셀 정합)
        // '문단' 기준 개체는 글상자 안에서 wrap 폭을 기준으로 해석한다 (#2)
        let boxResolver = sizeResolver?.withParagraphWidth(wrapWidth)
        let measurer = HwpParagraphMeasurer(
            index: index,
            fontResolver: fontResolver,
            sizeResolver: boxResolver,
            attributeCache: attributeCache
        )
        let collector = HwpParagraphObjectCollector(
            index: index,
            fontResolver: fontResolver,
            sizeResolver: boxResolver,
            collectsTextboxes: false,
            attributeCache: attributeCache
        )
        var contents = LaidOutTextboxContents()
        var contentY = insets.top
        var nextSourceOrder = 0
        // 글상자 문단의 번호 경로 서수 — 리스트를 지나며 이어 센다 (#158).
        var childIndex = firstChildIndex
        for list in component.textBoxListArray {
            for paragraph in list.paragraphArray {
                let scope = numbering?.paragraph(childIndex: childIndex)
                childIndex += 1
                let measured = measurer.measure(
                    paragraph, width: wrapWidth, options: .init(number: scope?.number)
                )
                // 위 간격만큼 rect 상단을 내린다 — 표 셀과 같은 규약 (한글 실측 #193: 위
                // 간격 10pt 문단의 첫 줄 상자가 그만큼 아래).
                let spacingBefore = HwpContainerContentExtent.spacingBefore(
                    of: paragraph, index: index
                )
                let rect = CGRect(
                    x: insets.left, y: contentY + spacingBefore,
                    width: wrapWidth, height: measured.frame.totalHeight - spacingBefore
                )
                contents.paragraphs.append(HwpLaidOutParagraph(
                    attributedString: measured.attributed,
                    frame: measured.frame,
                    rect: rect,
                    paragraphId: paragraph.paraHeader.paraId,
                    hyperlinkURL: paragraph.hyperlinkURL,
                    path: scope?.path
                ))
                let collected = collector.objects(
                    in: paragraph, frame: measured.frame, paragraphRect: rect,
                    firstSourceOrder: nextSourceOrder,
                    numbering: scope
                )
                contents.images.append(contentsOf: collected.images)
                contents.shapes.append(contentsOf: collected.shapes)
                nextSourceOrder = collected.nextSourceOrder
                contentY += measured.frame.totalHeight
                contents.paragraphContentBottom = contentY - measured.trailingGap
            }
        }
        return contents
    }

    /// 세로 정렬 (표 89 리스트 헤더 속성)에 따라 콘텐츠 rect를 아래로 민다.
    private func verticallyAligned(
        _ contents: LaidOutTextboxContents,
        component: CoreHwp.HwpShapeComponent,
        slack: CGFloat
    ) -> LaidOutTextboxContents {
        let alignment = component.textBoxListArray.first?
            .header.propertyInfo.verticalAlignment ?? .top
        let offset: CGFloat = switch alignment {
        case .top: 0
        case .center: slack / 2
        case .bottom: slack
        }
        guard offset > 0 else { return contents }
        var shifted = LaidOutTextboxContents()
        shifted.paragraphs = contents.paragraphs.map { paragraph in
            HwpLaidOutParagraph(
                attributedString: paragraph.attributedString,
                frame: paragraph.frame,
                rect: paragraph.rect.offsetBy(dx: 0, dy: offset),
                paragraphId: paragraph.paragraphId,
                hyperlinkURL: paragraph.hyperlinkURL,
                heightIsMeasured: paragraph.heightIsMeasured,
                path: paragraph.path
            )
        }
        shifted.images = contents.images.map { $0.offsetBy(deltaX: 0, deltaY: offset) }
        shifted.shapes = contents.shapes.map { $0.withRect($0.rect.offsetBy(dx: 0, dy: offset)) }
        return shifted
    }

    /// 글상자 텍스트 여백 (표 90). 정보가 없으면 0.
    private struct TextInsets {
        var left: CGFloat = 0
        var right: CGFloat = 0
        var top: CGFloat = 0
        var bottom: CGFloat = 0
    }

    private func textInsets(of component: CoreHwp.HwpShapeComponent) -> TextInsets {
        guard let info = component.textBoxListArray.first?.textBoxInfo else {
            return TextInsets()
        }
        return TextInsets(
            left: max(0, HwpUnits.points(fromHwpUnit16: info.leftMargin)),
            right: max(0, HwpUnits.points(fromHwpUnit16: info.rightMargin)),
            top: max(0, HwpUnits.points(fromHwpUnit16: info.topMargin)),
            bottom: max(0, HwpUnits.points(fromHwpUnit16: info.bottomMargin))
        )
    }

    /// 개체 요소 세부에서 해석한 테두리/채우기 외형
    private struct Appearance {
        var borderColor: HwpRGBColor?
        var borderWidth: CGFloat = 0
        var fillColor: HwpRGBColor?
    }

    private func appearance(of component: CoreHwp.HwpShapeComponent) -> Appearance {
        var appearance = Appearance()
        guard let detail = component.detail else { return appearance }
        if let borderLine = detail.borderLine, borderLine.hasVisibleLine {
            appearance.borderColor = HwpRGBColor(borderLine.color)
            let width = HwpUnits.points(fromHwpUnit: borderLine.width)
            appearance.borderWidth = width > 0 ? width : 1
        }
        if let fill = detail.fill, fill.hasSolidFill,
           let background = fill.solidBackgroundColor
        {
            appearance.fillColor = HwpRGBColor(background)
        }
        return appearance
    }
}

public extension HwpTextboxFrame {
    /// 페인터가 **실제로 긋는** 테두리 폭 — 0.7pt 미만은 보이지 않아 끌어올린다.
    /// `textboxCommands`와 이 하나를 공유해야 자격·커버리지가 상위집합이 된다
    /// (R62 — 저작 폭만 보면 0.3pt 테두리의 보이는 절반이 빠진다).
    var effectiveBorderWidth: CGFloat {
        guard borderColor != nil, borderWidth > 0 else { return 0 }
        return max(0.7, borderWidth)
    }

    /// 글상자가 하이퍼링크를 품는지 (문단·자식 개체 재귀, R61)
    var hasHyperlink: Bool {
        paragraphs.contains { $0.hasHyperlink }
            || images.contains { $0.wrapperURL != nil }
            || shapes.contains { $0.wrapperURL != nil }
    }
}
