#if os(iOS)
    import HwpKitCore
    import UIKit

    /// 시스템의 실행 취소를 편집기의 것으로 잇는다. 되돌릴 것은 편집기만 알고, 여기에는 아무것도
    /// 쌓지 않는다.
    final class HwpEditorUndoManager: UndoManager {
        private weak var editor: HwpDocumentEditor?

        init(editor: HwpDocumentEditor) {
            self.editor = editor
            super.init()
        }

        override var canUndo: Bool {
            MainActor.assumeIsolated { editor?.canUndo ?? false }
        }

        override var canRedo: Bool {
            MainActor.assumeIsolated { editor?.canRedo ?? false }
        }

        override func undo() {
            MainActor.assumeIsolated { _ = editor?.undo() }
        }

        override func redo() {
            MainActor.assumeIsolated { _ = editor?.redo() }
        }
    }
#endif
