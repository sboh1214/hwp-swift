@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 편집 엔진을 두 포맷의 실제 저장본 전부에 돌린다.
final class HwpEditableDocumentFixtureTests: XCTestCase {
    private typealias Support = EditableDocumentSupport

    /// 편집하지 않은 저장도 컨테이너를 다시 쓴다. `.hwpx`는 바이트까지, `.hwp`는 푼 스트림까지
    /// 원본과 같아야 한다.
    func testSavingWithoutEditsKeepsEveryFixture() throws {
        let samples = try Support.samples(includingLarge: true)
        expect(samples.filter { $0.format == .hwp }.count) >= 60
        expect(samples.filter { $0.format == .hwpx }.count) >= 41
        for sample in samples {
            let document = try HwpEditableDocument(data: sample.data)
            let saved = try document.fileData()
            if sample.format == .hwpx {
                expect(saved == sample.data).to(beTrue(), description: sample.name)
            } else {
                let isSame = try CompoundFileSamples.streamsByOLEKit(saved)
                    == CompoundFileSamples.streamsByOLEKit(sample.data)
                expect(isSame).to(beTrue(), description: sample.name)
            }
        }
    }

    func testOnlyDocumentsThatWouldLoseContentAreReadOnly() throws {
        for sample in try Support.samples() {
            let document = try HwpEditableDocument(data: sample.data)
            let hasViewText = sample.format == .hwp && !document.file.viewSectionArray.isEmpty
            expect(document.readOnlyReason == nil)
                .to(equal(!hasViewText), description: "\(sample.name) \(document.readOnlyReason?.description ?? "")")
        }
    }

    /// 다른 도구가 들여 써서 저장한 `.hwpx`도 고칠 수 있고, 고치지 않은 문단은 그대로 남는다.
    func testIndentedPackagesAreEditable() throws {
        let tags = [
            "<hp:p ", "</hp:p>", "<hp:run ", "</hp:run>", "<hp:linesegarray>", "<hp:tr>", "<hp:tc ",
            "<hp:subList ", "</hp:subList>", "<hh:charPr ", "</hh:charPr>", "</hh:charProperties>",
        ]
        for id in ["noori", "footnote-endnote", "table-cell-spacing"] {
            let original = try HwpxEditingSupport.document(id)
            var changes: [String: Data] = [:]
            for (name, content) in try HwpxEditingSupport.entries(of: original)
                where name.hasPrefix("Contents/") && name.hasSuffix(".xml")
            {
                changes[name] = Data(tags.reduce(HwpxEditingSupport.string(content)) {
                    $0.replacingOccurrences(of: $1, with: "\n  " + $1)
                }.utf8)
            }
            let data = try HwpxPackageWriter(data: original).data(replacing: changes)
            var document = try HwpEditableDocument(data: data)
            expect(document.readOnlyReason).to(beNil(), description: id)
            let paths = Support.paths(in: document)
            for path in paths {
                let end = HwpEditPosition(path: path, offset: document.length(of: path))
                _ = try document.replace(
                    HwpEditRange(start: end, end: end), with: "\u{FEFF}끝",
                    applying: HwpCharShapeChange(isBold: true)
                )
            }
            try Support.checkSaved(document, id)
            let untouched = try HwpEditableDocument(data: data)
            for path in paths {
                let before = try Support.unwrapped(untouched.paragraph(at: path))
                let after = try Support.unwrapped(document.paragraph(at: path))
                expect(HwpxEditingSupport.text(of: after)).to(
                    equal(HwpxEditingSupport.text(of: before) + "끝"), description: "\(id) \(path)"
                )
            }
        }
    }

    /// 글자 하나를 넣으면 그 구역만 바뀐다. 구역 안에서도 고친 문단 앞은 그대로다.
    func testAnEditChangesOnlyItsOwnSection() throws {
        for sample in try Support.samples() {
            var document = try HwpEditableDocument(data: sample.data)
            guard document.readOnlyReason == nil else { continue }
            let last = document.file.sectionArray[0].paragraph.count - 1
            let path = HwpEditPath(section: 0, paragraph: last)
            _ = try document.replace(
                HwpEditRange(caret: .init(path: path, offset: document.endOffset(of: path))),
                with: "끝"
            )
            let saved = try Support.parts(of: document.verifiedFileData(), format: sample.format)
            let original = try Support.parts(of: sample.data, format: sample.format)
            expect(Set(saved.keys)).to(equal(Set(original.keys)), description: sample.name)
            let changed = saved.filter { original[$0.key] != $0.value }.keys.sorted()
            // 저장된 캐럿이 문서 밖이 되면 DocInfo의 캐럿도 바뀔 수 있지만, 글자를 더하는
            // 편집에서는 그럴 일이 없다.
            expect(changed.count).to(equal(1), description: "\(sample.name) \(changed)")

            let before = try HwpEditableDocument(data: sample.data).source?.section(at: 0)
            let after = try HwpEditableDocument(data: document.fileData()).source?.section(at: 0)
            let isPrefixKept = before?.paragraphs.dropLast() == after?.paragraphs.dropLast()
                && before?.prefix == after?.prefix && before?.suffix == after?.suffix
            expect(isPrefixKept).to(beTrue(), description: sample.name)
        }
    }

