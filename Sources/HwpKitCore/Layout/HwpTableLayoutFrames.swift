import CoreGraphics
import CoreHwp
import CoreText
import Foundation

// MARK: - 행/셀 프레임 조립 (레이아웃 결과 → HwpTableRowFrame/HwpTableCellFrame)

extension HwpTableLayout {
    /// 셀 안 문단 하나의 레이아웃 결과 (문단 텍스트 + 그 문단에 붙은 중첩 표)
    struct PlacedCellContent {
        let paragraph: CoreHwp.HwpParagraph
        let frame: HwpParagraphFrame
        /// 이 문단의 번호 열쇠 (#158) — 측정(`measuredCellContents`)이 라벨을 붙여
        /// 잰 그 번호로 배치(`laidOutContents`)가 같은 문자열을 다시 만들고, 문단
        /// 안 글상자·중첩 표는 여기서 한 겹 더 내려간다.
        let numbering: HwpNumberingScope?
        /// 측정이 라인 캐시 높이를 썼을 때 그 줄 상자 범위 (#160). CT 측정 문단은 nil.
        let cachedLineExtent: HwpParagraphLayout.CachedLineExtent?
        /// `frame.totalHeight` 가운데 마지막 줄 상자 아래 몫 — 그 줄의 줄 간격 여분과 문단
        /// 아래 간격 (#193, `HwpParagraphMeasurer.Result.trailingGap` — 음수일 수 있다). 셀
        /// 내용 범위(행 높이·세로 정렬)는 마지막 문단에서 이만큼을 뺀 자리에서 끝난다.
        let trailingGap: CGFloat
        let nestedTables: [PlacedNestedTable]

        var totalHeight: CGFloat {
            frame.totalHeight + stackedTables.reduce(CGFloat(0)) {
                $0 + $1.frame.outerFrame.height
            }
        }

        /// 이 문단이 셀의 마지막 콘텐츠일 때 내용 범위 밖으로 빠지는 몫 — 중첩 표가 뒤에
        /// 붙으면 범위가 그 표 바닥에서 끝나므로 0이다.
        var trailingGapIfLast: CGFloat {
            stackedTables.isEmpty ? trailingGap : 0
        }
    }

    /// 행 높이 = max(저작된 셀 높이, 콘텐츠 높이). span 셀은 마지막 행에 나머지를 반영.
    /// 셀 문단 전부가 라인 캐시로 측정된 셀은 저작된 높이 (표 80)를 신뢰한다 —
    /// 캐시 합 + 여백 근사가 저작 높이를 살짝 넘겨 표가 부풀면 페이지 분할이
    /// 한글과 어긋난다 (헌법주석 실측). 단 저작 높이가 캐시 줄 상자를 쌓은 높이 +
    /// 위아래 여백(`cachedCellHeight`)보다 **작으면** 그 값으로 올린다 — 한글은
    /// 셀을 줄 상자보다 작게 그리지 않는다 (#160: 한컴오피스 한글 12.30 macOS는
    /// `표 만들기` 셀의 높이를 내용과 무관하게 여백 합 282 HWPUNIT로 저장해 행이
    /// 2.82pt로 접혔다; 한글은 줄 1000 + 282 = 12.82pt). 줄 간격까지 든
    /// `contentHeight`(18.82pt)로 올리면 정상 셀도 부푼다.
    ///
    /// 떠 있는 개체 (글자처럼 취급 아님)는 줄 캐시에도 저작 높이에도 없어
    /// 그 신뢰가 성립하지 않는다 — 별도 하한으로 얹는다 (#91,
    /// `HwpTableLayout.floatingObjectHeight`).
    func resolvedRowHeights(
        placed: [PlacedCell],
        rowCount: Int,
        defaultHeight: CGFloat
    ) -> [CGFloat] {
        func needed(_ cell: PlacedCell) -> CGFloat {
            // 저작 셀 높이(UInt32)를 상한한다 — UInt32.max 근처면 ~43M pt가 되어
            // 작은 문서가 페이지 단위 절단으로 수만 페이지를 만든다 (#6).
            // 실제 셀은 이 한도를 한참 밑돌아 렌더 불변. 개체 크기도 같은
            // UInt32라 하한을 얹은 뒤에 상한한다.
            let raw: CGFloat = if let cached = cell.cachedCellHeight, cell.authoredHeight > 0 {
                max(cell.authoredHeight, cached)
            } else {
                max(cell.contentHeight, cell.authoredHeight)
            }
            return min(max(raw, cell.floatingObjectHeight), HwpTableLayout.maximumCellHeight)
        }
        var heights = [CGFloat](repeating: 0, count: rowCount)
        for cell in placed where cell.rowSpan == 1 {
            heights[cell.row] = max(heights[cell.row], needed(cell))
        }
        for cell in placed where cell.rowSpan > 1 {
            let spanEnd = min(cell.row + cell.rowSpan, rowCount)
            let current = heights[cell.row ..< spanEnd].reduce(CGFloat(0), +)
            if needed(cell) > current {
                heights[spanEnd - 1] += needed(cell) - current
            }
        }
        return heights.map { $0 > 0 ? $0 : defaultHeight }
    }

