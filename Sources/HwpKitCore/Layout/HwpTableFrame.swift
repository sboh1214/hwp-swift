import CoreGraphics
import CoreHwp
import Foundation

public struct HwpTableCellFrame: @unchecked Sendable, Hashable {
    /// 표-로컬 좌표계 (origin 0,0 top-left, y-down)의 셀 영역
    public let cellFrame: CGRect
    /// grid 상 위치 (편집/히트테스트용 모델 참조)
    public let row: Int
    public let column: Int
    public let rowSpan: Int
    public let columnSpan: Int
    /// 셀 안 문단 (텍스트 + 지오메트리 + paraId)
    public let paragraphs: [HwpLaidOutParagraph]
    public let borders: HwpBorderSet
    public let fillColor: HwpRGBColor?
    /// 셀 안 중첩 표 (문단 뒤에 쌓인다)
    public let nestedTables: [HwpNestedTableFrame]
    /// 셀 안 그림 (문단 줄 위치에 배치)
    public let images: [HwpCellImage]
    /// 셀 안 도형 (문단 줄 위치에 배치, R29 #1)
    public let shapes: [HwpCellShape]
    /// 셀 안 글상자 (문단 줄 위치에 배치, R29 #1)
    public let textboxes: [HwpCellTextbox]
    /// 테두리 맥락 — 이웃 칸과 이은 단선 변의 자리(#238·#246), 여러 줄·물결 변의 모서리 맥락,
    /// 그리는 차례(#246). 셀 혼자로는 알 수 없어 표가 셀 배치에서 셈해 싣는다 (`HwpTableFrame.init`,
    /// `HwpBorderChaining`). 기본은 맥락 없는 칸 혼자의 테두리.
    var borderContext: HwpBorderContext = .none
    /// 행을 나눌 때 조각의 내용만으로는 알 수 없는 것.
    var splitContext = SplitContext()

    /// 칸을 배치할 때 내용 아래에 둔 높이로는 남은 띠가 안쪽 여백뿐인지 가린다 (`HwpTableSplitter.leavesOnlyPadding`).
    struct SplitContext: Hashable {
        /// 아래 안쪽 여백
        var padding: CGFloat = 0
        /// 행의 저작 높이나 옆 칸 때문에 내용과 안쪽 여백 사이에 남은 빈자리
        var blank: CGFloat = 0
        /// 캡션이 있는 안쪽 표를 앞 조각에 실은 칸의 나머지인가. 나머지도 같은 규칙으로 나눈다 (`keepsPiecesWhole`).
        var followsCaptionedTable = false
    }

    public init(
        cellFrame: CGRect,
        row: Int,
        column: Int,
        rowSpan: Int,
        columnSpan: Int,
        paragraphs: [HwpLaidOutParagraph],
        borders: HwpBorderSet,
        fillColor: HwpRGBColor?,
        nestedTables: [HwpNestedTableFrame] = [],
        images: [HwpCellImage] = [],
        shapes: [HwpCellShape] = [],
        textboxes: [HwpCellTextbox] = []
    ) {
        self.cellFrame = cellFrame
        self.row = row
        self.column = column
        self.rowSpan = rowSpan
        self.columnSpan = columnSpan
        self.paragraphs = paragraphs
        self.borders = borders
        self.fillColor = fillColor
        self.nestedTables = nestedTables
        self.images = images
        self.shapes = shapes
        self.textboxes = textboxes
    }

    /// 이 지점에 셀이 **칠했는가** — 채움 ∪ 테두리 4띠 (표-로컬 좌표).
    ///
    /// 안 채운 셀도 칸막이는 그리므로 그 선 위의 탭은 이 셀을 가리킨다 (R55).
    /// 띠 산식은 페인터 (`HwpPaintListBuilder.borderCommands`) 와 **같아야** 한다 —
    /// 갈리면 보이는 선 위의 탭이 아래 블록으로 새거나 그 반대가 된다. 점선·물결의
    /// 빈 자리도 띠로 친다 (한글도 선 위 탭은 셀을 가리킨다).
    public func paints(_ point: CGPoint) -> Bool {
        if fillColor != nil, cellFrame.contains(point) {
            return true
        }
        return borderRects.contains { $0.contains(point) }
    }

