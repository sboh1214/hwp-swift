/// 글이 나온 문단을 가리는 열쇠. 반복 제목 행의 사본에서 이미 나온 문단을 거를 때 쓴다.
///
/// 저장된 문단 번호는 흔히 겹치므로 캡션의 문단은 문서 안의 자리까지 견준다. 번호만 보면 같은 번호의 칸과 캡션이
/// 서로를 지운다. 값은 같은지만 견준다. ``HwpSearchMatch``를 새로 만들 때 원래 매치의
/// ``HwpSearchMatch/paragraphKey``를 넘기면 같은 문단으로 다룬다.
public struct HwpTextParagraphKey: Sendable, Hashable {
    let paragraphId: UInt32
    var isInCaption = false
    var captionPath: HwpParagraphPath?

    init(paragraphId: UInt32) {
        self.paragraphId = paragraphId
    }

    init?(_ unit: HwpTextUnit) {
        guard let paragraphId = unit.paragraphId else { return nil }
        self.paragraphId = paragraphId
        isInCaption = unit.isInCaption
        captionPath = unit.isInCaption ? unit.paragraphPath : nil
    }
}