    /// 라인 캐시가 담는 셀 콘텐츠 높이 (pt, 여백 제외) — 셀 문단의 측정 높이
    /// (캐시 전진량 + 문단 위/아래 간격)를 배치(`laidOutContents`)와 같은 순서로
    /// 쌓고 마지막 줄의 줄 간격과 마지막 문단의 아래 간격을 뺀다
    /// (`PlacedCellContent.trailingGap`). 즉 배치가 그리는 마지막 줄 **상자**의
    /// 아래다. 한글도 셀을 거기(+ 위아래 안쪽 여백)까지 그린다 (실측:
    /// numbering-sequence 3쪽 1줄 셀 1000 + 여백 282 = 표 공통 속성 height 1282 =
    /// 한글.app 12.81pt, 새 표 2문단 셀 1000+600+1000 = 2600 + 282 = 2882 — 표 공통
    /// 속성 height 8964가 행 높이 합이다). 줄 간격까지 더한 `contentHeight`로
    /// 잡으면 정상 셀까지 부푼다 (#160). 마지막 문단의 아래 간격도 행에 들지 않는다 —
    /// 아래 간격 10pt 문단 하나인 저작 282 셀이 한글 12.82pt다 (#193,
    /// `HwpContainerContentExtent`).
    ///
    /// 실물 셀 문단의 `lineLocation`은 셀 안에서 문단을 넘어 누적되고(헌법주석
    /// 5문단 셀 0·1300·…·10400, noori 4문단 셀 0·2700·6000·9000, 새 표 0·1600) 그
    /// 범위가 이 합과 같다 — 캐시 위치가 아니라 측정 높이를 쌓는 것은 배치와
    /// 같은 산술이어야 하한이 그려진 글자를 실제로 담기 때문이다 (첫 문단의 문단
    /// 위 간격, 누적이 깨진 캐시 — 헌법주석 s22/p201/c16의 셋째 문단이 0으로
    /// 되돌아간다). 중첩 표는 세지 않는다 — 저작 높이가 담는 몫이다. 어느
    /// 문단이든 캐시가 없으면 nil — 그 셀은 CT 측정(`contentHeight`)이 맡는다.
    static func cachedLineBoxHeight(of contents: [PlacedCellContent]) -> CGFloat? {
        guard let last = contents.last, last.cachedLineExtent != nil,
              contents.allSatisfy({ $0.cachedLineExtent != nil })
        else { return nil }
        return max(0, contents.reduce(CGFloat(0)) { $0 + $1.frame.totalHeight } - last.trailingGap)
    }

