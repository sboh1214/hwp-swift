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
        /// 내용 범위(행 높이·세로 정렬)는 마지막 문단에서 이만큼을 뺀 자리에서 끝난다. 줄에 놓은
        /// 표가 이 자리까지 쓰면 그만큼 준다.
        private(set) var trailingGap: CGFloat
        /// 문단 위 간격 절반 — `frame.totalHeight`에 들어 있다.
        let spacingBefore: CGFloat
        let nestedTables: [PlacedNestedTable]
        /// 글도 줄에 놓인 개체도 없는가. 표가 없는 문단은 따지지 않고 거짓이다.
        let isBlank: Bool
        /// 줄에 놓는 표의 컨트롤 서수 → 표와 캡션의 왼쪽 위 (문단 글 상자의 왼쪽 위 기준).
        let lineOrigins: [Int: CGPoint]
        /// 저장된 줄에 놓은 표와 우리 글줄이 저장된 높이에 함께 안 들어가는가. 그러면 저장된 줄을 버리고 우리가
        /// 조판한 줄로 문단을 다시 잰다. 높이가 0인 줄에는 표의 자리를 비울 수 없으므로 그때도 그렇다.
        let outgrowsSavedLines: Bool

        init(
            paragraph: CoreHwp.HwpParagraph,
            measured: HwpParagraphMeasurer.Result,
            numbering: HwpNumberingScope?,
            spacingBefore: CGFloat,
            nestedTables: [PlacedNestedTable],
            lineWidth: CGFloat
        ) {
            self.paragraph = paragraph
            frame = measured.frame
            self.numbering = numbering
            cachedLineExtent = measured.cachedLineExtent
            trailingGap = measured.trailingGap
            self.spacingBefore = spacingBefore
            self.nestedTables = nestedTables
            isBlank = !nestedTables.isEmpty && Self.isBlank(measured, stacking: nestedTables)
            guard nestedTables.contains(where: \.isHeldByLine) else {
                lineOrigins = [:]
                outgrowsSavedLines = nestedTables.contains(where: \.outgrowsReservedLine)
                return
            }
            let height = frame.totalHeight - spacingBefore
            let anchors = Self.anchorOrigins(in: measured, lineWidth: lineWidth)
            if cachedLineExtent == nil {
                lineOrigins = Self.measuredOrigins(of: nestedTables, anchors: anchors)
                outgrowsSavedLines = nestedTables.contains(where: \.outgrowsReservedLine)
            } else {
                lineOrigins = Self.savedOrigins(
                    of: nestedTables, anchors: anchors, height: height, trailingGap: trailingGap
                )
                let bottom = Self.savedBottom(of: nestedTables, at: lineOrigins, measured: measured)
                outgrowsSavedLines = nestedTables.contains {
                    $0.outgrowsReservedLine || $0.isHeldByLine && $0.savedLineHeight <= 0
                }
                    || bottom.map { $0 > height + 0.5 } ?? true
                // 줄이 늘어 마지막 줄 간격으로 내려온 글도 칸이 담는다.
                if let bottom, HwpParagraphLayout.linesOutgrow(
                    paragraph.paraLineSeg.paraLineSegInternalArray.indices, of: paragraph, lines: frame.lines,
                    hosts: HwpParagraphLayout.controlHostSegments(of: paragraph)
                ) {
                    trailingGap = min(trailingGap, height - bottom)
                }
            }
            for nested in nestedTables {
                guard let origin = lineOrigins[nested.controlIndex] else { continue }
                trailingGap = min(
                    trailingGap, height - origin.y - nested.boxHeight - nested.lineMargins.bottom
                )
            }
        }

        /// 문단 아래에 쌓는 표.
        var stackedTables: [PlacedNestedTable] {
            nestedTables.filter { !$0.isHeldByLine }
        }

        /// 줄에 놓기로 했지만 조판한 줄에 제 글자가 없는 표의 컨트롤 서수.
        var unanchoredTables: Set<Int> {
            let held = Set(nestedTables.filter(\.isHeldByLine).map(\.controlIndex))
            guard !held.isEmpty else { return [] }
            return held.subtracting(frame.lines.flatMap(\.inlineAnchors).map(\.controlIndex))
        }

        /// 조판한 글로 본다 — 문단 번호와 글머리표는 문단의 글자에 없다. 문단 아래에 쌓는 표의 글자는 줄에
        /// 자리를 비워도 거기에 아무것도 그리지 않는다.
        private static func isBlank(
            _ measured: HwpParagraphMeasurer.Result, stacking tables: [PlacedNestedTable]
        ) -> Bool {
            let stacked = Set(tables.filter { !$0.isHeldByLine }.map(\.controlIndex))
            return !measured.frame.lines.contains { line in
                line.inlineAnchors.contains { $0.ascent > 0 && !stacked.contains($0.controlIndex) }
            } && isBlank(measured.attributed.string)
        }

        static func isBlank(_ text: String) -> Bool {
            text.unicodeScalars.allSatisfy {
                $0 == "\u{FFFC}" || $0.properties.isWhitespace
                    || $0.properties.isDefaultIgnorableCodePoint
                    || $0.properties.generalCategory == .control
            }
        }

        /// 저장된 줄로 본 다음 문단까지의 거리. 저장된 줄이 없으면 nil이다.
        func savedDistance(to next: PlacedCellContent) -> CGFloat? {
            guard let extent = cachedLineExtent, let nextExtent = next.cachedLineExtent else {
                return nil
            }
            return spacingBefore - next.spacingBefore
                + HwpUnits.points(fromHwpUnit: Int32(clamping: nextExtent.top - extent.top))
        }

        /// 저장된 줄이 담은 표가 조판하는 줄에서 비울 높이 — 캡션과 바깥 여백의 자리까지 비워야 뒤 글줄이
        /// 캡션을 덮지 않는다. 줄 간격까지 쓰는 표는 저장된 줄의 높이만 비운다 — 줄 간격은 조판할 때 따로
        /// 붙으므로 더 비우면 뒤 글줄이 저장된 자리보다 내려가 칸 밖으로 나간다.
        ///
        /// 폭은 표의 폭이다. 폭을 적지 않은 표(`HwpTableLayout.reservedWidth`가 nil)도 줄에 자리를 비우게 한다.
        static func lineBoxes(holding tables: [PlacedNestedTable]) -> [Int: CGSize] {
            Dictionary(uniqueKeysWithValues: tables.filter(\.isHeldByLine).map {
                ($0.controlIndex, CGSize(
                    width: $0.frame.outerFrame.width,
                    height: min($0.lineBoxHeight, $0.savedLineHeight)
                ))
            })
        }

        /// 저장된 자리에 놓은 표와 우리 줄의 글의 아래 끝. 칸이 좁거나 글꼴이 달라 우리 줄이 저장된 줄보다 많아
        /// 줄에 놓은 표가 앞뒤의 글이나 표와 겹치면 nil이다.
        private static func savedBottom(
            of tables: [PlacedNestedTable], at origins: [Int: CGPoint], measured: HwpParagraphMeasurer.Result
        ) -> CGFloat? {
            let text = measured.attributed.string as NSString
            let ownIndexes = Set(tables.map(\.controlIndex))
            let held = Dictionary(uniqueKeysWithValues: tables.map { ($0.controlIndex, $0) })
            // 지금까지 본 줄의 글과 개체, 표의 아래. `boxBottom`은 표만 본다.
            var bottom = -CGFloat.greatestFiniteMagnitude
            var boxBottom = bottom
            for line in measured.frame.lines {
                let boxes = line.inlineAnchors.compactMap { anchor in
                    origins[anchor.controlIndex].flatMap { origin in
                        held[anchor.controlIndex].map { (top: origin.y, table: $0) }
                    }
                }
                let isVisible = line.inlineAnchors.contains {
                    $0.ascent > 0 && !ownIndexes.contains($0.controlIndex)
                } || !isBlank(text.substring(with: line.attributedRange))
                // 앞줄의 표가 저장된 줄 간격까지 썼는데 우리 줄 간격이 더 좁으면 이 줄의 글과 표가 걸린다. 앞줄의
                // 글과는 끌어올린 표만 본다 — 글끼리도 겹치는 좁은 줄 간격은 따지지 않는다.
                if isVisible && line.origin.y < boxBottom - 0.5 || boxes.contains(where: { box in
                    box.top < boxBottom - 0.5
                        || box.top < min(line.origin.y, bottom) - 0.5
                }) {
                    return nil
                }
                boxBottom = boxes.reduce(boxBottom) { max($0, $1.top + $1.table.boxHeight) }
                bottom = max(bottom, boxBottom)
                if isVisible {
                    bottom = max(
                        bottom, line.origin.y + HwpContainerContentExtent.lineBoxHeight(of: line)
                    )
                }
            }
            return bottom
        }

        /// 우리가 조판한 줄에 놓는 표와 캡션의 왼쪽 위.
        private static func measuredOrigins(
            of tables: [PlacedNestedTable], anchors: [Int: CGPoint]
        ) -> [Int: CGPoint] {
            Dictionary(uniqueKeysWithValues: tables.filter(\.isHeldByLine).map { nested in
                var origin = measuredOrigin(of: nested, anchors: anchors)
                origin.y += nested.lineMargins.top
                return (nested.controlIndex, origin)
            })
        }

        /// 저장된 줄에 놓는 표와 캡션의 왼쪽 위 (문단 글 상자의 왼쪽 위 기준). 우리 줄이 저장된 줄보다 길어도 칸
        /// 밖으로 나가거나 아래 줄의 표를 덮지 않게, 마지막 줄부터 거슬러 올라가며 끌어올린다. 저장된 줄은
        /// 저마다 제 표를 담으므로(`SavedLine.holds`) 저장된 자리보다 위로는 올라가지 않는다. 마지막 줄은
        /// 저장된 자리에서부터 줄 상자에 안 들어갈 때만 줄 간격까지 쓴다. 표의 바깥 여백도 줄이 담는다.
        private static func savedOrigins(
            of tables: [PlacedNestedTable], anchors: [Int: CGPoint], height: CGFloat, trailingGap: CGFloat
        ) -> [Int: CGPoint] {
            var origins: [Int: CGPoint] = [:]
            var limit = height
            let held = Dictionary(grouping: tables.filter(\.isHeldByLine)) { $0.heldLineTop ?? 0 }
            for (lineTop, tables) in held.sorted(by: { $0.key > $1.key }) {
                for nested in tables {
                    var origin = measuredOrigin(of: nested, anchors: anchors)
                    let lowest = min(
                        max(height - max(0, trailingGap) - nested.lineBoxHeight, lineTop),
                        limit - nested.lineBoxHeight
                    )
                    origin.y = max(0, min(origin.y, lowest)) + nested.lineMargins.top
                    origins[nested.controlIndex] = origin
                }
                limit = tables.compactMap { table in
                    origins[table.controlIndex].map { $0.y - table.lineMargins.top }
                }.min() ?? limit
            }
            return origins
        }

        /// 우리가 조판한 줄에서 표와 캡션이 놓이는 왼쪽과, 바깥 여백까지 담은 상자의 위.
        private static func measuredOrigin(
            of nested: PlacedNestedTable, anchors: [Int: CGPoint]
        ) -> CGPoint {
            var origin = anchors[nested.controlIndex] ?? .zero
            origin.x += nested.lineMargins.left
            return origin
        }

        /// 줄에 놓인 개체마다 줄이 비운 상자의 왼쪽 위 (컨트롤 서수별 첫 자리). 표마다 줄을 다시 훑지 않게 한
        /// 번만 만든다. 가로는 그려진 줄에서 잰다.
        private static func anchorOrigins(
            in measured: HwpParagraphMeasurer.Result, lineWidth: CGFloat
        ) -> [Int: CGPoint] {
            let lefts = HwpDrawnTextLayout.inlineAnchorLefts(in: measured.attributed, lineWidth: lineWidth)
            var origins: [Int: CGPoint] = [:]
            for line in measured.frame.lines {
                for anchor in line.inlineAnchors where origins[anchor.controlIndex] == nil {
                    var origin = HwpObjectAnchorGeometry.inlineAnchorOrigin(
                        paragraphOrigin: .zero, line: line, anchor: anchor
                    )
                    origin.x = lefts[anchor.controlIndex] ?? origin.x
                    origins[anchor.controlIndex] = origin
                }
            }
            return origins
        }
    }

    /// 셀 문단과 그 아래에 쌓는 표의 세로 자리 — 셀 높이를 재는 곳과 내용을 놓는 곳이 함께 쓴다.
    ///
    /// 캡션이 있는 표가 든 칸에서는 글 앞·뒤로 놓이거나 쪽을 기준으로 놓인 표가 자리를 쓰지 않는다
    /// (`growsCell`) — 겹치는 것이 설계라 칸을 키우거나 뒤 내용을 밀면 안 된다. 캡션이 없는 칸은 종전대로 모두
    /// 쌓는다.
    struct CellContentStack {
        struct Entry {
            /// 위 간격을 포함한 문단의 위.
            let top: CGFloat
            /// 문단 아래에 쌓는 표마다의 위 (`stackedTables` 순서).
            let tableTops: [CGFloat]
        }

        private(set) var entries: [Entry] = []
        /// 마지막 줄 상자나 그 아래 표의 끝.
        private(set) var bottom: CGFloat
        /// 캡션이 있는 표가 든 칸이 담아야 하는 표와 글줄의 끝. 담을 표가 없거나 캡션이 있는 표가 없는 칸이면 nil이다.
        /// 줄에 놓인 표도 앞에 쌓은 표가 줄을 밀어내면 저장된 높이 밖으로 나간다.
        private(set) var captionedBottom: CGFloat?
        /// 글 앞·뒤로 놓이거나 쪽을 기준으로 놓인 표가 자리를 쓰지 않는 칸인가. 캡션이 있는 표가 든 칸이 그렇다.
        let overlaysFloat: Bool

        init(_ contents: [PlacedCellContent], from top: CGFloat) {
            let overlaysFloat = contents.contains { $0.nestedTables.contains(where: \.holdsCaption) }
            self.overlaysFloat = overlaysFloat
            bottom = top
            var cursorY = top
            var overlayBottom = top
            for (index, content) in contents.enumerated() {
                let paragraphTop = cursorY
                cursorY += content.frame.totalHeight
                bottom = cursorY - content.trailingGap
                let stacked = content.stackedTables
                let flowing = overlaysFloat ? stacked.filter(\.growsCell) : stacked
                let height = flowing.reduce(0) { $0 + $1.boxHeight }
                // 캡션이 있는 표는 줄 간격을 표와 다음 문단 사이에 둔다 — 한글은 표를 줄 위에 놓는다. 줄
                // 간격이 글자보다 좁으면 줄 상자가 문단 아래로 나가므로 그만큼 더 내린다.
                let textBottom = cursorY - (overlaysFloat ? content.trailingGap : 0)
                var tablesTop = textBottom
                if !flowing.isEmpty {
                    cursorY = max(cursorY, tablesTop) + height
                    // 한글이 다음 문단을 내려 비워 둔 자리가 있으면 거기에 놓는다.
                    let earliest = content.isBlank ? paragraphTop : tablesTop
                    if overlaysFloat, contents.indices.contains(index + 1),
                       let distance = content.savedDistance(to: contents[index + 1]),
                       paragraphTop + distance < cursorY,
                       paragraphTop + distance - height >= earliest - 0.5
                    {
                        tablesTop = max(earliest, paragraphTop + distance - height)
                        cursorY = tablesTop + height
                    }
                    bottom = tablesTop + height
                }
                var flowTop = tablesTop
                entries.append(Entry(top: paragraphTop, tableTops: stacked.map { table in
                    if overlaysFloat, !table.growsCell {
                        let top = max(textBottom, overlayBottom)
                        overlayBottom = top + table.boxHeight
                        return top
                    }
                    defer { flowTop += table.boxHeight }
                    return flowTop
                }))
            }
            captionedBottom = overlaysFloat && contents.contains { $0.nestedTables.contains(where: \.growsCell) }
                ? bottom : nil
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
            min(max(cell.authoredHeight, cell.usedHeight), HwpTableLayout.maximumCellHeight)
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
    /// 되돌아간다). 중첩 표는 세지 않는다 — 저작 높이가 담는 몫이다 (캡션이 있는 표만
    /// `CellContentStack.captionedBottom`이 따로 본다 — 한글이 자리 차지 표가 든 셀의 저작 높이를 여백
    /// 합으로만 적기도 해, 그것을 믿으면 캡션과 표가 다음 행을 덮는다). 어느 문단이든
    /// 캐시가 없으면 nil — 그 셀은 CT 측정(`contentHeight`)이 맡는다.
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
        ).withSplitContext(cell.splitContext(below: laidOut, in: cellRect, padding: margins.bottom))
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
        /// 세로 정렬로 내린 거리
        var alignmentOffset: CGFloat = 0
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
        // 아무것도 없는 칸은 내릴 것도 없다 — 내린 거리를 남기면 빈자리가 없는 칸으로 친다(`SplitContext.blank`).
        guard let bottom = ([contents.paragraphContentBottom].compactMap { $0 }
            + contents.nestedTables.map(\.boxRect.maxY)
            + contents.images.map(\.rect.maxY)
            + contents.shapes.map(\.rect.maxY)
            + contents.textboxes.map(\.rect.maxY))
            .max() else { return contents }
        let slack = cellRect.maxY - margins.bottom - bottom
        guard slack > 0.5 else { return contents }
        let offset = alignment == .center ? slack / 2 : slack
        return LaidOutCellContents(
            paragraphs: contents.paragraphs.map {
                HwpLaidOutParagraph(
                    attributedString: $0.attributedString,
                    frame: $0.frame,
                    rect: $0.rect.offsetBy(dx: 0, dy: offset),
                    paragraphId: $0.paragraphId,
                    hyperlinkURL: $0.hyperlinkURL,
                    heightIsMeasured: $0.heightIsMeasured,
                    path: $0.path
                )
            },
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
            paragraphContentBottom: contents.paragraphContentBottom.map { $0 + offset },
            alignmentOffset: offset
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
        let stack = CellContentStack(cell.contents, from: cellRect.minY + margins.top)
        let innerX = cellRect.minX + margins.left
        let innerWidth = max(1, cellRect.width - margins.left - margins.right)
        let cellResolver = sizeResolver?.withParagraphWidth(innerWidth)
        var textBuilder = HwpTextRunBuilder(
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
        var paragraphContentBottom: CGFloat?
        for (content, entry) in zip(cell.contents, stack.entries) {
            // 문단 위 간격 (프레임 높이에 포함됨)만큼 텍스트 상단을 내린다
            let rect = CGRect(
                x: innerX,
                y: entry.top + content.spacingBefore,
                width: innerWidth,
                height: content.frame.totalHeight - content.spacingBefore
            )
            // 측정(`measuredCellContents`)이 붙인 그 번호로 같은 문자열을 만든다 —
            // 라벨이 한쪽에만 붙으면 줄바꿈·높이가 갈린다 (#158).
            textBuilder.inlineTableLineBoxes = PlacedCellContent
                .lineBoxes(holding: content.nestedTables)
            var frame = content.frame
            frame.trailingGap = content.trailingGap
            let paragraph = HwpLaidOutParagraph(
                attributedString: textBuilder.build(
                    paragraph: content.paragraph, number: content.numbering?.number
                ),
                frame: frame,
                rect: rect,
                paragraphId: content.paragraph.paraHeader.paraId,
                hyperlinkURL: content.paragraph.hyperlinkURL,
                // 측정이 라인 캐시 높이를 썼으면 rect 높이는 캐시 값이고 줄만 CT다 (#166).
                heightIsMeasured: content.cachedLineExtent == nil,
                path: content.numbering?.path
            )
            paragraphs.append(paragraph)
            let collected = collector.objects(
                in: content.paragraph, frame: content.frame,
                paragraphRect: rect, firstSourceOrder: objects.nextSourceOrder,
                numbering: content.numbering
            )
            objects.images.append(contentsOf: collected.images)
            objects.shapes.append(contentsOf: collected.shapes)
            objects.textboxes.append(contentsOf: collected.textboxes)
            objects.nextSourceOrder = collected.nextSourceOrder
            paragraphContentBottom = entry.top + content.frame.totalHeight - content.trailingGap
            var tableTops = entry.tableTops[...]
            // 표마다 문단을 다시 훑지 않게 링크를 한 번만 찾는다.
            let links = content.nestedTables.contains { $0.frame.caption != nil }
                ? HwpDrawnTextLayout.wrapperHyperlinkIndex(in: [paragraph]) : [:]
            for nested in content.nestedTables {
                let boxOrigin = content.lineOrigins[nested.controlIndex].map {
                    CGPoint(x: rect.minX + $0.x, y: rect.minY + $0.y)
                }
                var placed = HwpNestedTableFrame(
                    boxOrigin: boxOrigin
                        ?? CGPoint(x: innerX, y: tableTops.popFirst() ?? rect.maxY),
                    table: nested.frame,
                    controlInstanceId: nested.instanceId,
                    paintsBehindText: stack.overlaysFloat && nested.isBehindText,
                    zOrder: nested.zOrder,
                    sourceOrder: collected.tableSourceOrders[nested.controlIndex] ?? 0,
                    controlIndex: nested.controlIndex,
                    paragraphId: nested.paragraphId
                )
                // 자리를 쓰지 않는 표는 뒤 내용과, 줄에 놓인 표는 떠 있는 개체와 겹친다. 쌓기만 한 표는 맨 나중에 그린다.
                placed.sharesObjectOrder = stack.overlaysFloat || boxOrigin != nil
                placed.isTreatedAsChar = nested.isTreatedAsChar
                placed.isOverlay = !nested.growsCell && (stack.overlaysFloat || cell.cachedCellHeight != nil)
                nestedTables.append(placed.resolvingCaptionLink(in: links))
            }
        }
        return LaidOutCellContents(
            paragraphs: paragraphs,
            nestedTables: nestedTables,
            images: objects.images,
            shapes: objects.shapes,
            textboxes: objects.textboxes,
            paragraphContentBottom: paragraphContentBottom
        )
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
