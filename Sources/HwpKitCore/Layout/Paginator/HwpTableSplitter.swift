import CoreGraphics
import CoreHwp
import Foundation

/// 표 페이지 분할 — row 세그먼트 채우기·row/셀/문단 절단·행 이동의
/// 순수 기하 변환. HwpPaginator에서 추출 (동작 불변).
/// 상태가 없는 순수 enum: 분할 플랜 (세그먼트 row 목록·세그먼트 표 프레임)만
/// 산출하고, 페이지 확정·블록 방출은 paginator 루프가 담당한다.
enum HwpTableSplitter {
    // MARK: 세그먼트 채우기 (플랜 산출)

    /// 표 76 bit 2 (제목 줄 자동 반복): 첫 행부터 연속으로 모든 셀이
    /// 제목 셀 (표 79 bit 2)인 행 수.
    static func repeatingHeaderRowCount(of table: CoreHwp.HwpTable) -> Int {
        guard table.tableProperty.repeatsHeaderRow else { return 0 }
        var rowIsHeader: [Int: Bool] = [:]
        for cell in table.cellArray {
            guard let property = cell.header.cellProperty else { continue }
            let row = Int(property.rowAddress)
            rowIsHeader[row] = (rowIsHeader[row] ?? true) && cell.header.isHeader
        }
        var count = 0
        while rowIsHeader[count] == true {
            count += 1
        }
        return count
    }

    /// remaining 높이에 들어가는 만큼 row를 세그먼트로 담는다.
    /// 첫 row가 remaining보다 크면 잘라서 위 조각만 담고 아래 조각을 `replacement`로
    /// 돌려준다 (호출자가 커서 위치에 제자리 치환).
    ///
    /// `rows`를 ArraySlice로 받고 소비 개수(`consumed`)만 돌려줘 배열 앞을
    /// 반복 시프트하지 않는다 — 다페이지 표에서 removeFirst의 O(n²) 제거 (#5).
    /// `consumed`는 완전 소비한 행 수 (잘린 행은 미포함).
    ///
    /// 캡션이 있는 표는 갈리지 않는 행들 `groups`와, 그 가운데 제 각주까지 보고 고른 첫 묶음 `first`를 준다. 그러면
    /// 한 단에 들어가는, 걸친 행이 이어지는 합친 칸들을 한 덩어리로 싣고, 나누지 못하는 문단과 안쪽 표도 절단선에
    /// 걸치지 않게 한다 — 캡션이 자리를 줄인 조각에서 넘치지 않게. 행은 `maximumRowCount`개까지만 싣는다. 제 각주와
    /// 한 단에 못 들어가는 덩어리는 거기서 갈린다.
    static func fillSegment(
        rows: ArraySlice<HwpTableRowFrame>,
        remaining: CGFloat,
        maximumRowCount: Int = .max,
        groups: HwpTableRowGroups? = nil,
        chosen: [Int: HwpTableRowGroups.Group] = [:]
    ) -> (segment: [HwpTableRowFrame], consumed: Int, replacement: HwpTableRowFrame?) {
        let allowsRounding = groups != nil || rows.first?.keepsPiecesWhole == true
        let limit = remaining + (allowsRounding ? fitTolerance : 0)
        var segmentRows: [HwpTableRowFrame] = []
        var segmentHeight: CGFloat = 0
        var consumed = 0
        // 이미 들어간다고 본 합친 칸 묶음의 끝. 묶음의 칸이 걸친 행이라도 묶음에 안 들었으면 아직 보지 않았다.
        var groupBottom = -CGFloat.greatestFiniteMagnitude
        var groupEnd = rows.startIndex
        // 이미 실은 행과 그 합친 칸들의 끝.
        var filledBottom = groupBottom
        for (index, row) in zip(rows.indices, rows) {
            // 세그먼트 높이는 row 사이 cellSpacing까지 포함해
            // (첫 row 상단 ~ 이 row 하단) 실제 블록 높이로 판정한다.
            let segmentStartY = segmentRows.first?.rowFrame.minY ?? row.rowFrame.minY
            // rowspan 셀은 시작 행에만 존재하고 아래 행까지 뻗으므로, 세그먼트
            // 높이 판정에 병합 셀의 실제 maxY를 반영해 병합 셀이 조각 경계를
            // 넘어 잘리거나 이어지는 조각에서 사라지지 않게 한다.
            let rowExtent = spannedBottom(of: row)
            let prospectiveHeight = rowExtent - segmentStartY
            // 캡션이 있는 표는 행 아래로 나간 줄까지 본다.
            let drawnExtent = groups == nil ? rowExtent : max(rowExtent, drawnBottom(of: row))
            // 한 단보다 긴 묶음에서는 첫 행의 칸들만 묶는다 — 뒤 행의 칸이 더 내려가면 거기부터 여느 행처럼 본다.
            if segmentHeight > 0,
               index >= groupEnd && drawnExtent - segmentStartY > limit || consumed >= maximumRowCount
            {
                break
            }
            // 앞 행의 합친 칸이 걸친 행에서는 끊어도 그 칸이 잘리므로 새 묶음으로 보지 않는다.
            if row.rowFrame.minY >= filledBottom - fitTolerance,
               let group = chosen[index - rows.startIndex]
               ?? groups?.merged(at: index).first(where: { _ in true })
            {
                if row.rowFrame.minY + group.height - segmentStartY <= limit {
                    (groupBottom, groupEnd) = (group.bottom, index + group.count)
                } else if segmentHeight > 0 {
                    break
                }
            }
            // 물리 행 높이로 슬라이스 여부를 판정한다 — rowExtent(rowspan 셀 몫
            // 포함)로 판정하면 물리 행은 들어가는데 rowspan 셀만 넘칠 때 컷이
            // 행 아래로 내려가 height 0 continuation 행이 생겨 비진행·콘텐츠
            // 손실이 난다 (round13 #1). rowspan 셀이 페이지를 넘는 경우는 caller
            // (appendTableSegments)가 스팬 그룹을 통째로 다음 페이지에 유지한다 (#3).
            // 빈 페이지보다 큰 물리 행: 남은 높이에서 잘라 나머지를 이월한다.
            if segmentHeight == 0, let fragments = slicedToFit(
                row, limit: limit, remaining: remaining, isCaptioned: groups != nil
            ) {
                segmentRows.append(fragments.top)
                if leavesOnlyPadding(of: row, in: fragments) {
                    return (segmentRows, consumed + 1, nil)
                }
                return (segmentRows, consumed, fragments.bottom)
            }
            segmentRows.append(row)
            segmentHeight = prospectiveHeight
            filledBottom = max(filledBottom, rowExtent)
            consumed += 1
            // 꼭 맞는 묶음도 남은 행까지 싣는다.
            if segmentHeight >= remaining, row.rowFrame.maxY >= groupBottom - fitTolerance {
                break
            }
        }
        return (segmentRows, consumed, nil)
    }

