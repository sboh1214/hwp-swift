import CoreHwp
import Foundation
import HwpKit
import HwpKitCore
import Nimble
import XCTest

/// 두 포맷에 같은 검사를 돌리기 위한 문서 한 벌.
struct HwpEditorTestDocument {
    let format: HwpEditorFileFormat
    let url: URL

    static func pair(_ id: String, file: String = #file) -> [HwpEditorTestDocument] {
        [
            HwpEditorTestDocument(
                format: .hwp,
                url: FixtureRoot.url(from: file)
                    .appendingPathComponent(id).appendingPathComponent("document.hwp")
            ),
            HwpEditorTestDocument(
                format: .hwpx,
                url: FixtureRoot.url(from: file, subdirectory: "HwpxFixtures")
                    .appendingPathComponent(id).appendingPathComponent("document.hwpx")
            ),
        ]
    }
}

/// 편집 → 확인 → 실행 취소 → 다시 실행 → 저장 → 다시 열어 확인을 한 번에 돈다. **공개 API만** 쓴다.
@MainActor
enum HwpEditorRoundTrip {
    /// - Parameters:
    ///   - edit: 문서를 고치는 명령들
    ///   - verify: 고친 내용이 맞는지 본다. 편집한 편집기, 다시 실행한 편집기, 저장한 파일을 다시 연
    ///     편집기에서 똑같이 성립해야 한다.
    static func check(
        _ id: String, line: UInt = #line,
        edit: (HwpDocumentEditor) throws -> Void,
        verify: (HwpDocumentEditor) throws -> Void
    ) async throws {
        for document in HwpEditorTestDocument.pair(id) {
            let editor = try await HwpDocumentLoader().loadEditor(from: document.url)
            try await check(editor, format: document.format, line: line, edit: edit, verify: verify)
        }
    }

    static func check(
        _ editor: HwpDocumentEditor, format: HwpEditorFileFormat, line: UInt = #line,
        edit: (HwpDocumentEditor) throws -> Void,
        verify: (HwpDocumentEditor) throws -> Void
    ) async throws {
        let note = "\(format) (\(line)행)"
        expect(editor.readOnlyReason).to(beNil(), description: note)
        expect(editor.fileFormat).to(equal(format), description: note)
        let originalText = texts(of: editor)
        let originalFile = try await editor.fileForSaving()

        try edit(editor)
        editor.commitMarkedText()
        expect(editor.lastError).to(beNil(), description: note)
        expect(editor.hasUnsavedChanges).to(beTrue(), description: note)
        try verify(editor)
        let editedText = texts(of: editor)

        // 모두 되돌리면 원본과 바이트까지 같다.
        while editor.undo() {}
        expect(editor.canUndo).to(beFalse(), description: note)
        expect(editor.hasUnsavedChanges).to(beFalse(), description: note)
        expect(texts(of: editor)).to(equal(originalText), description: note)
        let restoredFile = try await editor.fileForSaving()
        expect(restoredFile.data == originalFile.data).to(beTrue(), description: note)

        while editor.redo() {}
        expect(editor.canRedo).to(beFalse(), description: note)
        expect(texts(of: editor)).to(equal(editedText), description: note)
        try verify(editor)

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("hwp-editor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("saved.\(format.fileExtension)")
        try await editor.save(to: url)
        expect(editor.hasUnsavedChanges).to(beFalse(), description: note)

        let reopened = try await HwpDocumentLoader().loadEditor(from: url)
        expect(reopened.fileFormat).to(equal(format), description: note)
        expect(reopened.readOnlyReason).to(beNil(), description: note)
        expect(texts(of: reopened)).to(equal(editedText), description: note)
        try verify(reopened)

        // 뷰어로도 열려 그려진다.
        let viewed = try await HwpDocumentLoader().load(from: url)
        expect(viewed.pages).toNot(beEmpty(), description: note)
        editor.undo()
        expect(editor.hasUnsavedChanges).to(beTrue(), description: note)
    }

    /// 본문과 표 셀을 문서 순서로 훑은 글.
    static func texts(of editor: HwpDocumentEditor) -> [String] {
        let whole = editor.documentSelection
        return [editor.text(in: whole) ?? ""]
            + paragraphs(of: editor).map { editor.text(of: $0) ?? "" }
    }

    /// 본문 문단의 주소.
    static func paragraphs(of editor: HwpDocumentEditor) -> [HwpParagraphPath] {
        var result: [HwpParagraphPath] = []
        var section = 0
        while true {
            var paragraph = 0
            while editor.text(of: path(section, paragraph)) != nil {
                result.append(path(section, paragraph))
                paragraph += 1
            }
            if paragraph == 0 {
                return result
            }
            section += 1
        }
    }

    static func path(_ section: Int, _ paragraph: Int) -> HwpParagraphPath {
        HwpParagraphPath(sectionIndex: section, paragraphIndex: paragraph)
    }
}

extension HwpDocumentEditor {
    /// 본문 첫 구역 `paragraph`번째 문단의 `offset`에 캐럿을 둔다.
    func placeCaret(_ paragraph: Int, _ offset: Int) {
        select(HwpEditorSelection(caret: position(paragraph, offset)))
    }

    func selectRange(_ start: (Int, Int), _ end: (Int, Int)) {
        select(HwpEditorSelection(
            anchor: position(start.0, start.1), focus: position(end.0, end.1)
        ))
    }

    func bodyText(_ paragraph: Int) -> String? {
        text(of: HwpEditorRoundTrip.path(0, paragraph))
    }

    private func position(_ paragraph: Int, _ offset: Int) -> HwpEditorPosition {
        HwpEditorPosition(paragraph: HwpEditorRoundTrip.path(0, paragraph), offset: offset)
    }
}
