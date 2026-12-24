@testable import CoreHwp
import Foundation
import Nimble

/// 편집 엔진을 실제 저장본에 돌리는 시험이 함께 쓰는 재료와 검사.
enum EditableDocumentSupport {
    struct Sample {
        let id: String
        let format: HwpDocumentFormat
        let data: Data

        var name: String {
            "\(id).\(format)"
        }
    }

    /// 1,030쪽 문서. 여러 번 저장해 보는 시험에서는 따로 다룬다.
    static let largeDocument = "legacy-common-control-property"

    /// 열 수 있는 두 포맷의 픽스처 전부.
    static func samples(includingLarge: Bool = false) throws -> [Sample] {
        let binary = try FixtureLoader.loadAll().filter {
            $0.manifest.expectedError == nil
                && (includingLarge || $0.fixtureURL.lastPathComponent != largeDocument)
        }.map {
            try Sample(
                id: $0.fixtureURL.lastPathComponent, format: .hwp,
                data: Data(contentsOf: $0.documentURL)
            )
        }
        let package = try HwpxFixtureLoader.loadAll().filter {
            $0.manifest.expectedError == nil
        }.map {
            try Sample(
                id: $0.manifest.id, format: .hwpx, data: Data(contentsOf: $0.documentURL)
            )
        }
        return binary + package
    }

    /// 본문과 표 셀의 모든 문단 (문서 순서).
    static func paths(in document: HwpEditableDocument) -> [HwpEditPath] {
        var result: [HwpEditPath] = []
        func visit(_ path: HwpEditPath, _ paragraph: HwpParagraph) {
            result.append(path)
            for (slot, control) in (paragraph.ctrlHeaderArray ?? []).enumerated() {
                guard case let .table(table) = control else { continue }
                for (cell, value) in table.cellArray.enumerated() {
                    for (index, inner) in value.paragraphArray.enumerated() {
                        var next = path
                        next.steps.append(.init(control: slot, cell: cell, paragraph: index))
                        visit(next, inner)
                    }
                }
            }
        }
        for (section, value) in document.file.sectionArray.enumerated() {
            for (index, paragraph) in value.paragraph.enumerated() {
                visit(HwpEditPath(section: section, paragraph: index), paragraph)
            }
        }
        return result
    }

    /// 저장한 파일의 푼 내용. `.hwp`는 스트림, `.hwpx`는 ZIP 항목이다.
    static func parts(of data: Data, format: HwpDocumentFormat) throws -> [String: Data] {
        switch format {
        case .hwpx:
            return try HwpxEditingSupport.entries(of: data)
        case .hwp:
            let isCompressed = try HwpFile(fromData: data).fileHeader.fileProperty.isCompressed
            var parts: [String: Data] = [:]
            for (path, stored) in try CompoundFileSamples.streamsByOLEKit(data) {
                let name = path.joined(separator: "/")
                let isBody = path.first == "BodyText" || name == "DocInfo"
                parts[name] = isCompressed && isBody ? try HwpInflate.decompress(
                    stored, limit: HwpReadLimits.default.maxDecompressedStreamBytes
                ) : stored
            }
            return parts
        }
    }

    /// 저장한 파일이 편집 중인 문서와 같고, 포맷의 개수·순서 규칙을 지키는지 본다.
    static func checkSaved(_ document: HwpEditableDocument, _ name: String) throws {
        let data = try document.verifiedFileData()
        let file = try HwpFile(
            fromData: data, options: HwpLoadOptions(preserveRawPayload: false)
        )
        // 값을 그대로 넘기면 실패할 때 Nimble이 문서 전체를 문자열로 만든다.
        let hasSameBody = file.sectionArray.map(\.paragraph)
            == document.file.sectionArray.map(\.paragraph)
        expect(hasSameBody).to(beTrue(), description: "\(name) 본문")
        let hasSameShapes = file.docInfo.idMappings == document.file.docInfo.idMappings
        expect(hasSameShapes).to(beTrue(), description: "\(name) 모양 표")
        guard document.format == .hwp else {
            let entries = try HwpxArchive(data: data)
            expect(entries.entriesByName.keys.contains("mimetype")) == true
            return
        }
        let parts = try parts(of: data, format: .hwp)
        let docInfo = try unwrapped(parts["DocInfo"])
        let sections = try file.sectionArray.indices.map {
            try unwrapped(parts["BodyText/Section\($0)"])
        }
        expect(HwpDocumentIntegrity.violations(
            docInfo: docInfo, sections: sections, version: file.fileHeader.version
        ).map(\.description)).to(beEmpty(), description: name)
        guard file.fileHeader.fileProperty.isCompressed else { return }
        let stored = try CompoundFileSamples.streamsByOLEKit(data)
        for (path, plain) in [(["DocInfo"], docInfo)] + sections.enumerated().map({
            (["BodyText", "Section\($0.offset)"], $0.element)
        }) {
            let hasTail = try HwpCompressedStream.hasValidTail(unwrapped(stored[path]), plain: plain)
            expect(hasTail).to(beTrue(), description: "\(name) \(path) 꼬리")
        }
    }

    struct MissingValue: Error {}

    static func unwrapped<Value>(_ value: Value?) throws -> Value {
        guard let value else { throw MissingValue() }
        return value
    }
}

/// 실패를 재현할 수 있도록 씨앗을 고정한 난수.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        var value = state
        value ^= value >> 33
        value = value &* 0xFF51_AFD7_ED55_8CCD
        value ^= value >> 33
        return value
    }
}