    /// `limit`보다 높은 행의 두 조각. 들어가는 행이거나, 행 아래로 나간 줄을 피해 나눌 자리가 없으면 nil이다.
    private static func slicedToFit(
        _ row: HwpTableRowFrame, limit: CGFloat, remaining: CGFloat, isCaptioned: Bool
    ) -> (top: HwpTableRowFrame, bottom: HwpTableRowFrame)? {
        guard minimumRowHeight([row], isCaptioned: isCaptioned) > limit else { return nil }
        let fragments = sliced(
            row: row, at: row.rowFrame.minY + max(1, remaining), keepsUnsplittable: isCaptioned
        )
        return row.rowFrame.height > limit || fragments.bottom.rowFrame.height > 0 ? fragments : nil
    }

    // MARK: 세그먼트 표 프레임

    /// 세그먼트 row들을 표-로컬 원점으로 올려 붙인 표 프레임을 만든다.
    /// repeatedHeaderRows가 있으면 (표 76 bit 2 제목 줄 반복) 세그먼트 위에
    /// 제목 행 사본을 얹은 뒤 본문 행을 그 아래로 이어 붙인다. rows가 비면 nil.
    static func segmentFrame(
        rows: [HwpTableRowFrame],
        original: HwpTableFrame,
        repeatedHeaderRows: [HwpTableRowFrame]
    ) -> HwpTableFrame? {
        guard let firstRow = rows.first else { return nil }
        var shiftedRows: [HwpTableRowFrame] = []
        var headerHeight: CGFloat = 0
        if let headerFirst = repeatedHeaderRows.first {
            let headerShift = headerFirst.rowFrame.minY
            // 클론된 제목 행에 표식을 달아 복사 소스 텍스트에서 페이지마다
            // 중복되지 않게 한다 (원본은 첫 세그먼트 — #21).
            let shiftedHeader = repeatedHeaderRows.map {
                markedAsRepeatedHeaderClone(shifted(row: $0, deltaY: -headerShift))
            }
            // 제목 셀이 비-제목 행까지 rowspan하면 rowFrame.maxY만으로는
            // 높이가 과소평가돼 본문 행이 클론 제목과 겹친다 — 병합 셀의
            // 실제 maxY를 반영한다 (#29).
            headerHeight = shiftedHeader.reduce(CGFloat(0)) { partial, row in
                max(partial, spannedBottom(of: row))
            }
            shiftedRows.append(contentsOf: shiftedHeader)
        }
        let yShift = firstRow.rowFrame.minY - headerHeight
        shiftedRows.append(contentsOf: rows.map { shifted(row: $0, deltaY: -yShift) })
        let segmentHeight = shiftedRows.reduce(CGFloat(0)) { max($0, $1.rowFrame.maxY) }
        return HwpTableFrame(
            outerFrame: CGRect(
                x: 0,
                y: 0,
                width: original.outerFrame.width,
                height: segmentHeight
            ),
            rows: shiftedRows,
            borderColor: original.borderColor,
            borderWidth: original.borderWidth
        )
    }