    func rows(
        placed: [PlacedCell],
        rowHeights: [CGFloat],
        columnWidths: [CGFloat],
        context: LayoutContext
    ) -> [HwpTableRowFrame] {
        var result: [HwpTableRowFrame] = []
        result.reserveCapacity(rowHeights.count)
        var rowOrigins: [CGFloat] = []
        var yOffset = context.metrics.spacing
        for height in rowHeights {
            rowOrigins.append(yOffset)
            yOffset += height + context.metrics.spacing
        }

        let rowWidth = columnWidths.reduce(CGFloat(0), +)
            + context.metrics.spacing * CGFloat(columnWidths.count + 1)

        // 열 원점 prefix 합을 한 번만 계산한다 — 셀마다 prefix reduce를 다시
        // 돌면 열 수의 제곱이 된다 (#9). columnOrigins[c] = xOffset(c)와 동일.
        var columnOrigins: [CGFloat] = []
        columnOrigins.reserveCapacity(columnWidths.count)
        var columnX = context.metrics.spacing
        for width in columnWidths {
            columnOrigins.append(columnX)
            columnX += width + context.metrics.spacing
        }

        // 셀을 시작 행으로 한 번만 버킷한다 — 행마다 전체 placed를 filter하면
        // 행 수 × 셀 수가 된다 (#3).
        var cellsByRow = [[PlacedCell]](repeating: [], count: rowHeights.count)
        for cell in placed where cell.row >= 0 && cell.row < rowHeights.count {
            cellsByRow[cell.row].append(cell)
        }

        for row in rowHeights.indices {
            let cells = cellsByRow[row]
                .sorted { $0.column < $1.column }
                .map { cell in
                    cellFrame(
                        for: cell,
                        rowOrigins: rowOrigins,
                        rowHeights: rowHeights,
                        columnWidths: columnWidths,
                        columnOrigins: columnOrigins,
                        context: context
                    )
                }
            result.append(HwpTableRowFrame(
                rowFrame: CGRect(
                    x: 0,
                    y: rowOrigins[row],
                    width: rowWidth,
                    height: rowHeights[row]
                ),
                cells: cells
            ))
        }
        return result
    }

    func cellFrame(
        for cell: PlacedCell,
        rowOrigins: [CGFloat],
        rowHeights: [CGFloat],
        columnWidths: [CGFloat],
        columnOrigins: [CGFloat],
        context: LayoutContext
    ) -> HwpTableCellFrame {
        let metrics = context.metrics
        let cellRect = CGRect(
            x: columnOrigins.indices.contains(cell.column)
                ? columnOrigins[cell.column]
                : xOffset(for: cell.column, columnWidths: columnWidths, spacing: metrics.spacing),
            y: rowOrigins[cell.row],
            width: width(
                from: cell.column,
                span: cell.columnSpan,
                columnWidths: columnWidths,
                spacing: metrics.spacing
            ),
            height: height(
                from: cell.row,
                span: cell.rowSpan,
                rowHeights: rowHeights,
                spacing: metrics.spacing
            )
        )
        let margins = cellMargins(for: cell.cell, metrics: metrics)
        var laidOut = laidOutContents(
            for: cell,
            in: cellRect,
            margins: margins,
            index: context.index,
            sizeResolver: context.sizeResolver
        )
        laidOut = verticallyAligned(laidOut, cell: cell.cell, cellRect: cellRect, margins: margins)

        let resolved = resolvedBorderFill(
            id: cell.cell.header.cellProperty?.borderFillId
                ?? context.table.tableProperty.borderFillId,
            index: context.index
        )
        return HwpTableCellFrame(
            cellFrame: cellRect,
            row: cell.row,
            column: cell.column,
            rowSpan: cell.rowSpan,
            columnSpan: cell.columnSpan,
            paragraphs: laidOut.paragraphs,
            borders: borders(from: resolved, cellSpacing: metrics.spacing),
            fillColor: fillColor(from: resolved),
            nestedTables: laidOut.nestedTables,
            images: laidOut.images,
            shapes: laidOut.shapes,
            textboxes: laidOut.textboxes
        )
        .withContentPlacement(HwpTableCellContentPlacement(
            cellIndex: cell.index,
            topMargin: margins.top,
            bottomMargin: margins.bottom,
            alignment: cell.cell.header.propertyInfo.verticalAlignment ?? .top,
            alignmentOffset: laidOut.alignmentOffset,
            freeOverlays: laidOut.freeOverlays,
            lineObjects: laidOut.lineObjects
        ))
    }

