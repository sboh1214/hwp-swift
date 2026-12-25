import HwpKit
import HwpKitCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// 문서 하나를 고치는 동안 호스트가 드는 상태 — 편집기와, 저장할 파일.
///
/// 라이브러리의 `HwpDocumentEditor`는 파일 바이트까지만 만든다. 어디에 쓸지, 저장하지 않은
/// 내용을 어떻게 물을지는 앱의 일이라 여기 모은다.
@MainActor
@Observable
final class EditorSession {
    /// 편집을 끝낸 뒤 할 일. 저장하지 않은 내용이 있으면 묻는 동안 `pendingExit`에 머문다.
    enum Exit {
        case showDocument
        case open(URL, isOwnedDropCopy: Bool)
    }

    let editor: HwpDocumentEditor
    /// 저장할 파일. 새 문서와 드롭 사본은 없다 — 처음 저장할 때 고른다.
    private(set) var fileURL: URL?
    /// 이 세션에서 저장한 파일. 편집을 끝내면 뷰어가 이것을 다시 연다.
    private(set) var savedURL: URL?
    private(set) var isSaving = false
    /// 저장 패널로 내보낼 파일. 패널이 닫힐 때까지 든다.
    private(set) var exportedFile: HwpEditorFile?
    var pendingExit: Exit?
    var errorMessage: String?
    private let name: String

    /// 파일의 보안 범위 접근은 편집하는 내내 열어 둔다 — 저장이 같은 자리에 쓴다.
    private var accessedURL: URL?

    init(newDocument format: HwpEditorFileFormat) throws {
        editor = try HwpDocumentEditor(newDocument: format)
        name = "새 문서"
    }

    /// 뷰어가 보여 주던 파일을 편집기로 연다.
    init(source: DocumentSource) async throws {
        let isAccessing = source.url.startAccessingSecurityScopedResource()
        do {
            editor = try await HwpDocumentLoader().loadEditor(from: source.url)
        } catch {
            if isAccessing {
                source.url.stopAccessingSecurityScopedResource()
            }
            throw error
        }
        name = source.url.deletingPathExtension().lastPathComponent
        fileURL = source.isOwnedDropCopy ? nil : source.url
        accessedURL = isAccessing ? source.url : nil
    }

    var contentType: UTType {
        switch editor.fileFormat {
        case .hwp: DropOpenSupport.hwpType
        case .hwpx: DropOpenSupport.hwpxType
        }
    }

    var suggestedFileName: String {
        "\(name).\(editor.fileFormat.fileExtension)"
    }

    /// 열었던 파일에 다시 쓴다. 저장했으면 true.
    func save() async -> Bool {
        guard let fileURL, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            try await editor.save(to: fileURL)
            savedURL = fileURL
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// 저장 패널에 넘길 파일을 만든다. 만들었으면 true.
    func prepareExport() async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            exportedFile = try await editor.fileForSaving()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// 저장 패널이 닫혔다. 그 자리에 썼으면 앞으로의 저장도 그 파일로 간다.
    func finishExport(_ result: Result<URL, any Error>) -> Bool {
        defer { exportedFile = nil }
        switch result {
        case let .success(url):
            guard let exportedFile else { return false }
            editor.markSaved(exportedFile)
            stopAccessing()
            accessedURL = url.startAccessingSecurityScopedResource() ? url : nil
            fileURL = url
            savedURL = url
            return true
        case let .failure(error):
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// 편집을 끝낸다. 저장하지 않은 내용은 버려진다.
    func close() {
        stopAccessing()
    }

    private func stopAccessing() {
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
    }
}

/// 화면의 문서를 읽어 온 파일.
struct DocumentSource {
    let url: URL
    /// 드롭이 만든 앱 소유 사본이면 true — 거기에 저장하면 사용자는 결과를 찾지 못한다.
    let isOwnedDropCopy: Bool
}

/// 편집기가 만든 파일을 `fileExporter`로 넘기는 래퍼.
struct EditedFileDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        [DropOpenSupport.hwpType, DropOpenSupport.hwpxType]
    }

    let data: Data

    init(file: HwpEditorFile) {
        data = file.data
    }

    init(configuration _: ReadConfiguration) throws {
        // 이 앱은 파일을 `HwpDocumentLoader`로 연다 (내보내기 전용).
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
