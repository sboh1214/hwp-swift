import CoreGraphics
import CoreHwp
import Foundation

/// 표 페이지 분할 — row 세그먼트 채우기·row/셀/문단 절단·행 이동의
/// 순수 기하 변환. HwpPaginator에서 추출 (동작 불변).
/// 상태가 없는 순수 enum: 분할 플랜 (세그먼트 row 목록·세그먼트 표 프레임)만
/// 산출하고, 페이지 확정·블록 방출은 paginator 루프가 담당한다.
enum HwpTableSplitter {
    // MARK: 세그먼트 채우기 (플랜 산출)

    /// 조각 하나의 플랜 — 담을 행과 커서가 나아갈 만큼.
    struct SegmentFill {
        var segment: [HwpTableRowFrame]
        /// 다 담아 소비한 행 수 (잘린 행은 세지 않는다)
        var consumed: Int
        /// 소비한 행 뒤가 원래와 다르면 그 남은 행들 — 첫 행은 잘린 행이나 병합 칸의 아래 조각이고, 병합 칸의 아래
        /// 조각을 담느라 뒤 행의 높이도 바뀔 수 있다.
        var rest: HwpTableRows?

        var replacement: HwpTableRowFrame? {
            rest?.first
        }

        /// `rows`를 이 조각으로 다 내는가.
        func finishes(_ rows: HwpTableRows) -> Bool {
            consumed >= rows.count
        }

        /// 소비한 행을 넘긴다.
        func advance(_ rows: inout HwpTableRows) {
            rows = rest ?? rows.dropFirst(consumed)
        }
    }

    /// remaining 높이에 들어가는 만큼 row를 세그먼트로 담는다.
    /// 첫 row가 remaining보다 크면 잘라서 위 조각만 담고 아래 조각을 `rest`의 첫
    /// 행으로 돌려준다.
    ///
    /// 소비 개수(`consumed`)만 돌려줘 배열 앞을 반복 시프트하지 않는다 — 다페이지 표에서
    /// removeFirst의 O(n²) 제거 (#5).
    /// `consumed`는 완전 소비한 행 수 (잘린 행은 미포함).
    ///
    /// 끝나는 자리가 엇갈려 이어진 병합 칸들(`mergedGroupHeight`)의 가운데면 `keepsGroup`에 묶음부터의 행들을
    /// 물어, 참이면 묶음 앞에서 끝낸다 — 다음 조각이 묶음을 통째로 담는다.
    static func fillSegment(
        rows: HwpTableRows,
        remaining: CGFloat,
        keepsGroup: (HwpTableRows) -> Bool = { _ in false }
    ) -> SegmentFill {
        var segmentRows: [HwpTableRowFrame] = []
        var segmentHeight: CGFloat = 0
        var consumed = 0
        // 담은 행들의 병합 칸 바닥과, 그 칸들이 뒤 행에 걸치지 않는 마지막 자리까지의 행 수
        var spanBottom = -CGFloat.greatestFiniteMagnitude
        var wholeCount = 0
        for row in rows {
            // 세그먼트 높이는 row 사이 cellSpacing까지 포함해
            // (첫 row 상단 ~ 이 row 하단) 실제 블록 높이로 판정한다.
            let segmentStartY = segmentRows.first?.rowFrame.minY ?? row.rowFrame.minY
            // rowspan 셀은 시작 행에만 존재하고 아래 행까지 뻗으므로, 세그먼트
            // 높이 판정에 병합 셀의 실제 maxY를 반영해 병합 셀이 조각 경계를
            // 넘어 잘리거나 이어지는 조각에서 사라지지 않게 한다.
            let rowExtent = row.cells.reduce(row.rowFrame.maxY) { partial, cell in
                cell.rowSpan > 1 ? max(partial, cell.cellFrame.maxY) : partial
            }
            let prospectiveHeight = rowExtent - segmentStartY
            if segmentHeight > 0, !fits(prospectiveHeight, in: remaining) {
                break
            }
            // 물리 행 높이로 슬라이스 여부를 판정한다 — rowExtent(rowspan 셀 몫
            // 포함)로 판정하면 물리 행은 들어가는데 rowspan 셀만 넘칠 때 컷이
            // 행 아래로 내려가 height 0 continuation 행이 생겨 비진행·콘텐츠
            // 손실이 난다 (round13 #1). rowspan 셀이 페이지를 넘는 경우는 caller
            // (appendTableSegments)가 스팬 그룹을 통째로 다음 페이지에 유지한다 (#3).
            if segmentHeight == 0, !fits(row.rowFrame.height, in: remaining) {
                // 빈 페이지보다 큰 물리 행: 남은 높이에서 잘라 나머지를 이월한다.
                let fragments = sliced(
                    row: row,
                    at: row.rowFrame.minY + max(1, remaining)
                )
                segmentRows.append(fragments.top)
                return SegmentFill(
                    segment: segmentRows, consumed: consumed,
                    rest: rows.dropFirst(consumed).replacingFirst(
                        with: fragments.bottom,
                        carriedCount: weight(of: fragments.top) + weight(of: fragments.bottom)
                            - weight(of: row)
                    )
                )
            }
            segmentRows.append(row)
            segmentHeight = prospectiveHeight
            consumed += 1
            spanBottom = max(spanBottom, rowExtent)
            if spanBottom <= row.rowFrame.maxY + 0.5 {
                wholeCount = consumed
            }
            // 꼭 찼으면 다음 행에서 멈춘다 — 이 높이가 병합 칸의 것이면 그 칸이 덮는 행이 아직 남았다.
            if !fits(segmentHeight, in: remaining) {
                break
            }
        }
        if consumed < rows.count, wholeCount > 0, wholeCount < consumed,
           keepsGroup(rows.dropFirst(wholeCount))
        {
            return SegmentFill(
                segment: Array(segmentRows.prefix(wholeCount)), consumed: wholeCount
            )
        }
        return SegmentFill(segment: segmentRows, consumed: consumed)
    }

