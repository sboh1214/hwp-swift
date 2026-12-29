import CoreGraphics
import CoreHwp
import Foundation

// MARK: - 글자처럼 취급 표의 줄 예약 높이 (#214)

//
// 글자처럼 취급 표의 줄 예약은 **그려지는 높이**다 (`HwpTextRunBuilder.inlineObjectReservation`)
// — 셀 내용이 행을 키운 표를 저작 높이로 예약하면 줄이 표보다 작아 뒤 문단이 표를 덮는다.
// 조판 문자열을 만들기 전에 표를 조판해야 하므로, 본문 경로는 측정 직전에 문단의 글자처럼
// 취급 표를 조판해 그 높이를 빌더에 넘기고(`inlineTableHeights(for:)`), 배치가 같은 표를 다시
// 조판하지 않게 결과를 문단 단위로 메모한다(`InlineTableFrameMemo`).

extension HwpTableFrame {
    /// 흐름 경로(`HwpPaginator`의 줄 안 표·글 앞/뒤로 표)가 표 블록으로 그리는 높이 — 가장
    /// 아래 행 프레임의 바닥이다. 줄 예약(#214)과 블록이 같은 값을 써야 표가 줄을 넘치지 않는다.
    var flowBlockHeight: CGFloat {
        rows.reduce(CGFloat(0)) { max($0, $1.rowFrame.maxY) }
    }
}

/// 최상위 문단 하나의 글자처럼 취급 표 레이아웃 메모 (#214).
///
/// 표 레이아웃은 (표, 가용 폭, 크기 해석기, 셀 번호 경로)의 순수 함수라 열쇠가 같으면 결과가
/// 같다 — 표는 문단 경로와 컨트롤 서수로 특정한다. 문단이 바뀌면(`owner`) 통째로 비워 메모가
/// 문단 하나 몫만 들고 있게 한다. 쪽을 넘겨 같은 문단을 다시 처리할 때(`measureMemo`와 같은
/// 경우)는 그대로 쓴다.
struct InlineTableFrameMemo {
    struct Key: Hashable {
        let hostPath: HwpParagraphPath
        let controlIndex: Int
        let availableWidth: CGFloat
        let sizeResolver: HwpObjectSizeResolver
    }

    /// 표와, 그 조판이 적은 옆 캡션의 보인 몫. 같은 표를 다른 폭으로 재 보면 기록이 그 폭의 것으로
    /// 바뀌므로, 메모를 다시 쓸 때 함께 되돌린다.
    struct Entry {
        let frame: HwpTableFrame
        let sideCaptions: HwpSideCaptionLog.Entries
    }

    private var owner: HwpParagraphPath?
    private var frames: [Key: Entry] = [:]

    func entry(for key: Key, owner current: HwpParagraphPath) -> Entry? {
        guard owner == current else { return nil }
        return frames[key]
    }

    mutating func store(_ frame: Entry, for key: Key, owner current: HwpParagraphPath) {
        if owner != current {
            frames = [:]
            owner = current
        }
        frames[key] = frame
    }
}

extension HwpTableLayout {
    /// 문단의 글자처럼 취급 표가 **컨테이너 줄 앵커에** 그려질 높이 (controlIndex → pt, #214) —
    /// 표를 그 자리에 그리는 컨테이너(각주·미주: `HwpParagraphObjectCollector.table`)가 문단을
    /// 재기 전에 부른다. 수집기와 같은 입력(문단 폭·크기 해석기·셀 번호 경로)·같은
    /// 높이(외곽 높이 + 위·아래 캡션 자리)라 줄 예약과 그림이 갈리지 않는다. 조판이 실패한 표는 싣지 않는다.
    /// 폭을 적지 않은 캡션 표는 줄에서 비울 상자도 함께 돌려준다 (`reservesDrawnWidth`).
    func inlineTableSizes(
        in paragraph: CoreHwp.HwpParagraph,
        availableWidth: CGFloat,
        index: HwpIndex,
        sizeResolver: HwpObjectSizeResolver?,
        numbering: HwpNumberingScope?
    ) -> (heights: [Int: CGFloat], lineBoxes: [Int: CGSize]) {
        var heights: [Int: CGFloat] = [:]
        var lineBoxes: [Int: CGSize] = [:]
        guard let ctrls = paragraph.ctrlHeaderArray else { return (heights, lineBoxes) }
        for (ordinal, ctrl) in ctrls.enumerated() {
            guard case let .table(table) = ctrl,
                  table.commonCtrlProperty.propertyInfo.treatAsChar,
                  case let .success(frame) = layout(
                      table: table,
                      availableWidth: availableWidth,
                      index: index,
                      sizeResolver: sizeResolver,
                      numbering: numbering?.container(controlIndex: ordinal)
                  )
            else { continue }
            heights[ordinal] = frame.boxSize(tableHeight: frame.outerFrame.height).height
            if Self.reservesDrawnWidth(of: table, sizeResolver: sizeResolver) {
                lineBoxes[ordinal] = Self.drawnLineBox(
                    of: table, frame: frame, tableHeight: frame.outerFrame.height
                )
            }
        }
        return (heights, lineBoxes)
    }
}