    /// 반복 제목 행 클론의 셀 문단에 표식을 달아, 선택·렌더에는 남기되 복사
    /// 소스 텍스트에서 한 번만 포함되게 한다 (#21).
    private static func markedAsRepeatedHeaderClone(
        _ row: HwpTableRowFrame
    ) -> HwpTableRowFrame {
        HwpTableRowFrame(
            rowFrame: row.rowFrame,
            cells: row.cells.map { cell in
                HwpTableCellFrame(
                    cellFrame: cell.cellFrame,
                    row: cell.row,
                    column: cell.column,
                    rowSpan: cell.rowSpan,
                    columnSpan: cell.columnSpan,
                    paragraphs: cell.paragraphs.map(markedCloneParagraph),
                    borders: cell.borders,
                    fillColor: cell.fillColor,
                    // 중첩 표의 텍스트도 클론 표식을 재귀로 단다 — 안 그러면
                    // 중첩 제목 텍스트가 페이지마다 복사에 중복된다 (#25).
                    nestedTables: cell.nestedTables.map(markedNestedClone),
                    images: cell.images,
                    shapes: cell.shapes,
                    // 셀 글상자 문단도 같은 표식을 받는다 — `HwpSelectableText` 가
                    // 그 문단을 선택·검색 단위로 내므로, 빼면 반복 머리행 안
                    // 글상자 텍스트만 페이지마다 중복으로 남는다 (#75 리뷰 8차).
                    textboxes: cell.textboxes.map(markedTextboxClone)
                )
            }
        )
    }

    /// 중첩 표의 모든 행과 캡션을 반복 제목 클론으로 표식한다 (재귀, 깊이 ≤ 3).
    private static func markedNestedClone(_ nested: HwpNestedTableFrame) -> HwpNestedTableFrame {
        var table = HwpTableFrame(
            outerFrame: nested.table.outerFrame,
            rows: nested.table.rows.map(markedAsRepeatedHeaderClone),
            borderColor: nested.table.borderColor,
            borderWidth: nested.table.borderWidth
        )
        table.caption = nested.table.caption?.mappingParagraphs(markedCloneParagraph)
        return nested.withTable(table)
    }

    private static func markedCloneParagraph(
        _ paragraph: HwpLaidOutParagraph
    ) -> HwpLaidOutParagraph {
        HwpLaidOutParagraph(
            attributedString: markRepeatedHeader(paragraph.attributedString),
            frame: paragraph.frame,
            rect: paragraph.rect,
            paragraphId: paragraph.paragraphId,
            hyperlinkURL: paragraph.hyperlinkURL,
            heightIsMeasured: paragraph.heightIsMeasured,
            path: paragraph.path
        )
    }

    /// 셀 글상자 안 문단에 클론 표식을 단다. 글상자 안 그림·도형은 텍스트가
    /// 없어 대상이 아니고, 글상자 안 글상자·표는 `HwpTextboxLayout` 이 수집하지
    /// 않으므로 (R40 #2) 재귀도 없다.
    private static func markedTextboxClone(_ textbox: HwpCellTextbox) -> HwpCellTextbox {
        textbox.withTextbox(
            textbox.textbox.withParagraphs(
                textbox.textbox.paragraphs.map(markedCloneParagraph)
            )
        )
    }

    private static func markRepeatedHeader(_ attributed: NSAttributedString) -> NSAttributedString {
        guard attributed.length > 0 else { return attributed }
        let mutable = NSMutableAttributedString(attributedString: attributed)
        mutable.addAttribute(
            HwpAttributedStringKey.repeatedTableHeaderClone,
            value: NSNumber(value: true),
            range: NSRange(location: 0, length: attributed.length)
        )
        return mutable
    }