    // MARK: 세그먼트 표 프레임

    /// 이어지는 조각마다 맨 위에 얹는 제목 행들의 사본 (표 76 bit 2 제목 줄 반복). 조각마다 똑같으므로 표마다 한 번
    /// 만들어 함께 쓴다 — 조각마다 만들면 제목 칸의 글과 중첩 표까지 쪽 수만큼 복제된다 (PR 리뷰).
    struct RepeatedHeader {
        fileprivate let rows: [HwpTableRowFrame]
        /// 제목 셀이 비-제목 행까지 rowspan하면 그 바닥까지다 — 행 높이만 세면 본문 행이 클론 제목과
        /// 겹친다 (#29).
        fileprivate let height: CGFloat

        init(_ header: [HwpTableRowFrame]) {
            let top = header.first?.rowFrame.minY ?? 0
            // 표식을 달아 복사 소스 텍스트에서 페이지마다 중복되지 않게 한다 (원본은 첫 세그먼트 — #21).
            rows = header.map {
                HwpTableSplitter.markedAsRepeatedHeaderClone(
                    HwpTableSplitter.shifted(row: $0, deltaY: -top)
                )
            }
            height = HwpTableSplitter.repeatedHeaderHeight(rows)
        }
    }

    /// 세그먼트 row들을 표-로컬 원점으로 올려 붙인 표 프레임을 만든다.
    /// `header`가 있으면 그 사본을 얹은 뒤 본문 행을 그 아래로 `headerGap`만큼 띄워 이어 붙인다. rows가 비면 nil.
    static func segmentFrame(
        rows: [HwpTableRowFrame],
        original: HwpTableFrame,
        header: RepeatedHeader? = nil,
        headerGap: CGFloat = 0
    ) -> HwpTableFrame? {
        guard let firstRow = rows.first else { return nil }
        let headerHeight = header.map { $0.height + headerGap } ?? 0
        let yShift = firstRow.rowFrame.minY - headerHeight
        let shiftedRows = (header?.rows ?? []) + rows.map { shifted(row: $0, deltaY: -yShift) }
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
        ).identified(as: original.occurrence)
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