extension HwpTableLayout {
    /// 폭을 적지 않아(`reservedWidth`가 nil) 그려 봐야 폭을 아는, 캡션이 있는 글자처럼 취급 표인가. 캡션은 칸에 든
    /// 표의 것이어도 된다. 줄이 자리를 비우지 않으면 캡션이 뒤 글을 덮는다. 캡션이 없는 표는 종전대로 자리를 비우지
    /// 않는다.
    static func reservesDrawnWidth(
        of table: CoreHwp.HwpTable, sizeResolver: HwpObjectSizeResolver?
    ) -> Bool {
        table.commonCtrlProperty.propertyInfo.treatAsChar
            && drawsCaption(table)
            && reservedWidth(of: table, sizeResolver: sizeResolver) == nil
    }

    /// 표나, 그 칸에 그려지는 표가 캡션을 그리는가. `depth`는 표를 담은 표의 수다.
    static func drawsCaption(_ table: CoreHwp.HwpTable, depth: Int = 0) -> Bool {
        if HwpTableLayout.drawnCaption(of: table) != nil { return true }
        guard depth < HwpTableLayout.maximumNestingDepth else { return false }
        let holding = table.cellArray.indices.filter { index in
            table.cellArray[index].paragraphArray.contains { paragraph in
                (paragraph.ctrlHeaderArray ?? []).contains { ctrl in
                    if case let .table(nested) = ctrl { drawsCaption(nested, depth: depth + 1) } else { false }
                }
            }
        }
        // 캡션이 없는 문서에서는 어느 칸이 그려지는지 세지 않는다.
        guard !holding.isEmpty, let grid = HwpTableLayout.grid(of: table) else { return false }
        let drawn = HwpTableLayout.acceptedCells(of: table, rowCount: grid.rows, columnCount: grid.columns)
        return !Set(holding).isDisjoint(with: drawn.map(\.index))
    }

    /// 그런 표가 줄에서 비울 상자 (`HwpTextRunBuilder.inlineTableLineBoxes`). 옆 캡션의 폭은 예약이 더한다.
    static func drawnLineBox(
        of table: CoreHwp.HwpTable, frame: HwpTableFrame, tableHeight: CGFloat
    ) -> CGSize {
        CGSize(
            width: frame.outerFrame.width,
            height: frame.boxSize(tableHeight: tableHeight).height
                + HwpObjectAnchorGeometry.OuterMargins(table.commonCtrlProperty).vertical
        )
    }
}

extension HwpParagraphLayout {
    /// 컨트롤마다 그것을 실은 줄 캐시 세그먼트의 색인 (controlIndex 순) — 컨트롤 문자의 WCHAR
    /// 위치를 덮는 마지막 세그먼트다. 확장 컨트롤 문자 수가 컨트롤 수와 달라 위치를 못 풀면 nil,
    /// 첫 세그먼트보다 앞에 놓인 컨트롤은 원소가 nil이다.
    static func controlHostSegments(of paragraph: CoreHwp.HwpParagraph) -> [Int?]? {
        let segments = paragraph.paraLineSeg.paraLineSegInternalArray
        guard let ctrls = paragraph.ctrlHeaderArray else { return nil }
        var offsets: [Int] = []
        var offset = 0
        for char in paragraph.paraText?.charArray ?? [] {
            if char.type == .extended {
                offsets.append(offset)
            }
            offset += char.type == .char ? 1 : 8
        }
        guard offsets.count == ctrls.count else { return nil }
        // 앞에서부터 한 번만 훑는다 — `earliest[i]`는 i번째부터의 가장 이른 시작이다.
        var earliest = segments.map { Int($0.textStartingIndex) }
        for index in earliest.indices.dropLast().reversed() {
            earliest[index] = min(earliest[index], earliest[index + 1])
        }
        var next = 0
        return offsets.map { offset in
            while next < earliest.count, earliest[next] <= offset {
                next += 1
            }
            return next > 0 ? next - 1 : nil
        }
    }

