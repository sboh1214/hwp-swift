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
    /// 문서 하나에서 글 앞·뒤로 표들이 나눠 쓰는, 이어지는 조각의 상한. 이 표들은 같은 쪽에 겹쳐 이어지므로
    /// 표마다의 상한(`HwpTableLayout.maximumTableSegments`)과 쪽 상한만으로는 조각이 표 수 × 쪽 수까지
    /// 는다. 쪽 상한과 같은 자릿수 — 쪽마다 한 조각꼴이다.
    static let maximumDocumentContinuations = 10000

    let table: CoreHwp.HwpTable
    /// 첫 조각이 놓인(또는 놓일 자리가 없던) 쪽의 0-기반 인덱스 — 남은 조각은 이 뒤 쪽부터다.
    let startPageIndex: Int
    /// 표가 든 최상위 문단의 순번 — 탐색 목록이 잘린 표를 찾을 때 쓴다.
    let paragraphOrdinal: Int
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
    /// 더 낼 수 있는 조각 수 — 표 하나의 조각 상한(`maximumTableSegments`)과 문서에 남은 몫에서 센다.
    private var remainingFragments: Int
    /// 지금까지 낸 조각들이 그린 앞쪽 행 수 (가른 행도 그린 행이다)
    private var drawnRowCount = 0
    /// 문서의 몫(`maximumDocumentContinuations`)에서 이 표에 미리 떼어 둔 조각 수 — `estimatedFragmentCount`다.
    /// 다 쓴 뒤의 조각은 부르는 쪽이 낼 때마다 문서의 몫에서 뗀다.
    var reservedFragments = 0

    init(
        table: CoreHwp.HwpTable,
        frame: HwpTableFrame,
        originX: CGFloat,
        column: CGRect,
        startPageIndex: Int,
        paragraphOrdinal: Int = 0,
        fragmentLimit: Int
    ) {
        self.table = table
        remainingFragments = fragmentLimit
        self.startPageIndex = startPageIndex
        self.paragraphOrdinal = paragraphOrdinal
        self.originX = originX
        original = frame
        rows = frame.rows[...]
        margins = HwpObjectAnchorGeometry.OuterMargins(table.commonCtrlProperty)
        isPageAnchored = table.commonCtrlProperty.propertyInfo.verticalRelativeTo == .page
        columnOffsetX = switch table.commonCtrlProperty.propertyInfo.horizontalRelativeTo {
        case .column, .paragraph: isPageAnchored ? nil : originX - column.minX
        case .paper, .page, nil: nil
        }
        repeatedRows = Array(
            frame.rows.prefix(HwpTableSplitter.repeatingHeaderRowCount(of: table))
        )
        repeatedHeight = HwpTableSplitter.repeatedHeaderHeight(repeatedRows)
        unplacedHeaderRows = repeatedRows.count
    }

    /// 남은 행이 없거나 조각 상한에 걸렸다.
    var isFinished: Bool {
        rows.isEmpty || remainingFragments <= 0
    }

    /// 다 내지 못했으면 지금까지 그린 앞쪽 행 수 — 끝난(`isFinished`) 뒤에 물으면 그 뒤 행은 문서에 없다.
    var rowLimit: Int? {
        rows.isEmpty ? nil : drawnRowCount
    }

    /// 남은 조각을 내지 않는다.
    mutating func abandon() {
        remainingFragments = 0
    }

    /// 조각 하나를 놓을 자리.
    struct Slot {
        /// 바깥 여백까지의 높이
        let room: CGFloat
        /// 자를 자리가 없는 행도 잘라서 놓는 빈 단인가 (진행 보장)
        var isFresh = true
        /// 다음 쪽 단의 높이 — 있으면 거기에 통째로 들어갈 행은 빈 단에서도 자르지 않고 넘긴다.
        var nextPageHeight: CGFloat?
    }

    /// 앵커 쪽 뒤로 문서 쪽 상한까지 남은 쪽들 — 조각 수를 셀 때 쓰는 어림이다.
    struct LaterPages {
        let count: Int
        let columnCount: Int
        let height: CGFloat
        /// 앵커 쪽에 다 못 실어 다음 쪽 하단으로 이어지는 각주 영역의 높이 — 쪽마다 차례로 한 번 부른다.
        var nextNoteHeight: () -> CGFloat = { 0 }
    }

    /// 앞으로 낼 조각 수의 어림 — 문서의 몫에서 이 표가 쓸 만큼을 미리 떼어 둔다. `slots`는 앵커가 놓인 쪽의
    /// 자리들이고, `laterPages`는 그 뒤 쪽들이다.
    ///
    /// 뒤 본문의 각주·단 구성은 아직 모르니 이 쪽의 단으로 모의한 어림이다 — 조각 상한 자체는 실제로 낼 때
    /// 조각마다 센다(`nextFragment`). 취소된 로드면 모의를 그만둔다 — 흐름 표의 조각 루프와 같다.
    func estimatedFragmentCount(slots: [Slot], laterPages: LaterPages) -> Int {
        // 높이로 조각 수를 어림하지 않는다 — 반복 제목과 칸 여백이 조각마다 다시 들어, 한 조각에 한 줄씩만
        // 나가는 표도 있다.
        var trial = self
        var count = 0
        func take(_ slot: Slot) {
            guard count < remainingFragments, !Task.isCancelled, trial.takeFill(slot) != nil
            else { return }
            count += 1
        }
        for slot in slots {
            take(slot)
        }
        var page = 0
        while page < laterPages.count, count < remainingFragments, !trial.rows.isEmpty,
              !Task.isCancelled
        {
            let room = laterPages.height - laterPages.nextNoteHeight()
            let isFresh = Self.isFresh(
                room: room, columnHeight: laterPages.height, half: laterPages.height / 2
            )
            for _ in 0 ..< laterPages.columnCount {
                take(Slot(room: room, isFresh: isFresh))
            }
            page += 1
        }
        return count
    }

    /// 표 조각을 강제로라도 놓을 만큼 빈 단인가 — 각주가 절반 넘게 차지한 단에서는 안 들어가는 행을 자르지
    /// 않고 각주가 빠진 뒤 쪽을 기다린다.
    static func isFresh(room: CGFloat, columnHeight: CGFloat, half: CGFloat) -> Bool {
        room >= min(columnHeight, half) - 0.5
    }

    /// `top`(위 바깥 여백 앞)부터 `slot`에 놓을 다음 조각. 이 자리에 하나도 못 놓거나 조각 상한에 걸렸으면
    /// nil이다.
    mutating func nextFragment(top: CGFloat, in column: CGRect, slot: Slot) -> AnyHwpBlock? {
        guard !isFinished,
              let taken = takeFill(slot),
              let segment = HwpTableSplitter.segmentFrame(
                  rows: taken.fill.segment, original: original, repeatedHeaderRows: taken.header
              )
        else { return nil }
        remainingFragments -= 1
        reservedFragments = max(0, reservedFragments - 1)
        if let lastRow = HwpTableSplitter.lastRow(of: taken.fill) {
            drawnRowCount = max(drawnRowCount, lastRow + 1)
        }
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

    /// `slot`에 놓을 다음 조각의 행들을 꺼낸다.
    private mutating func takeFill(
        _ slot: Slot
    ) -> (fill: HwpTableSplitter.SegmentFill, header: [HwpTableRowFrame], topMargin: CGFloat)? {
        guard !rows.isEmpty else { return nil }
        var margins = margins
        if slot.isFresh, slot.room - margins.vertical < HwpTableSplitter.droppedRowRemainder {
            margins = .zero
        }
        let room = slot.room - margins.vertical
        var header = unplacedHeaderRows > 0 ? [] : repeatedRows
        var fill = header.isEmpty ? nil : nextFill(room: room - repeatedHeight, forced: false)
        if fill.map({ !Self.advances($0, room: room - repeatedHeight) }) ?? true {
            header = []
            fill = nextFill(room: room, forced: false)
        }
        // 여백만 버리면 놓이는 묶음은 자르지 않는다 — 다음 쪽에서 그래도 같다.
        let dropsMargins = table.tableProperty.pageBreakMode != .none
        if fill == nil, slot.isFresh, slot.nextPageHeight.map({
            nextFill(room: $0 - (dropsMargins ? 0 : margins.vertical), forced: false) == nil
        }) ?? true {
            if dropsMargins, let whole = nextFill(room: slot.room, forced: false) {
                fill = whole
                margins = .zero
            } else {
                fill = nextFill(room: room, forced: true)
            }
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
            ) ?? (forced ? HwpTableSplitter.forcedPageEndFill(rows: rows, remaining: room) : nil)
        default:
            // 남은 행은 언제나 다음 단에서 잇는다 — 이어진 병합 칸들의 가운데에서 끝내지 않는다.
            let isWhole = HwpTableSplitter.mergedGroupHeight(
                rows, headerRowCount: unplacedHeaderRows, limit: room
            ) != nil
            guard isWhole || forced else { return nil }
            let fill = HwpTableSplitter.fillSegment(
                rows: rows, remaining: room, keepsGroup: { _ in true }
            )
            // 옮길 자리가 없는 묶음은 병합 칸까지 함께 가른다 — 조각 밖으로 나간 몫은 그려지지 않는다.
            // 한글은 통째로 두어 쪽 밖으로 넘친다 (12.30 실측).
            let bottom = fill.segment.last?.rowFrame.maxY ?? 0
            return isWhole || HwpTableSplitter.extent(of: fill.segment) <= bottom + 0.5
                ? fill : HwpTableSplitter.forcedPageEndFill(rows: rows, remaining: room)
        }
    }
}

