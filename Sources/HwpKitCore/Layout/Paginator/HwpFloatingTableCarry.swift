import CoreGraphics
import CoreHwp
import Foundation

/// 쪽 끝을 넘는 글 앞으로·글 뒤로 표 — 이 쪽부터 나눠 놓고 남은 조각을 다음 단·쪽에 잇는다.
///
/// 한글 12.30 실측(2026-12-25)의 규칙:
///
/// - 나눔이 있는 표(표 76 bits 0-1)는 앵커 자리에서 시작해 본문 하단(그 쪽 각주 영역 상단)에서 아래
///   바깥 여백을 뺀 자리까지 채우고, 나머지는 다음 단·쪽 본문 상단 + 위 바깥 여백에서 같은 가로
///   자리로 잇는다. 세로 오프셋은 첫 조각에만 든다. 제목 줄 반복도 조각마다 든다.
/// - 나눔이 없고 쪽 영역 안으로 제한된 표는 통째로 다음 단·쪽 본문 상단으로 간다 (빈 쪽보다 커도 같다 —
///   거기서 넘친다).
/// - 본문 흐름은 어느 쪽이든 표를 못 본 듯 앵커 줄에서 이어진다. 글이 먼저 끝나거나 쪽 나누기·새
///   구역이 오면 남은 조각을 다 낸 뒤에 간다.
///
/// 어느 쪽·어느 단에 언제 놓을지는 `HwpPaginator`가 정하고, 여기는 남은 행과 조각 하나의 블록만 만든다.
struct HwpFloatingTableCarry {
    let table: CoreHwp.HwpTable
    /// 첫 조각이 놓인(또는 놓일 자리가 없던) 쪽의 0-기반 인덱스 — 남은 조각은 이 뒤 쪽부터다.
    let startPageIndex: Int
    private let original: HwpTableFrame
    private let margins: HwpObjectAnchorGeometry.OuterMargins
    private let repeatedRows: [HwpTableRowFrame]
    private let repeatedHeight: CGFloat
    /// 세로 기준이 쪽인 표인가 — 조각마다 다음 **쪽**으로 가고 가로 자리는 첫 조각 그대로다. 세로 기준이
    /// 문단이면 남은 단부터 잇는다.
    let isPageAnchored: Bool
    /// 단 왼쪽에서 표까지의 거리 — 가로 기준이 단·문단인 표. 종이·쪽 기준이면 nil이고 `originX`를 쓴다:
    /// 다음 단의 조각도 같은 자리라 앞 조각에 겹쳐 그려지는데, 한글이 그렇게 그린다.
    private let columnOffsetX: CGFloat?
    private let originX: CGFloat
    private var rows: ArraySlice<HwpTableRowFrame>
    /// 아직 놓지 않은 반복 제목 행 — 그 행들은 자르지 않고 묶어 옮기며, 반복은 다 놓은 뒤부터다.
    private var unplacedHeaderRows: Int
    /// 더 낼 수 있는 조각 수 — 표 하나의 조각 상한(`maximumTableSegments`)에서 센다.
    private var remainingFragments: Int

    init(
        table: CoreHwp.HwpTable,
        frame: HwpTableFrame,
        originX: CGFloat,
        column: CGRect,
        startPageIndex: Int,
        fragmentLimit: Int
    ) {
        self.table = table
        remainingFragments = fragmentLimit
        self.startPageIndex = startPageIndex
        self.originX = originX
        original = frame
        rows = frame.rows[...]
        margins = HwpObjectAnchorGeometry.OuterMargins(table.commonCtrlProperty)
        isPageAnchored = table.commonCtrlProperty.propertyInfo.verticalRelativeTo == .page
        columnOffsetX = switch table.commonCtrlProperty.propertyInfo.horizontalRelativeTo {
        case .column, .paragraph: isPageAnchored ? nil : originX - column.minX
        case .paper, .page, nil: nil
        }
        let headerCount = HwpTableSplitter.repeatingHeaderRowCount(of: table)
        repeatedRows = headerCount < frame.rows.count ? Array(frame.rows.prefix(headerCount)) : []
        repeatedHeight = HwpTableSplitter.repeatedHeaderHeight(repeatedRows)
        unplacedHeaderRows = repeatedRows.count
    }

