import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽마다 다시 가르는 칸의 개체(`HwpTableCellObjects`) — 남은 것을 한데 보고 넘겨도(`HwpTableCellObjectExtent`)
    /// 하나씩 본 것과 같은 조각에 간다.
    final class HwpTableCellObjectsTests: XCTestCase {
        /// 20pt 문단 `count`개와 문단마다 붙은 그림을 담은 한 칸 행. `top`은 `index`번째 문단의 그림이 그려진 자리다.
        private func row(
            count: Int, placement: HwpTableCellContentPlacement = .init(),
            top: (Int) -> CGFloat
        ) throws -> HwpTableRowFrame {
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [1000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("줄")]]]
            )
            let laidOut = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get()
            let cell = try XCTUnwrap(laidOut.rows.first?.cells.first)
            let line = try XCTUnwrap(cell.paragraphs.first)
            let frame = CGRect(x: 0, y: 0, width: 200, height: CGFloat(count) * 20)
            return HwpTableRowFrame(rowFrame: frame, cells: [HwpTableCellFrame(
                cellFrame: frame, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                paragraphs: (0 ..< count).map { index in
                    HwpLaidOutParagraph(
                        attributedString: line.attributedString, frame: line.frame,
                        rect: line.rect.offsetBy(dx: 0, dy: CGFloat(index) * 20),
                        paragraphId: UInt32(index), heightIsMeasured: true
                    )
                },
                borders: cell.borders, fillColor: nil,
                images: (0 ..< count).map { index in
                    HwpCellImage(
                        rect: CGRect(x: 0, y: top(index), width: 5, height: 5), binItemId: 1,
                        style: nil, sourceOrder: index, controlInstanceId: UInt32(index),
                        paragraphId: UInt32(index)
                    )
                }
            ).withContentPlacement(placement)])
        }

        /// `row`를 `remaining`씩 끝까지 가른 조각들의 그림 번호.
        private func imagesByFragment(
            _ row: HwpTableRowFrame, remaining: CGFloat
        ) throws -> [[UInt32]] {
            var row = row
            var fragments: [[UInt32]] = []
            while true {
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: [row][...], remaining: remaining)
                )
                let images = fill.segment[0].cells[0].images
                // 조각에 든 그림은 그 조각의 행 안에 그려진다.
                expect(images.allSatisfy {
                    $0.rect.minY >= fill.segment[0].rowFrame.minY - 0.5
                        && $0.rect.maxY <= fill.segment[0].rowFrame.maxY + 0.5
                }) == true
                fragments.append(images.map(\.controlInstanceId))
                guard let rest = fill.replacements.first else { return fragments }
                row = rest
            }
        }

        /// 떠 있는 그림이 문단 순서와 다르게 그려져 있어도 저마다 그려진 자리의 조각에 한 번씩 실린다.
        func testObjectsDrawnOutOfOrderGoWithTheirPlace() throws {
            let inOrder = try imagesByFragment(
                try row(count: 12) { CGFloat($0) * 20 + 1 }, remaining: 50
            )
            expect(inOrder) == [[0, 1], [2, 3], [4, 5], [6, 7], [8, 9], [10, 11]]
            let reversed = try imagesByFragment(
                try row(count: 12) { CGFloat(11 - $0) * 20 + 1 }, remaining: 50
            )
            expect(reversed) == [[10, 11], [8, 9], [6, 7], [4, 5], [2, 3], [0, 1]]
        }

        /// 줄 안 그림은 그려진 자리가 아니라 제 줄을 따라간다 — 조각을 거듭 갈라도 줄 번호가 이어진다.
        func testLineObjectsFollowTheirLinesAcrossFragments() throws {
            var placement = HwpTableCellContentPlacement()
            for index in 0 ..< 12 {
                placement.lineObjects[index] = .init(paragraph: index, line: 0)
            }
            let fragments = try imagesByFragment(
                try row(count: 12, placement: placement) { CGFloat($0) * 20 + 1 }, remaining: 50
            )
            expect(fragments) == [[0, 1], [2, 3], [4, 5], [6, 7], [8, 9], [10, 11]]
        }

        /// 행을 강제로 자를 때 절단선에서 먼 그림은 제 조각에만 실린다 (PR 리뷰 뒤 무작위 시험이 찾음) — 두 조각에 모두
        /// 남으면 안 보이는 그림의 자리 때문에 다음 조각이 칸 높이 상한까지 늘어난다.
        func testForcedCutKeepsDistantImagesInOneFragment() throws {
            let fill = HwpTableSplitter.fillSegment(
                rows: [try row(count: 12) { CGFloat($0) * 20 + 1 }][...], remaining: 40
            )
            let top = try XCTUnwrap(fill.segment.first?.cells.first)
            let bottom = try XCTUnwrap(fill.replacements.first?.cells.first)
            expect(top.images.map(\.controlInstanceId)) == [0, 1]
            expect(bottom.images.map(\.controlInstanceId)) == Array(2 ..< 12)
            expect(bottom.images.allSatisfy { $0.clipRect == nil }) == true
        }

        /// 칸을 키우지 않는 겹침 그림은 칸 바닥 아래로 나가도 강제 절단에서 사라지지 않는다.
        func testForcedCutKeepsImagesBelowTheCell() throws {
            var placement = HwpTableCellContentPlacement()
            placement.freeOverlays[11] = 11
            let fill = HwpTableSplitter.fillSegment(
                rows: [try row(count: 12, placement: placement) { index in
                    CGFloat(index) * 20 + (index == 11 ? 60 : 1)
                }][...],
                remaining: 50
            )
            let bottom = try XCTUnwrap(fill.replacements.first?.cells.first)
            let image = try XCTUnwrap(bottom.images.first { $0.controlInstanceId == 11 })
            expect(image.visibleRect) == CGRect(x: 0, y: 280, width: 5, height: 5)
        }

        /// 칸을 키우지 않는 겹침 개체는 강제로 자를 때도 앵커 문단과 같은 조각에 실린다 (PR 리뷰) — 세로 오프셋으로 옮겨
        /// 그려진 자리로 나누면 앵커와 다른 쪽에 서거나 절단선에서 갈린다.
        func testForcedCutKeepsFreeOverlaysWithTheirAnchors() throws {
            // 문단은 20pt씩이고 40pt에서 자른다 — 앵커가 앞 두 문단이면 위, 아니면 아래.
            for (anchor, offset) in [(0, CGFloat(230)), (1, 18), (1, 19), (5, -90), (2, -3), (2, 0)] {
                let drawn = CGRect(x: 0, y: CGFloat(anchor) * 20 + offset, width: 5, height: 5)
                var placement = HwpTableCellContentPlacement()
                for order in 0 ..< 3 {
                    placement.freeOverlays[order] = anchor
                }
                let cell = try XCTUnwrap(
                    try row(count: 12, placement: placement) { _ in 0 }.cells.first
                )
                let overlay = HwpTableCellFrame(
                    cellFrame: cell.cellFrame, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                    paragraphs: cell.paragraphs, borders: cell.borders, fillColor: nil,
                    images: [HwpCellImage(
                        rect: drawn, binItemId: 1, style: nil, sourceOrder: 0, controlInstanceId: 0,
                        controlIndex: 0, paragraphId: 0
                    )],
                    shapes: [HwpCellShape(
                        rect: drawn, geometry: HwpShapeGeometry(
                            path: CGPath(rect: drawn, transform: nil), fillColor: nil,
                            strokeColor: nil, strokeWidth: 0
                        ), sourceOrder: 1, controlInstanceId: 0
                    )],
                    textboxes: [HwpCellTextbox(
                        rect: drawn, textbox: HwpTextboxFrame(
                            outerFrame: drawn, paragraphs: [], borderColor: nil, borderWidth: 0,
                            fillColor: nil
                        ), sourceOrder: 2, controlInstanceId: 0
                    )]
                ).withContentPlacement(placement)
                let fill = HwpTableSplitter.fillSegment(
                    rows: [HwpTableRowFrame(rowFrame: cell.cellFrame, cells: [overlay])][...],
                    remaining: 40
                )
                let label = "\(anchor) \(offset)"
                let pieces = [
                    try XCTUnwrap(fill.segment.first?.cells.first),
                    try XCTUnwrap(fill.replacements.first?.cells.first),
                ]
                let expected = anchor < 2 ? [1, 0] : [0, 1]
                expect(pieces.map(\.images.count)).to(equal(expected), description: label)
                expect(pieces.map(\.shapes.count)).to(equal(expected), description: label)
                expect(pieces.map(\.textboxes.count)).to(equal(expected), description: label)
                expect(pieces.flatMap(\.images).map(\.visibleRect))
                    .to(equal([drawn]), description: label)
            }
        }
    }
#endif
