import CoreGraphics
@testable import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 겹쳐 그려진 글에서 점이 고르는 단위 — 블록 배열은 문서 순서라 위에 그려진 것이 뒤에 온다는 보장이 없다.
final class HwpSelectionPaintOrderTests: XCTestCase {
    /// 겹친 자리에서는 위에 그려진 블록의 글을 고른다 (PR 리뷰) — 평면, zOrder, 놓인 차례의 순이다.
    func testTheTopmostPaintedTextIsPicked() {
        typealias Layer = (plane: HwpBlockPaintPlane, zOrder: Int32)
        let cases: [(blocks: [Layer], topmost: Int)] = [
            ([(.normal, 0), (.normal, 0)], 1),
            ([(.front, 0), (.normal, 0)], 0),
            ([(.normal, 0), (.behind, 9)], 0),
            ([(.front, 2), (.front, 1), (.normal, 5)], 0),
            ([(.behind, 0), (.front, 1), (.front, 1), (.normal, 0)], 2),
        ]
        let frame = CGRect(x: 50, y: 100, width: 200, height: 20)
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        for (blocks, topmost) in cases {
            let page = HwpPage(
                size: CGSize(width: 595, height: 842),
                margins: HwpPageMargins(top: 0, left: 0, bottom: 0, right: 0),
                blocks: blocks.enumerated().map { index, layer in
                    AnyHwpBlock(
                        frame: frame, kind: .text,
                        attributedString: NSAttributedString(
                            string: "글 \(index)",
                            attributes: [kCTFontAttributeName as NSAttributedString.Key: font]
                        ),
                        paintPlane: layer.plane, zOrder: layer.zOrder
                    )
                },
                pageNumber: 1
            )
            let point = CGPoint(x: 55, y: 110)
            let picked = Self.geometry([page]).position(nearest: point, pageIndex: 0)
            expect(picked?.blockIndex).to(equal(topmost), description: "\(blocks)")
            // 누름 판정과 같은 블록이다.
            guard case let .text(hit, _)? = HwpHitTester().hit(page: page, point: point) else {
                fail("\(blocks): 글이 아니다")
                continue
            }
            expect(picked?.blockIndex).to(equal(hit), description: "\(blocks)")
        }
    }

    #if canImport(CoreText)
        /// 글 앞으로 표의 이어진 조각은 쪽의 본문보다 먼저 놓이지만, 눌러 고르는 것은 보이는 표의 글이다 (PR 리뷰).
        func testTextOfAContinuedFloatingTableIsPickedOverTheCoveredText() async throws {
            typealias Support = TablePageBreakSupport
            let covered = String(repeating: "가려진 본문 ", count: 200)
            let pages = try await Support.pages(bodyParagraphs: [
                try Support.host(rowCount: 20),
                try HwpSynthetic.textParagraph(covered), try HwpSynthetic.textParagraph(covered),
                try HwpSynthetic.textParagraph(covered),
            ])
            let index = 1
            let blocks = try XCTUnwrap(pages.dropFirst(index).first).blocks
            // 이어진 조각이 앞에 있고 그 아래에 본문이 깔려 있다.
            expect(blocks.first?.kind) == .table
            let geometry = Self.geometry(pages)
            let units = geometry.units(forPage: index)
            let cells = units.filter { blocks[$0.blockIndex].kind == .table }
            let body = units.filter { blocks[$0.blockIndex].kind == .text }
            expect(cells.count) >= 2
            var coveredCount = 0
            for cell in cells {
                let point = CGPoint(x: cell.rect.minX + 3, y: cell.rect.midY)
                coveredCount += body.contains { $0.rect.contains(point) } ? 1 : 0
                let picked = geometry.position(nearest: point, pageIndex: index)
                expect(picked?.blockIndex) == cell.blockIndex
                expect(picked?.unitIndex) == cell.unitIndex
            }
            expect(coveredCount) >= 2
        }
    #endif

    private static func geometry(_ pages: [HwpPage]) -> HwpSelectionGeometry {
        HwpSelectionGeometry(document: HwpDocument(
            pages: pages, metadata: HwpDocumentMetadata(pageCount: pages.count),
            unsupportedElements: []
        ))
    }
}
