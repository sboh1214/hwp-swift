import CoreGraphics
import CoreText
import Foundation

/// 쪽보다 큰 물리 행을 그 자리에서 자를 때(`HwpTableSplitter.fillSegment`)의 칸 하나.
///
/// 쪽 끝 자르기(`HwpTableCellPieces`)와 달리 내용을 다시 놓지 않고 상자와 함께 절단선에서 나누기만 한다. 아래 조각은
/// 쪽마다 다시 잘리므로 절단선 가까이만 하나씩 보고 나머지는 통째로 넘긴다 — 남은 줄·문단·개체를 쪽마다 다시 훑으면
/// 큰 칸 하나가 쪽 수 × 남은 내용만큼 든다 (PR 리뷰).
struct HwpTableCellForcedCut {
    private let cell: HwpTableCellFrame
    private let objects: HwpTableCellObjects
    private var reader: HwpTableCellObjectReader

    init(_ cell: HwpTableCellFrame) {
        let resolved = cell.resolvedForCut()
        var reader = HwpTableCellObjectReader(resolved)
        objects = resolved.objects.indexed(by: &reader)
        self.cell = resolved
        self.reader = reader
    }

    // MARK: 절단선

    /// `cutY`보다 위에서 시작하는, 줄 사이에서 나눌 수 있는 문단들
    func splittableParagraphs(above cutY: CGFloat) -> [HwpLaidOutParagraph] {
        paragraphs(above: cutY).filter { $0.lineCount > 1 && $0.cutBottom > $0.rect.minY }
    }

    /// `cutY`보다 위에서 시작하는 문단들
    private func paragraphs(above cutY: CGFloat) -> [HwpLaidOutParagraph] {
        isInOrder
            ? Array(cell.paragraphList.prefix { $0.rect.minY < cutY - 0.5 })
            : cell.paragraphList.filter { $0.rect.minY < cutY - 0.5 }
    }

    /// 칸 내용이 시작하는 자리 — 이 위에는 칸 여백뿐이다.
    var contentTop: CGFloat {
        cell.cellFrame.minY + cell.contentPlacement.topMargin
    }

    /// 문단이 위에서부터 차례로 놓였는가
    private var isInOrder: Bool {
        cell.paragraphList.isInOrder ?? false
    }

    /// 절단선을 지나게 두지 않는 자리
    struct UncutSpan {
        let top: CGFloat
        let bottom: CGFloat

        func crosses(_ cutY: CGFloat) -> Bool {
            top < cutY - 0.5 && bottom > cutY + 0.5
        }
    }

    /// 한 줄 문단들. 칸의 맨 위에 선 것은 올릴 자리가 없어 뺀다.
    func singleLineSpans(above cutY: CGFloat) -> [UncutSpan] {
        paragraphs(above: cutY).filter {
            $0.lineCount <= 1 && $0.rect.minY > contentTop + 0.5
        }.map { UncutSpan(top: $0.rect.minY, bottom: min($0.lastLineBottom, $0.cutBottom)) }
    }

    /// 글이 있는 줄 하나의 자리
    struct TextLine {
        let top: CGFloat
        let bottom: CGFloat
        /// 가장 큰 글자의 위
        let textTop: CGFloat
        let baseline: CGFloat
        /// 걸쳐도 위 조각에 남는 줄 (`share`)
        let staysAbove: Bool

        /// `cutY`에서 자르면 글자가 제 조각 밖으로 나가는 높이
        func overflow(at cutY: CGFloat) -> CGFloat {
            guard top < cutY - 0.5, bottom > cutY + 0.5, baseline > cutY else { return 0 }
            return staysAbove ? baseline - cutY : max(0, cutY - textTop)
        }
    }

