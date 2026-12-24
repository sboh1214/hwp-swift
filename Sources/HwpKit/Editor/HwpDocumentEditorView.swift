import HwpKitCore
import HwpKitNative
import SwiftUI

/// `HwpDocumentEditor`의 문서를 보여 주고 화면에서 바로 고치게 하는 SwiftUI 뷰.
///
/// 글자 입력(한글 조합 포함)·캐럿·선택·잘라내기·복사·붙여넣기·실행 취소를 내장한다. 서식 버튼은
/// 같은 편집기를 넘긴 `HwpEditorToolbar`가 맡고, 파일을 고르고 저장하는 일은 호스트 앱이 맡는다.
///
/// ```swift
/// VStack(spacing: 0) {
///     HwpEditorToolbar(editor: editor)
///     HwpDocumentEditorView(editor: editor)
/// }
/// ```
///
/// 읽기 전용으로 열린 문서면 그 까닭을 위에 알리고 `HwpDocumentView`처럼 보기·선택·복사만 한다.
/// 거절된 명령(`HwpDocumentEditor.lastError`)도 같은 자리에 알린다.
public struct HwpDocumentEditorView: View {
    private let editor: HwpDocumentEditor
    private let zoomScale: Binding<CGFloat>?
    private let fitZoom: Binding<HwpZoomFit?>?
    private let currentPage: Binding<Int>?

    /// - Parameters:
    ///   - editor: 호스트가 들고 있는 편집기. 다른 편집기로 바꾸면 화면을 새로 만든다.
    ///   - zoomScale: 배율. 핀치로 바꾼 값도 돌아온다.
    ///   - fitZoom: 배율을 뷰포트에 맞추는 원샷 명령. `HwpDocumentView`와 같다.
    ///   - currentPage: 1부터 세는 지금 쪽. 다른 값을 넣으면 그 쪽으로 스크롤한다.
    public init(
        editor: HwpDocumentEditor,
        zoomScale: Binding<CGFloat>? = nil,
        fitZoom: Binding<HwpZoomFit?>? = nil,
        currentPage: Binding<Int>? = nil
    ) {
        self.editor = editor
        self.zoomScale = zoomScale
        self.fitZoom = fitZoom
        self.currentPage = currentPage
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let reason = editor.readOnlyReason {
                HwpEditorNotice(systemImage: "lock", text: Self.readOnlyText(for: reason))
            }
            if let error = editor.lastError {
                HwpEditorNotice(
                    systemImage: "exclamationmark.triangle", text: error.description
                ) {
                    editor.lastError = nil
                }
            }
            HwpEditorViewWrapper(
                editor: editor,
                bindings: HwpEditorViewBindings(
                    zoomScale: zoomScale, fitZoom: fitZoom, currentPage: currentPage,
                    pageCount: editor.document.pages.count,
                    isComplete: editor.document.metadata.isComplete
                )
            )
            // 네이티브 뷰는 편집기 하나에 묶인다. 호스트가 다른 편집기로 바꾸면 새로 만든다.
            .id(ObjectIdentifier(editor))
        }
    }

    static func readOnlyText(for reason: HwpEditorReadOnlyReason) -> String {
        "읽기 전용 — \(reason.description)"
    }
}

/// 문서 위에 한 줄로 알리는 띠.
struct HwpEditorNotice: View {
    let systemImage: String
    let text: String
    var onClose: (() -> Void)?

    var closeAccessibilityLabel: String {
        "알림 닫기"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
                Text(verbatim: text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(closeAccessibilityLabel)
                }
            }
            .font(.callout)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.regularMaterial)
            Divider()
        }
    }
}
