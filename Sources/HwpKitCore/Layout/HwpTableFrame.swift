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
    public var paragraphs: [HwpLaidOutParagraph] {
        paragraphList.array
    }

    let paragraphList: HwpTableCellParagraphs
    public internal(set) var borders: HwpBorderSet
    public let fillColor: HwpRGBColor?
    /// 셀 안 중첩 표 (문단 뒤에 쌓인다)
    public var nestedTables: [HwpNestedTableFrame] {
        objects.nestedTables
    }

    /// 셀 안 그림 (문단 줄 위치에 배치)
    public var images: [HwpCellImage] {
        objects.images.array
    }

    /// 셀 안 도형 (문단 줄 위치에 배치, R29 #1)
    public var shapes: [HwpCellShape] {
        objects.shapes.array
    }

    /// 셀 안 글상자 (문단 줄 위치에 배치, R29 #1)
    public var textboxes: [HwpCellTextbox] {
        objects.textboxes.array
    }

    let objects: HwpTableCellObjects
    /// 테두리 맥락 — 이웃 칸과 이은 단선 변의 자리(#238·#246), 여러 줄·물결 변의 모서리 맥락,
    /// 그리는 차례(#246). 셀 혼자로는 알 수 없어 표가 셀 배치에서 셈해 싣는다 (`HwpTableFrame.init`,
    /// `HwpBorderChaining`). 기본은 맥락 없는 칸 혼자의 테두리.
    var borderContext: HwpBorderContext = .none
    /// 내용이 칸 상자 안에 놓인 자리 — 쪽 끝에서 행을 자를 때 두 조각의 내용을 다시 놓는 데 쓴다
    /// (`HwpTableSplitter.fillToPageEnd`). 기본은 여백 없는 위 정렬이다.
    var contentPlacement: HwpTableCellContentPlacement = .init()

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
        self.init(
            cellFrame: cellFrame, row: row, column: column, rowSpan: rowSpan,
            columnSpan: columnSpan, paragraphList: HwpTableCellParagraphs(paragraphs),
            borders: borders, fillColor: fillColor, objects: HwpTableCellObjects(
                nestedTables: nestedTables, images: images, shapes: shapes, textboxes: textboxes
            )
        )
    }

    init(
        cellFrame: CGRect,
        row: Int,
        column: Int,
        rowSpan: Int,
        columnSpan: Int,
        paragraphList: HwpTableCellParagraphs,
        borders: HwpBorderSet,
        fillColor: HwpRGBColor?,
        objects: HwpTableCellObjects
    ) {
        self.cellFrame = cellFrame
        self.row = row
        self.column = column
        self.rowSpan = rowSpan
        self.columnSpan = columnSpan
        self.paragraphList = paragraphList
        self.borders = borders
        self.fillColor = fillColor
        self.objects = objects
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
    /// 셀 단위 강제 절단은 문단과 개체를 각자 다른 규칙으로 조각에
    /// 배정한다 — 그림은 절단면에 걸치면 **양쪽에 복사**되고, 도형·글상자는 midY로,
    /// 중첩 표는 minY로 간다. U+FFFC run이 남지 않은 조각에서는 (문단, 서수) 조회가
    /// 실패하므로 짝이 온전한 지금 해석해 실어 보낸다. 이미 고정된 값은 덮지
    /// 않는다 — 여러 페이지에 걸친 표는 조각이 **다시** 쪼개진다.
    ///
    /// 조회는 셀마다 색인 하나로 한다(`wrapperHyperlinkIndex`) — 개체마다 문단을 처음부터 훑으면 문단마다
    /// 개체가 붙은 셀이 이차가 된다. 찾을 개체가 없으면 색인도 만들지 않는다.
    public func resolvingWrapperURLs() -> HwpTableCellFrame {
        var index: [HwpWrapperLinkKey: String]?
        func resolved(_ paragraphId: UInt32, _ controlIndex: Int) -> String? {
            guard controlIndex >= 0 else { return nil }
            let links = index ?? HwpDrawnTextLayout.wrapperHyperlinkIndex(in: paragraphs)
            index = links
            return links[HwpWrapperLinkKey(paragraphId: paragraphId, controlIndex: controlIndex)]
        }
        return replacingContents(
            frame: cellFrame, paragraphs: paragraphList, objects: HwpTableCellObjects(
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
        )
        .withBorderContext(borderContext)
    }

    /// 셀과 모든 콘텐츠 지오메트리를 deltaY만큼 이동한 사본 (분할 세그먼트 이동).
    public func offsetBy(deltaY: CGFloat) -> HwpTableCellFrame {
        // 쪽에 실리는 조각이 남은 칸의 내용까지 붙들지 않게 제 내용만 담는다.
        let shifted = shifted(by: deltaY)
        return shifted.replacingContents(
            frame: shifted.cellFrame, paragraphs: shifted.paragraphList.flattened,
            objects: shifted.objects.flattened
        )
        // 테두리 맥락은 칸 모서리 기준이라 옮겨도 그대로다
        .withBorderContext(borderContext)
    }

    /// 상자와 내용을 옮긴 사본 — 내용은 배열로 펴지 않고 옮긴 거리만 적는다. 남은 행에 둘 칸은 이것으로 옮긴다.
    func shifted(by deltaY: CGFloat) -> HwpTableCellFrame {
        replacingContents(
            frame: cellFrame.offsetBy(dx: 0, dy: deltaY),
            paragraphs: paragraphList.offsetBy(deltaY: deltaY),
            objects: objects.offsetBy(deltaY: deltaY)
        )
        .withBorderContext(borderContext)
    }

    /// 상자는 두고 내용만 옮긴 사본.
    func movingContents(by deltaY: CGFloat) -> HwpTableCellFrame {
        guard deltaY != 0 else { return self }
        return replacingContents(
            frame: cellFrame, paragraphs: paragraphList.offsetBy(deltaY: deltaY),
            objects: objects.offsetBy(deltaY: deltaY)
        )
    }

    /// 문단이 위에서부터 차례로 놓였는지 잰 사본 (`HwpTableCellParagraphs.checkingOrder`)
    func checkingParagraphOrder() -> HwpTableCellFrame {
        guard paragraphList.isInOrder == nil else { return self }
        return replacingContents(
            frame: cellFrame, paragraphs: paragraphList.checkingOrder(), objects: objects
        )
        .withBorderContext(borderContext)
    }

    /// 상자와 내용만 바꾼 사본 — 새 콘텐츠 종류가 누락되지 않게 여기 한 곳에서만 만든다.
    func replacingContents(
        frame: CGRect, paragraphs: HwpTableCellParagraphs, objects: HwpTableCellObjects
    ) -> HwpTableCellFrame {
        HwpTableCellFrame(
            cellFrame: frame,
            row: row,
            column: column,
            rowSpan: rowSpan,
            columnSpan: columnSpan,
            paragraphList: paragraphs,
            borders: borders,
            fillColor: fillColor,
            objects: objects
        )
        .withContentPlacement(contentPlacement)
    }
}

public struct HwpTableRowFrame: @unchecked Sendable, Hashable {
    public let rowFrame: CGRect
    public let cells: [HwpTableCellFrame]
    /// 행이 차지하는 바닥 — 뒤 행까지 뻗은 병합 칸을 함께 센다. 이어진 각주가 물러나기를 기다리는 표는 쪽마다 다시 묻는데,
    /// 그때마다 칸을 모두 훑으면 쪽 수 × 칸 수가 든다 (PR 리뷰).
    let extent: CGFloat

    public init(rowFrame: CGRect, cells: [HwpTableCellFrame]) {
        self.rowFrame = rowFrame
        self.cells = cells
        extent = cells.reduce(rowFrame.maxY) { extent, cell in
            cell.rowSpan > 1 ? max(extent, cell.cellFrame.maxY) : extent
        }
    }
}

public struct HwpTableFrame: @unchecked Sendable, Hashable {
    /// 표-로컬 좌표계의 전체 영역 (origin 0,0)
    public let outerFrame: CGRect
    public let rows: [HwpTableRowFrame]
    public let borderColor: HwpRGBColor
    public let borderWidth: CGFloat
    /// 문서의 어느 표인가 — 쪽 끝에서 갈린 조각들이 같은 값을 든다. 조판을 거치지 않고 만든 프레임은 nil이다.
    private(set) var occurrence: HwpTableOccurrence?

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

    func identified(as occurrence: HwpTableOccurrence?) -> HwpTableFrame {
        var frame = self
        frame.occurrence = occurrence
        return frame
    }
}

/// 문서에서 표 하나의 자리 — 표를 품은 문단의 경로와 그 문단 안 컨트롤 서수. 인스턴스 id(표 69)는 표끼리 겹칠 수
/// 있어 (파서가 중복을 거부하지 않고 기본값이 0이다) 같은 표인지를 가리지 못한다.
struct HwpTableOccurrence: Hashable {
    let hostPath: HwpParagraphPath
    let controlIndex: Int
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
            || nestedTables.contains { $0.wrapperURL != nil || $0.table.hasHyperlink }
    }
}

public extension HwpTableFrame {
    /// 표가 하이퍼링크를 품는지 (셀 재귀, R61)
    var hasHyperlink: Bool {
        rows.contains { $0.cells.contains { $0.hasHyperlink } }
    }
}