    /// 테두리 히트 띠 (모서리 중심, 연장 포함) — 페인터가 칠하는 변의 띠와, 이웃 칸과 이은 변
    /// 가운데 제 몫의 요소가 없어 칠하지 않는 변의 모서리 구간 띠 (점선의 빈 자리처럼 선 위다, #238).
    /// 경로 없이 띠만 만든다
    private var borderRects: [CGRect] {
        borders.bands(around: cellFrame, context: borderContext)
    }

    /// 분할 **전에** 감싼 링크를 개체에 고정한 사본 (R58).
    ///
    /// `HwpTableSplitter.splitCell`은 문단과 개체를 각자 다른 규칙으로 조각에
    /// 배정한다 — 그림은 절단면에 걸치면 **양쪽에 복사**되고, 도형·글상자는 midY로,
    /// 중첩 표는 minY로 간다. U+FFFC run이 남지 않은 조각에서는 (문단, 서수) 조회가
    /// 실패하므로 짝이 온전한 지금 해석해 실어 보낸다. 이미 고정된 값은 덮지
    /// 않는다 — 여러 페이지에 걸친 표는 조각이 **다시** 쪼개진다.
    public func resolvingWrapperURLs() -> HwpTableCellFrame {
        func resolved(_ paragraphId: UInt32, _ controlIndex: Int) -> String? {
            HwpDrawnTextLayout.wrapperHyperlinkURL(
                in: paragraphs, paragraphId: paragraphId, controlIndex: controlIndex
            )
        }
        let copy = HwpTableCellFrame(
            cellFrame: cellFrame,
            row: row,
            column: column,
            rowSpan: rowSpan,
            columnSpan: columnSpan,
            paragraphs: paragraphs,
            borders: borders,
            fillColor: fillColor,
            nestedTables: nestedTables.map {
                $0.withWrapperURL($0.wrapperURL ?? resolved($0.paragraphId, $0.controlIndex))
            },
            images: images.map {
                $0.withWrapperURL($0.wrapperURL ?? resolved($0.paragraphId, $0.controlIndex))
            },
            shapes: shapes.map {
                $0.withWrapperURL($0.wrapperURL ?? resolved($0.paragraphId, $0.controlIndex))
            },
            textboxes: textboxes.map {
                $0.withWrapperURL($0.wrapperURL ?? resolved($0.paragraphId, $0.controlIndex))
            }
        )
        return copy.withBorderContext(borderContext).withSplitContext(splitContext)
    }

    func withSplitContext(_ space: SplitContext) -> HwpTableCellFrame {
        var copy = self
        copy.splitContext = space
        return copy
    }

    /// 셀과 모든 콘텐츠 지오메트리를 deltaY만큼 이동한 사본 (분할 세그먼트 이동).
    /// 새 콘텐츠 종류가 누락되지 않게 이동 산식은 여기 한 곳에만 둔다.
    public func offsetBy(deltaY: CGFloat) -> HwpTableCellFrame {
        HwpTableCellFrame(
            cellFrame: cellFrame.offsetBy(dx: 0, dy: deltaY),
            row: row,
            column: column,
            rowSpan: rowSpan,
            columnSpan: columnSpan,
            paragraphs: paragraphs.map { paragraph in
                HwpLaidOutParagraph(
                    attributedString: paragraph.attributedString,
                    frame: paragraph.frame,
                    rect: paragraph.rect.offsetBy(dx: 0, dy: deltaY),
                    paragraphId: paragraph.paragraphId,
                    hyperlinkURL: paragraph.hyperlinkURL,
                    heightIsMeasured: paragraph.heightIsMeasured,
                    path: paragraph.path
                )
            },
            borders: borders,
            fillColor: fillColor,
            nestedTables: nestedTables.map {
                $0.withRect($0.rect.offsetBy(dx: 0, dy: deltaY))
            },
            images: images.map { $0.offsetBy(deltaX: 0, deltaY: deltaY) },
            shapes: shapes.map { $0.withRect($0.rect.offsetBy(dx: 0, dy: deltaY)) },
            textboxes: textboxes.map { $0.withRect($0.rect.offsetBy(dx: 0, dy: deltaY)) }
        )
        // 테두리 맥락은 칸 모서리 기준이라 옮겨도 그대로다
        .withBorderContext(borderContext).withSplitContext(splitContext)
    }
}

public struct HwpTableRowFrame: @unchecked Sendable, Hashable {
    public let rowFrame: CGRect
    public let cells: [HwpTableCellFrame]

    public init(rowFrame: CGRect, cells: [HwpTableCellFrame]) {
        self.rowFrame = rowFrame
        self.cells = cells
    }
}

