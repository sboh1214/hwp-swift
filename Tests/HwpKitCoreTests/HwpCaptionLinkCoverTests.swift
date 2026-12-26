import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸의 글이 뒤에 놓인 표와 캡션의 링크를 가리는지.
    final class HwpCaptionLinkCoverTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 저장된 줄보다 여러 줄로 나뉘거나 칸보다 넓은 글자가 제 문단 밖에 그려져도, 그 글자를 누르면 뒤에 놓인
        /// 캡션의 링크가 열리지 않는다.
        func testTextBeyondItsParagraphCoversTheLinkBehindIt() async throws {
            let text = String(repeating: "글", count: 60)
            var paragraph = try HwpSynthetic.lineSegParagraph(text, segments: [(location: 0, height: 1000)])
            paragraph.paraText?.charArray = text.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
            let captioned = Support.host(HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .top, paragraphs: (0 ..< 4).map { _ in
                    try Support.linked("", link: String(repeating: "링크", count: 10))
                }
            )), treatAsChar: false, textWrap: .behindText), suffix: "")
            let table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [20000], cellParagraphs: [[[paragraph, captioned]]]
            ), treatAsChar: false)
            let pages = try await Support.pages([Support.host(table, suffix: "")])
            let page = try XCTUnwrap(pages.first)
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
            guard case let .table(frame) = block.payload else { return fail("no table") }
            let drawn = try XCTUnwrap(frame.rows[0].cells[0].paragraphs.first)
            let lines = HwpDrawnTextLayout.lines(
                attributedString: drawn.attributedString,
                origin: CGPoint(x: block.frame.minX + drawn.rect.minX, y: block.frame.minY + drawn.rect.minY),
                lineWidth: drawn.rect.width
            )
            let links = Support.linkRects(on: page)
            let covered = lines.map(\.selectionRect).filter { line in
                line.minY > block.frame.minY + drawn.rect.maxY + 15 && links.contains { $0.intersects(line) }
            }
            expect(covered).toNot(beEmpty())
            for line in covered {
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: line.minX + 30, y: line.midY))
                if case .hyperlink? = hit {
                    fail("\(line)")
                }
            }
        }
    }
#endif