extension HwpFloatingTableCarry {
    /// 문단에 줄 위에 보이는 것이 없는가 — 공백·문단 끝과 폭 0 컨트롤 표식뿐이고 글자처럼 취급
    /// 개체도 없다. 번호·글머리표처럼 만들어 붙이는 글은 부르는 쪽이 본다. 책갈피·찾아보기 표시·새 번호만 든
    /// 문단을 한글이 빈 문단과 같게 놓는 것은 실측했다 (12.30, 2026-12-25).
    static func holdsNoText(_ paragraph: CoreHwp.HwpParagraph) -> Bool {
        let characters = paragraph.paraText?.charArray ?? []
        let blanks: Set<CoreHwp.WCHAR> = [0x09, 0x0A, 0x0D, 0x20, 0xA0, 0x3000]
        guard characters.allSatisfy({ $0.type != .char || blanks.contains($0.value) }) else {
            return false
        }
        return (paragraph.ctrlHeaderArray ?? []).allSatisfy { ctrl in
            switch ctrl {
            case let .table(table): !table.commonCtrlProperty.propertyInfo.treatAsChar
            case .section, .column, .header, .footer, .pageNumberPosition, .pageHide,
                 .bookmark, .indexmark, .newNumber: true
            default: false
            }
        }
    }
}
