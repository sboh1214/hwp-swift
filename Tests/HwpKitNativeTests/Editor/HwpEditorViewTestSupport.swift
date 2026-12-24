import CoreHwp
import Foundation
import HwpKitCore
@testable import HwpKitNative

enum HwpEditorFixture {
    static func data(_ id: String, isHwpx: Bool = false, file: String = #file) throws -> Data {
        var url = URL(fileURLWithPath: file).deletingLastPathComponent()
        while url.lastPathComponent != "Tests", url.path != "/" {
            url.deleteLastPathComponent()
        }
        url.appendPathComponent("CoreHwpTests")
        url.appendPathComponent(isHwpx ? "HwpxFixtures" : "Fixtures")
        url.appendPathComponent(id)
        return try Data(contentsOf: url.appendingPathComponent(
            isHwpx ? "document.hwpx" : "document.hwp"
        ))
    }

    /// 조판까지 끝난 편집기. 설치된 글꼴과 무관하게 같은 자리가 나온다.
    @MainActor
    static func editor(_ id: String, isHwpx: Bool = false) async throws -> HwpDocumentEditor {
        let editor = try await HwpDocumentEditor.open(
            data(id, isHwpx: isHwpx), fontResolver: .testDeterministic
        )
        await editor.waitForLayout()
        return editor
    }

    static func path(_ paragraph: Int) -> HwpParagraphPath {
        HwpParagraphPath(sectionIndex: 0, paragraphIndex: paragraph)
    }
}

extension HwpDocumentEditor {
    func placeCaret(_ paragraph: Int, _ offset: Int) {
        select(HwpEditorSelection(caret: HwpEditorPosition(
            paragraph: HwpEditorFixture.path(paragraph), offset: offset
        )))
    }

    func selectRange(_ start: (Int, Int), _ end: (Int, Int)) {
        select(HwpEditorSelection(
            anchor: .init(paragraph: HwpEditorFixture.path(start.0), offset: start.1),
            focus: .init(paragraph: HwpEditorFixture.path(end.0), offset: end.1)
        ))
    }

    /// 글자가 아닌 첫 개체를 고른다. 지우기는 개체를 만나면 먼저 고른다.
    func selectFirstObject() -> Bool {
        moveCaret(.documentStart)
        for _ in 0 ..< 500 {
            if !deleteForward() {
                return !selection.isCaret
            }
            undo()
            moveCaret(.characterForward)
        }
        return false
    }

    func bodyText(_ paragraph: Int) -> String? {
        text(of: HwpEditorFixture.path(paragraph))
    }
}