    /// 컨트롤을 실은 저장된 줄.
    struct SavedLine {
        /// 문단 첫 줄의 위에서 이 줄의 위까지 (pt).
        let top: CGFloat
        /// 줄 간격을 뺀 줄 높이 (pt).
        let height: CGFloat
        /// 줄 높이 + 줄 간격 (HWPUNIT).
        let advance: Int

        /// 줄 간격까지 써서 높이가 `height`(pt)인 상자를 담는가. HWPUNIT으로 견준다 — pt로 견주면 꼭 맞는
        /// 상자가 부동소수 오차로 떨어진다. 정수로 바꾸지는 않는다 — 병적으로 높은 표는 `Int32`를 넘는다.
        func holds(height: CGFloat) -> Bool {
            CGFloat(advance) >= (height * 100).rounded()
        }
    }

    /// 컨트롤마다 그것을 실은 저장된 줄. 높이를 줄 캐시로 재지 않는 문단은 nil이다.
    static func savedLines(holdingControlsOf paragraph: CoreHwp.HwpParagraph) -> [SavedLine?]? {
        let segments = paragraph.paraLineSeg.paraLineSegInternalArray
        guard cachedLineExtent(paragraph) != nil, let ctrls = paragraph.ctrlHeaderArray,
              let first = segments.first
        else { return nil }
        let hosts = controlHostSegments(of: paragraph)
            ?? Array(repeating: segments.count == 1 ? 0 : nil, count: ctrls.count)
        return hosts.map { host in
            host.map {
                SavedLine(
                    top: HwpUnits.points(fromHwpUnit: Int32(
                        clamping: Int(segments[$0].lineLocation) - Int(first.lineLocation)
                    )),
                    height: HwpUnits.points(fromHwpUnit: segments[$0].lineHeight),
                    advance: Int(segments[$0].lineHeight) + max(0, Int(segments[$0].lineSpacing))
                )
            }
        }
    }

    /// 문단의 줄 캐시가 글자처럼 취급 표보다 낡았는가 (#214 리뷰) — 한글이 저장한 캐시에서 표를
    /// 실은 줄의 높이(`vertsize`)는 그 표의 바깥 상자(표 + 위·아래 바깥 여백) 이상이다. 그보다
    /// 낮으면 저작 뒤 셀 내용이 표를 키운 문서라, 줄 예약이 그려지는 높이인 지금(#214) 표 줄이
    /// 커지며 그 아래 줄과 뒤 문단이 모두 내려간다 — 캐시 높이를 믿으면 표가 뒤 줄·문단을 덮는다.
    /// 한글도 그런 문서를 열 때 캐시를 버리고 다시 조판한다 (한글 12.30 실측: 한글이 저장한 문서의
    /// 4행 표 셀마다 문단 다섯을 더한 사본 — 표 51.28 → 371.28pt — 은 호스트 줄 캐시가 56.94pt로
    /// 남아 있어도 표 줄을 376.94pt로 키우고 뒤 문단을 그만큼 내려 그린다).
    ///
    /// 본문 흐름 배치(`HwpPaginator.lineCacheHeightIsUsable`)·다단 캐시 run·절대 캐시의 낡은 캐시
    /// 보정·각주 측정(`HwpFootnoteLayout.measureNote`)이 같은 술어를 쓴다. 위치를 못 푸는 문단은
    /// 가장 높은 캐시 줄과 견준다. `tableHeights`는 표 높이(바깥 여백 제외, pt)다. 우리 레이아웃
    /// 높이를 믿을 수 없는 표(`rowsHaveOwnCells`가 거짓)는 견주지 않는다.
    ///
    /// `lines`는 지금 조판한 줄이다. 캡션이 있는 표가 든 문단의 줄이 저장된 줄을 넘쳐도 낡았다
    /// (`linesOutgrow`).
    static func lineCacheIsStale(
        _ paragraph: CoreHwp.HwpParagraph,
        inlineTableHeights tableHeights: [Int: CGFloat],
        lines: [HwpLineFrame] = []
    ) -> Bool {
        let segments = paragraph.paraLineSeg.paraLineSegInternalArray
        guard !tableHeights.isEmpty, !segments.isEmpty, let ctrls = paragraph.ctrlHeaderArray
        else { return false }
        let hosts = controlHostSegments(of: paragraph)
        let tallest = segments.map(\.lineHeight).max() ?? 0
        if captionedLinesOutgrow(paragraph, inlineTableHeights: tableHeights, lines: lines, hosts: hosts) {
            return true
        }
        for (ordinal, height) in tableHeights where ctrls.indices.contains(ordinal) {
            guard case let .table(table) = ctrls[ordinal], rowsHaveOwnCells(table) else { continue }
            let margins = HwpObjectAnchorGeometry.OuterMargins(table.commonCtrlProperty)
            let lineHeight = hosts?[ordinal].map { segments[$0].lineHeight } ?? tallest
            if height + margins.vertical > HwpUnits.points(fromHwpUnit: lineHeight) + 0.5 {
                return true
            }
        }
        return false
    }