    /// laidOutContents 결과 묶음
    struct LaidOutCellContents {
        let paragraphs: [HwpLaidOutParagraph]
        let nestedTables: [HwpNestedTableFrame]
        let images: [HwpCellImage]
        let shapes: [HwpCellShape]
        let textboxes: [HwpCellTextbox]
        /// 문단 내용의 끝 — 마지막 문단의 마지막 줄 **상자** 아래 (문단 rect 바닥에서
        /// `PlacedCellContent.trailingGap`을 뺀 자리, #193). 문단이 없으면 nil.
        var paragraphContentBottom: CGFloat?
        /// 세로 정렬이 내용을 내린 양 (`verticallyAligned`) — 위 정렬이면 0.
        var alignmentOffset: CGFloat = 0
        /// 칸이 담지 않는 겹침 개체 (`HwpTableCellContentPlacement.freeOverlays`)
        var freeOverlays: [Int: Int] = [:]
        /// 줄 안 개체 (`HwpTableCellContentPlacement.lineObjects`)
        var lineObjects: [Int: HwpTableCellContentPlacement.LinePosition] = [:]
    }

    /// 셀 세로 정렬 (표 89 리스트 헤더 속성): 콘텐츠가 셀보다 작으면
    /// 가운데/아래 정렬만큼 내린다 (noori 제목 셀 실물: 위·아래 여백 균등).
    /// 콘텐츠 범위는 첫 문단 위 간격부터 마지막 줄 **상자** 아래까지다 —
    /// `HwpContainerContentExtent` (#193).
    func verticallyAligned(
        _ contents: LaidOutCellContents,
        cell: CoreHwp.HwpTableCell,
        cellRect: CGRect,
        margins: CellMargins
    ) -> LaidOutCellContents {
        let alignment = cell.header.propertyInfo.verticalAlignment ?? .top
        guard alignment != .top else { return contents }
        // 콘텐츠 하단은 문단뿐 아니라 중첩 표·이미지 자식의 extent도 포함해야
        // 한다 — 문단만 보면 slack이 과대돼 자식이 셀 하단을 넘긴다 (#7).
        // 문단은 마지막 줄 상자 아래까지다 — 줄 간격 여분·아래 간격은 범위 밖 (#193).
        let bottom = ([contents.paragraphContentBottom].compactMap { $0 }
            + contents.nestedTables.map(\.contentBottom)
            + contents.images.map(\.rect.maxY)
            + contents.shapes.map(\.rect.maxY)
            + contents.textboxes.map(\.rect.maxY))
            .max() ?? (cellRect.minY + margins.top)
        let slack = cellRect.maxY - margins.bottom - bottom
        guard slack > 0.5 else { return contents }
        let offset = alignment == .center ? slack / 2 : slack
        return LaidOutCellContents(
            paragraphs: contents.paragraphs.map { $0.offsetBy(deltaY: offset) },
            nestedTables: contents.nestedTables.map {
                $0.withRect($0.rect.offsetBy(dx: 0, dy: offset))
            },
            images: contents.images.map {
                $0.offsetBy(deltaX: 0, deltaY: offset)
            },
            shapes: contents.shapes.map {
                $0.withRect($0.rect.offsetBy(dx: 0, dy: offset))
            },
            textboxes: contents.textboxes.map {
                $0.withRect($0.rect.offsetBy(dx: 0, dy: offset))
            },
            alignmentOffset: offset,
            freeOverlays: contents.freeOverlays,
            lineObjects: contents.lineObjects
        )
    }