    /// 중첩 표의 모든 행을 반복 제목 클론으로 표식한다 (재귀, 깊이 ≤ 3).
    private static func markedNestedClone(_ nested: HwpNestedTableFrame) -> HwpNestedTableFrame {
        nested.withTable(HwpTableFrame(
            outerFrame: nested.table.outerFrame,
            rows: nested.table.rows.map(markedAsRepeatedHeaderClone),
            borderColor: nested.table.borderColor,
            borderWidth: nested.table.borderWidth
        ).identified(as: nested.table.occurrence))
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
            heightIsMeasured: paragraph.heightIsMeasured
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

    // MARK: row/셀/문단 절단

    /// rect를 y = cutY에서 위/아래로 나눈다 (표-로컬 좌표).
    static func splitRect(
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
        at cutY: CGFloat
    ) -> (top: HwpTableRowFrame, bottom: HwpTableRowFrame) {
        let alignedCut = lineAlignedCut(for: row, proposed: cutY)
        let rowFrames = splitRect(row.rowFrame, at: alignedCut)
        let cellFragments = row.cells.map { splitCell($0, at: alignedCut) }
        return (
            HwpTableRowFrame(rowFrame: rowFrames.top, cells: cellFragments.map(\.0)),
            HwpTableRowFrame(rowFrame: rowFrames.bottom, cells: cellFragments.map(\.1))
        )
    }

    /// `row`의 칸과 그림의 수 — 두 조각의 합에서 가르기 전의 것을 빼면 겹쳐 실린 수다.
    private static func weight(of row: HwpTableRowFrame) -> Int {
        row.cells.reduce(0) { $0 + 1 + $1.images.count }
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
        // 첫 줄부터 아래로 간 문단들과 그 위 끝
        var moved: Set<Int> = []
        var movedTop = CGFloat.greatestFiniteMagnitude
        for (index, paragraph) in cell.paragraphs.enumerated() {
            if paragraph.rect.maxY <= cutY + 0.5 {
                topParagraphs.append(paragraph)
            } else if paragraph.rect.minY >= cutY - 0.5 {
                bottomParagraphs.append(paragraph)
                moved.insert(index)
                movedTop = min(movedTop, paragraph.rect.minY)
            } else {
                let fragments = slicedParagraph(paragraph, at: cutY)
                if let top = fragments.top {
                    topParagraphs.append(top)
                } else {
                    moved.insert(index)
                    movedTop = min(movedTop, paragraph.rect.minY)
                }
                if let bottom = fragments.bottom {
                    bottomParagraphs.append(bottom)
                }
            }
        }
        // 겹쳐 놓는 개체는 앵커 문단이 간 조각에 둔다. 표는 `lineAlignedCut`이 그 문단 위로 절단선을 올린다.
        func followsDown(paragraph: Int) -> Bool {
            moved.contains(cell.contentPlacement.firstLine(ofParagraph: paragraph).paragraph)
        }
        func staysAbove(_ nested: HwpNestedTableFrame) -> Bool {
            guard nested.rect.minY < cutY else { return false }
            guard let overlay = nested.overlay else { return true }
            // 앵커를 앞 조각에 두고 온 표는 그려진 자리로 본다.
            return !(overlay.paragraph.map(followsDown) ?? (nested.anchorTop >= movedTop - 0.5))
        }
        let topNested = cell.nestedTables.filter(staysAbove)
        let bottomNested = cell.nestedTables.filter { !staysAbove($0) }
        let objects = partitionedObjects(of: cell, at: cutY, followsDown: followsDown)
        // 절단선이 내용 사이를 지나면 두 조각 모두 원래 정렬 몫이 남지 않는다. 내용이 통째로 한쪽에
        // 남으면 그 조각의 내용은 정렬로 내려간 자리 그대로다 — 다시 자를 때 걷을 수 있게 남긴다.
        func placement(leaving offset: CGFloat, whole: Bool) -> HwpTableCellContentPlacement {
            var placement = cell.contentPlacement
            placement.alignmentOffset = whole ? max(0, offset) : 0
            return placement
        }
        let offset = cell.contentPlacement.alignmentOffset
        let topPlacement = placement(
            leaving: offset,
            whole: bottomParagraphs.isEmpty && bottomNested.isEmpty && objects.bottom.count == 0
        )
        let keptParagraphs = cell.paragraphs.count - bottomParagraphs.count
        let bottomPlacement = placement(
            leaving: offset - frames.top.height,
            whole: topParagraphs.isEmpty && topNested.isEmpty && objects.top.count == 0
        ).dropping(
            paragraphs: keptParagraphs,
            lines: bottomParagraphs.first.map {
                cell.paragraphs[keptParagraphs].lineCount - $0.lineCount
            } ?? 0
        )
        func fragment(
            _ frame: CGRect,
            _ paragraphs: [HwpLaidOutParagraph],
            _ nested: [HwpNestedTableFrame],
            _ objects: HwpParagraphObjectCollector.Objects,
            _ placement: HwpTableCellContentPlacement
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
            )
            .withContentPlacement(placement)
        }
        return (
            fragment(frames.top, topParagraphs, topNested, objects.top, topPlacement),
            fragment(frames.bottom, bottomParagraphs, bottomNested, objects.bottom, bottomPlacement)
        )
    }