    /// 줄에 놓은 그림이나 도형이 그것을 실은 저장된 줄보다 높은가. 저장된 줄은 개체의 바깥 상자 이상이므로, 낮으면
    /// 저장한 뒤에 개체가 커진 것이다. 표는 여기서 보지 않는다 — 저작 높이가 그려지는 높이보다 클 수 있다.
    static func objectsOutgrowSavedLines(of paragraph: CoreHwp.HwpParagraph, lines: [HwpLineFrame]) -> Bool {
        guard let ctrls = paragraph.ctrlHeaderArray else { return false }
        let anchors = lines.flatMap(\.inlineAnchors).filter {
            // 번호로 바꾼 글자에도 컨트롤의 앵커가 있다.
            guard ctrls.indices.contains($0.controlIndex) else { return false }
            if case .table = ctrls[$0.controlIndex] { return false }
            let parts = HwpTextRunBuilder.inlineObjectParts(of: ctrls[$0.controlIndex])
            return parts?.0?.propertyInfo.treatAsChar == true
        }
        guard !anchors.isEmpty else { return false }
        let segments = paragraph.paraLineSeg.paraLineSegInternalArray
        let hosts = controlHostSegments(of: paragraph)
        let tallest = segments.map(\.lineHeight).max() ?? 0
        return anchors.contains {
            let saved = hosts?[$0.controlIndex].map { segments[$0].lineHeight } ?? tallest
            return $0.ascent > HwpUnits.points(fromHwpUnit: saved) + 0.5
        }
    }

    /// 캡션이 있는 표를 줄에 놓은 문단의 줄이 저장된 줄을 넘치는가.
    private static func captionedLinesOutgrow(
        _ paragraph: CoreHwp.HwpParagraph, inlineTableHeights tableHeights: [Int: CGFloat],
        lines: [HwpLineFrame], hosts: [Int?]?
    ) -> Bool {
        let segments = paragraph.paraLineSeg.paraLineSegInternalArray.indices
        return placesCaptionedTable(in: lines, of: paragraph, inlineTableHeights: tableHeights)
            && linesOutgrow(segments, of: paragraph, lines: lines, hosts: hosts)
    }

    /// 캡션이 있는 표를 줄에 놓은 문단의 줄이 저장된 줄을 넘치면 우리 줄 상자들의 아래 끝(첫 줄 상자의 위 끝부터).
    /// 늘어난 줄이 저장된 마지막 줄의 줄 간격 안에 들면 저장된 높이로도 뒤 문단을 덮지 않지만, 쪽 끝과 각주는 줄
    /// 간격을 비우지 않으므로 저장된 줄의 아래 끝으로 견주면 글이 쪽이나 각주로 내려간다.
    static func outgrownLineBoxBottom(
        of paragraph: CoreHwp.HwpParagraph, lines: [HwpLineFrame], inlineTableHeights tableHeights: () -> [Int: CGFloat]
    ) -> CGFloat? {
        let holdsCaption = paragraph.ctrlHeaderArray?.contains { ctrl in
            guard case let .table(table) = ctrl else { return false }
            return HwpTableLayout.drawsCaption(table)
        }
        guard holdsCaption == true, let first = lines.first, captionedLinesOutgrow(
            paragraph, inlineTableHeights: tableHeights(), lines: lines,
            hosts: controlHostSegments(of: paragraph)
        ) else { return nil }
        return lines.map { $0.origin.y + $0.boxHeight - first.origin.y }.max()
    }

    /// 캡션이 있는 표(칸에 든 표의 것도 센다)를 줄에 놓은 문단인가. 줄이 옆 캡션의 폭까지 비우므로 글꼴이 조금만 달라도 표나 그 뒤의 글과
    /// 개체가 다음 줄이나 단으로 넘어가고, 저장된 높이로는 뒤 문단을 덮는다. 그래서 그런 문단은 저장된 줄을
    /// 넘치는지(`linesOutgrow`) 본다. 캡션이 있는 표가 없는 문단은 종전대로 보지 않는다.
    static func placesCaptionedTable(
        in lines: [HwpLineFrame], of paragraph: CoreHwp.HwpParagraph,
        inlineTableHeights tableHeights: [Int: CGFloat]
    ) -> Bool {
        guard let ctrls = paragraph.ctrlHeaderArray else { return false }
        return lines.contains { line in
            // 떠 있는 표의 자리도 앵커로 온다.
            line.inlineAnchors.contains {
                guard tableHeights[$0.controlIndex] != nil, ctrls.indices.contains($0.controlIndex),
                      case let .table(table) = ctrls[$0.controlIndex]
                else { return false }
                return HwpTableLayout.drawsCaption(table)
            }
        }
    }