    /// `top`과 `cutY` 사이에 걸친 줄 가운데 글이 있는 것들
    func textLines(from top: CGFloat, to cutY: CGFloat) -> [TextLine] {
        paragraphs(above: cutY).flatMap { paragraph -> [TextLine] in
            let (start, bottom) = (paragraph.rect.minY, paragraph.cutBottom)
            guard bottom > top + 0.5, paragraph.lineCount > 0 else { return [] }
            let lines = paragraph.remainingLines
            let staysAbove = staysAbove(paragraph)
            var place = paragraph.lineCount == 1 ? (count: 0, height: 0)
                : lines.leading(within: top - start, height: bottom - start)
            var found: [TextLine] = []
            while place.count < lines.frames.count, start + place.height < cutY - 0.5 {
                let line = lines.frames[lines.frames.startIndex + place.count]
                let lineTop = start + place.height
                place.height += paragraph.lineCount == 1
                    ? bottom - start : lines.advance(ofLine: place.count, height: bottom - start)
                place.count += 1
                guard let size = Self.visibleTextSize(
                    in: line.attributedRange, of: lines.source.attributedString
                ) else { continue }
                let baseline = lineTop + line.baseline
                found.append(TextLine(
                    top: lineTop, bottom: start + place.height,
                    textTop: baseline - size * HwpRenderTuning.Text.baselineAnchorRatio,
                    baseline: baseline, staysAbove: staysAbove
                ))
            }
            return found
        }
    }

    /// 칸의 맨 위에 선, 개체 없는 한 줄 문단 — 걸치면 위에 남는다.
    private func staysAbove(_ paragraph: HwpLaidOutParagraph) -> Bool {
        paragraph.lineCount == 1 && paragraph.rect.minY <= contentTop + 0.5
            && paragraph.remainingLines.frames.first?.inlineAnchors.isEmpty == true
    }

