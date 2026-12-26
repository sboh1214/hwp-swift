import CoreGraphics
import Foundation
@testable import HwpKitCore

/// 배열의 행을 그대로 넘기는 시험용 덮개 — 제품 코드는 남은 행을 `HwpTableRows`로 들고 다닌다.
extension HwpTableSplitter {
    static func fillToPageEnd(
        rows: ArraySlice<HwpTableRowFrame>, remaining: CGFloat, headerRowCount: Int = 0
    ) -> SegmentFill? {
        fillToPageEnd(
            rows: HwpTableRows(Array(rows)), remaining: remaining, headerRowCount: headerRowCount
        )
    }

    static func forcedPageEndFill(
        rows: ArraySlice<HwpTableRowFrame>, remaining: CGFloat
    ) -> SegmentFill {
        forcedPageEndFill(rows: HwpTableRows(Array(rows)), remaining: remaining)
    }

    static func fillSegment(
        rows: ArraySlice<HwpTableRowFrame>, remaining: CGFloat
    ) -> SegmentFill {
        fillSegment(rows: HwpTableRows(Array(rows)), remaining: remaining)
    }

    static func mergedGroupHeight(
        _ rows: ArraySlice<HwpTableRowFrame>, limit: CGFloat
    ) -> CGFloat? {
        mergedGroupHeight(HwpTableRows(Array(rows)), limit: limit)
    }

    static func lineAlignedCut(for row: HwpTableRowFrame, proposed cutY: CGFloat) -> CGFloat {
        lineAlignedCut(
            for: row.cells.map(HwpTableCellForcedCut.init), contentTop: row.rowFrame.minY,
            proposed: cutY
        )
    }
}

extension HwpTableSplitter.SegmentFill {
    /// 소비한 행 바로 뒤부터 바뀐 마지막 행까지 — 첫 행은 갈린 행이나 병합 칸의 아래 조각이다.
    var replacements: [HwpTableRowFrame] {
        rest.map { Array($0.changed) } ?? []
    }

    func advance(_ rows: inout ArraySlice<HwpTableRowFrame>) {
        rows = rows.dropFirst(consumed)
        rows.replaceSubrange(
            rows.startIndex ..< rows.startIndex + replacements.count, with: replacements
        )
    }
}