    /// 남은 행이 없거나 조각 상한에 걸렸다.
    var isFinished: Bool {
        rows.isEmpty || remainingFragments <= 0
    }

    /// 조각 하나를 놓을 자리 — 바깥 여백까지의 높이와, 못 놓는 일이 없는 빈 단인지.
    typealias Slot = (room: CGFloat, isFresh: Bool)

    /// 상한 안에 다 못 내는 표의 뒤 행을 버리고, 남긴 행 수를 돌려준다 (다 내면 nil). `slots`는 앵커가 놓인
    /// 쪽의 자리들이고, `laterSlots`는 문서 쪽 상한까지 뒤 쪽들에 남은 자리 수(높이 `freshHeight`)다.
    ///
    /// 앵커 문단의 탐색 목록은 이 문단을 놓은 직후 만들어지므로, 뒤 쪽에서 나갈 조각까지 여기서 미리
    /// 세어야 그리지 않을 행의 책갈피가 목록에 남지 않는다. 뒤 쪽의 각주·단 구성은 아직 모르니 이 쪽의
    /// 단으로 모의한 어림이다 — 조각 상한 자체는 실제로 낼 때 조각마다 센다(`nextFragment`).
    mutating func limitRows(slots: [Slot], laterSlots: Int, freshHeight: CGFloat) -> Int? {
        // 조각마다 행 하나나 단의 4분의 1은 나간다 — 상한이 한참 먼 표는 모의하지 않는다. 반복 제목이 단의
        // 절반을 넘으면 조각이 얼마나 나갈지 모른다.
        let height = (rows.last?.rowFrame.maxY ?? 0) - (rows.first?.rowFrame.minY ?? 0)
        guard repeatedHeight + margins.vertical > freshHeight / 2
            || CGFloat(rows.count) + 4 * height / max(1, freshHeight)
            >= CGFloat(min(remainingFragments, laterSlots))
        else { return nil }
        var trial = self
        var lastRow = -1
        var count = 0
        func take(_ slot: Slot) -> Bool {
            guard count < remainingFragments,
                  let taken = trial.takeFill(room: slot.room, isFreshColumn: slot.isFresh)
            else { return false }
            count += 1
            lastRow = HwpTableSplitter.lastRow(of: taken.fill).map { max(lastRow, $0) } ?? lastRow
            return true
        }
        for slot in slots {
            _ = take(slot)
        }
        var laterSlots = laterSlots
        while laterSlots > 0, take((freshHeight, true)) {
            laterSlots -= 1
        }
        guard !trial.rows.isEmpty else { return nil }
        rows = rows.prefix(lastRow + 1)
        return lastRow + 1
    }

    /// `top`(위 바깥 여백 앞)부터 `bottom`(각주 영역 상단·본문 하단)까지에 놓을 다음 조각. 이 자리에
    /// 하나도 못 놓으면 nil이다. `isFreshColumn`이면 못 놓는 일이 없다 — 빈 단에도 안 들어가는 행은
    /// 잘라서라도 싣는다 (진행 보장). 조각 상한에 걸린 뒤로는 언제나 nil이다.
    mutating func nextFragment(
        top: CGFloat, bottom: CGFloat, column: CGRect, isFreshColumn: Bool
    ) -> AnyHwpBlock? {
        guard !isFinished,
              let taken = takeFill(room: bottom - top, isFreshColumn: isFreshColumn),
              let segment = HwpTableSplitter.segmentFrame(
                  rows: taken.fill.segment, original: original, repeatedHeaderRows: taken.header
              )
        else { return nil }
        remainingFragments -= 1
        let property = table.commonCtrlProperty
        return AnyHwpBlock(
            frame: CGRect(
                origin: CGPoint(
                    x: columnOffsetX.map { column.minX + $0 } ?? originX, y: top + taken.topMargin
                ),
                size: segment.outerFrame.size
            ),
            kind: .table,
            payload: .table(segment),
            source: HwpBlockSource(controlInstanceId: property.instanceId),
            paintPlane: property.propertyInfo.textWrap == .behindText ? .behind : .front,
            zOrder: property.zOrder
        )
    }