    /// 행/셀/문단 지오메트리를 deltaY만큼 이동한 사본을 만든다.
    /// 셀 콘텐츠 이동 산식은 HwpTableCellFrame.offsetBy(deltaY:)가 단일 소스다.
    private static func shifted(row: HwpTableRowFrame, deltaY: CGFloat) -> HwpTableRowFrame {
        HwpTableRowFrame(
            rowFrame: row.rowFrame.offsetBy(dx: 0, dy: deltaY),
            cells: row.cells.map { $0.offsetBy(deltaY: deltaY) }
        )
    }
}

// MARK: - row/셀/문단 절단

extension HwpTableSplitter {
    /// rect를 y = cutY에서 위/아래로 나눈다 (표-로컬 좌표).
    private static func splitRect(
        _ rect: CGRect,
        at cutY: CGFloat
    ) -> (top: CGRect, bottom: CGRect) {
        let topHeight = max(0, min(rect.height, cutY - rect.minY))
        let top = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: topHeight)
        let bottom = CGRect(
            x: rect.minX,
            y: rect.minY + topHeight,
            width: rect.width,
            height: max(0, rect.height - topHeight)
        )
        return (top, bottom)
    }

    /// row를 표-로컬 y ≈ cutY에서 위/아래 조각으로 나눈다.
    /// 절단선은 경계에 걸친 문단들의 라인 경계로 내려 정렬해, 이월 문단이
    /// 조각 상단 위로 삐져나오거나 분할마다 오프셋이 누적되지 않게 한다.
    /// 경계에 걸친 문단은 라인 단위로 분할해 이월하고, 중첩 표는 시작 y 기준으로
    /// 한 조각에 남는다.
    private static func sliced(
        row: HwpTableRowFrame,
        at cutY: CGFloat,
        keepsUnsplittable: Bool
    ) -> (top: HwpTableRowFrame, bottom: HwpTableRowFrame) {
        let alignedCut = lineAlignedCut(
            for: row, proposed: cutY, keepsUnsplittable: keepsUnsplittable
        )
        let rowFrames = splitRect(row.rowFrame, at: alignedCut)
        let cellFragments = row.cells.map { splitCell($0, at: alignedCut) }
        return (
            HwpTableRowFrame(rowFrame: rowFrames.top, cells: cellFragments.map(\.0)),
            HwpTableRowFrame(rowFrame: rowFrames.bottom, cells: cellFragments.map(\.1))
        )
    }

    private static func splitCell(
        _ cell: HwpTableCellFrame,
        at cutY: CGFloat
    ) -> (HwpTableCellFrame, HwpTableCellFrame) {
        // 조각을 나누기 **전에** 감싼 링크를 개체에 고정한다 — 나눈 뒤에는
        // 마커 문단이 반대 조각에 있어 (문단, 서수) 조회가 실패한다 (R58)
        let cell = cell.resolvingWrapperURLs()
        let frames = splitRect(cell.cellFrame, at: cutY)
        var topParagraphs: [HwpLaidOutParagraph] = []
        var bottomParagraphs: [HwpLaidOutParagraph] = []
        let keepsPiecesWhole = cell.keepsPiecesWhole
        for paragraph in cell.paragraphs {
            if visibleRect(of: paragraph, besideCaptionedTable: keepsPiecesWhole).maxY <= cutY + 0.5 {
                topParagraphs.append(paragraph)
            } else if paragraph.rect.minY >= cutY - 0.5 {
                bottomParagraphs.append(paragraph)
            } else {
                let fragments = slicedParagraph(paragraph, at: cutY)
                if let top = fragments.top {
                    topParagraphs.append(top)
                }
                if let bottom = fragments.bottom {
                    bottomParagraphs.append(bottom)
                }
            }
        }
        // 캡션은 표와 떨어지지 않는다 — 둘을 담은 상자의 위쪽으로 가른다.
        let topNested = cell.nestedTables.filter { $0.boxRect.minY < cutY }
        let bottomNested = cell.nestedTables.filter { $0.boxRect.minY >= cutY }
        let objects = partitionedObjects(
            of: cell, at: cutY, topFrame: frames.top, bottomFrame: frames.bottom
        )
        func fragment(
            _ frame: CGRect,
            _ paragraphs: [HwpLaidOutParagraph],
            _ nested: [HwpNestedTableFrame],
            _ objects: HwpParagraphObjectCollector.Objects
        ) -> HwpTableCellFrame {
            HwpTableCellFrame(
                cellFrame: frame,
                row: cell.row,
                column: cell.column,
                rowSpan: cell.rowSpan,
                columnSpan: cell.columnSpan,
                paragraphs: paragraphs,
                borders: cell.borders,
                fillColor: cell.fillColor,
                nestedTables: nested,
                images: objects.images,
                shapes: objects.shapes,
                textboxes: objects.textboxes
            ).withSplitContext(cell.splitContext)
        }
        var bottom = fragment(frames.bottom, bottomParagraphs, bottomNested, objects.bottom)
        bottom.splitContext.followsCaptionedTable = keepsPiecesWhole
        return (fragment(frames.top, topParagraphs, topNested, objects.top), bottom)
    }

    /// 셀 개체를 조각에 배정한다. 그림은 절단면에 걸치면 양쪽 조각에 각자의
    /// 가시 영역 클립으로 배정한다 — rect 축소는 비트맵 스케일 왜곡이라
    /// 저작 기하를 유지하고 클립으로 자른다 (R32 #2, 한글: 절단면 클립).
    /// 도형/글상자는 잘라 그릴 수 없어 중심(midY)으로 한 조각에 배정한다
    /// (손실 방지, #13). 걸치지 않는 개체는 원본 그대로 (렌더 불변).
    private static func partitionedObjects(
        of cell: HwpTableCellFrame,
        at cutY: CGFloat,
        topFrame: CGRect,
        bottomFrame: CGRect
    ) -> (top: HwpParagraphObjectCollector.Objects, bottom: HwpParagraphObjectCollector.Objects) {
        (
            HwpParagraphObjectCollector.Objects(
                images: cell.images.compactMap { clippedImage($0, band: topFrame) },
                shapes: cell.shapes.filter { $0.rect.midY < cutY },
                textboxes: cell.textboxes.filter { $0.rect.midY < cutY }
            ),
            HwpParagraphObjectCollector.Objects(
                images: cell.images.compactMap { clippedImage($0, band: bottomFrame) },
                shapes: cell.shapes.filter { $0.rect.midY >= cutY },
                textboxes: cell.textboxes.filter { $0.rect.midY >= cutY }
            )
        )
    }

    /// 그림의 조각 y-대역 가시 부분 — 완전히 안이면 그대로, 걸치면 저작
    /// rect를 유지한 채 대역 교차분을 클립으로 (기존 클립과는 교집합),
    /// 대역과 안 겹치면 (0.5pt 미만) nil.
    private static func clippedImage(
        _ image: HwpCellImage,
        band: CGRect
    ) -> HwpCellImage? {
        let visible = image.clipRect.map { $0.intersection(band) }
            ?? CGRect(
                x: image.rect.minX,
                y: max(image.rect.minY, band.minY),
                width: image.rect.width,
                height: min(image.rect.maxY, band.maxY) - max(image.rect.minY, band.minY)
            )
        // `CGRect.height`는 음수를 양수로 바꾼다.
        guard visible.size.height > 0.5 else { return nil }
        if visible.minY <= image.rect.minY + 0.5, visible.maxY >= image.rect.maxY - 0.5 {
            return image
        }
        return image.withClip(visible)
    }

    /// 조각 경계에 걸친 셀 문단을 라인 단위로 위/아래 조각으로 나눠
    /// 텍스트가 다음 페이지로 실제로 이월되게 한다.
    /// 라인 정보가 없으면 통째로 위 조각에 남긴다.
    static func slicedParagraph(
        _ paragraph: HwpLaidOutParagraph,
        at cutY: CGFloat
    ) -> (top: HwpLaidOutParagraph?, bottom: HwpLaidOutParagraph?) {
        let lines = paragraph.frame.lines
        let rect = paragraph.rect
        guard lines.count > 1, rect.height > 0 else { return (paragraph, nil) }
        // 라인별 실제 전진량(origin.y 델타)으로 cut 위 라인을 센다 — 등분
        // (rect.height/개수)은 혼합 높이 라인에서 cut을 넘는 라인을 "맞음"으로
        // 오분류한다 (#5). lineAlignedCut과 같은 lineAdvances를 써 절단선과 조각
        // 경계가 일치한다 (R53 #2). origin.y는 재분할된 fragment에서 0-기반이
        // 아니라(paragraphFragment가 origin을 rebase하지 않음) 마지막 라인이
        // 잔여를 흡수한다.
        let advances = lineAdvances(of: paragraph)
        let cutLocal = cutY - rect.minY
        var topCount = 0
        var accumulated: CGFloat = 0
        while topCount < lines.count, accumulated + advances[topCount] <= cutLocal + fitTolerance {
            accumulated += advances[topCount]
            topCount += 1
        }
        if topCount == 0 {
            return (nil, paragraph)
        }
        if topCount == lines.count {
            return (paragraph, nil)
        }

        let topHeight = accumulated
        // 위 조각의 높이는 측정 줄 전진량 합이고, 아래 조각은 잔여를 흡수한 마지막 줄을
        // 담으므로 문단 높이의 출처(`heightIsMeasured`)를 물려받는다 (#166).
        let top = paragraphFragment(
            of: paragraph,
            lines: lines[..<topCount],
            rect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: topHeight),
            heightIsMeasured: true
        )
        let bottom = paragraphFragment(
            of: paragraph,
            lines: lines[topCount...],
            rect: CGRect(
                x: rect.minX,
                y: rect.minY + topHeight,
                width: rect.width,
                height: rect.height - topHeight
            ),
            heightIsMeasured: paragraph.heightIsMeasured
        )
        return (top, bottom)
    }

    /// 문단이 다음 단/쪽으로 이어지는 조각에 마커를 단다 — 렌더러의 양쪽 정렬이 조각
    /// 끝 줄을 문단 마지막 줄로 오인하지 않도록 (Column 실물: 단 경계 직전 줄도 양쪽
    /// 정렬로 늘어난다), 그리고 MS 워드 호환 문단 끝 상자(`HwpDrawnLine.endsParagraph`)가
    /// 조각 끝 줄에 들지 않도록. 쪽 흐름 분할(`HwpPaginator.appendLineSliceBlock`)·절대
    /// 캐시 run 분할(`HwpAbsoluteCachePlacer.runAttributedSlice`)·다단 균형 재배치
    /// (`HwpColumnBandController.rebalancedFragment`)·표 행 분할·각주 이어짐이 모두 이
    /// 함수로 단다 (PR 리뷰: 앞 셋이 안 달아 앞 조각 끝 줄이 문단 끝으로 오인됐다).
    ///
    /// 마커는 **조각 전체**에 붙는다 (읽는 쪽은 끝 글자로 판정한다) — 끝 글자 하나에만 붙이면
    /// 속성 경계가 그 글자의 글리프 조합(서로게이트 쌍·결합 문자·합자)을 가르고, 표식 조각을
    /// 다시 자르면(표 다중 쪽 분할·다단 재배치) 앞부분이 표식을 잃는다. 전체에 붙으면 부분
    /// 문자열이 표식을 물려받아 다시 잘라도 유지된다.
    static func markedAsContinuedFragment(_ attributed: NSAttributedString) -> NSAttributedString {
        guard attributed.length > 0 else { return attributed }
        let mutable = NSMutableAttributedString(attributedString: attributed)
        mutable.addAttribute(
            HwpAttributedStringKey.continuedParagraphFragment,
            value: NSNumber(value: true),
            range: NSRange(location: 0, length: attributed.length)
        )
        return mutable
    }

    /// 단별 캐시 run으로 놓인 조각에 그 run 마지막 줄의 줄 간격(pt)을 단다
    /// (`HwpAttributedStringKey.cachedTrailingLineSpacing`) — 이어짐 표식과 같은 이유로 조각
    /// 전체에 붙인다.
    static func marked(
        _ attributed: NSAttributedString, cachedTrailingLineSpacing spacing: CGFloat
    ) -> NSAttributedString {
        guard attributed.length > 0 else { return attributed }
        let mutable = NSMutableAttributedString(attributedString: attributed)
        mutable.addAttribute(
            HwpAttributedStringKey.cachedTrailingLineSpacing,
            value: NSNumber(value: Double(spacing)),
            range: NSRange(location: 0, length: attributed.length)
        )
        return mutable
    }

    /// 조각을 다시 잘라 앞부분을 만들 때 물려받은 캐시 줄 간격 표식을 벗긴다 — 그 값은 원래
    /// 블록 마지막 줄의 것이다 (`HwpColumnBandController.rebalancedFragment`).
    static func strippingCachedTrailingLineSpacing(
        _ attributed: NSAttributedString
    ) -> NSAttributedString {
        guard attributed.length > 0,
              attributed.attribute(
                  HwpAttributedStringKey.cachedTrailingLineSpacing,
                  at: attributed.length - 1, effectiveRange: nil
              ) != nil
        else { return attributed }
        let mutable = NSMutableAttributedString(attributedString: attributed)
        mutable.removeAttribute(
            HwpAttributedStringKey.cachedTrailingLineSpacing,
            range: NSRange(location: 0, length: attributed.length)
        )
        return mutable
    }

    /// 지정한 라인들만 담은 하위 문단을 만든다. 라인 range는 하위 문자열 기준으로
    /// 재기준화해 (다중 페이지 row에서) 이후 분할에서도 라인 정보를 쓸 수 있게 한다.
    /// `heightIsMeasured`는 `rect.height`가 측정 줄 전진량에서 왔는지 — 그럴 때만 측정
    /// 줄 조각 표식을 달고(#166), 하위 문단에도 그 출처를 실어 다시 나뉠 때 같은 판정을 한다.
    /// `isCaption`이면 링크 글이 잘려 나간 조각은 문단의 링크도 물려받지 않는다.
    static func paragraphFragment(
        of paragraph: HwpLaidOutParagraph,
        lines: ArraySlice<HwpLineFrame>,
        rect: CGRect,
        heightIsMeasured: Bool,
        isCaption: Bool = false
    ) -> HwpLaidOutParagraph {
        let range = lines.dropFirst().reduce(lines[lines.startIndex].attributedRange) {
            NSUnionRange($0, $1.attributedRange)
        }
        let rebased = lines.map { line in
            HwpLineFrame(
                origin: line.origin,
                width: line.width,
                baseline: line.baseline,
                attributedRange: NSRange(
                    location: max(0, line.attributedRange.location - range.location),
                    length: line.attributedRange.length
                ),
                inlineAnchors: line.inlineAnchors,
                boxHeight: line.boxHeight,
                objectBaselineRatio: line.objectBaselineRatio
            )
        }
        // 문단 첫머리가 아닌 조각은 이어지는 조각 — 첫 줄 들여쓰기를 둘째 줄에 맞춘다.
        // 조각 높이가 측정한 줄 전진량(`lineAdvances`)이면 렌더러가 그 줄 수 그대로
        // 그려야 한다 — 측정 줄 조각 표식 (#166). 저장본 줄 캐시 높이의 잔여를 담은
        // 조각은 캐시 줄 수가 오라클이라 종전대로 둔다. 셀 폭은 쪽이 바뀌어도 같다.
        let sub = HwpParagraphLayout.measuredLineFragment(
            HwpParagraphLayout.continuationFragment(of: paragraph.attributedString, range: range),
            heightIsMeasured: heightIsMeasured,
            measuredLineCount: lines.count,
            measuredWidth: rect.width,
            columnWidth: rect.width
        )
        let continued = range.location + range.length < paragraph.attributedString.length
        var frame = HwpParagraphFrame(totalHeight: rect.height, lines: rebased)
        // 문단의 끝이 든 조각은 마지막 줄의 줄 간격도 이어받는다.
        frame.trailingGap = continued ? 0 : paragraph.frame.trailingGap
        return HwpLaidOutParagraph(
            attributedString: continued ? markedAsContinuedFragment(sub) : sub,
            frame: frame,
            rect: rect,
            paragraphId: paragraph.paragraphId,
            hyperlinkURL: isCaption ? hyperlinkURL(of: paragraph, inFragment: sub) : paragraph.hyperlinkURL,
            heightIsMeasured: heightIsMeasured,
            path: paragraph.path
        )
    }
}

