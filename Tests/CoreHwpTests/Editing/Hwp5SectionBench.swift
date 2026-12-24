@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 픽스처 구역 하나를 편집하고, 고칠 때마다 검사기와 로더로 결과를 확인하는 작업대.
struct Hwp5SectionBench {
    let codec: Hwp5ParagraphCodec
    let counts: HwpDocumentIntegrity.ReferenceCounts
    var source: HwpSectionSource

    init(_ id: String, section: Int = 0) throws {
        let streams = try Hwp5FixtureStreams.load(id)
        try self.init(streams, stream: streams.sections[section])
    }

    init(_ streams: Hwp5FixtureStreams, stream: Data) throws {
        codec = Hwp5ParagraphCodec(version: streams.version)
        counts = try XCTUnwrap(HwpDocumentIntegrity.referenceCounts(of: streams.docInfo))
        source = try HwpRecordScanner.section(of: stream)
    }

    func content(_ paragraph: Int) throws -> HwpParagraphContent {
        try codec.content(of: source.paragraphs[paragraph])
    }

    /// 문단 하나를 `contents`로 바꾼다. 마지막 문단 표시는 목록 자리대로 맞춘다.
    mutating func replace(_ paragraph: Int, with contents: [HwpParagraphContent]) throws {
        let isLast = paragraph == source.paragraphs.count - 1
        let bytes = try contents.enumerated().map { index, content in
            try codec.markingLast(
                isLast && index == contents.count - 1, in: codec.source(of: content)
            )
        }
        source.paragraphs.replaceSubrange(paragraph ... paragraph, with: bytes)
    }

    @discardableResult
    mutating func edit(
        _ paragraph: Int, _ change: (inout HwpParagraphContent) throws -> Void
    ) throws -> HwpParagraphContent {
        var content = try content(paragraph)
        try change(&content)
        try replace(paragraph, with: [content])
        return content
    }

    /// 검사기 위반 0건 + 다시 읽기 성공 + 모든 문단이 다시 편집 가능해야 한다.
    @discardableResult
    func verify(file: FileString = #filePath, line: UInt = #line) throws -> HwpSection {
        let report = HwpDocumentIntegrity.check(
            section: source.data, at: 0, version: codec.version, counts: counts
        )
        expect(file: file, line: line, report.violations).to(beEmpty())
        let section = try HwpSection.load(source.data, codec.version, options: codec.options)
        expect(file: file, line: line, section.paragraph.count) == source.paragraphs.count
        for bytes in source.paragraphs {
            _ = try codec.content(of: bytes)
        }
        return section
    }

    /// 첫 표의 (문단, 컨트롤) 자리
    func firstTable() throws -> (paragraph: Int, control: Int, table: HwpTable) {
        for (index, bytes) in source.paragraphs.enumerated() {
            let model = try codec.model(of: bytes, isLast: false)
            for (control, ctrl) in (model.ctrlHeaderArray ?? []).enumerated() {
                if case let .table(table) = ctrl {
                    return (index, control, table)
                }
            }
        }
        throw HwpError.recordDoesNotExist(tag: HwpSectionTag.table.rawValue)
    }
}