    /// 빈칸과 개체 표식이 아닌 글자 가운데 가장 큰 글꼴 크기. 그런 글자가 없으면 nil이다.
    static func visibleTextSize(in range: NSRange, of text: NSAttributedString) -> CGFloat? {
        let visible = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "\u{FFFC}")).inverted
        var size: CGFloat?
        text.enumerateAttribute(
            kCTFontAttributeName as NSAttributedString.Key, in: range
        ) { value, range, _ in
            guard (text.string as NSString).substring(with: range)
                .rangeOfCharacter(from: visible) != nil
            else { return }
            let ref = value as CFTypeRef?
            let isFont = ref.map { CFGetTypeID($0) == CTFontGetTypeID() } ?? false
            size = max(
                size ?? 0, isFont ? CTFontGetSize(unsafeBitCast(ref, to: CTFont.self)) : 0
            )
        }
        return size
    }

    /// 겹쳐 그리는 표와 앵커 문단은 가르지 않는다 — `cutY` 위의 앵커 문단 상단과 그 표의 바닥. 앵커가 칸의 맨 위
    /// 문단이면 위에 남길 것이 없어 뺀다.
    func overlaySpans(above cutY: CGFloat) -> [UncutSpan] {
        guard !objects.overlayTables.isEmpty, let first = isInOrder
            ? cell.paragraphList.first?.rect.minY : cell.paragraphList.map(\.rect.minY).min()
        else { return [] }
        return [objects.overlayTables.lined, objects.overlayTables.placed].flatMap { tables in
            guard isInOrder else {
                return tables.filter { $0.anchorTop > first + 0.5 && $0.anchorTop < cutY - 0.5 }
                    .map { UncutSpan(top: $0.anchorTop, bottom: $0.contentBottom) }
            }
            // 따로 든 표들 뒤로는 앵커 차례다 — 앞 조각에 앵커를 두고 온 표들은 건너뛴다.
            let ordered = tables.end(from: tables.leadingCount) { $0.anchorTop <= first + 0.5 }
            let near = tables[..<tables.leadingCount].filter {
                $0.anchorTop > first + 0.5 && $0.anchorTop < cutY - 0.5
            } + tables[ordered...].prefix { $0.anchorTop < cutY - 0.5 }
            return near.map { UncutSpan(top: $0.anchorTop, bottom: $0.contentBottom) }
        }
    }

    // MARK: 나누기

    /// 첫 줄부터 아래로 가는 문단들 — 앵커 문단을 따라가는 개체는 이 문단들의 것이 아래로 간다.
    fileprivate struct MovedParagraphs {
        /// 그 첫 문단. 문단이 차례대로 놓였으면 여기부터 모두다.
        var first: Int
        /// 차례대로 놓이지 않은 칸의 것들
        var scattered: Set<Int>?
        /// 가장 높은 상단
        var top = CGFloat.greatestFiniteMagnitude

        func contains(_ paragraph: Int) -> Bool {
            scattered?.contains(paragraph) ?? (paragraph >= first)
        }
    }

    /// 문단을 나눈 자리
    private struct Division {
        var top: [HwpLaidOutParagraph]
        var bottom = HwpTableCellParagraphs([])
        var moved: MovedParagraphs
        var numbering: Numbering
    }

    /// 아래 조각의 줄·문단 번호 (`HwpTableCellContentPlacement`)
    private enum Numbering {
        /// 이 줄부터 통째로 아래에 있다.
        case suffix(HwpTableCellContentPlacement.LinePosition)
        /// 문단마다 아래 조각에서 놓인 자리와 그 문단에서 두고 온 줄 수. 다 두고 왔으면 nil이다.
        case scattered([(paragraph: Int, lines: Int)?])
    }

    /// `cutY`의 위·아래 조각과, 이어진 칸으로서 문서에서 떼는 몫. `columnHeight`는 `Divider.columnHeight`다.
    mutating func divided(
        at cutY: CGFloat, columnHeight: CGFloat? = nil
    ) -> (top: HwpTableCellFrame, bottom: HwpTableCellFrame, continuedCount: Int) {
        let division = isInOrder ? divideParagraphs(at: cutY) : scatterParagraphs(at: cutY)
        let objects = divideObjects(at: cutY, division, columnHeight: columnHeight)
        let frames = HwpTableSplitter.splitRect(cell.cellFrame, at: cutY)
        // 절단선이 내용 사이를 지나면 두 조각 모두 원래 정렬 몫이 남지 않는다. 내용이 통째로 한쪽에
        // 남으면 그 조각의 내용은 정렬로 내려간 자리 그대로다 — 다시 자를 때 걷을 수 있게 남긴다.
        func placement(leaving offset: CGFloat, whole: Bool) -> HwpTableCellContentPlacement {
            var placement = cell.contentPlacement
            placement.alignmentOffset = whole ? max(0, offset) : 0
            return placement
        }
        let offset = cell.contentPlacement.alignmentOffset
        let top = cell.replacingContents(
            frame: frames.top, paragraphs: .init(division.top), objects: objects.top
        ).withContentPlacement(placement(
            leaving: offset, whole: division.bottom.isEmpty && objects.bottom.isEmpty
        ))
        let below = placement(
            leaving: offset - frames.top.height,
            whole: division.top.isEmpty && objects.top.isEmpty
        )
        switch division.numbering {
        case let .suffix(line):
            let bottom = cell.replacingContents(
                frame: frames.bottom, paragraphs: division.bottom, objects: objects.bottom
            ).withContentPlacement(below.dropping(paragraphs: line.paragraph, lines: line.line))
            return (top, bottom, objects.continuedCount)
        case let .scattered(places):
            func position(
                _ line: HwpTableCellContentPlacement.LinePosition
            ) -> HwpTableCellContentPlacement.LinePosition? {
                guard places.indices.contains(line.paragraph), let place = places[line.paragraph],
                      line.line >= place.lines
                else { return nil }
                return .init(paragraph: place.paragraph, line: line.line - place.lines)
            }
            let bottom = cell.replacingContents(
                frame: frames.bottom, paragraphs: division.bottom,
                objects: objects.bottom.relisted {
                    below.renumbered($0, below: position)
                }
            )
            let placement = below.renumbered(below: position).limited(to: bottom)
            return (top, bottom.withContentPlacement(placement), objects.continuedCount)
        }
    }

    /// 문단 하나의 두 몫
    private enum Share {
        case above
        /// 줄을 쟀으면 그 값을 갖춘 문단이다 — 단보다 큰 줄은 여러 쪽에서 다시 잰다.
        case below(HwpLaidOutParagraph)
        case split(top: HwpLaidOutParagraph, bottom: HwpLaidOutParagraph, lineCount: Int)

        var isAbove: Bool {
            guard case .above = self else { return false }
            return true
        }
    }

    /// 절단선에 걸친 문단은 줄 단위로 나눈다. 줄 정보가 없으면 통째로 위에 남긴다.
    ///
    /// 절단선 정렬(`HwpTableSplitter.lineAlignedCut`)을 포기하면 줄 하나가 절단선에 걸친다. 그 줄은 글이 놓인 조각에
    /// 남긴다 — 고정 줄 간격이 단보다 크면 글은 줄 자리의 맨 위에 있어, 제자리 그대로 아래로 보내면 조각 위로 나가
    /// 사라진다. 큰 개체가 든 줄은 글이 맨 아래에 있어 거꾸로다 (PR 리뷰).
    private func share(of paragraph: HwpLaidOutParagraph, at cutY: CGFloat) -> Share {
        // 높이가 없는 문단도 절단선에서 시작하면 아래다 — 글은 그 아래에 그려진다 (PR 리뷰).
        let start = paragraph.rect.minY
        guard start < cutY - 0.5 else { return .below(paragraph) }
        let height = paragraph.cutBottom - start
        guard start + height > cutY + 0.5 else { return .above }
        let paragraph = paragraph.measuredForCuts
        // 줄별 실제 전진량으로 센다 — 등분(rect.height/개수)은 혼합 높이 라인에서 절단선을 넘는 라인을
        // "맞음"으로 오분류한다 (#5). 절단선 정렬과 같은 셈이라 절단선과 조각 경계가 일치한다 (R53 #2).
        let lines = paragraph.lineCount > 0 ? paragraph.remainingLines : nil
        guard let lines, !lines.frames.isEmpty else { return .above }
        let isSingle = paragraph.lineCount == 1
        var fitting = isSingle ? (count: 0, height: 0)
            : lines.leading(within: cutY - start, height: height)
        guard fitting.count < paragraph.lineCount else { return .above }
        let line = lines.frames[lines.frames.startIndex + fitting.count]
        let top = start + fitting.height
        if top < cutY - 0.5, top + line.baseline <= cutY || staysAbove(paragraph) {
            fitting.height += lines.advance(ofLine: fitting.count, height: height)
            fitting.count += 1
        }
        guard fitting.count < paragraph.lineCount else { return .above }
        guard fitting.count > 0 else { return .below(paragraph) }
        // 절단선을 넘겨 남긴 줄의 전진량이 저장본 줄 캐시의 높이보다 크면 아래 조각의 높이가 음수가 된다 (PR 리뷰).
        if fitting.height >= height {
            fitting.height = max(cutY - start, lines.compressed(fitting.height, into: height))
        }
        let pieces = HwpTableSplitter.fragments(
            of: paragraph, lines: lines, topLineCount: fitting.count, cutY: start + fitting.height
        )
        return .split(top: pieces.top, bottom: pieces.bottom, lineCount: fitting.count)
    }

    /// 차례대로 놓인 문단들 — 하나가 아래로 가면 뒤 문단도 모두 아래다.
    private func divideParagraphs(at cutY: CGFloat) -> Division {
        let paragraphs = cell.paragraphList
        var top: [HwpLaidOutParagraph] = []
        for (index, paragraph) in paragraphs.enumerated() {
            let share = share(of: paragraph, at: cutY)
            // 음수 문단 간격으로 줄어든 상자 밖에 줄이 남은 문단이 갈리면 절단선 위에서 시작하는 뒤 문단은 따로 본다.
            if !share.isAbove, index + 1 < paragraphs.count,
               paragraphs[index + 1].rect.minY < cutY - 0.5
            {
                return scatterParagraphs(at: cutY)
            }
            switch share {
            case .above:
                top.append(paragraph)
            case let .below(paragraph):
                return Division(
                    top: top, bottom: paragraphs.dropping(index, head: paragraph),
                    moved: .init(first: index, top: paragraph.rect.minY),
                    numbering: .suffix(.init(paragraph: index, line: 0))
                )
            case let .split(above, below, lineCount):
                let next = index + 1
                return Division(
                    top: top + [above], bottom: paragraphs.dropping(index, head: below),
                    moved: .init(
                        first: next, top: next < paragraphs.count
                            ? paragraphs[next].rect.minY : .greatestFiniteMagnitude
                    ),
                    numbering: .suffix(.init(paragraph: index, line: lineCount))
                )
            }
        }
        return Division(
            top: top, moved: .init(first: paragraphs.count),
            numbering: .suffix(.init(paragraph: paragraphs.count, line: 0))
        )
    }

    /// 음수 문단 간격으로 겹치거나 거꾸로 놓인 문단들 — 저마다 제자리로 가른다 (PR 리뷰). 앞 문단을 따라 보내면 절단선
    /// 위에 놓인 뒤 문단이 아래 조각의 상단 위에 그려진다. 조각마다 모두 다시 보므로 문서의 몫에서 뗀다
    /// (`divideObjects`).
    private func scatterParagraphs(at cutY: CGFloat) -> Division {
        var top: [HwpLaidOutParagraph] = []
        var bottom: [HwpLaidOutParagraph] = []
        var places: [(paragraph: Int, lines: Int)?] = []
        var scattered: Set<Int> = []
        var movedTop = CGFloat.greatestFiniteMagnitude
        for (index, paragraph) in cell.paragraphList.enumerated() {
            switch share(of: paragraph, at: cutY) {
            case .above:
                top.append(paragraph)
                places.append(nil)
            case let .below(paragraph):
                places.append((bottom.count, 0))
                bottom.append(paragraph)
                scattered.insert(index)
                movedTop = min(movedTop, paragraph.rect.minY)
            case let .split(above, below, lineCount):
                top.append(above)
                places.append((bottom.count, lineCount))
                bottom.append(below)
            }
        }
        return Division(
            top: top, bottom: .init(bottom),
            moved: .init(
                first: scattered.min() ?? places.count, scattered: scattered, top: movedTop
            ),
            numbering: .scattered(places)
        )
    }

    /// 개체를 조각에 배정한다. 그림은 절단면에 걸치면 양쪽 조각에 각자의 가시 영역 클립으로 배정한다 — rect 축소는
    /// 비트맵 스케일 왜곡이라 저작 기하를 유지하고 클립으로 자른다 (R32 #2, 한글: 절단면 클립). 도형·글상자는 잘라
    /// 그릴 수 없어 중심(midY)으로, 쌓인 중첩 표는 상단으로 한 조각에 배정한다 (손실 방지, #13). 칸이 담지 않는
    /// 겹침 개체는 그려진 자리와 상관없이 앵커 문단을 따라가고(`HwpTableCellContentPlacement.freeOverlays`), 겹쳐
    /// 그리는 표도 그렇다 — 절단선이 그 문단 위로 올라가 있다. 앵커를 앞 조각에 두고 온 표는 그려진 자리로 본다.
    private mutating func divideObjects(
        at cutY: CGFloat, _ division: Division, columnHeight: CGFloat?
    ) -> (top: HwpTableCellObjects, bottom: HwpTableCellObjects, continuedCount: Int) {
        // 하나씩 아래로 옮긴 문단
        let movedParagraphs = division.moved.scattered == nil ? 0 : division.bottom.count
        guard !objects.isEmpty else {
            return (objects, objects, HwpTableContinuationBudget.continuedCount(
                slicedImages: 0, movedContents: movedParagraphs
            ))
        }
        var divider = Divider(
            cutY: cutY, columnHeight: columnHeight, moved: division.moved, reader: reader
        )
        let stackedTables = divider.divided(objects.stackedTables)
        let overlayTables = divider.divided(objects.overlayTables)
        let images = divider.divided(objects.images)
        let shapes = divider.divided(objects.shapes)
        let textboxes = divider.divided(objects.textboxes)
        return (
            HwpTableCellObjects(
                stackedTables: stackedTables.top, overlayTables: overlayTables.top,
                images: images.top, shapes: shapes.top, textboxes: textboxes.top
            ),
            HwpTableCellObjects(
                stackedTables: stackedTables.bottom, overlayTables: overlayTables.bottom,
                images: images.bottom, shapes: shapes.bottom, textboxes: textboxes.bottom
            ),
            HwpTableContinuationBudget.continuedCount(
                slicedImages: divider.slicedCount,
                movedContents: divider.movedCount + movedParagraphs
            )
        )
    }
}