    /// 셀 안 문단과 중첩 표를 셀 여백 안쪽에 위에서 아래로 쌓는다.
    /// 셀 문단의 개체 컨트롤 (그림/도형/글상자)은 문단 rect 위치에 셀
    /// 콘텐츠로 배치한다 (한글: 셀 안 개체는 페이지 흐름을 소비하지 않는다).
    func laidOutContents(
        for cell: PlacedCell,
        in cellRect: CGRect,
        margins: CellMargins,
        index: HwpIndex,
        sizeResolver: HwpObjectSizeResolver?
    ) -> LaidOutCellContents {
        var cursorY = cellRect.minY + margins.top
        let innerX = cellRect.minX + margins.left
        let innerWidth = max(1, cellRect.width - margins.left - margins.right)
        let cellResolver = sizeResolver?.withParagraphWidth(innerWidth)
        let textBuilder = HwpTextRunBuilder(
            index: index, fontResolver: fontResolver, sizeResolver: cellResolver,
            attributeCache: attributeCache
        )
        let collector = HwpParagraphObjectCollector(
            index: index,
            fontResolver: fontResolver,
            sizeResolver: cellResolver,
            collectsTextboxes: true,
            attributeCache: attributeCache
        )
        var paragraphs: [HwpLaidOutParagraph] = []
        var nestedTables: [HwpNestedTableFrame] = []
        var objects = HwpParagraphObjectCollector.Objects()
        var freeOverlays: [Int: Int] = [:]
        var lineObjects: [Int: HwpTableCellContentPlacement.LinePosition] = [:]
        var nextSourceOrder = 0
        var paragraphContentBottom: CGFloat?
        for content in cell.contents {
            // 문단 위 간격 (프레임 높이에 포함됨)만큼 텍스트 상단을 내린다
            let spacingBefore = halfSpacingBefore(of: content.paragraph, index: index)
            let paragraphTop = cursorY
            let (rect, lineFrame) = HwpContainerContentExtent.lineBox(
                of: content.frame, spacingBefore: spacingBefore,
                at: CGPoint(x: innerX, y: paragraphTop), width: innerWidth
            )
            // 측정(`measuredCellContents`)이 붙인 그 번호로 같은 문자열을 만든다 —
            // 라벨이 한쪽에만 붙으면 줄바꿈·높이가 갈린다 (#158).
            var paragraph = HwpLaidOutParagraph(
                attributedString: textBuilder.build(
                    paragraph: content.paragraph, number: content.numbering?.number
                ),
                frame: lineFrame,
                rect: rect,
                paragraphId: content.paragraph.paraHeader.paraId,
                hyperlinkURL: content.paragraph.hyperlinkURL,
                // 측정이 라인 캐시 높이를 썼으면 rect 높이는 캐시 값이고 줄만 CT다 (#166).
                heightIsMeasured: content.cachedLineExtent == nil
            )
            paragraph.cellOrdinal = paragraphs.count
            paragraphs.append(paragraph)
            let collected = collector.objects(
                in: content.paragraph, frame: content.frame,
                paragraphRect: rect, firstSourceOrder: nextSourceOrder,
                numbering: content.numbering
            )
            nextSourceOrder = collected.nextSourceOrder
            objects.images.append(contentsOf: collected.images)
            objects.shapes.append(contentsOf: collected.shapes)
            objects.textboxes.append(contentsOf: collected.textboxes)
            for order in collected.freeOverlays {
                freeOverlays[order] = paragraphs.count - 1
            }
            for (order, line) in collected.lineObjects {
                lineObjects[order] = .init(paragraph: paragraphs.count - 1, line: line)
            }
            cursorY += content.frame.totalHeight
            paragraphContentBottom = cursorY - content.trailingGap
            nestedTables.append(contentsOf: nestedFrames(
                of: content, cell: cellRect, inner: rect,
                paragraph: .init(
                    index: paragraphs.count - 1, top: paragraphTop,
                    margins: index.margins(of: content.paragraph)
                ),
                sourceOrders: collected.tableSourceOrders, cursorY: &cursorY
            ))
        }
        return LaidOutCellContents(
            paragraphs: paragraphs,
            nestedTables: nestedTables,
            images: objects.images,
            shapes: objects.shapes,
            textboxes: objects.textboxes,
            paragraphContentBottom: paragraphContentBottom,
            freeOverlays: freeOverlays,
            lineObjects: lineObjects
        )
    }