    /// 셀 개체를 조각에 배정한다. 그림은 절단면에 걸치면 양쪽 조각에 각자의
    /// 가시 영역 클립으로 배정한다 — rect 축소는 비트맵 스케일 왜곡이라
    /// 저작 기하를 유지하고 클립으로 자른다 (R32 #2, 한글: 절단면 클립).
    /// 도형/글상자는 잘라 그릴 수 없어 중심(midY)으로 한 조각에 배정한다
    /// (손실 방지, #13). 걸치지 않는 개체는 원본 그대로 (렌더 불변). 칸이 담지 않는 겹침 개체는 그려진
    /// 자리와 상관없이 앵커 문단을 따라간다 (`HwpTableCellContentPlacement.freeOverlays`).
    private static func partitionedObjects(
        of cell: HwpTableCellFrame,
        at cutY: CGFloat,
        followsDown: (_ paragraph: Int) -> Bool
    ) -> (top: HwpParagraphObjectCollector.Objects, bottom: HwpParagraphObjectCollector.Objects) {
        // 칸 밖으로 나간 그림은 절단선으로만 자른다 — 칸 바닥으로도 자르면 칸을 키우지 않는 겹침 그림이 사라진다.
        let (topFrame, bottomFrame) = splitRect(
            cell.images.reduce(cell.cellFrame) { $0.union($1.visibleRect) }, at: cutY
        )
        // 겹침 개체면 앵커 문단과 함께 아래로 가는지, 아니면 nil.
        func followsAnchor(_ order: Int) -> Bool? {
            cell.contentPlacement.freeOverlays[order].map(followsDown)
        }
        func objects(isBottom: Bool) -> HwpParagraphObjectCollector.Objects {
            func holds(_ order: Int, _ rect: CGRect) -> Bool {
                (followsAnchor(order) ?? (rect.midY >= cutY)) == isBottom
            }
            return HwpParagraphObjectCollector.Objects(
                images: cell.images.compactMap { image in
                    followsAnchor(image.sourceOrder)
                        .map { $0 == isBottom ? image : nil }
                        ?? clippedImage(image, band: isBottom ? bottomFrame : topFrame)
                },
                shapes: cell.shapes.filter { holds($0.sourceOrder, $0.rect) },
                textboxes: cell.textboxes.filter { holds($0.sourceOrder, $0.rect) }
            )
        }
        return (objects(isBottom: false), objects(isBottom: true))
    }

    /// 그림의 조각 y-대역 가시 부분 — 완전히 안이면 그대로, 걸치면 저작
    /// rect를 유지한 채 대역 교차분을 클립으로 (기존 클립과는 교집합),
    /// 대역과 안 겹치면 (0.5pt 미만) nil.
    static func clippedImage(
        _ image: HwpCellImage,
        band: CGRect
    ) -> HwpCellImage? {
        // 높이를 재기 전에 겹치는지부터 본다 — `CGRect.height`는 음수 높이를 양수로 돌려주어, 대역에서 떨어진 그림이
        // 두 조각에 모두 남는다.
        let shown = image.clipRect ?? image.rect
        let top = max(shown.minY, band.minY)
        let height = min(shown.maxY, band.maxY) - top
        guard height > 0.5 else { return nil }
        let visible = image.clipRect?.intersection(band)
            ?? CGRect(x: shown.minX, y: top, width: shown.width, height: height)
        if visible.minY <= image.rect.minY + 0.5, visible.maxY >= image.rect.maxY - 0.5 {
            return image
        }
        return image.withClip(visible)
    }

