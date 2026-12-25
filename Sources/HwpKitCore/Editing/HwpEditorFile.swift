import Foundation

/// 저장할 파일의 내용으로, `HwpDocumentEditor.fileForSaving()`이 만든다.
///
/// 호스트가 직접 쓰는 경우(`fileExporter` 등) 쓰기에 성공한 뒤 이 값을 `markSaved(_:)`에
/// 넘긴다. 어느 시점의 내용인지 함께 들고 있어, 쓰는 동안 더 입력한 내용은 저장되지 않은
/// 것으로 남는다.
public struct HwpEditorFile: Sendable {
    /// 원본과 같은 포맷의 파일 바이트.
    public let data: Data
    public let fileFormat: HwpEditorFileFormat
    let state: Int
}