// MARK: - 절단선 라인 정렬 (row 분할과 slicedParagraph가 공유하는 경계 산식)

extension HwpTableSplitter {
    /// 미수렴 시 정렬을 포기하는 pass 상한 — 정상 문서는 셀 수 안팎에서 수렴하고,
    /// 엇갈린 라인 그리드로 pass당 0.5pt씩만 내려가는 조작 문서는 O(절단 높이)
    /// pass × 문단 스캔으로 로드를 지연시킨다 (R56 #1).
    private static let maxAlignmentPasses = 32

    /// 절단선을 경계에 걸친 (분할 가능한) 문단들의 라인 경계 이하로 내린다.
    /// 진행을 보장할 수 없으면 (첫 라인도 안 들어가는 경우) 원래 값을 유지한다. 한 줄짜리 문단과
    /// 캡션 없는 안쪽 표는 `keepsUnsplittable`일 때만 본다 — 아니면 통째로 위 조각에 남아 절단선 아래로
    /// 넘친다.
    static func lineAlignedCut(
        for row: HwpTableRowFrame,
        proposed cutY: CGFloat,
        keepsUnsplittable: Bool = false
    ) -> CGFloat {
        alignedCut(for: row, proposed: cutY, keepsUnsplittable: keepsUnsplittable) ?? cutY
    }