    /// 조각 경계에 걸친 셀 문단을 라인 단위로 위/아래 조각으로 나눠
    /// 텍스트가 다음 페이지로 실제로 이월되게 한다.
    /// 라인 정보가 없으면 통째로 위 조각에 남긴다.
    private static func slicedParagraph(
        _ paragraph: HwpLaidOutParagraph,
        at cutY: CGFloat
    ) -> (top: HwpLaidOutParagraph?, bottom: HwpLaidOutParagraph?) {
        let lineCount = paragraph.lineCount
        let rect = paragraph.rect
        guard lineCount > 1, rect.height > 0 else { return (paragraph, nil) }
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
        while topCount < lineCount, accumulated + advances[topCount] <= cutLocal {
            accumulated += advances[topCount]
            topCount += 1
        }
        if topCount == 0 {
            return (nil, paragraph)
        }
        if topCount == lineCount {
            return (paragraph, nil)
        }

        let pieces = fragments(
            of: paragraph, topLineCount: topCount, cutY: rect.minY + accumulated
        )
        return (pieces.top, pieces.bottom)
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
}

// MARK: - 절단선 라인 정렬 (row 분할과 slicedParagraph가 공유하는 경계 산식)

extension HwpTableSplitter {
    /// 미수렴 시 정렬을 포기하는 pass 상한 — 정상 문서는 셀 수 안팎에서 수렴하고,
    /// 엇갈린 라인 그리드로 pass당 0.5pt씩만 내려가는 조작 문서는 O(절단 높이)
    /// pass × 문단 스캔으로 로드를 지연시킨다 (R56 #1).
    private static let maxAlignmentPasses = 32

    /// 절단선을 경계에 걸친 (분할 가능한) 문단들의 라인 경계 이하로 내린다.
    /// 진행을 보장할 수 없으면 (첫 라인도 안 들어가는 경우) 원래 값을 유지한다.
    static func lineAlignedCut(
        for row: HwpTableRowFrame,
        proposed cutY: CGFloat
    ) -> CGFloat {
        var aligned = cutY
        var changed = true
        // 전진량은 pass 불변이라 1회만 계산한다 — pass마다 재구축하면 상한 안에서도
        // 라인 수 × pass 곱으로 비용이 커진다 (R56 #1). 분할 후보(다중 라인)만 담는다.
        let cellCandidates = row.cells.map { cell in
            cell.paragraphs.compactMap { paragraph -> (rect: CGRect, advances: [CGFloat])? in
                guard paragraph.lineCount > 1, paragraph.rect.height > 0 else {
                    return nil
                }
                return (paragraph.rect, lineAdvances(of: paragraph))
            }
        }
        // 겹쳐 그리는 표와 앵커 문단은 가르지 않는다 — 표가 절단선에 걸치거나 그 아래면 앵커 문단 위에서 자른다.
        // 앵커가 칸의 첫 문단이면 위에 남길 것이 없어 그대로 둔다. 아래 앵커부터 보아, 서로 걸친 표들이 한 번에
        // 올라간다.
        let overlays = row.cells.flatMap { cell -> [(top: CGFloat, bottom: CGFloat)] in
            guard let first = cell.paragraphList.first?.rect.minY else { return [] }
            return cell.nestedTables.filter { $0.isOverlay && $0.anchorTop > first + 0.5 }
                .map { ($0.anchorTop, $0.contentBottom) }
        }.sorted { $0.top > $1.top }
        var passes = 0
        // 고정점까지 반복한다 — 도중 값은 앞서 처리한 셀의 라인 경계가 아닐 수
        // 있다 (R55 #3). pass 상한 초과는 미정렬(cutY)로 폴백해 도중 값 반환과
        // 조작 문서의 준-무한 반복을 모두 막는다 (R56 #1).
        while changed {
            guard passes < Self.maxAlignmentPasses else { return cutY }
            passes += 1
            changed = false
            for overlay in overlays
                where overlay.top < aligned - 0.5 && overlay.bottom > aligned + 0.5
            {
                aligned = overlay.top
                changed = true
            }
            for candidates in cellCandidates {
                for (rect, advances) in candidates {
                    guard rect.minY < aligned - 0.5, rect.maxY > aligned + 0.5 else { continue }
                    // slicedParagraph와 같은 실제 전진량으로, 첫 미적합 라인에서
                    // 멈춰 절단선 이하 마지막 라인 경계를 찾는다 (R53 #2, R54 #1).
                    let cutLocal = aligned - rect.minY
                    var accumulated: CGFloat = 0
                    var boundaryLocal: CGFloat = 0
                    for advance in advances {
                        guard accumulated + advance <= cutLocal else { break }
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
        // 첫 라인조차 안 들어가면 정렬을 포기하고 원래 절단선으로 진행을 보장한다.
        return aligned > row.rowFrame.minY + 1 ? aligned : cutY
    }
}
