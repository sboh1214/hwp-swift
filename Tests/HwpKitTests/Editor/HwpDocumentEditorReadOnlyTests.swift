@testable import CoreHwp
import Foundation
import HwpKit
import HwpKitCore
import Nimble
import XCTest

/// 고치면 원본을 잃는 문서는 까닭을 알리고 읽기 전용으로 연다. 보기·선택·복사는 된다.
///
/// 손상된 파일을 만드는 데만 내부 API를 쓴다.
@MainActor
final class HwpDocumentEditorReadOnlyTests: XCTestCase {
    private func fixture(_ id: String, _ format: HwpEditorFileFormat) throws -> Data {
        let index = format == .hwp ? 0 : 1
        return try Data(contentsOf: HwpEditorTestDocument.pair(id)[index].url)
    }

    /// 둘째 구역의 내용만 깨뜨린 문서. 나머지 구역은 멀쩡하다.
    private func damaged(_ format: HwpEditorFileFormat) throws -> Data {
        let data = try fixture("multi-section", format)
        switch format {
        case .hwp:
            let path = ["BodyText", "Section1"]
            let container = try HwpCompoundFile(data: data)
            let section = try HwpInflate.decompress(container.streamData(at: path), limit: 1 << 20)
            return try container.replacing([
                path: HwpCompressedStream.encode(section.dropLast(section.count / 2)),
            ])
        case .hwpx:
            return try HwpxPackageWriter(data: data)
                .data(replacing: ["Contents/section1.xml": Data("<hs:sec".utf8)])
        }
    }

    private func expectReadOnly(
        _ editor: HwpDocumentEditor, _ reason: HwpEditorReadOnlyReason, line: UInt = #line
    ) async {
        let note = "\(line)행"
        expect(editor.readOnlyReason).to(equal(reason), description: note)
        expect(editor.isEditable).to(beFalse(), description: note)
        await editor.waitForLayout()
        expect(editor.document.pages).toNot(beEmpty(), description: note)
        editor.selectAll()
        let text = editor.copy()
        expect(text).toNot(beNil(), description: note)

        let commands: [(String, (HwpDocumentEditor) -> Bool)] = [
            ("입력", { $0.insertText("가") }),
            ("문단 나누기", { $0.insertParagraphBreak() }),
            ("지우기", { $0.deleteBackward() }),
            ("조합", { $0.setMarkedText("가") }),
            ("잘라내기", { $0.cut() != nil }),
            ("굵게", { $0.toggleBold() }),
            ("정렬", { $0.setAlignment(.center) }),
        ]
        for (name, command) in commands {
            editor.lastError = nil
            expect(command(editor)).to(beFalse(), description: "\(note) \(name)")
            expect(editor.lastError).to(equal(.readOnly(reason)), description: "\(note) \(name)")
        }
        expect(editor.hasUnsavedChanges).to(beFalse(), description: note)
        expect(editor.canUndo).to(beFalse(), description: note)
        editor.selectAll()
        expect(editor.copy()).to(equal(text), description: note)
    }

    func testDocumentWithDisplayText() async throws {
        let url = HwpEditorTestDocument.pair("track-changes")[0].url
        let editor = try await HwpDocumentLoader().loadEditor(from: url)
        await expectReadOnly(editor, .containsDisplayText)
    }

    func testDamagedDocuments() async throws {
        for format in [HwpEditorFileFormat.hwp, .hwpx] {
            let editor = try await HwpDocumentLoader().loadEditor(from: damaged(format))
            expect(editor.fileFormat) == format
            await expectReadOnly(editor, .recoveredFromDamage)
            // 읽을 수 있는 구역의 글은 보인다.
            let intact = try await HwpDocumentLoader().loadEditor(from: fixture("multi-section", format))
            let first = HwpParagraphPath(sectionIndex: 0, paragraphIndex: 0)
            expect(editor.text(of: first)) == intact.text(of: first)
        }
    }

    /// 뷰어도 열지 못하는 파일은 편집기도 같은 오류로 거절한다.
    func testUnreadableFilesFailLikeTheViewer() async {
        let loader = HwpDocumentLoader()
        let encrypted = HwpEditorTestDocument.pair("문서암호설정-보안수준높음")[0].url
        await expect { try await loader.loadEditor(from: encrypted) }.to(throwError { error in
            guard case HwpDocumentLoadError.unsupportedDocument(.encryptedDocument) = error else {
                return fail("\(error)")
            }
        })
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("hwp-editor-missing-\(UUID().uuidString).hwp")
        await expect { try await loader.loadEditor(from: missing) }
            .to(throwError(errorType: HwpDocumentLoadError.self))
        await expect { try await loader.loadEditor(from: Data("문서가 아니다".utf8)) }
            .to(throwError(errorType: HwpDocumentLoadError.self))
    }

    func testReasonsAndErrorsExplainThemselves() {
        let reasons: [HwpEditorReadOnlyReason] = [
            .containsDisplayText, .containsTrackedChanges, .recoveredFromDamage,
            .unsupportedStructure("전자 서명"),
        ]
        expect(Set(reasons.map(\.description)).count) == reasons.count
        for reason in reasons {
            let error = HwpEditorError.readOnly(reason)
            expect(error.description).to(contain(reason.description))
            expect(error.localizedDescription) == error.description
        }
        expect(HwpEditorError.cannotEdit("까닭").description).to(contain("까닭"))
        expect(HwpEditorError.cannotSave("까닭").description).to(contain("까닭"))
    }
}
