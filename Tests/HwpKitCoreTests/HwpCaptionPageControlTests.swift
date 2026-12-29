import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 한글은 캡션에 든 쪽 장식(머리말·꼬리말·쪽 번호 위치·감추기)을 어디에도 걸지 않는다. 캡션 속 표와 글상자에 든 것도
    /// 같고, 칸과 글상자에 든 것은 건다 (12.30 실측).
    final class HwpCaptionPageControlTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 쪽 장식을 둔 자리.
        private enum Holder: CaseIterable {
            case text, textbox, cell
        }

        /// 쪽 번호를 감추고, 그 꾸밈을 바꾸고, 머리말을 다는 문단.
        private func marked(hides: Bool = true) throws -> [CoreHwp.HwpParagraph] {
            let header = HwpSynthetic.listControl(
                ctrlId: .header, paragraphs: [try HwpSynthetic.textParagraph("머리말")]
            )
            return [
                .header(header), HwpSynthetic.pageNumberPositionControl(sideChar: "~"),
                HwpSynthetic.pageHideControl(mask: hides ? 0x20 : 0),
            ].map { control in
                var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: "글", suffix: "")
                paragraph.ctrlHeaderArray = [control]
                return paragraph
            }
        }

        /// `holder`에 쪽 장식을 둔 문단들.
        private func paragraphs(
            in holder: Holder, treatAsChar: Bool = true, hides: Bool = true
        ) throws -> [CoreHwp.HwpParagraph] {
            let marked = try marked(hides: hides)
            switch holder {
            case .text:
                return marked
            case .textbox:
                var textbox = try HwpSynthetic.inlineTextboxObject(width: 5000, height: 2000, text: "상자")
                textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = marked
                var host = HwpSynthetic.paragraphWithInlineControl(prefix: "글", suffix: "")
                host.ctrlHeaderArray = [.genShapeObject(textbox)]
                return [host]
            case .cell:
                return [Support.host(HwpSynthetic.placed(
                    try Support.table(caption: nil, cell: marked), treatAsChar: treatAsChar
                ))]
            }
        }

        /// 한 행이 70pt라 한 쪽에 두 행이 드는 표. 자리 차지로 놓는다.
        private func longTable(caption: CoreHwp.HwpCaption) throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: Array(repeating: 7000, count: 5),
                cellParagraphs: try (0 ..< 5).map { [[try HwpSynthetic.textParagraph("칸 \($0)")]] }
            )
            table.caption = caption
            return HwpSynthetic.placed(table, treatAsChar: false)
        }

        /// 쪽마다 본문 밖에 그려진 글. 본문은 200.8pt다.
        private func decorations(_ paragraphs: [CoreHwp.HwpParagraph]) async throws -> [String] {
            let section = HwpSynthetic.section(
                firstParagraphControls: [
                    .section(HwpSynthetic.sectionDef(pageHeight: 30000)), HwpSynthetic.pageNumberPositionControl(),
                ],
                bodyParagraphs: paragraphs
            )
            let paginator = HwpPaginator(
                sections: [section], index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            var decorations: [String] = []
            while let page = try await paginator.page(at: decorations.count) {
                decorations.append(
                    page.blocks.filter { $0.role != .body }.compactMap { $0.attributedString?.string }.joined()
                )
            }
            return decorations
        }

        /// 흐름에 놓은 표, 줄에 놓은 표, 칸에 든 표의 캡션이 모두 같다.
        func testControlsInACaptionDecorateNoPage() async throws {
            for holder in Holder.allCases {
                for treatAsChar in [true, false] {
                    for direction in [Support.Direction.top, .bottom, .left] {
                        let caption = Support.caption(
                            direction, paragraphs: try paragraphs(in: holder, treatAsChar: treatAsChar)
                        )
                        let table = HwpSynthetic.placed(try Support.table(caption: caption), treatAsChar: treatAsChar)
                        let outer = HwpSynthetic.placed(try Support.table(caption: nil, cell: [Support.host(table)]))
                        for host in [Support.host(table), Support.host(outer)] {
                            let pages = try await decorations([host])
                            expect(pages).to(
                                equal(["- 1 -"]), description: "\(holder) \(treatAsChar) \(direction)"
                            )
                        }
                    }
                }
            }
        }

        /// 여러 쪽에 걸친 표의 캡션도 어느 쪽에도 걸지 않는다.
        func testCaptionOfASplitTableDecoratesNoPage() async throws {
            for direction in [Support.Direction.top, .bottom, .left] {
                let table = try longTable(caption: Support.caption(direction, paragraphs: marked()))
                let pages = try await decorations([Support.host(table)])
                expect(pages.count).to(beGreaterThanOrEqualTo(3))
                expect(pages).to(equal(pages.indices.map { "- \($0 + 1) -" }), description: "\(direction)")
            }
        }

        /// 캡션 밖의 것은 종전대로 건다. 캡션이 있는 표의 칸도 캡션 밖이다.
        func testControlsOutsideACaptionStillDecorateThePage() async throws {
            for holder in Holder.allCases {
                let shown = try await decorations(paragraphs(in: holder, hides: false))
                expect(shown).to(equal(["머리말~ 1 ~"]), description: "\(holder)")
                let hidden = try await decorations(paragraphs(in: holder))
                expect(hidden).to(equal(["머리말"]), description: "\(holder)")
            }
            let caption = Support.caption(.bottom, paragraphs: [try HwpSynthetic.textParagraph("캡션")])
            let table = HwpSynthetic.placed(try Support.table(caption: caption, cell: marked()))
            let pages = try await decorations([Support.host(table)])
            expect(pages) == ["머리말"]
        }
    }
#endif