    /// 중첩 표가 딸린 칸 문단의 자리
    private struct NestedAnchor {
        let index: Int
        /// 문단 위 간격을 두기 전의 상단
        let top: CGFloat
        let margins: (left: CGFloat, right: CGFloat)
    }

    /// 문단에 붙은 중첩 표를 문단 아래에 쌓는다 (커서 전진 포함). 겹쳐 그리는 표
    /// (`NestedOverlay`)는 문단 상단 기준 제자리에 두고 커서를 옮기지 않는다. `inner`는 문단의 줄이 놓이는 상자다.
    private func nestedFrames(
        of content: PlacedCellContent,
        cell: CGRect,
        inner: CGRect,
        paragraph: NestedAnchor,
        sourceOrders: [Int: Int],
        cursorY: inout CGFloat
    ) -> [HwpNestedTableFrame] {
        content.nestedTables.map { nested in
            let size = nested.frame.outerFrame.size
            let origin = nested.overlay.map {
                CGPoint(
                    x: $0.originX(
                        width: size.width, cell: cell, inner: inner,
                        paragraphMargins: paragraph.margins
                    ),
                    y: paragraph.top + $0.offsetY
                )
            } ?? CGPoint(x: inner.minX, y: cursorY)
            if nested.overlay == nil {
                cursorY += size.height
            }
            var placed = HwpNestedTableFrame(
                rect: CGRect(origin: origin, size: size),
                table: nested.frame,
                controlInstanceId: nested.instanceId,
                paintsBehindText: nested.overlay?.paintsBehindText ?? false,
                zOrder: nested.overlay?.zOrder ?? 0,
                sourceOrder: sourceOrders[nested.controlIndex] ?? 0,
                controlIndex: nested.controlIndex,
                paragraphId: nested.paragraphId
            )
            placed.stackedParagraph = nested.overlay == nil ? paragraph.index : nil
            placed.overlay = nested.overlay.map {
                HwpNestedTableFrame.Overlay(
                    paragraph: paragraph.index,
                    offsetY: paragraph.top + $0.offsetY - inner.minY, bottomMargin: $0.bottomMargin
                )
            }
            return placed
        }
    }

    /// 문단 위 간격 절반 (pt) — 셀 조판은 문단별 개별 조판이라 직접 더한다.
    /// paraShape(for:)로 shape 0 폴백해 측정(HwpParagraphMeasurer.paraShapeOrDefault)과
    /// 같은 간격을 쓴다 — 누락 para-shape 참조에서 측정 높이는 shape 0 간격을 담는데
    /// 배치가 0을 더해 문단이 어긋나던 것 방지 (R52 #2).
    func halfSpacingBefore(
        of paragraph: CoreHwp.HwpParagraph,
        index: HwpIndex
    ) -> CGFloat {
        HwpUnits.points(
            fromHwpUnit: index.paraShape(for: paragraph)?.paragraphSpacingTop ?? 0
        ) / 2
    }

    func width(from column: Int, span: Int, columnWidths: [CGFloat], spacing: CGFloat) -> CGFloat {
        let last = min(column + span, columnWidths.count)
        let widths = columnWidths[column ..< last].reduce(CGFloat(0), +)
        return widths + spacing * CGFloat(max(0, span - 1))
    }

    func xOffset(for column: Int, columnWidths: [CGFloat], spacing: CGFloat) -> CGFloat {
        spacing + columnWidths.prefix(column).reduce(CGFloat(0), +) + spacing * CGFloat(column)
    }

    func height(from row: Int, span: Int, rowHeights: [CGFloat], spacing: CGFloat) -> CGFloat {
        let last = min(row + span, rowHeights.count)
        let heights = rowHeights[row ..< last].reduce(CGFloat(0), +)
        return heights + spacing * CGFloat(max(0, span - 1))
    }
}