    /// 임의의 편집을 이어 가며 중간중간 저장해 다시 열고, 모두 되돌리면 원본인지 본다.
    func testRandomEditsSaveReopenAndUndo() throws {
        var generator = SeededGenerator(state: 42)
        var appliedCount = 0
        var refusals: [String] = []
        for sample in try Support.samples() {
            var document = try HwpEditableDocument(data: sample.data)
            guard document.readOnlyReason == nil else { continue }
            for step in 1 ... 16 {
                do {
                    try Self.applyRandomEdit(to: &document, using: &generator)
                    appliedCount += 1
                } catch let error as HwpEditError {
                    refusals.append("\(sample.name): \(error)")
                }
                if step.isMultiple(of: 8) {
                    try Support.checkSaved(document, "\(sample.name) \(step)")
                }
            }
            while document.undo() != nil {}
            let restored = try document.fileData()
            let isRestored = try sample.format == .hwpx
                ? restored == sample.data
                : Support.parts(of: restored, format: .hwp)
                == Support.parts(of: sample.data, format: .hwp)
            expect(isRestored).to(beTrue(), description: "\(sample.name) 되돌리기")
        }
        expect(appliedCount) >= 1400
        // 거절은 허용되지만 드물어야 한다 — 많으면 편집기가 아니라 보기 도구다.
        expect(refusals.count).to(beLessThan(appliedCount / 50), description: "\(refusals)")
    }

    private static func applyRandomEdit(
        to document: inout HwpEditableDocument, using generator: inout SeededGenerator
    ) throws {
        let paths = Support.paths(in: document)
        func position() throws -> HwpEditPosition {
            let path = try Support.unwrapped(paths.randomElement(using: &generator))
            let start = document.startOffset(of: path)
            let offset = Int.random(
                in: start ... max(start, document.endOffset(of: path)), using: &generator
            )
            return document.validated(.init(path: path, offset: offset))
                ?? .init(path: path, offset: start)
        }
        let anchor = try position()
        let focus = try Bool.random(using: &generator) ? anchor : position()
        let range = document.range(from: anchor, to: focus)
        switch Int.random(in: 0 ..< 7, using: &generator) {
        case 0: _ = try document.replace(range, with: "글<&>\t\u{1F600}")
        case 1: _ = try document.replace(range, with: "가\n나\n다\n")
        case 2: _ = try document.replace(range, with: "")
        case 3:
            _ = try document.applyCharShape(.init(
                isBold: Bool.random(using: &generator),
                isUnderlined: Bool.random(using: &generator)
            ), in: range)
        case 4:
            _ = try document.applyCharShape(.init(
                isItalic: true, isStruckThrough: Bool.random(using: &generator),
                baseSize: Int32.random(in: 8 ... 30, using: &generator) * 100,
                textColor: HwpColor(200, 10, 30)
            ), in: range)
        case 5:
            let alignment = HwpParagraphAlignment.allCases.randomElement(using: &generator)
            _ = try document.applyAlignment(Support.unwrapped(alignment), in: range)
        default:
            _ = Bool.random(using: &generator) ? document.undo() : document.redo()
        }
    }

    /// 1,030쪽 문서의 가운데를 고쳐 저장한다.
    func testLargeDocumentRoundTrip() throws {
        let sample = try Support.unwrapped(
            Support.samples(includingLarge: true).first { $0.id == Support.largeDocument }
        )
        var document = try HwpEditableDocument(data: sample.data)
        expect(document.readOnlyReason).to(beNil())
        let section = document.file.sectionArray.count - 1
        let path = HwpEditPath(
            section: section, paragraph: document.file.sectionArray[section].paragraph.count / 2
        )
        _ = try document.replace(
            HwpEditRange(caret: .init(path: path, offset: document.startOffset(of: path))),
            with: "큰 문서\n"
        )
        try Support.checkSaved(document, sample.name)
    }
}
