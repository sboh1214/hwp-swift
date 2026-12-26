import CoreGraphics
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
        // 조각을 나누기 **전에** 감싼 링크를 개체에 고정한다 — 나눈 뒤에는 마커 문단이 반대 조각에 있어 (문단, 서수)
        // 조회가 실패한다 (R58). 아래 조각은 이미 고정했다.
        let resolved = cell.contentPlacement.isContinuation ? cell : cell.resolvingWrapperURLs()
        var reader = HwpTableCellObjectReader(resolved)
        objects = resolved.objects.indexed(by: &reader)
        self.cell = resolved
        self.reader = reader
    }

    // MARK: 절단선

    /// `cutY`보다 위에서 시작하는, 줄 사이에서 나눌 수 있는 문단들
    func splittableParagraphs(above cutY: CGFloat) -> [HwpLaidOutParagraph] {
        cell.paragraphList.prefix { $0.rect.minY < cutY - 0.5 }
            .filter { $0.lineCount > 1 && $0.rect.height > 0 }
    }

    /// 겹쳐 그리는 표와 앵커 문단은 가르지 않는다 — `cutY` 위의 앵커 문단 상단과 그 표의 바닥. 앵커가 칸의 첫
    /// 문단이면 위에 남길 것이 없어 뺀다.
    func overlaySpans(above cutY: CGFloat) -> [(top: CGFloat, bottom: CGFloat)] {
        guard let first = cell.paragraphList.first?.rect.minY else { return [] }
        return [objects.overlayTables.lined, objects.overlayTables.placed].flatMap { tables in
            // 따로 든 표들 뒤로는 앵커 차례다 — 앞 조각에 앵커를 두고 온 표들은 건너뛴다.
            let ordered = tables.end(from: tables.leadingCount) { $0.anchorTop <= first + 0.5 }
            let near = tables[..<tables.leadingCount].filter {
                $0.anchorTop > first + 0.5 && $0.anchorTop < cutY - 0.5
            } + tables[ordered...].prefix { $0.anchorTop < cutY - 0.5 }
            return near.map { ($0.anchorTop, $0.contentBottom) }
        }
    }

    // MARK: 나누기

    /// 문단을 나눈 자리
    private struct Division {
        var top: [HwpLaidOutParagraph]
        var bottom = HwpTableCellParagraphs([])
        /// 아래 조각의 첫 줄
        var line: HwpTableCellContentPlacement.LinePosition
        /// 첫 줄부터 아래로 가는 첫 문단과 그 상단 — 앵커 문단을 따라가는 개체는 여기부터 아래로 간다.
        var moved: Int
        var movedTop = CGFloat.greatestFiniteMagnitude
    }

    /// `cutY`의 위·아래 조각과, 이어진 칸으로서 문서에서 떼는 몫
    mutating func divided(
        at cutY: CGFloat
    ) -> (top: HwpTableCellFrame, bottom: HwpTableCellFrame, continuedCount: Int) {
        let division = divideParagraphs(at: cutY)
        let objects = divideObjects(at: cutY, division)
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
        let bottom = cell.replacingContents(
            frame: frames.bottom, paragraphs: division.bottom, objects: objects.bottom
        ).withContentPlacement(placement(
            leaving: offset - frames.top.height,
            whole: division.top.isEmpty && objects.top.isEmpty
        ).dropping(paragraphs: division.line.paragraph, lines: division.line.line))
        return (top, bottom, objects.continuedCount)
    }

    /// 절단선에 걸친 문단은 줄 단위로 나눈다. 줄 정보가 없으면 통째로 위에 남긴다.
    private func divideParagraphs(at cutY: CGFloat) -> Division {
        let paragraphs = cell.paragraphList
        var top: [HwpLaidOutParagraph] = []
        for (index, paragraph) in paragraphs.enumerated() {
            let rect = paragraph.rect
            guard rect.maxY > cutY + 0.5 else {
                top.append(paragraph)
                continue
            }
            if rect.minY < cutY - 0.5 {
                let lines = paragraph.lineCount > 1 ? paragraph.remainingLines : nil
                // 줄별 실제 전진량으로 센다 — 등분(rect.height/개수)은 혼합 높이 라인에서 절단선을 넘는 라인을
                // "맞음"으로 오분류한다 (#5). 절단선 정렬과 같은 셈이라 절단선과 조각 경계가 일치한다 (R53 #2).
                let fitting = lines?.leading(within: cutY - rect.minY, height: rect.height)
                guard let lines, let fitting, fitting.count < paragraph.lineCount else {
                    top.append(paragraph)
                    continue
                }
                if fitting.count > 0 {
                    let pieces = HwpTableSplitter.fragments(
                        of: paragraph, lines: lines, topLineCount: fitting.count,
                        cutY: rect.minY + fitting.height
                    )
                    let next = index + 1
                    return Division(
                        top: top + [pieces.top],
                        bottom: paragraphs.dropping(index, head: pieces.bottom),
                        line: .init(paragraph: index, line: fitting.count), moved: next,
                        movedTop: next < paragraphs.count
                            ? paragraphs[next].rect.minY : .greatestFiniteMagnitude
                    )
                }
            }
            // 문단은 위에서부터 놓여 있어 뒤 문단도 모두 아래다.
            return Division(
                top: top, bottom: paragraphs.dropping(index),
                line: .init(paragraph: index, line: 0), moved: index, movedTop: rect.minY
            )
        }
        return Division(
            top: top, line: .init(paragraph: paragraphs.count, line: 0), moved: paragraphs.count
        )
    }

    /// 개체를 조각에 배정한다. 그림은 절단면에 걸치면 양쪽 조각에 각자의 가시 영역 클립으로 배정한다 — rect 축소는
    /// 비트맵 스케일 왜곡이라 저작 기하를 유지하고 클립으로 자른다 (R32 #2, 한글: 절단면 클립). 도형·글상자는 잘라
    /// 그릴 수 없어 중심(midY)으로, 쌓인 중첩 표는 상단으로 한 조각에 배정한다 (손실 방지, #13). 칸이 담지 않는
    /// 겹침 개체는 그려진 자리와 상관없이 앵커 문단을 따라가고(`HwpTableCellContentPlacement.freeOverlays`), 겹쳐
    /// 그리는 표도 그렇다 — 절단선이 그 문단 위로 올라가 있다. 앵커를 앞 조각에 두고 온 표는 그려진 자리로 본다.
    private mutating func divideObjects(
        at cutY: CGFloat, _ division: Division
    ) -> (top: HwpTableCellObjects, bottom: HwpTableCellObjects, continuedCount: Int) {
        guard !objects.isEmpty else { return (objects, objects, 1) }
        var divider = Divider(
            cutY: cutY, moved: division.moved, movedTop: division.movedTop, reader: reader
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
                slicedImages: divider.slicedCount, movedObjects: divider.movedCount
            )
        )
    }
}

/// 칸의 개체를 절단선에서 위·아래로 나눈다.
private struct Divider {
    let cutY: CGFloat
    /// 첫 줄부터 아래로 가는 첫 문단과 그 상단
    let moved: Int
    let movedTop: CGFloat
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
        let followsAnchor = place.anchor.line.map { $0.paragraph >= moved }
            ?? (place.anchor.top >= movedTop - 0.5)
        if place.isFree {
            return followsAnchor
        }
        return place.cutTop >= cutY || place.overlaps && followsAnchor
    }

    /// 한데 본 것들이 모두 온전히 아래로 가는 것이 확실한가 (`goesDown`).
    private func movesAll(_ rest: HwpTableCellObjectExtent) -> Bool {
        let first = reader.placement.undroppedPosition(.init(paragraph: moved, line: 0)).paragraph
        if rest.overlaps {
            return rest.cutTop >= cutY
                || rest.line?.paragraph ?? .max >= first && rest.anchorTop >= movedTop - 0.5
        }
        return rest.cutTop >= cutY && rest.freeParagraph >= first
    }
}
