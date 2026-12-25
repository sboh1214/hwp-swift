import CoreGraphics
import CoreHwp
import Foundation

// MARK: - 칸 안의 글자처럼 취급 표 (줄 안 배치)

//
// 한글 12.30 실측(2026-12-25, 합성 HWPX + 공개 양식 문서): 칸 안에서도 글자처럼 취급 표는 본문과
// 같은 규칙이다 — 표의 바깥 상자(그려지는 높이 + 위·아래 바깥 여백)가 줄의 한 글자이고, 표는 그
// 상자 안에 바깥 여백만큼 들어가 놓이며, 같은 줄의 글자는 상자 0.85 자리의 베이스라인에 선다.
// 줄이 이미 표 높이를 담으므로 문단 아래에 다시 쌓으면 자리를 두 번 잡아 뒤 문단·행을 덮는다.
// 가로·세로 오프셋과 정렬, 글 앞·뒤로 값은 보지 않는다.

extension HwpTableLayout.PlacedNestedTable {
    /// 문단 rect 원점에서 표까지 — 줄 안 자리나 겹쳐 그리는 자리. nil이면 문단 아래에 쌓는다.
    var offsetInParagraph: CGPoint? {
        inlineOffset ?? overlay?.offset
    }

    /// 문단을 잰 줄에서 이 표의 마커가 예약한 자리를 찾아 실은 사본. 글자처럼 취급이 아니거나
    /// 줄이 자리를 예약하지 못한 표(앵커 없음·예약 0)는 그대로다 — 종전대로 문단 아래에 쌓는다.
    func anchored(in frame: HwpParagraphFrame) -> Self {
        guard let margins = inlineMargins,
              let anchor = HwpParagraphObjectCollector.lineAnchor(
                  for: controlIndex, frame: frame, paragraphOrigin: .zero
              ), anchor.reservesSpace
        else { return self }
        var copy = self
        copy.inlineOffset = HwpObjectAnchorGeometry.inlineObjectOrigin(
            outerBoxOrigin: anchor.origin, margins: margins
        )
        return copy
    }
}

extension [HwpTableLayout.PlacedNestedTable] {
    /// 글자처럼 취급 표가 그려지는 높이 (controlIndex → pt) — 줄 예약이 저작 높이 대신 쓴다 (#214).
    var inlineHeights: [Int: CGFloat] {
        reduce(into: [:]) { heights, nested in
            guard nested.inlineMargins != nil else { return }
            heights[nested.controlIndex] = nested.frame.outerFrame.height
        }
    }
}