    /// 바깥 여백까지 `room` 높이에 놓을 다음 조각의 행들을 꺼낸다.
    private mutating func takeFill(
        room: CGFloat, isFreshColumn: Bool
    ) -> (fill: HwpTableSplitter.SegmentFill, header: [HwpTableRowFrame], topMargin: CGFloat)? {
        guard !rows.isEmpty else { return nil }
        var margins = margins
        if isFreshColumn, room - margins.vertical < HwpTableSplitter.droppedRowRemainder {
            margins = .zero
        }
        let room = room - margins.vertical
        var header = unplacedHeaderRows > 0 ? [] : repeatedRows
        var fill = header.isEmpty ? nil : nextFill(room: room - repeatedHeight, forced: false)
        if fill.map({ !Self.advances($0, room: room - repeatedHeight) }) ?? true {
            header = []
            fill = nextFill(room: room, forced: isFreshColumn)
        }
        guard let fill else { return nil }
        fill.advance(&rows)
        unplacedHeaderRows = max(0, unplacedHeaderRows - fill.consumed)
        return (fill, header, margins.top)
    }

    /// 되풀이한 제목 뒤의 조각이 표를 줄이는가 — 행을 끝내거나, 줄이 나가거나, 빈 조각이라도 버리는 높이보다
    /// 크다. 한글은 한 줄이라도 들어가면 제목을 되풀이한다. 줄이 다 나간 행이 단마다 0.04pt씩만 줄면 쪽이
    /// 폭주하므로 (#13과 같은 방어) 그런 조각에는 되풀이하지 않는다.
    private static func advances(_ fill: HwpTableSplitter.SegmentFill, room: CGFloat) -> Bool {
        fill.consumed > 0 || room > HwpTableSplitter.droppedRowRemainder
            || fill.segment.contains { $0.cells.contains { !$0.paragraphs.isEmpty } }
    }

    /// `room` 높이에 담을 행들 — 표의 쪽 경계 나눔 방식대로.
    private func nextFill(room: CGFloat, forced: Bool) -> HwpTableSplitter.SegmentFill? {
        switch table.tableProperty.pageBreakMode {
        case .none:
            let height = (rows.last?.rowFrame.maxY ?? 0) - (rows.first?.rowFrame.minY ?? 0)
            return forced || height <= room
                ? HwpTableSplitter.SegmentFill(segment: Array(rows), consumed: rows.count) : nil
        case .split:
            return HwpTableSplitter.fillToPageEnd(
                rows: rows, remaining: room, headerRowCount: unplacedHeaderRows
            ) ?? (forced ? HwpTableSplitter.fillSegment(rows: rows, remaining: room) : nil)
        default:
            return forced || HwpTableSplitter.unsplittableHeight(
                rows, headerRowCount: unplacedHeaderRows
            ) <= room
                ? HwpTableSplitter.fillSegment(rows: rows, remaining: room) : nil
        }
    }
}

extension HwpFloatingTableCarry {
    /// 문단에 줄 위에 보이는 것이 없는가 — 공백·문단 끝과 폭 0 컨트롤 표식뿐이고 글자처럼 취급
    /// 개체도 없다. 번호·글머리표처럼 만들어 붙이는 글은 부르는 쪽이 본다.
    static func holdsNoText(_ paragraph: CoreHwp.HwpParagraph) -> Bool {
        let characters = paragraph.paraText?.charArray ?? []
        let blanks: Set<CoreHwp.WCHAR> = [0x09, 0x0A, 0x0D, 0x20, 0xA0, 0x3000]
        guard characters.allSatisfy({ $0.type != .char || blanks.contains($0.value) }) else {
            return false
        }
        return (paragraph.ctrlHeaderArray ?? []).allSatisfy { ctrl in
            switch ctrl {
            case let .table(table): !table.commonCtrlProperty.propertyInfo.treatAsChar
            case .section, .column, .header, .footer, .pageNumberPosition, .pageHide: true
            default: false
            }
        }
    }
}