/// 칸의 개체를 절단선에서 위·아래로 나눈다.
private struct Divider {
    let cutY: CGFloat
    /// 단의 높이. 있으면 자를 수 없는 단보다 큰 개체를 가운데가 아니라 **더 많이 보이는** 조각에 둔다 — 가운데로 고르면
    /// 단의 맨 위에서 시작한 개체가 다음 조각의 위로 반 넘게 나간다.
    let columnHeight: CGFloat?
    let moved: HwpTableCellForcedCut.MovedParagraphs
    var reader: HwpTableCellObjectReader
    /// 두 조각에 모두 실린 그림의 수
    private(set) var slicedCount = 0
    /// 통째로 넘기지 못하고 하나씩 아래로 옮긴 개체의 수
    private(set) var movedCount = 0

    mutating func divided<Object: HwpTableCellObject>(
        _ list: HwpTableCellObjectList<Object>
    ) -> (top: HwpTableCellObjectList<Object>, bottom: HwpTableCellObjectList<Object>) {
        let lined = division(of: list.lined)
        let placed = division(of: list.placed)
        movedCount += lined.moved.count + placed.moved.count
        return (
            .init(unordered: lined.kept + placed.kept),
            list.replacing(
                lined: lined.rest, placed: placed.rest.prepending(lined.moved + placed.moved)
            )
        )
    }

