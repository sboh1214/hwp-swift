import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션보다 넓은 그림이 캡션 밖으로 나간 자리를 눌렀을 때.
    final class HwpCaptionHitTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 폭 260pt 그림 하나가 든 캡션이 위에 있는 표. 캡션의 폭은 표의 폭이다.
        private func table(cellWidth: UInt32) throws -> CoreHwp.HwpTable {
            var caption = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            caption.ctrlHeaderArray = [.genShapeObject(
                HwpSynthetic.inlinePictureObject(width: 26000, height: 2000, binItemId: 1)
            )]
            var table = HwpSynthetic.table(
                cellWidth: cellWidth, rowHeights: [2000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("안쪽")]]]
            )
            table.caption = Support.caption(.top, paragraphs: [caption])
            return table
        }

        /// 캡션 있는 표를 `column`번째 칸에 담은 두 칸짜리 표 (칸의 폭은 200pt).
        private func host(column: Int) throws -> CoreHwp.HwpParagraph {
            var cells = [[try HwpSynthetic.textParagraph("옆")], [try HwpSynthetic.textParagraph("옆")]]
            cells[column] = [Support.host(
                HwpSynthetic.placed(try table(cellWidth: 5000), treatAsChar: false), suffix: ""
            )]
            return Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [2000], cellParagraphs: [cells]
            ), treatAsChar: false))
        }

        /// 표 블록과, 그 안쪽 표의 캡션에 든 그림의 자리 (쪽 좌표).
        private func placed(
            on page: HwpPage, column: Int
        ) throws -> (block: AnyHwpBlock, cells: [CGRect], image: CGRect) {
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
            guard case let .table(frame) = block.payload else {
                throw XCTSkip("no table")
            }
            let origin = block.frame.origin
            let cells = frame.rows[0].cells
            let caption = try XCTUnwrap(cells[column].nestedTables.first?.caption)
            let image = try XCTUnwrap(caption.textbox.images.first).rect
                .offsetBy(dx: caption.rect.minX, dy: caption.rect.minY)
            return (
                block, cells.map { $0.cellFrame.offsetBy(dx: origin.x, dy: origin.y) },
                image.offsetBy(dx: origin.x, dy: origin.y)
            )
        }

        /// 바깥 표 밖으로 나간 그림을 누르면 그 캡션이 든 칸이 답이다.
        func testObjectOutsideTheTableBelongsToItsCell() async throws {
            for column in 0 ... 1 {
                let pages = try await Support.pages([host(column: column)])
                let page = try XCTUnwrap(pages.first)
                let placed = try placed(on: page, column: column)
                let point = CGPoint(x: placed.image.maxX - 5, y: placed.image.midY)
                expect(placed.block.frame.contains(point)) == (column == 0)
                guard case let .table(_, row, col) = HwpHitTester().hit(page: page, point: point) else {
                    fail("column \(column)")
                    continue
                }
                expect([row, col]) == [0, 1]
            }
        }

        /// 옆 칸을 덮은 그림을 누르면 가려진 칸에 캐럿이 서지 않는다.
        func testCaretDoesNotEnterTheCellUnderACaptionObject() async throws {
            let laid = try await EditorFixture.lay(
                sections: [Support.section([try host(column: 0)])],
                index: HwpIndex(from: CoreHwp.HwpFile())
            )
            let placed = try placed(on: laid.document.pages[0], column: 0)
            expect(placed.image.maxX) > placed.cells[1].minX + 40
            func cell(atX x: CGFloat) -> Int? {
                laid.locator.caret(at: CGPoint(x: x, y: placed.image.midY), pageIndex: 0)
                    .flatMap { laid.locator.editPosition(for: $0.position) }?.path.steps.last?.cell
            }
            expect(cell(atX: placed.image.maxX - 5)).to(beNil())
            expect(cell(atX: placed.image.maxX + 5)) == 1
        }

        /// 본문에 놓인 표의 캡션도 같다. 글 뒤로 보낸 표 위의 글은 그대로 눌린다.
        func testCaretDoesNotEnterTheBodyUnderACaptionObject() async throws {
            for (wrap, isCovered) in [
                (CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText, true), (.behindText, false),
            ] {
                var body = HwpSynthetic.paragraphWithInlineControl(
                    prefix: "", suffix: String(repeating: "본문 ", count: 200)
                )
                body.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try table(cellWidth: 5000), treatAsChar: false, textWrap: wrap
                ))]
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([body])], index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .textbox })
                guard case let .textbox(textbox) = block.payload else { return fail("no caption") }
                let image = try XCTUnwrap(textbox.images.first).rect
                    .offsetBy(dx: block.frame.minX, dy: block.frame.minY)
                expect(image.maxX) > block.frame.maxX + 100
                func caret(atX x: CGFloat) -> HwpEditorCaret? {
                    laid.locator.caret(at: CGPoint(x: x, y: image.midY), pageIndex: 0)
                }
                let covered = caret(atX: image.maxX - 20)
                expect(covered == nil).to(equal(isCovered), description: "\(wrap)")
                expect(caret(atX: image.maxX + 20)).toNot(beNil(), description: "\(wrap)")
            }
        }
    }
#endif
