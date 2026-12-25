@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 실문서에서 편집마다 다시 조판한 결과가 처음부터 조판한 결과와 같은지 본다.
    final class HwpEditLayoutSessionFixtureTests: XCTestCase {
        private static let longText = String(repeating: "다시 조판하면 줄이 늘어난다. ", count: 90)

        private func assertEditsMatchScratch(_ id: String) async throws {
            let harness = try await EditLayoutSessionHarness.opened(id)
            let sections = harness.document.sections
            let lastSection = sections.count - 1
            let positions = [
                (0, 0),
                (sections.count / 2, sections[sections.count / 2].paragraph.count / 2),
                (lastSection, sections[lastSection].paragraph.count - 1),
            ]
            for (section, paragraph) in positions {
                let place = "\(id) (\(section), \(paragraph))"
                let original = harness.document.sections
                try await harness.edit("\(place) type") {
                    $0.append("가", section: section, paragraph: paragraph)
                }
                try await harness.edit("\(place) type again") {
                    $0.append("나", section: section, paragraph: paragraph)
                }
                try await harness.edit("\(place) grow") {
                    $0.append(Self.longText, section: section, paragraph: paragraph)
                }
                try await harness.edit("\(place) insert") {
                    try $0.insert(["새 문단", "", "끝"], section: section, after: paragraph)
                }
                try await harness.edit("\(place) remove") {
                    $0.remove(section: section, paragraphs: paragraph + 1 ..< paragraph + 4)
                }
                try await harness.edit("\(place) shrink") {
                    $0.removeText(section: section, paragraph: paragraph)
                }
                // 실행 취소 — 문단과 함께 뒤 문단들의 줄 캐시가 되살아난다.
                try await harness.edit("\(place) undo") {
                    $0.sections = original
                    return .init(
                        section: section, firstParagraph: paragraph, oldCount: 1, newCount: 1
                    )
                }
            }
        }

        func testNoori() async throws {
            try await assertEditsMatchScratch("noori")
        }

        func testWideTables() async throws {
            try await assertEditsMatchScratch("wide-tables")
        }

        func testPageEndLineBox() async throws {
            try await assertEditsMatchScratch("page-end-line-box")
        }

        func testMultiSection() async throws {
            try await assertEditsMatchScratch("multi-section")
        }

        func testSectionPageNumberSkip() async throws {
            try await assertEditsMatchScratch("section-page-number-skip")
        }

        func testFootnoteEndnote() async throws {
            try await assertEditsMatchScratch("footnote-endnote")
        }

        func testNumberingSequence() async throws {
            try await assertEditsMatchScratch("numbering-sequence")
        }

        func testColumn() async throws {
            try await assertEditsMatchScratch("Column")
        }

        func testCharShape() async throws {
            try await assertEditsMatchScratch("CharShape")
        }
    }
#endif
