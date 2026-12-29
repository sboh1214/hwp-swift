import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if os(macOS) || os(iOS)
    /// 캡션과 옮겨진 글자가 없는 문서의 누르기. 줄과 칸의 자리로만 고른다.
    final class HwpEditorUncaptionedHitTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 아랫칸까지 내려온 안쪽 표의 글자는 아랫칸 문단의 빈 자리가 아니라 안쪽 칸이다.
        func testNestedTableOverTheNextRowIsClickable() async throws {
            let inner = HwpSynthetic.placed(try Support.table(text: "안쪽", caption: nil))
            var host = try HwpSynthetic.cachedInlineControlParagraph(segments: [(location: 0, height: 2000)])
            host.ctrlHeaderArray = [.table(inner)]
            let blanks = try (0 ..< 3).map { _ in try HwpSynthetic.textParagraph("") }
            let outer = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [2000, 6000], cellParagraphs: [[[host]], [blanks]]
            ), treatAsChar: false)
            let laid = try await EditorFixture.lay(
                sections: [Support.section([Support.host(outer, suffix: "")])],
                index: HwpIndex(from: CoreHwp.HwpFile())
            )
            let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .table })
            guard case let .table(frame)? = block.payload else { return fail("표가 없다") }
            let cells = frame.rows.flatMap(\.cells)
            let nested = try XCTUnwrap(cells[0].nestedTables.first)
            let local = CGPoint(x: nested.rect.minX + 5, y: nested.rect.minY + 5)
            expect(cells[1].paragraphs.contains { $0.rect.contains(local) }) == true
            let caret = try XCTUnwrap(laid.locator.caret(
                at: CGPoint(x: block.frame.minX + local.x, y: block.frame.minY + local.y), pageIndex: 0
            ))
            expect(laid.locator.editPosition(for: caret.position)?.path.steps.count) == 2
        }

        /// 글꼴의 위 끝이 줄 상자보다 높아도, 줄 상자 위의 자리는 앞 줄이다.
        func testClickAboveTheNextLineBoxStaysOnTheLine() async throws {
            let shape = CoreHwp.HwpParaShape(property1: 0, marginLeft: 0, tabDefId: 0, lineSpacing2: 100)
            var paragraph = try HwpSynthetic.columnCacheParagraph(
                String(repeating: "gypq", count: 100), segments: [], paraShapeId: 1
            )
            paragraph.ctrlHeaderArray = nil
            let laid = try await EditorFixture.lay(
                sections: [Support.section([paragraph])],
                index: HwpNumberingHeadingRenderTests.index(paraShape: shape)
            )
            let geometry = laid.locator.geometry
            let ordinal = try XCTUnwrap(geometry.units(forPage: 0).firstIndex {
                $0.attributedString.string.hasPrefix("gypq")
            })
            let lines = geometry.drawnLines(pageIndex: 0, unitOrdinal: ordinal)
            expect(lines[1].selectionRect.minY) < lines[1].boxTop
            let point = CGPoint(
                x: lines[0].selectionRect.minX + 30, y: (lines[1].selectionRect.minY + lines[1].boxTop) / 2
            )
            expect(lines[0].selectionRect.contains(point)) == true
            let caret = try XCTUnwrap(laid.locator.caret(at: point, pageIndex: 0))
            expect(caret.position.characterOffset) < lines[1].stringRange.location
        }
    }
#endif
