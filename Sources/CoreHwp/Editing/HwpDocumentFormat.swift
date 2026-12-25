import Foundation

/// 문서 파일 포맷으로, 편집기가 어떤 포맷으로 저장하는지 나타낸다.
///
/// 편집기는 포맷을 바꿔 저장하지 않으므로 이 값은 연 문서의 포맷과 항상 같다.
/// 확장자가 아니라 파일의 선두 바이트로 판정한다.
package enum HwpDocumentFormat: String, HwpPrimitive, CaseIterable {
    /// 한글 5.0 바이너리 문서 (OLE compound document)
    case hwp
    /// 개방형 문서 (OWPML — ZIP + XML)
    case hwpx

    /// 저장할 때 쓰는 파일 확장자 (점 없음).
    package var fileExtension: String {
        rawValue
    }
}