    /// 위에 남는 것과 하나씩 아래로 옮긴 것, 통째로 아래로 가는 나머지
    private mutating func division<Object: HwpTableCellObject>(
        of list: HwpTableCellContentList<Object>
    ) -> (kept: [Object], moved: [Object], rest: HwpTableCellContentList<Object>) {
        var kept: [Object] = []
        var moved: [Object] = []
        for index in list.indices {
            if let rest = list.rest(from: index), movesAll(rest) {
                return (kept, moved, list.dropping(index))
            }
            let object = list[index]
            let place = object.uncut(in: &reader)
            if !place.isFree, let portions = object.portions(at: cutY) {
                kept += [portions.top].compactMap { $0 }
                moved += [portions.bottom].compactMap { $0 }
                slicedCount += portions.top != nil && portions.bottom != nil ? 1 : 0
            } else if goesDown(place) {
                moved.append(object)
            } else {
                kept.append(object)
            }
        }
        return (kept, moved, .init([]))
    }

    private func goesDown(_ place: HwpUncutCellObject) -> Bool {
        let followsAnchor = place.anchor.line.map { moved.contains($0.paragraph) }
            ?? (place.anchor.top >= moved.top - 0.5)
        if place.isFree {
            return followsAnchor
        }
        let cutTop = min(place.cutTop, place.anchor.top + (columnHeight ?? .infinity) / 2)
        return cutTop >= cutY || place.overlaps && followsAnchor
    }

    /// 한데 본 것들이 모두 온전히 아래로 가는 것이 확실한가 (`goesDown`).
    private func movesAll(_ rest: HwpTableCellObjectExtent) -> Bool {
        guard moved.scattered == nil else { return false }
        let first = reader.placement
            .undroppedPosition(.init(paragraph: moved.first, line: 0)).paragraph
        if rest.overlaps {
            return rest.cutTop >= cutY
                || rest.line?.paragraph ?? .max >= first && rest.anchorTop >= moved.top - 0.5
        }
        guard rest.cutTop >= cutY, rest.freeParagraph >= first else { return false }
        // 단보다 큰 개체는 가운데가 절단선 아래여도 위에 남을 수 있다 — 첫 줄에 있거나 단 안에서 시작하는 것뿐이다.
        let firstLine = reader.placement.undroppedPosition(.init(paragraph: 0, line: 0))
        return columnHeight == nil
            || rest.anchorTop >= cutY && rest.line.map { $0 > firstLine } ?? true
    }
}
