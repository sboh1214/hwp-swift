/// 복사나 검색 결과에 이미 기여한 문단의 열쇠. 저장된 문단 번호는 흔히 겹치므로 캡션의 문단은 자리까지 견준다 —
/// 번호만 보면 반복 제목 행의 사본에서 같은 번호의 칸과 캡션이 서로를 지운다.
struct HwpContributedParagraph: Hashable {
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