    /// 여러 줄인 문단의 줄과, 나누지 못하는 `pieces`를 가르지 않는 절단선. 그런 자리가 없으면 nil이다.
    /// `keepsLineBoxes`면 전진량보다 높은 줄 상자도 `cutY`를 넘지 않는다.
    static func alignedCut(
        for row: HwpTableRowFrame,
        proposed cutY: CGFloat,
        around pieces: [CGRect],
        keepsLineBoxes: Bool = false
    ) -> CGFloat? {
        var aligned = cutY
        var changed = true
        // 전진량은 pass 불변이라 1회만 계산한다 — pass마다 재구축하면 상한 안에서도
        // 라인 수 × pass 곱으로 비용이 커진다 (R56 #1). 분할 후보(다중 라인)만 담는다.
        let cellCandidates = row.cells.map { cell in
            let keepsPiecesWhole = cell.keepsPiecesWhole
            return cell.paragraphs.compactMap { paragraph -> CutCandidate? in
                guard paragraph.rect.height > 0, paragraph.frame.lines.count > 1 else {
                    return nil
                }
                var advances = lineAdvances(of: paragraph)
                let rect = visibleRect(of: paragraph, besideCaptionedTable: keepsPiecesWhole)
                advances[advances.count - 1] -= paragraph.rect.height - rect.height
                return (rect, advances, keepsLineBoxes
                    ? tallLineBottoms(of: paragraph.frame.lines, advances: advances) : [:])
            }
        }
        var passes = 0
        // 고정점까지 반복한다 — 도중 값은 앞서 처리한 셀의 라인 경계가 아닐 수
        // 있다 (R55 #3). pass 상한 초과는 미정렬(nil)로 폴백해 도중 값 반환과
        // 조작 문서의 준-무한 반복을 모두 막는다 (R56 #1).
        while changed {
            guard passes < Self.maxAlignmentPasses else { return nil }
            passes += 1
            changed = false
            for box in pieces where box.minY < aligned && box.maxY > aligned + 0.5 {
                aligned = box.minY
                changed = true
            }
            for candidates in cellCandidates {
                for (rect, advances, tallLines) in candidates {
                    let lowest = tallLines.values.max() ?? 0
                    guard rect.minY < aligned - 0.5,
                          rect.maxY > aligned + 0.5 || rect.minY + lowest > cutY + 0.5
                    else { continue }
                    // slicedParagraph와 같은 실제 전진량으로, 첫 미적합 라인에서
                    // 멈춰 절단선 이하 마지막 라인 경계를 찾는다 (R53 #2, R54 #1).
                    let cutLocal = aligned - rect.minY
                    var accumulated: CGFloat = 0
                    var boundaryLocal: CGFloat = 0
                    for (index, advance) in advances.enumerated() {
                        // 문단의 위 끝을 뺀 자리라 소수점 오차가 있다.
                        guard accumulated + advance <= cutLocal + fitTolerance,
                              rect.minY + (tallLines[index] ?? 0) <= cutY + fitTolerance
                        else { break }
                        accumulated += advance
                        boundaryLocal = accumulated
                    }
                    let boundary = rect.minY + boundaryLocal
                    if boundary < aligned - 0.5 {
                        aligned = boundary
                        changed = true
                    }
                }
            }
        }
        // 첫 라인조차 안 들어가면 정렬을 포기한다 (`lineAlignedCut`은 원래 절단선으로 진행을 보장한다).
        return aligned > row.rowFrame.minY + 1 ? aligned : nil
    }

