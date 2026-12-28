import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 글자처럼 취급하는 캡션 표의 셀 각주. 표를 줄에 놓은 뒤에 걷으므로 문단을 놓기 전에 자리를 잰다.
    final class HwpInlineCaptionNoteTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame

        /// 각주 영역의 위 끝. 구분선부터다.
        private func noteTop(on page: HwpPage) -> CGFloat? {
            page.blocks.compactMap { block in
                guard case let .footnote(note) = block.payload else { return nil }
                return min(block.frame.minY, note.separatorLine.minY)
            }.min()
        }

        /// 앞 글 `leading`줄 뒤에, 칸에 각주가 `noteCount`줄 달린 표를 줄에 놓은 문단.
        private func pages(
            caption: CoreHwp.HwpCaption?, leading: Int, noteCount: Int, columns: Int, prefix: String = ""
        ) async throws -> [HwpPage] {
            let table = HwpSynthetic.placed(try Support.table(caption: caption, cell: [
                Support.noted("칸", note: (0 ..< noteCount).map { try HwpSynthetic.textParagraph("각주 \($0)") }),
            ]))
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: prefix, suffix: "")
            host.ctrlHeaderArray = [.table(table)]
            return try await Support.pages(in: [HwpSynthetic.section(
                firstParagraphControls: [
                    .section(HwpSynthetic.sectionDef()), .column(HwpSynthetic.column(count: columns, spacing: 1000)),
                ],
                bodyParagraphs: (0 ..< leading).map { try HwpSynthetic.textParagraph("앞 \($0)") } + [host]
            )])
        }

        /// 셀 각주까지 놓으면 안 들어가는 문단은 다음 쪽이나 다음 단으로 간다.
        func testNoteDoesNotCoverTheCaptionOfAnInlineTable() async throws {
            let lines = Int(content.height / 16)
            for columns in [1, 2] {
                for direction in [Support.Direction.top, .bottom] {
                    for noteCount in [1, 4] {
                        var moved = 0
                        for leading in (lines - 10) ... (lines - 1) {
                            let pages = try await pages(
                                caption: Support.caption(direction), leading: leading, noteCount: noteCount,
                                columns: columns
                            )
                            let name = "\(columns) \(direction) \(noteCount) \(leading)"
                            let page = try XCTUnwrap(pages.last { !Support.placed(on: $0).isEmpty })
                            let placed = Support.placed(on: page)
                            let top = try XCTUnwrap(noteTop(on: page), name)
                            expect(placed.map(\.kind)).to(equal(
                                direction == .top ? [.textbox, .table] : [.table, .textbox]
                            ), description: name)
                            for block in placed {
                                expect(block.frame.maxY).to(beLessThanOrEqualTo(top + 0.01), description: name)
                            }
                            moved += pages.count > 1 || placed[0].frame.minX > content.midX ? 1 : 0
                        }
                        expect(moved).to(beGreaterThanOrEqualTo(noteCount == 1 ? 4 : 7), description: "\(columns)")
                        expect(moved) < 10
                    }
                }
            }
        }

        /// 여러 줄인 문단도 표와 글줄이 갈리지 않게 통째로 간다. 캡션이 없는 표와, 새 쪽에도 각주와 함께 안
        /// 들어가는 표는 종전대로 그 쪽에 놓는다.
        func testOnlyCaptionedTablesThatFitAFreshPageMove() async throws {
            let lines = Int(content.height / 16)
            let long = String(repeating: "가", count: 60)
            for (name, caption, prefix, noteCount, firstPageHasTable) in [
                ("captioned", Support.caption(.bottom), "", 4, false),
                ("two lines", Support.caption(.bottom), long, 4, false),
                ("plain", nil, "", 4, true),
                ("plain two lines", nil, long, 4, true),
                ("too long", Support.caption(.bottom), "", lines, true),
            ] {
                let pages = try await pages(
                    caption: caption, leading: lines - 7, noteCount: noteCount, columns: 1, prefix: prefix
                )
                let first = Support.placed(on: pages[0])
                expect(!first.isEmpty).to(equal(firstPageHasTable), description: name)
                let texts = pages.map { page in page.blocks.filter { $0.kind == .text }.count }
                expect(texts[0]).to(equal(lines - 6 + (firstPageHasTable ? 1 : 0)), description: name)
            }
        }
    }
#endif
