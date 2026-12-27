import CoreGraphics
import CoreText
import Foundation

// MARK: - 음영과 메모 앵커 괄호가 칠해지는 자리

/// 렌더러와 글 선택이 함께 쓴다 — 따로 어림하면 보이는 괄호를 눌러도 뒤의 글이 골라진다 (PR 리뷰).
public extension HwpRunDecorationLines {
    /// 음영 상자 (텍스트 공간) — run의 진행 폭 × 1em. 실물 음영 상자는 정확히 1em이다 — run의 typographic
    /// ascent가 아니라 글리프에 밀착한 em 박스다 (라운드 7 실측: 상하 각 1px 여유).
    static func shadeBounds(
        of run: CTRun, attributes: [NSAttributedString.Key: Any], lineOrigin: CGPoint
    ) -> CGRect {
        let typographic = runBounds(of: run, lineOrigin: lineOrigin)
        let size = runFont(attributes).map(CTFontGetSize) ?? typographic.height
        return CGRect(
            x: typographic.minX, y: lineOrigin.y - size * shadeDescentRatio,
            width: typographic.width, height: size
        )
    }

    /// 줄의 메모 앵커 범위들 — 줄 안에서 잇닿은 앵커 run(글꼴·스크립트·자간이 갈라 놓은 조각)이 한 범위다.
    /// run마다 세우면 자간이 있는 라틴 글자열(#260: 글자마다 run)의 글자마다 괄호가 선다.
    static func memoAnchors(
        of runs: [CTRun], attributes runAttributes: [[NSAttributedString.Key: Any]],
        lineOrigin: CGPoint, lineEnd: HwpLineEndEdge?
    ) -> [MemoAnchor] {
        var anchors: [MemoAnchor] = []
        var isOpen = false
        for (run, attributes) in zip(runs, runAttributes) {
            guard let stroke = attributes[HwpAttributedStringKey.memoAnchorStroke],
                  attributes[HwpAttributedStringKey.shadeColor] != nil
            else {
                isOpen = false
                continue
            }
            var bounds = shadeBounds(of: run, attributes: attributes, lineOrigin: lineOrigin)
            lineEnd?.adjust(&bounds)
            if isOpen, let last = anchors.last, abs(bounds.minX - last.bounds.maxX) < 0.5 {
                anchors[anchors.count - 1].bounds = last.bounds.union(bounds)
            } else {
                anchors.append(MemoAnchor(bounds: bounds, stroke: stroke))
            }
            isOpen = true
        }
        return anchors
    }

    /// 메모 앵커 범위 하나 — 양 끝에 둥근 괄호가 선다. 높이는 범위에서 가장 큰 음영이라 작은 글자 쪽 괄호는 그 글자의
    /// 음영보다 훨씬 높다.
    struct MemoAnchor {
        public fileprivate(set) var bounds: CGRect
        public let stroke: Any

        /// 괄호의 모서리 반지름이자 가로로 뻗은 폭
        public static let bracketRadius: CGFloat = 1.2
        /// 여는 괄호는 옅고 닫는 괄호가 진하다 (라운드 10 실측).
        public static let openingWidth: CGFloat = 0.55
        public static let closingWidth: CGFloat = 0.9

        /// 두 괄호가 칠하는 자리 — 획의 굵기까지
        var brackets: [CGRect] {
            [
                (bounds.minX, Self.openingWidth),
                (bounds.maxX - Self.bracketRadius, Self.closingWidth),
            ].map { x, width in
                CGRect(x: x, y: bounds.minY, width: Self.bracketRadius, height: bounds.height)
                    .insetBy(dx: -width / 2, dy: -width / 2)
            }
        }
    }
}