public struct HwpTableFrame: @unchecked Sendable, Hashable {
    /// 표-로컬 좌표계의 전체 영역 (origin 0,0)
    public let outerFrame: CGRect
    public let rows: [HwpTableRowFrame]
    public let borderColor: HwpRGBColor
    public let borderWidth: CGFloat
    /// 표 바깥에 놓이는 캡션. 본문의 표는 옆에 놓인 다른 블록으로 그리므로 표 블록에는 없고
    /// (`withoutCaption`), 셀과 각주 안의 표는 그대로 지녀 표를 따라다닌다
    /// (`HwpNestedTableFrame.caption`).
    var caption: HwpTableCaptionFrame?

    /// 셀 테두리의 맥락(단선 이음·모서리·그리는 차례)은 이 표의 셀 배치로 셈한다 (#238·#246) —
    /// `rows`의 칸이 싣고 온 맥락은 버리고 새로 셈한다 (쪽 조각·옮겨 온 칸도 이 표 기준이 된다).
    public init(
        outerFrame: CGRect,
        rows: [HwpTableRowFrame],
        borderColor: HwpRGBColor,
        borderWidth: CGFloat
    ) {
        self.outerFrame = outerFrame
        self.rows = HwpBorderChaining.chained(rows)
        self.borderColor = borderColor
        self.borderWidth = borderWidth
    }
}

extension HwpTableLayout.PlacedCell {
    /// 내용과 위아래 안쪽 여백이 쓰는 높이. 저작된 칸 높이는 이보다 클 수 있다.
    var usedHeight: CGFloat {
        let content = authoredHeight > 0 ? cachedCellHeight ?? contentHeight : contentHeight
        return max(content, floatingObjectHeight)
    }

    /// `cellRect`에 놓은 내용의 아래. 글 앞·뒤로 놓여 칸의 자리를 쓰지 않는 표는 내용으로 세지 않는다 — 그런 표 때문에
    /// 가운데나 아래로 정렬하지 못한 칸에는 빈자리가 아래에 남는다.
    func splitContext(
        below contents: HwpTableLayout.LaidOutCellContents, in cellRect: CGRect, padding: CGFloat
    ) -> HwpTableCellFrame.SplitContext {
        let drawnBottom = contents.nestedTables.filter { !$0.isOverlay }.map(\.boxRect.maxY)
            .reduce(contents.paragraphContentBottom ?? cellRect.minY, max)
        let blank = min(
            cellRect.maxY - padding - drawnBottom, cellRect.height - usedHeight - contents.alignmentOffset
        )
        return .init(padding: padding, blank: max(0, blank))
    }
}

// MARK: - borderFill 참조 해석

extension HwpTableLayout {
    /// borderFill 참조는 1-based (0 = 없음) 관례를 따르되, 관례 밖 파일을 위해 원래 id도 시도한다.
    func resolvedBorderFill(id: UInt16, index: HwpIndex) -> CoreHwp.HwpBorderFill? {
        guard id > 0 else { return nil }
        return index.borderFill(id: UInt32(id) - 1) ?? index.borderFill(id: UInt32(id))
    }

    /// 칸의 테두리 — `cellSpacing`은 표의 셀 간격(pt, 표 76)이라 셀 간격이 있는 표의 칸 상자
    /// 규칙(#243)을 테두리가 스스로 고르게 싣는다
    func borders(
        from borderFill: CoreHwp.HwpBorderFill?, cellSpacing: CGFloat = 0
    ) -> HwpBorderSet {
        guard let borderFill, borderFill.borderLineArray.count == 4 else {
            return .uniform(
                width: 0.5, color: HwpRGBColor(red: 0, green: 0, blue: 0), cellSpacing: cellSpacing
            )
        }
        // 4방향 순서: 왼쪽/오른쪽/위쪽/아래쪽 (표 23)
        let lines = borderFill.borderLineArray
        func width(_ line: CoreHwp.HwpBorderLine) -> CGFloat {
            // 선 종류가 없어도 (표 25 type 0 = 선 없음) 굵기 값은 남아 있고 (CCL 한글.app 실측) 한글은
            // 그 굵기를 모서리 계산에 쓴다 (#246) — 그리지 않는 것은 `HwpBorderSet`이 모양으로 가른다
            CGFloat(CoreHwp.HwpBorderFill.borderThicknessPoints(at: line.thickness))
        }
        func color(_ line: CoreHwp.HwpBorderLine) -> HwpRGBColor {
            HwpRGBColor(line.color)
        }
        return HwpBorderSet(
            top: width(lines[2]),
            bottom: width(lines[3]),
            left: width(lines[0]),
            right: width(lines[1]),
            topColor: color(lines[2]),
            bottomColor: color(lines[3]),
            leftColor: color(lines[0]),
            rightColor: color(lines[1]),
            topShape: lines[2].type ?? .line,
            bottomShape: lines[3].type ?? .line,
            leftShape: lines[0].type ?? .line,
            rightShape: lines[1].type ?? .line,
            cellSpacing: cellSpacing
        )
    }