    /// 저장된 줄 `segments`의 글을 지금 조판한 `lines`가 그 줄들을 넘치는가. 줄의 수가 그대로여도 개체가 낮은
    /// 줄로 넘어가면 그렇다. 앞줄로 올라온 개체와 다음 줄로 넘어간 큰 글자는 그 줄을 높이므로, 줄들의 아래 끝이
    /// 내려가도 그렇다. `hosts`는 `controlHostSegments(of:)`다.
    static func linesOutgrow(
        _ segments: Range<Int>, of paragraph: CoreHwp.HwpParagraph, lines: [HwpLineFrame], hosts: [Int?]?
    ) -> Bool {
        guard lines.count <= segments.count else { return true }
        guard let ctrls = paragraph.ctrlHeaderArray else { return false }
        let savedLines = Array(paragraph.paraLineSeg.paraLineSegInternalArray[segments])
        // 우리 높이가 한글보다 큰 표(`rowsHaveOwnCells`가 거짓)는 줄이 그대로여도 그 줄을 저장된 것보다 높인다.
        // 다른 줄까지 못 견주지 않게 그 줄이 높아진 만큼만 뺀다.
        var excess: CGFloat = 0
        var bottom: CGFloat = 0
        for (number, line) in lines.enumerated() {
            var movesUp = false
            var untrusted: CGFloat = 0
            for anchor in line.inlineAnchors where anchor.width > 0 && ctrls.indices.contains(anchor.controlIndex) {
                let saved = hosts?[anchor.controlIndex] ?? segments.upperBound - 1
                guard segments.lowerBound + number <= saved else { return true }
                movesUp = movesUp || segments.lowerBound + number < saved
                if case let .table(table) = ctrls[anchor.controlIndex], !rowsHaveOwnCells(table) {
                    untrusted = max(untrusted, anchor.ascent)
                }
            }
            // 줄의 높이를 그 표가 정했을 때만이다.
            if untrusted > 0, !movesUp, untrusted + 0.5 >= line.baseline / line.objectBaselineRatio {
                excess += max(0, line.boxHeight - HwpUnits.points(fromHwpUnit: savedLines[number].lineHeight))
            }
            bottom = max(bottom, line.origin.y + line.boxHeight - excess)
        }
        guard let first = lines.first, let savedFirst = savedLines.first else { return false }
        let savedBottom = savedLines.map { Int($0.lineLocation) + Int($0.lineHeight) }.max() ?? 0
        return bottom - first.origin.y > CGFloat(savedBottom - Int(savedFirst.lineLocation)) / 100 + 0.5
    }

    /// 표의 모든 행에 그 행 하나만 차지하는 셀이 있는가 (#214 PR 리뷰) — 행 병합으로만 덮인 행은 우리
    /// 표 레이아웃이 셀 안쪽 여백만큼의 기본 높이를 얹고 병합 셀의 모자란 몫을 마지막 행에 몰아
    /// (`HwpTableLayoutFrames.resolvedRowHeights`) 한글보다 높게 잡을 수 있다 — 두 행을 합친 이름 칸
    /// 옆에 두 행을 합친 값 칸이 있는 양식 꼴이다(1열 2행을 합친 표: 한글 20pt, 우리 22.82pt). 그런 표의
    /// 레이아웃 높이로 캐시를 견주면 한글이 저장한 신선한 캐시를 낡았다고 오판해 뒤 문단을 밀므로
    /// 판정에서 뺀다 — 그 표가 저장 뒤에 커진 문서는 종전처럼 캐시를 따른다. 셀 속성이 없어 주소를 모르는
    /// 셀이 있으면 가를 수 없으니 거짓이다.
    static func rowsHaveOwnCells(_ table: CoreHwp.HwpTable) -> Bool {
        guard let grid = HwpTableLayout.grid(of: table) else { return false }
        var rows = Set<Int>()
        for cell in table.cellArray {
            guard let property = cell.header.cellProperty else { return false }
            if property.rowSpan <= 1 {
                rows.insert(Int(property.rowAddress))
            }
        }
        return (0 ..< grid.rows).allSatisfy(rows.contains)
    }
}
