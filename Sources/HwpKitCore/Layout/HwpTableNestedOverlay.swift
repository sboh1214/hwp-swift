import CoreGraphics
import CoreHwp
import Foundation

extension HwpTableLayout {
    /// 칸 문단에 붙은 **겹쳐 그리는** 중첩 표의 자리 — 세로 기준이 '문단'이고 쪽 영역 안으로
    /// 제한된(표 70 bit 13) 글 앞으로·글 뒤로 표.
    ///
    /// 한글 12.30 실측(2026-12-25): 그런 표는 문단 줄 아래에 쌓이지 않고 그 문단의 **상단**에서
    /// 세로 오프셋과 위 바깥 여백만큼, 칸 안쪽에서 가로 오프셋과 왼쪽 바깥 여백만큼 들어가 놓인다.
    /// 뒤 문단은 표를 못 본 듯 이어지고, 칸은 표 바닥 + 아래 바깥 여백까지 자란다 (표 86,400에
    /// 바깥 여백 283씩, 칸 여백 141씩인 행이 87,246). 제한이 없는 표(bit 13 = 0)는 다른 규칙이다 —
    /// 한글은 문단이 아니라 바깥 표의 왼쪽 위에 놓고 칸도 키우지 않는다(같은 날 한 문서로 실측).
    /// 오프셋·여백까지 재지 않아 그 표와 세로 기준이 '문단'이 아닌 표(미실측)는 종전대로 문단
    /// 아래에 쌓는다.
    struct NestedOverlay {
        /// 문단 상단·칸 안쪽 왼쪽에서 표까지 (pt)
        let offset: CGPoint
        let bottomMargin: CGFloat
        let paintsBehindText: Bool
        let zOrder: Int32

        init?(_ property: CoreHwp.HwpCommonCtrlProperty) {
            let info = property.propertyInfo
            guard !info.treatAsChar, info.restrictInPage,
                  info.verticalRelativeTo == .paragraph,
                  !HwpParagraphObjectCollector.consumesFlow(info)
            else { return nil }
            let margins = HwpObjectAnchorGeometry.OuterMargins(property)
            offset = CGPoint(
                x: margins.left
                    + HwpUnits.points(fromHwpUnit: Int32(bitPattern: property.horizontalOffset)),
                y: margins.top
                    + HwpUnits.points(fromHwpUnit: Int32(bitPattern: property.verticalOffset))
            )
            bottomMargin = margins.bottom
            paintsBehindText = info.textWrap == .behindText
            zOrder = property.zOrder
        }
    }
}

extension HwpTableLayout.PlacedCellContent {
    /// 문단 줄 아래에 쌓이는 중첩 표 — 흐름을 차지하는 것들.
    var stackedTables: [HwpTableLayout.PlacedNestedTable] {
        nestedTables.filter { $0.overlay == nil }
    }

    /// 겹쳐 그리는 중첩 표를 담는 데 필요한 바닥 — 문단 상단 기준 (아래 바깥 여백 포함). 없으면 nil.
    var overlayBottom: CGFloat? {
        nestedTables.compactMap { nested in
            nested.overlay.map {
                $0.offset.y + nested.frame.outerFrame.height + $0.bottomMargin
            }
        }.max()
    }
}
