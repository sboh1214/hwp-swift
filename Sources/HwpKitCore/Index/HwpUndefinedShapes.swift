import CoreHwp
import Foundation

/// 문서가 쓰지만 모양 표에 없는 번호.
///
/// 손상된 문서의 그런 글자는 기본 모양으로 그려진다. 그런데 편집이 더하는 모양은 표의 다음 번호를
/// 받으므로, 바로 그 번호를 쓰던 문단은 고치지 않아도 모습이 달라진다. 실행 취소로 거둘 때도
/// 마찬가지다.
struct HwpUndefinedShapes {
    /// 번호는 0부터 이어지므로 가장 작은 것만 알면 표가 자랄 때 뜻이 생기는지 안다.
    private var charShape: UInt32?
    private var paraShape: UInt32?

    /// 문서를 열 때의 구역과 표로 만든다. 편집은 표에 있는 번호만 쓴다.
    init(in sections: [CoreHwp.HwpSection], index: HwpIndex) {
        for paragraph in sections.lazy.flatMap(\.paragraph) {
            collect(paragraph, index: index)
        }
        for format in index.numberings.values.lazy.flatMap({
            $0.formatArray + ($0.extendedFormatArray ?? [])
        }) {
            // 음수는 "문단을 따른다"는 뜻이다.
            if let id = format.paraHeadInfo.map(\.charShapeId), id >= 0 {
                note(charShape: UInt32(id), index: index)
            }
        }
        for style in index.styles.values
            where style.styelEnglishName == HwpPageChromeBuilder.pageNumberStyleEnglishName
        {
            note(charShape: UInt32(style.charShapeId), index: index)
        }
    }

    /// 표를 `old`에서 `new`로 바꾸면 고치지 않은 글자의 모습이 달라질 수 있는가.
    func areRedefined(from old: HwpIndex, to new: HwpIndex) -> Bool {
        if let charShape, charShape < max(old.charShapes.count, new.charShapes.count),
           old.charShapes != new.charShapes
        {
            return true
        }
        guard let paraShape else { return false }
        return paraShape < max(old.paraShapes.count, new.paraShapes.count)
            && old.paraShapes != new.paraShapes
    }

    private mutating func note(charShape id: UInt32, index: HwpIndex) {
        if index.charShapes[id] == nil {
            charShape = min(charShape ?? id, id)
        }
    }

    /// 컨테이너와 메모 안까지 내려간다. 깊이는 파서의 중첩 한도로 묶여 있다.
    private mutating func collect(_ paragraph: CoreHwp.HwpParagraph, index: HwpIndex) {
        for id in paragraph.paraCharShape.shapeId {
            note(charShape: id, index: index)
        }
        let id = UInt32(paragraph.paraHeader.paraShapeId)
        if index.paraShapes[id] == nil {
            paraShape = min(paraShape ?? id, id)
        }
        for control in paragraph.ctrlHeaderArray ?? [] {
            for (child, _) in HwpPaginator.childParagraphSequence(of: control) {
                collect(child, index: index)
            }
        }
        for memo in (paragraph.memoParagraphGroups ?? []).joined() {
            collect(memo, index: index)
        }
    }
}
