import HwpKit
import HwpKitCore
import SwiftUI

/// 편집 화면 — 라이브러리의 `HwpDocumentEditorView`와 `HwpEditorToolbar`에 저장·닫기를 더한다.
///
/// 저장 패널과 "저장할까요?"는 라이브러리가 내지 않는다. 앱마다 문서를 두는 곳이 다르기 때문이다.
struct EditorScreen: View {
    @Bindable var session: EditorSession
    /// 저장 여부를 물었고 이제 떠나도 된다.
    let onExit: (EditorSession.Exit) -> Void

    @State private var zoomScale: CGFloat = 1
    @State private var fitZoom: HwpZoomFit?
    @State private var currentPage = 1
    @State private var showsSavePanel = false
    /// 저장 패널이 닫힌 뒤 떠날 곳. 저장을 취소하면 남는다.
    @State private var exitAfterExport: EditorSession.Exit?

    private var editor: HwpDocumentEditor {
        session.editor
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
                documentBar
            #else
                // `HwpDocumentToolbar`는 `HStack`이라 iPhone 폭에서는 옆으로 넘겨 본다.
                ScrollView(.horizontal, showsIndicators: false) {
                    documentBar
                }
                .fixedSize(horizontal: false, vertical: true)
            #endif
            HwpEditorToolbar(editor: editor)
            HwpDocumentEditorView(
                editor: editor, zoomScale: $zoomScale, fitZoom: $fitZoom,
                currentPage: $currentPage
            )
        }
        .fileExporter(
            isPresented: $showsSavePanel,
            document: session.exportedFile.map(EditedFileDocument.init(file:)),
            contentType: session.contentType,
            defaultFilename: session.suggestedFileName
        ) { result in
            let exit = exitAfterExport
            exitAfterExport = nil
            if session.finishExport(result), let exit {
                leave(exit)
            }
        }
        .confirmationDialog(
            "저장하지 않은 변경이 있습니다",
            isPresented: presence(of: $session.pendingExit),
            titleVisibility: .visible,
            presenting: session.pendingExit
        ) { exit in
            Button("저장") { save(then: exit) }
            Button("저장 안 함", role: .destructive) { onExit(exit) }
            Button("취소", role: .cancel) {}
        }
        .alert("저장하지 못했습니다", isPresented: presence(of: $session.errorMessage)) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(session.errorMessage ?? "")
        }
    }

    private var documentBar: some View {
        HwpDocumentToolbar {
            Button("완료") {
                if editor.hasUnsavedChanges {
                    session.pendingExit = .showDocument
                } else {
                    onExit(.showDocument)
                }
            }
            .buttonStyle(.bordered)

            Button("저장") { save(then: nil) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(!editor.hasUnsavedChanges || session.isSaving)

            Button("다른 이름으로 저장…") { export(then: nil) }
                .buttonStyle(.bordered)
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(session.isSaving)

            if editor.hasUnsavedChanges {
                Text("저장 안 됨")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider().frame(height: 20)

            HwpPageNavigator(
                currentPage: $currentPage, totalPages: max(editor.document.pages.count, 1)
            )

            Spacer()

            HwpZoomControls(zoomScale: $zoomScale, fitZoom: $fitZoom)
        }
    }

    private func save(then exit: EditorSession.Exit?) {
        guard session.fileURL != nil else {
            export(then: exit)
            return
        }
        Task {
            if await session.save(), let exit {
                leave(exit)
            }
        }
    }

    /// 저장하는 동안에도 편집할 수 있으므로, 그사이 고친 것이 있으면 그것까지 저장하고 떠난다.
    private func leave(_ exit: EditorSession.Exit) {
        if editor.hasUnsavedChanges {
            save(then: exit)
        } else {
            onExit(exit)
        }
    }

    private func export(then exit: EditorSession.Exit?) {
        Task {
            guard await session.prepareExport() else { return }
            exitAfterExport = exit
            showsSavePanel = true
        }
    }

    private func presence(of value: Binding<(some Any)?>) -> Binding<Bool> {
        Binding(
            get: { value.wrappedValue != nil },
            set: { isPresented in
                if !isPresented {
                    value.wrappedValue = nil
                }
            }
        )
    }
}
