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
/// - 나눔이 없고 쪽 영역 안으로 제한된 표는 통째로 다음 쪽 본문 상단으로 간다 (빈 쪽보다 커도 같다 —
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
    /// 단 왼쪽에서 표까지의 거리 — 가로 기준이 단·문단인 표. 종이·쪽 기준이면 nil이고 `originX`를 쓴다.
    private let columnOffsetX: CGFloat?
    private let originX: CGFloat
    private var rows: ArraySlice<HwpTableRowFrame>
    private var placesFirstFragment = true
    private var fragmentCount = 0
    /// 방출한 최대 행 + 1 — 조각 상한에 걸린 표의 그려진 행 수.
    private(set) var emittedRowLimit = 0

    init(
        table: CoreHwp.HwpTable,
        frame: HwpTableFrame,
        originX: CGFloat,
        column: CGRect,
        startPageIndex: Int
    ) {
        self.table = table
        self.startPageIndex = startPageIndex
        self.originX = originX
        original = frame
        rows = frame.rows[...]
        margins = HwpObjectAnchorGeometry.OuterMargins(table.commonCtrlProperty)
        columnOffsetX = switch table.commonCtrlProperty.propertyInfo.horizontalRelativeTo {
        case .column, .paragraph: originX - column.minX
        case .paper, .page, nil: nil
        }
        let headerCount = HwpTableSplitter.repeatingHeaderRowCount(of: table)
        repeatedRows = headerCount < frame.rows.count ? Array(frame.rows.prefix(headerCount)) : []
        repeatedHeight = HwpTableSplitter.segmentFrame(
            rows: repeatedRows, original: frame, repeatedHeaderRows: []
        )?.outerFrame.height ?? 0
    }

    var isFinished: Bool {
        rows.isEmpty
    }

    /// 조각 상한에 걸려 남은 행을 더 내지 않는가.
    func isTruncated(limit: Int) -> Bool {
        !rows.isEmpty && fragmentCount >= limit
    }

    /// `top`(위 바깥 여백 앞)부터 `bottom`(각주 영역 상단·본문 하단)까지에 놓을 다음 조각. 이 자리에
    /// 하나도 못 놓으면 nil이다. `isFreshColumn`이면 못 놓는 일이 없다 — 빈 단에도 안 들어가는 행은
    /// 잘라서라도 싣는다 (진행 보장).
    mutating func nextFragment(
        top: CGFloat, bottom: CGFloat, column: CGRect, isFreshColumn: Bool
    ) -> AnyHwpBlock? {
        guard !rows.isEmpty else { return nil }
        var margins = margins
        if isFreshColumn, bottom - top - margins.vertical < HwpTableSplitter.droppedRowRemainder {
            margins = .zero
        }
        let room = bottom - top - margins.vertical
        var header = placesFirstFragment ? [] : repeatedRows
        var fill = header.isEmpty ? nil : nextFill(room: room - repeatedHeight, forced: false)
        if fill == nil {
            header = []
            fill = nextFill(room: room, forced: isFreshColumn)
        }
        guard let fill, let segment = HwpTableSplitter.segmentFrame(
            rows: fill.segment, original: original, repeatedHeaderRows: header
        ) else { return nil }
        rows = rows.dropFirst(fill.consumed)
        if let replacement = fill.replacement, !rows.isEmpty {
            rows[rows.startIndex] = replacement
        }
        placesFirstFragment = false
        fragmentCount += 1
        emittedRowLimit = max(
            emittedRowLimit, (fill.segment.flatMap(\.cells).map(\.row).max() ?? -1) + 1
        )
        let property = table.commonCtrlProperty
        return AnyHwpBlock(
            frame: CGRect(
                origin: CGPoint(
                    x: columnOffsetX.map { column.minX + $0 } ?? originX, y: top + margins.top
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

    /// `room` 높이에 담을 행들 — 표의 쪽 경계 나눔 방식대로.
    private func nextFill(room: CGFloat, forced: Bool) -> HwpTableSplitter.SegmentFill? {
        switch table.tableProperty.pageBreakMode {
        case .none:
            let height = (rows.last?.rowFrame.maxY ?? 0) - (rows.first?.rowFrame.minY ?? 0)
            return forced || height <= room ? (Array(rows), rows.count, nil) : nil
        case .split:
            return HwpTableSplitter.fillToPageEnd(rows: rows, remaining: room)
                ?? (forced ? HwpTableSplitter.fillSegment(rows: rows, remaining: room) : nil)
        default:
            return forced || HwpTableSplitter.firstRowSpanningHeight(rows) <= room
                ? HwpTableSplitter.fillSegment(rows: rows, remaining: room) : nil
        }
    }
}

extension HwpFloatingTableCarry {
    /// 문단에 줄 위에 보이는 것이 없는가 — 공백·문단 끝과 폭 0 컨트롤 표식뿐이고 글자처럼 취급
    /// 개체도 없다.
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
