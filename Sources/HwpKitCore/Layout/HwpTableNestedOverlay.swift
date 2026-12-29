import CoreGraphics
import CoreHwp
import Foundation

extension HwpTableLayout {
    /// 칸 문단에 붙은 **겹쳐 그리는** 중첩 표의 자리 — 세로 기준이 '문단'이고 쪽 영역 안으로
    /// 제한된(표 70 bit 13) 글 앞으로·글 뒤로 표.
    ///
    /// 한글 12.30 실측(2026-12-25): 그런 표는 문단 줄 아래에 쌓이지 않고 그 문단의 **상단**에서
    /// 세로 오프셋과 위 바깥 여백만큼 내려가 놓인다. 가로는 바깥 여백까지의 상자를 가로 기준에 정렬한다 (`originX`).
    /// 뒤 문단은 표를 못 본 듯 이어지고, 칸은 표 바닥 + 아래 바깥 여백까지 자란다 (표 86,400에
    /// 바깥 여백 283씩, 칸 여백 141씩인 행이 87,246). 제한이 없는 표(bit 13 = 0)는 다른 규칙이다 —
    /// 한글은 문단이 아니라 바깥 표의 왼쪽 위에 놓고 칸도 키우지 않는다(같은 날 한 문서로 실측).
    /// 오프셋·여백까지 재지 않아 그 표와 세로 기준이 '문단'이 아닌 표(미실측)는 종전대로 문단
    /// 아래에 쌓는다.
    struct NestedOverlay {
        /// 문단 상단에서 표까지 (pt) — 글의 상단이 아니라 문단 위 간격을 두기 **전**의 자리다 (PR 리뷰; 한글 12.30 실측
        /// 2026-12-26: 위 간격 20pt 문단의 표는 글보다 20pt 위에, −16pt 문단의 표는 글보다 16pt 아래에 놓인다). 위로 올린
        /// 표(음수 세로 오프셋)는 오프셋 0과 같은 자리다 (2026-12-28: −5·−20·−40·−80pt, 위 바깥 여백 0·15pt).
        let offsetY: CGFloat
        let bottomMargin: CGFloat
        let paintsBehindText: Bool
        let zOrder: Int32
        private let margins: HwpObjectAnchorGeometry.OuterMargins
        private let horizontalOffset: CGFloat
        private let horizontalRelativeTo: CoreHwp.HwpCommonCtrlHorizontalRelativeTo?
        private let horizontalAlignment: CoreHwp.HwpCommonCtrlRelativeAlignment?

        init?(_ property: CoreHwp.HwpCommonCtrlProperty) {
            let info = property.propertyInfo
            guard !info.treatAsChar, info.restrictInPage,
                  info.verticalRelativeTo == .paragraph,
                  !HwpParagraphObjectCollector.consumesFlow(info)
            else { return nil }
            margins = HwpObjectAnchorGeometry.OuterMargins(property)
            offsetY = margins.top
                + max(0, HwpUnits.points(fromHwpUnit: Int32(bitPattern: property.verticalOffset)))
            horizontalOffset = HwpUnits.points(
                fromHwpUnit: Int32(bitPattern: property.horizontalOffset)
            )
            horizontalRelativeTo = info.horizontalRelativeTo
            horizontalAlignment = info.horizontalAlignment
            bottomMargin = margins.bottom
            paintsBehindText = info.textWrap == .behindText
            zOrder = property.zOrder
        }

        /// 폭 `width`인 표의 왼쪽 자리. `cell`은 칸 전체, `inner`는 칸 여백 안쪽이다.
        ///
        /// 한글 12.30 실측(2026-12-26): 기준은 단·쪽이면 칸 여백 안쪽, 문단이면 거기서 문단 좌우 여백을 뺀 폭, 종이면
        /// 칸 여백까지 든 칸 전체다. 오프셋은 왼쪽·가운데 정렬에서 오른쪽으로, 오른쪽·바깥쪽 정렬에서는 왼쪽으로 간다.
        /// 칸보다 넓은 표는 정렬한 그대로 칸 밖으로 넘친다.
        func originX(
            width: CGFloat, cell: CGRect, inner: CGRect,
            paragraphMargins: (left: CGFloat, right: CGFloat)
        ) -> CGFloat {
            let whole = horizontalRelativeTo == .paper ? cell : inner
            let reference = HwpObjectAnchorGeometry.columnReference(
                horizontalRelativeTo, in: inner, paragraphMargins: paragraphMargins
            ) ?? (whole.minX, whole.width)
            let origin = HwpObjectAnchorGeometry.aligned(
                base: reference.base, extent: reference.extent,
                size: width + margins.horizontal, alignment: horizontalAlignment
            ) + margins.left
            return switch horizontalAlignment {
            case .bottomOrRight, .outside: origin - horizontalOffset
            case .topOrLeft, .center, .inside, nil: origin + horizontalOffset
            }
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
                $0.offsetY + nested.frame.outerFrame.height + $0.bottomMargin
            }
        }.max()
    }
}
