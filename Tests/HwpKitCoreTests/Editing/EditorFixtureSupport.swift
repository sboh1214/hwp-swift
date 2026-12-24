@testable import CoreHwp
import Foundation
@testable import HwpKitCore

/// 편집기 대응표·캐럿 스위트가 함께 쓰는 픽스처 순회와 조판.
enum EditorFixture {
    struct Source {
        let id: String
        let file: HwpFile
    }

    /// 조판 한 벌과 그 조회기.
    struct Laid {
        let id: String
        let sections: [HwpSection]
        let index: HwpIndex
        let numbering: HwpParagraphNumbering
        let geometry: HwpSelectionGeometry
        let locator: HwpEditorTextLocator

        var document: HwpDocument {
            geometry.document
        }

        /// 편집할 수 있는 문단의 경로 전부 (본문 + 표 셀, 모델 순서).
        func editablePaths() -> [HwpEditPath] {
            sections.indices.flatMap { section in
                sections[section].paragraph.indices.flatMap { paragraph in
                    Self.paths(
                        in: sections[section].paragraph[paragraph],
                        at: HwpEditPath(section: section, paragraph: paragraph)
                    )
                }
            }
        }

        private static func paths(
            in paragraph: HwpParagraph, at path: HwpEditPath
        ) -> [HwpEditPath] {
            var result = [path]
            for (control, header) in (paragraph.ctrlHeaderArray ?? []).enumerated() {
                guard case let .table(table) = header else { continue }
                for (cell, contents) in table.cellArray.enumerated() {
                    for (child, childParagraph) in contents.paragraphArray.enumerated() {
                        var childPath = path
                        childPath.steps.append(
                            .init(control: control, cell: cell, paragraph: child)
                        )
                        result += paths(in: childParagraph, at: childPath)
                    }
                }
            }
            return result
        }
    }

    /// 1,030쪽 문서 — 느려서 이름을 대고 부르는 테스트만 연다.
    static let largeFixtureId = "legacy-common-control-property"
    /// FileHeader에서 거부되는 픽스처 (암호 2종·배포용·DRM).
    static let unreadableIds: Set<String> = [
        "drm-unsupported-derived", "배포용문서",
        "문서암호설정-보안수준높음", "문서암호설정-보안수준보통",
    ]

    private static func root(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CoreHwpTests/\(name)")
    }

    static func hwp(_ id: String) throws -> Source {
        let path = root("Fixtures").appendingPathComponent("\(id)/document.hwp").path
        return try Source(id: id, file: HwpFile(fromPath: path))
    }

    static func hwpx(_ id: String) throws -> Source {
        let path = root("HwpxFixtures").appendingPathComponent("\(id)/document.hwpx").path
        return try Source(id: "\(id).hwpx", file: HwpFile(fromPath: path))
    }

    /// 두 포맷의 픽스처 전부 — 큰 문서와 열 수 없는 문서만 뺀다.
    static func all() throws -> [Source] {
        let hwpIds = try ids(in: "Fixtures", document: "document.hwp")
            .filter { $0 != largeFixtureId && !unreadableIds.contains($0) }
        let hwpxIds = try ids(in: "HwpxFixtures", document: "document.hwpx")
        return try hwpIds.map(hwp) + hwpxIds.map(hwpx)
    }

    private static func ids(in rootName: String, document: String) throws -> [String] {
        let root = root(rootName)
        return try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter {
                FileManager.default.fileExists(
                    atPath: root.appendingPathComponent("\($0)/\(document)").path
                )
            }
            .sorted()
    }

    /// 설치 글꼴과 무관하게 조판한다 — 좌표를 보는 단언이 기기마다 갈리지 않는다.
    static func lay(_ source: Source) async throws -> Laid {
        try await lay(
            sections: source.file.displaySectionArray, index: HwpIndex(from: source.file),
            id: source.id
        )
    }

    static func lay(
        sections: [HwpSection], index: HwpIndex, id: String = "synthetic"
    ) async throws -> Laid {
        let paginator = HwpPaginator(
            sections: sections, index: index, fontResolver: .testDeterministic
        )
        var pages: [HwpPage] = []
        while let page = try await paginator.page(at: pages.count) {
            pages.append(page)
        }
        let geometry = HwpSelectionGeometry(document: HwpDocument(
            pages: pages, metadata: HwpDocumentMetadata(pageCount: pages.count),
            unsupportedElements: []
        ))
        let numbering = paginator.paragraphNumbering
        return Laid(
            id: id, sections: sections, index: index, numbering: numbering, geometry: geometry,
            locator: HwpEditorTextLocator(
                geometry: geometry, sections: sections, index: index,
                fontResolver: .testDeterministic, numbering: numbering
            )
        )
    }

    /// 모든 컨테이너 안 문단까지 경로와 함께 걷는다 — 조판의 자식 서수를 그대로 쓴다.
    static func forEachParagraph(
        in sections: [HwpSection], _ body: (HwpParagraph, HwpParagraphPath) -> Void
    ) {
        func walk(_ paragraph: HwpParagraph, _ path: HwpParagraphPath) {
            body(paragraph, path)
            for (control, header) in (paragraph.ctrlHeaderArray ?? []).enumerated() {
                let children = HwpPaginator.childParagraphs(of: header)
                for (child, entry) in children.enumerated() {
                    walk(entry.0, path.appending(controlIndex: control, childIndex: child))
                }
            }
        }
        for (sectionIndex, section) in sections.enumerated() {
            for (paragraphIndex, paragraph) in section.paragraph.enumerated() {
                walk(paragraph, HwpParagraphPath(
                    sectionIndex: sectionIndex, paragraphIndex: paragraphIndex
                ))
            }
        }
    }
}
