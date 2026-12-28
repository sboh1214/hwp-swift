import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 안의 쪽 장식(쪽 번호 감추기)이 걸리는 쪽.
    final class HwpCaptionPageControlTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 쪽 번호를 감추는 캡션. `isInTextbox`면 감추기를 캡션 안의 글상자에 둔다.
        private func caption(
            _ direction: Support.Direction, isInTextbox: Bool = false
        ) throws -> CoreHwp.HwpCaption {
            var hiding = HwpSynthetic.paragraphWithInlineControl(prefix: "캡션", suffix: "")
            hiding.ctrlHeaderArray = [HwpSynthetic.pageHideControl(mask: 0x20)]
            guard isInTextbox else { return Support.caption(direction, paragraphs: [hiding]) }
            var textbox = try HwpSynthetic.inlineTextboxObject(width: 5000, height: 2000, text: "상자")
            textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [hiding]
            var holder = HwpSynthetic.paragraphWithInlineControl(prefix: "캡션", suffix: "")
            holder.ctrlHeaderArray = [.genShapeObject(textbox)]
            return Support.caption(direction, paragraphs: [holder])
        }

        /// 쪽마다 그려진 쪽 번호. 본문은 200.8pt다.
        private func numbers(_ paragraphs: [CoreHwp.HwpParagraph]) async throws -> [String] {
            let section = HwpSynthetic.section(
                firstParagraphControls: [
                    .section(HwpSynthetic.sectionDef(pageHeight: 30000)), HwpSynthetic.pageNumberPositionControl(),
                ],
                bodyParagraphs: paragraphs
            )
            return try await Support.pages(in: [section]).map { page in
                page.blocks.filter { $0.role != .body }.compactMap { $0.attributedString?.string }.joined()
            }
        }

        /// 여러 쪽에 걸친 표의 캡션이 감추는 것은 캡션이 놓인 쪽이다.
        func testCaptionHidesTheNumberOfItsOwnPage() async throws {
            for isInTextbox in [false, true] {
                for direction in [Support.Direction.top, .bottom, .left] {
                    // 한 행이 70pt라 한 쪽에 두 행이 든다.
                    var table = HwpSynthetic.table(
                        cellWidth: 20000, rowHeights: Array(repeating: 7000, count: 5),
                        cellParagraphs: try (0 ..< 5).map { [[try HwpSynthetic.textParagraph("칸 \($0)")]] }
                    )
                    table.caption = try caption(direction, isInTextbox: isInTextbox)
                    let numbers = try await numbers([
                        Support.host(HwpSynthetic.placed(table, treatAsChar: false)),
                    ])
                    let hidden = direction == .bottom ? numbers.count - 1 : 0
                    expect(numbers.count).to(beGreaterThanOrEqualTo(3))
                    expect(numbers).to(
                        equal(numbers.indices.map { $0 == hidden ? "" : "- \($0 + 1) -" }),
                        description: "\(isInTextbox) \(direction)"
                    )
                }
            }
        }

        /// 두 쪽으로 나뉜 문단의 첫 조각에 놓인 표의 캡션은 그 쪽만 감춘다.
        func testCaptionInAnEarlierFragmentHidesThatPage() async throws {
            let table = HwpSynthetic.placed(try Support.table(caption: caption(.bottom)))
            var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                lines: [(5, [11])] + Array(repeating: (5, []), count: 15), segments: []
            )
            host.ctrlHeaderArray = [.table(table)]
            let numbers = try await numbers([host])
            expect(numbers) == ["", "- 2 -"]
        }
    }
#endif
