import CoreHwp
import Foundation

/// 편집으로 달라진 모양 표를 견준다. 편집은 글자·문단 모양을 뒤에 더하고 실행 취소는 그 몫만
/// 거둔다 — 원래 있던 정의는 바뀌지 않는다.
extension HwpIndex {
    /// 처음 열 때의 모양 수.
    struct BaseCounts {
        let charShapes: Int
        let paraShapes: Int
    }

    var baseCounts: BaseCounts {
        BaseCounts(charShapes: charShapes.count, paraShapes: paraShapes.count)
    }

    /// 처음부터 있던 정의가 모두 `other`에도 그대로인가. 아니면 앞서 조판한 쪽을 쓸 수 없다.
    func sharesBase(with other: HwpIndex, counts: BaseCounts) -> Bool {
        Self.agree(charShapes, other.charShapes, below: counts.charShapes)
            && Self.agree(paraShapes, other.paraShapes, below: counts.paraShapes)
            && borderFills == other.borderFills
            && tabDefs == other.tabDefs
            && styles == other.styles
            && bullets == other.bullets
            && numberings == other.numberings
            && binData == other.binData
            && faceNamesKorean == other.faceNamesKorean
            && faceNamesEnglish == other.faceNamesEnglish
            && faceNamesChinese == other.faceNamesChinese
            && faceNamesJapanese == other.faceNamesJapanese
            && faceNamesEtc == other.faceNamesEtc
            && faceNamesSymbol == other.faceNamesSymbol
            && faceNamesUser == other.faceNamesUser
            && compatibleDocumentTarget == other.compatibleDocumentTarget
            && isCompatibilityDocument == other.isCompatibilityDocument
    }

    /// 이 표의 모든 모양 번호가 `other`에서도 같은 모양인가 — 모양 번호로 담은 캐시를 계속
    /// 써도 되는 조건이다. 실행 취소로 거둔 번호는 다음 편집이 다른 모양에 다시 쓴다.
    func isExtended(by other: HwpIndex) -> Bool {
        Self.agree(charShapes, other.charShapes, below: charShapes.count)
            && Self.agree(paraShapes, other.paraShapes, below: paraShapes.count)
    }

    private static func agree<Shape: Equatable>(
        _ shapes: [UInt32: Shape], _ others: [UInt32: Shape], below count: Int
    ) -> Bool {
        (0 ..< count).allSatisfy { id in
            let key = UInt32(id)
            return shapes[key] != nil && shapes[key] == others[key]
        }
    }
}