    func fillColor(from borderFill: CoreHwp.HwpBorderFill?) -> HwpRGBColor? {
        guard let fill = borderFill?.fill, fill.hasSolidFill,
              let background = fill.solidBackgroundColor
        else { return nil }
        return HwpRGBColor(background)
    }

    func outerBorderColor(table: CoreHwp.HwpTable, index: HwpIndex) -> HwpRGBColor {
        let resolved = resolvedBorderFill(id: table.tableProperty.borderFillId, index: index)
        guard let line = resolved?.borderLineArray.first else {
            return HwpRGBColor(red: 0, green: 0, blue: 0)
        }
        return HwpRGBColor(line.color)
    }
}

extension HwpTableCellFrame {
    /// `paints` ∪ 이 셀 안 중첩 표의 칠(재귀) — `tableGridPosition`용 모듈 안 헬퍼 (PR 리뷰)
    func paintsIncludingNestedTables(_ point: CGPoint) -> Bool {
        paints(point) || nestedTableContentPaints(point)
    }

    /// 이 셀이 **제 변으로** 칠했는가 — 채움 ∪ 이웃 칸과 잇지 않은 것처럼 본 제 변의 띠 ∪ 중첩 표의 칠.
    /// 이은 실선은 자리 0을 담은 조각(보통 첫 조각)이 사슬 전체를 긋고 그 띠도 사슬 전체라 (#246) `paints`로 셀을 고르면
    /// 다른 칸의 바깥 테두리 위 점이 첫 칸으로 간다 — `tableGridPosition`은 이것으로 그 점의 칸을 고른다
    /// (표의 claim `HwpTableFrame.paints`는 그대로 사슬 띠다).
    func paintsWithOwnEdges(_ point: CGPoint) -> Bool {
        if fillColor != nil, cellFrame.contains(point) {
            return true
        }
        var own = borderContext
        own.top = nil
        own.bottom = nil
        own.left = nil
        own.right = nil
        return borders.bands(around: cellFrame, context: own).contains { $0.contains(point) }
            || nestedTableContentPaints(point)
    }

    private func nestedTableContentPaints(_ point: CGPoint) -> Bool {
        nestedTables.contains {
            $0.table.paints(CGPoint(x: point.x - $0.rect.minX, y: point.y - $0.rect.minY))
        }
    }
}

public extension HwpTableFrame {
    /// 표가 이 지점에 칠했는가 (표-로컬 좌표) — 셀 채움·테두리 ∪ 중첩 표 재귀.
    /// `tableHit`의 순회와 같은 분해라 히트 결과와 갈리지 않는다 (R55).
    func paints(_ point: CGPoint) -> Bool {
        rows.contains { $0.cells.contains { $0.paintsIncludingNestedTables(point) } }
    }
}

public extension HwpRGBColor {
    init(_ color: CoreHwp.HwpColor) {
        self.init(
            red: CGFloat(color.red) / 255,
            green: CGFloat(color.green) / 255,
            blue: CGFloat(color.blue) / 255
        )
    }
}

public extension HwpTableCellFrame {
    /// 셀이 하이퍼링크를 품는지 (문단·개체·글상자·중첩 표 재귀, R61)
    var hasHyperlink: Bool {
        paragraphs.contains { $0.hasHyperlink }
            || images.contains { $0.wrapperURL != nil }
            || shapes.contains { $0.wrapperURL != nil }
            || textboxes.contains { $0.wrapperURL != nil || $0.textbox.hasHyperlink }
            || nestedTables.contains(where: \.hasHyperlink)
    }
}

public extension HwpTableFrame {
    /// 표가 하이퍼링크를 품는지 (셀 재귀, R61). 캡션은 표를 담은 쪽이 그리므로 보지 않는다
    /// (`HwpNestedTableFrame.hasHyperlink`).
    var hasHyperlink: Bool {
        rows.contains { $0.cells.contains { $0.hasHyperlink } }
    }
}
