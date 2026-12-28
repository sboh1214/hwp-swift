import CoreGraphics
import CoreText
import Foundation

/// 탭의 채움(점선 리더)을 그릴 자리 — 렌더러(`HwpPageLayer`)와 조판이 함께 묻는다.
///
/// 채움은 탭 정의가 아니라 **탭 자리마다** 다르다(표 37). 탭이 어느 자리에 닿는지는 줄을 놓아 봐야 알 수 있어, 탭
/// 정의만 보고 점선이 있다고 하면 화면의 빈 줄을 글이 있는 줄로 오인한다 (PR 리뷰).
public enum HwpTabLeader {
    /// 점선을 그릴 가로 범위와 그 점들 (pt). 실물 리더 실측 (legacy 목차): 점 지름 ~0.08em, 중심 간격 ~0.3em.
    public struct Span: Equatable, Sendable {
        /// 줄 시작에서의 거리
        public let start: CGFloat
        public let width: CGFloat
        public let fontSize: CGFloat

        /// 점의 반지름
        public var radius: CGFloat {
            max(0.4, fontSize * 0.04)
        }

        /// 점 중심 사이의 간격 — 첫 점은 범위의 시작에서 그 절반만큼 안에 있다.
        public var spacing: CGFloat {
            max(2.5, fontSize * 0.3)
        }

        /// 베이스라인에서 점의 중심까지 (위가 양수). 실물 리더 실측 (legacy 목차): x-height 중간 높이
        public var elevation: CGFloat {
            fontSize * 0.16
        }

        /// 점들이 칠하는 세로 범위 (베이스라인 위가 양수)
        var extent: ClosedRange<CGFloat> {
            elevation - radius ... elevation + radius
        }

        /// 점이 하나라도 들어가는가
        var holdsDots: Bool {
            spacing / 2 < width - radius
        }
    }

    /// 탭 run에 그릴 점선. 그리지 않는 run이면 nil이다 — 점 하나 들어갈 폭도 없는 탭도 그렇다 (PR 리뷰).
    ///
    /// 탭이 겨냥한 자리(탭 끝 이후 첫 자리)의 채움을 위치로 판정한다 — 채움 없는 자리를 겨냥한 탭에는 리더가 없다
    /// (#4). 자리를 못 찾거나 목록이 없으면 그린다 (legacy 렌더 보존).
    public static func span(
        of run: CTRun, attributes: [NSAttributedString.Key: Any]
    ) -> Span? {
        guard attributes[HwpAttributedStringKey.tabLeader] != nil else { return nil }
        let width = CGFloat(
            CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil)
        )
        guard width > 4 else { return nil }
        var position = CGPoint.zero
        if CTRunGetGlyphCount(run) > 0 {
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
        }
        // run 위치는 글꼴 매트릭스(장평) 적용 전 좌표다 — 렌더러의 run 상자와 같은 매트릭스를 씌운다.
        let start = position.applying(CTRunGetTextMatrix(run)).x
        let span = Span(start: start, width: width, fontSize: fontSize(of: attributes))
        guard span.holdsDots else { return nil }
        guard let stops = attributes[HwpAttributedStringKey.tabLeaderStops] as? [NSNumber] else {
            return span
        }
        for index in stride(from: 0, to: stops.count - 1, by: 2)
            where CGFloat(truncating: stops[index]) >= start + width - 2
        {
            return stops[index + 1].intValue == 0 ? nil : span
        }
        return span
    }

    private static func fontSize(of attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        guard let value = attributes[kCTFontAttributeName as NSAttributedString.Key],
              CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID()
        else { return 10 }
        return CTFontGetSize(value as! CTFont) // swiftlint:disable:this force_cast
    }
}
