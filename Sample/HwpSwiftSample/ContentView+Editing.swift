import HwpKit
import HwpKitCore
import SwiftUI

/// 보기와 편집을 오가는 흐름. 편집 중의 상태는 `EditorSession`이, 화면은 `EditorScreen`이 맡는다.
extension ContentView {
    func createDocument(_ format: HwpEditorFileFormat) {
        do {
            session = try EditorSession(newDocument: format)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 보고 있는 파일을 편집기로 다시 연다. 뷰어의 문서는 원본 바이트를 들지 않아 이어 쓸 수 없다.
    func startEditing() {
        guard let documentSource, !isOpeningEditor else { return }
        isOpeningEditor = true
        let generation = loadGeneration
        Task {
            defer { isOpeningEditor = false }
            do {
                let opened = try await EditorSession(source: documentSource)
                // 여는 사이 다른 문서로 바뀌었으면 버린다.
                guard generation == loadGeneration, session == nil else {
                    opened.close()
                    return
                }
                session = opened
            } catch {
                editingError = error.localizedDescription
            }
        }
    }

    /// 편집을 끝내고 다음 화면으로 간다. 저장 여부는 이미 물었다.
    func endEditing(_ exit: EditorSession.Exit) {
        guard let ended = session else { return }
        ended.close()
        session = nil
        switch exit {
        case .showDocument:
            // 저장한 적이 있으면 그 파일을 다시 읽는다. 없으면 고치기 전 화면이 그대로 맞다.
            if let savedURL = ended.savedURL {
                loadDocument(from: savedURL)
            }
        case let .open(url, isOwnedDropCopy):
            loadDocument(from: url, isOwnedDropCopy: isOwnedDropCopy)
        }
    }

    /// 편집 중에 다른 파일을 열려 하면 저장할지부터 묻는다. 여기서 맡았으면 true.
    func deferOpeningToEditor(_ url: URL, isOwnedDropCopy: Bool) -> Bool {
        guard let session else { return false }
        let exit = EditorSession.Exit.open(url, isOwnedDropCopy: isOwnedDropCopy)
        if session.editor.hasUnsavedChanges {
            // 묻는 사이 밀려나거나 취소된 드롭 사본은 다음 실행의 잔해 청소가 거둔다.
            session.pendingExit = exit
        } else {
            endEditing(exit)
        }
        return true
    }
}
