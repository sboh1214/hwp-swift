import Foundation

/// 편집기 화면이 편집기의 변화를 곧바로 받는 통로.
///
/// SwiftUI 관찰은 다음 갱신 주기에 한 번 오므로, 글자를 치는 즉시 캐럿과 쪽을 다시 그려야
/// 하는 네이티브 뷰는 이것을 쓴다.
@MainActor
package protocol HwpDocumentEditorObserver: AnyObject {
    /// 조판 결과가 바뀌었다. `document`는 이미 새 값이다.
    /// - Parameter changedPages: 내용이 바뀐 쪽 번호 (0부터)
    func editor(_ editor: HwpDocumentEditor, didUpdatePages changedPages: IndexSet)

    /// 캐럿이나 선택이 바뀌었다.
    func editorDidChangeSelection(_ editor: HwpDocumentEditor)

    /// 조합 중이던 글자를 편집기가 확정했다. 입력기에도 알려야 한다.
    func editorDidEndComposition(_ editor: HwpDocumentEditor)
}

/// 뷰를 붙들지 않는 관찰자 목록.
@MainActor
struct HwpEditorObserverList {
    private struct Entry {
        weak var observer: (any HwpDocumentEditorObserver)?
    }

    private var entries: [Entry] = []

    mutating func add(_ observer: any HwpDocumentEditorObserver) {
        remove(observer)
        entries.append(Entry(observer: observer))
    }

    mutating func remove(_ observer: any HwpDocumentEditorObserver) {
        entries.removeAll { $0.observer == nil || $0.observer === observer }
    }

    func forEach(_ body: (any HwpDocumentEditorObserver) -> Void) {
        for entry in entries {
            entry.observer.map(body)
        }
    }
}