    /// 문단의 라인별 실제 전진량(origin.y 델타). 마지막 라인은 잔여(간격 포함)를
    /// 흡수한다. origin이 비단조(캐시 열화)면 등분으로 폴백한다. 절단선 정렬
    /// (lineAlignedCut)과 조각 슬라이스(slicedParagraph)가 공유해 절단선과 실제
    /// 조각 경계가 정의상 일치한다 (R53 #2).
    static func lineAdvances(of paragraph: HwpLaidOutParagraph) -> [CGFloat] {
        let lines = paragraph.frame.lines
        let rect = paragraph.rect
        guard lines.count > 1, rect.height > 0 else {
            return lines.isEmpty ? [] : [max(1, rect.height)]
        }
        let strictlyIncreasing = zip(lines, lines.dropFirst())
            .allSatisfy { $0.origin.y < $1.origin.y }
        let average = rect.height / CGFloat(lines.count)
        let base = lines[0].origin.y
        return lines.indices.map { index in
            guard strictlyIncreasing else { return max(1, average) }
            if index + 1 < lines.count {
                return max(1, lines[index + 1].origin.y - lines[index].origin.y)
            }
            return max(1, rect.height - (lines[index].origin.y - base))
        }
    }

    /// 자른 캡션 문단이 물려받을 링크. 링크 글(필드 스팬)이 잘려 나갔으면 없다 — 스팬 없는 문단의 링크는
    /// 문단 전체로 번지므로 평문이 링크가 된다. 나뉜 칸의 문단은 종전대로 문단의 링크를 물려받는다.
    private static func hyperlinkURL(
        of paragraph: HwpLaidOutParagraph, inFragment fragment: NSAttributedString
    ) -> String? {
        guard let url = paragraph.hyperlinkURL,
              HwpDrawnTextLayout.hasHyperlinkSpan(fragment)
              || !HwpDrawnTextLayout.hasHyperlinkSpan(paragraph.attributedString)
        else { return nil }
        return url
    }
}
