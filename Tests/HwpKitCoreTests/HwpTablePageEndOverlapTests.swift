import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 음수 문단 간격으로 앞 문단보다 위에 놓이거나 겹친 문단이 있는 칸을 쪽 끝에서 가를 때 — 한글처럼 내용 차례로 가르되
    /// (안 들어가는 문단부터 뒤를 모두 보낸다), 아래 조각의 글이 그 칸을 벗어나지 않는다 (PR 리뷰).
    final class HwpTablePageEndOverlapTests: XCTestCase {
        private typealias Overlap = HwpTableForcedSplitOverlapTests

        /// 함께 넘어간 문단들은 서로의 거리를 지키고, 가장 높은 것이 칸의 맨 위에 선다. 행은 가장 낮은 것까지 담는다.
        func testMovedParagraphsStayInsideTheContinuedCell() throws {
            let paragraphs = [0, 48, 16].enumerated().map { index, top in
                Overlap.paragraph(index, top: CGFloat(top), lineCount: 1)
            }
            for alignment in [VerticalAlignment.top, .center, .bottom] {
                var placement = HwpTableCellContentPlacement()
                placement.topMargin = 3
                placement.bottomMargin = 2
                placement.alignment = alignment
                let row = try HwpTableForcedSplitTests.row(
                    height: 69, paragraphs: paragraphs.map { $0.offsetBy(deltaY: 3) }
                )
                var rows = HwpTableRows([HwpTableRowFrame(
                    rowFrame: row.rowFrame,
                    cells: row.cells.map { $0.withContentPlacement(placement) }
                )])
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 40)
                )
                expect(fill.segment.flatMap(\.cells).flatMap(\.paragraphs).map(\.paragraphId)) == [0]
                fill.advance(&rows)
                let cell = try XCTUnwrap(rows.first?.cells.first)
                expect(cell.paragraphs.map(\.paragraphId)) == [1, 2]
                // 여백과, 16pt부터 둘째 문단의 줄 상자 바닥까지
                expect(cell.cellFrame.height)
                    .to(beCloseTo(5 + paragraphs[1].lastLineBottom - 16, within: 0.01))
                expect(cell.paragraphs.map { $0.rect.minY - cell.cellFrame.minY })
                    .to(equal([35, 3]), description: "\(alignment)")
            }
        }

        /// 문단 안에서 갈려도 같다 — 긴 문단의 남은 줄이 그 위에 겹친 뒤 문단만큼 내려간다.
        func testParagraphOverLinesLeftBehindStaysInsideTheContinuedCell() throws {
            var rows = try HwpTableRows([HwpTableForcedSplitTests.row(height: 96, paragraphs: [
                Overlap.paragraph(0, top: 0, lineCount: 6),
                Overlap.paragraph(1, top: 32, lineCount: 1),
            ])])
            try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 66)).advance(&rows)
            let cell = try XCTUnwrap(rows.first?.cells.first)
            expect(cell.paragraphs.map(\.attributedString.string)) == ["45", "0"]
            expect(cell.paragraphs.map { $0.rect.minY - cell.cellFrame.minY }) == [32, 0]
            // 32pt 내려간 두 줄의 바닥까지
            let lineBox = Overlap.paragraph(0, top: 0, lineCount: 1).lastLineBottom
            expect(cell.cellFrame.height).to(beCloseTo(48 + lineBox, within: 0.01))
        }

        /// 어떤 차례로 겹치고 몇 번을 갈려도 글은 한 번씩만 실리고, 조각의 글은 그 칸 안에 있다. 병합 칸도 같다.
        func testOverlappingParagraphsAreDrawnOnceInsideTheirPieces() throws {
            var generator = Overlap.SplitMix(state: 32)
            for seed in 0 ..< 400 {
                let count = Int.random(in: 2 ... 8, using: &generator)
                let paragraphs = (0 ..< count).map { index in
                    Overlap.paragraph(
                        index,
                        top: index == 0
                            ? 0 : CGFloat(Int.random(in: 0 ... 15, using: &generator) * 16),
                        lineCount: Int.random(in: 1 ... 6, using: &generator)
                    )
                }
                let isMerged = seed % 2 == 1
                var placement = HwpTableCellContentPlacement()
                placement.topMargin = CGFloat(Int.random(in: 0 ... 5, using: &generator))
                placement.bottomMargin = CGFloat(Int.random(in: 0 ... 5, using: &generator))
                placement.alignment = [.top, .center, .bottom][seed / 2 % 3]
                let segment = CGFloat(Int.random(in: 40 ... 200, using: &generator))
                let pieces = try Self.pieces(
                    of: Self.rows(paragraphs, isMerged: isMerged, placement: placement), segment: segment
                )
                let label = "\(seed)번 배치, \(segment)pt"
                expect(pieces.count).to(beLessThan(60), description: label)
                var texts = Array(repeating: "", count: count)
                for (number, cell) in pieces.enumerated() {
                    for paragraph in cell.paragraphs {
                        texts[Int(paragraph.paragraphId)] += paragraph.attributedString.string
                        let place = "\(label) 조각 \(number) 문단 \(paragraph.paragraphId)"
                        expect(paragraph.rect.minY)
                            .to(beGreaterThanOrEqualTo(cell.cellFrame.minY - 0.5), description: place)
                        let lines = paragraph.frame.lines
                        let last = try XCTUnwrap(lines.last)
                        expect(paragraph.rect.minY + last.origin.y - lines[0].origin.y + last.boxHeight)
                            .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.5), description: place)
                    }
                }
                expect(texts)
                    .to(equal(paragraphs.map(\.attributedString.string)), description: label)
            }
        }

        /// 칸이 담지 않는 겹침 개체는 이어진 칸을 키우지 않는다 (PR 리뷰) — 문단에서 아주 멀리 내려 놓아도 조각들의 높이가
        /// 그 개체가 없을 때와 같다.
        func testFreeOverlaysDoNotGrowTheContinuedPieces() throws {
            var generator = Overlap.SplitMix(state: 35)
            for seed in 0 ..< 400 {
                let count = Int.random(in: 2 ... 8, using: &generator)
                let paragraphs = (0 ..< count).map { index in
                    Overlap.paragraph(
                        index,
                        top: index == 0
                            ? 0 : CGFloat(Int.random(in: 0 ... 15, using: &generator) * 16),
                        lineCount: Int.random(in: 1 ... 6, using: &generator)
                    )
                }
                let segment = CGFloat(Int.random(in: 40 ... 200, using: &generator))
                let isMerged = seed % 2 == 1
                let anchor = Int.random(in: 0 ..< count, using: &generator)
                func pieces(hasOverlay: Bool) throws -> [HwpTableCellFrame] {
                    var placement = HwpTableCellContentPlacement()
                    placement.freeOverlays = hasOverlay ? [0: anchor] : [:]
                    return try Self.pieces(of: Self.rows(
                        paragraphs, isMerged: isMerged, placement: placement,
                        shapes: hasOverlay ? [CGRect(x: 0, y: 5000, width: 5, height: 5)] : []
                    ), segment: segment)
                }
                let plain = try pieces(hasOverlay: false)
                let overlaid = try pieces(hasOverlay: true)
                let label = "\(seed)번 배치, \(segment)pt, 앵커 \(anchor)"
                expect(overlaid.map(\.cellFrame.height))
                    .to(equal(plain.map(\.cellFrame.height)), description: label)
                expect(overlaid.map(\.shapes.count).reduce(0, +)).to(equal(1), description: label)
            }
        }

        private typealias VerticalAlignment = CoreHwp.HwpListHeaderVerticalAlignment

        /// `paragraphs`를 담은 칸 — `isMerged`면 두 행을 덮는다.
        private static func rows(
            _ paragraphs: [HwpLaidOutParagraph], isMerged: Bool,
            placement: HwpTableCellContentPlacement, shapes: [CGRect] = []
        ) throws -> HwpTableRows {
            let height = placement.topMargin + placement.bottomMargin
                + (paragraphs.map(\.rect.maxY).max() ?? 0)
            let row = try HwpTableForcedSplitTests.row(
                height: height,
                paragraphs: paragraphs.map { $0.offsetBy(deltaY: placement.topMargin) },
                shapes: shapes
            )
            let cell = try XCTUnwrap(row.cells.first).withContentPlacement(placement)
            guard isMerged else {
                return HwpTableRows([HwpTableRowFrame(rowFrame: row.rowFrame, cells: [cell])])
            }
            let frames = [0, 1].map {
                CGRect(x: 0, y: CGFloat($0) * height / 2, width: 400, height: height / 2)
            }
            return HwpTableRows([
                HwpTableRowFrame(rowFrame: frames[0], cells: [HwpTableCellFrame(
                    cellFrame: cell.cellFrame, row: 0, column: 0, rowSpan: 2, columnSpan: 1,
                    paragraphs: cell.paragraphs, borders: cell.borders, fillColor: nil,
                    nestedTables: [], images: [], shapes: cell.shapes, textboxes: []
                ).withContentPlacement(placement)]),
                HwpTableRowFrame(rowFrame: frames[1], cells: []),
            ])
        }

        /// `rows`를 쪽 끝 자르기로 끝까지 나눈 칸들
        private static func pieces(
            of source: HwpTableRows, segment: CGFloat
        ) -> [HwpTableCellFrame] {
            var rows = source
            var pieces: [HwpTableCellFrame] = []
            while !rows.isEmpty, pieces.count < 100 {
                let fill = HwpTableSplitter.forcedPageEndFill(rows: rows, remaining: segment)
                pieces += fill.segment.flatMap(\.cells)
                fill.advance(&rows)
            }
            return pieces
        }
    }
#endif
