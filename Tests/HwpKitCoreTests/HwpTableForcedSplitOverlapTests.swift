import CoreGraphics
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 음수 문단 간격으로 앞 문단보다 위에 놓이거나 겹친 문단이 있는 칸을 그 자리에서 자를 때.
    final class HwpTableForcedSplitOverlapTests: XCTestCase {
        /// 문단은 저마다 제자리로 가른다 (PR 리뷰) — 앞 문단이 아래로 간다고 그보다 위에 있는 뒤 문단까지 보내면 아래
        /// 조각의 상단 위에 그려진다.
        func testParagraphAboveAMovedOneStays() throws {
            let paragraphs = [0, 48, 16].enumerated().map { index, top in
                Self.paragraph(index, top: CGFloat(top), lineCount: 1)
            }
            let row = try HwpTableForcedSplitTests.row(paragraphs: paragraphs)
            let pieces = Self.pieces(of: row, segment: 35)
            expect(pieces.map { $0.paragraphs.map(\.paragraphId) }) == [[0, 2], [1], []]
            expect(pieces[1].paragraphs.map(\.rect.minY)) == [48]
        }

        /// 어떤 차례로 겹쳐도 글은 한 번씩만 실리고, 아래 조각의 글은 그 상단 아래에 있다. 칸이 담지 않는 겹침 개체는
        /// 앵커 문단의 첫 줄과 같은 조각에 있다.
        func testOverlappingParagraphsAndTheirObjectsKeepTheirPlaces() throws {
            var generator = SplitMix(state: 31)
            for seed in 0 ..< 300 {
                let count = Int.random(in: 2 ... 8, using: &generator)
                let paragraphs = (0 ..< count).map { index in
                    Self.paragraph(
                        index, top: CGFloat(Int.random(in: 0 ... 15, using: &generator) * 16),
                        lineCount: Int.random(in: 1 ... 6, using: &generator)
                    )
                }
                // 앵커에서 멀리 놓은 도형 — 자리로 가르면 앵커와 갈린다.
                let shapes = (0 ..< count).map { _ in
                    CGRect(
                        x: 0, y: CGFloat(Int.random(in: 0 ... 300, using: &generator)), width: 5,
                        height: 5
                    )
                }
                var row = try HwpTableForcedSplitTests.row(
                    height: 340, paragraphs: paragraphs, shapes: shapes
                )
                var placement = HwpTableCellContentPlacement()
                placement.freeOverlays = Dictionary(
                    uniqueKeysWithValues: (0 ..< count).map { ($0, $0) }
                )
                row = HwpTableRowFrame(
                    rowFrame: row.rowFrame,
                    cells: row.cells.map { $0.withContentPlacement(placement) }
                )
                let segment = CGFloat(Int.random(in: 33 ... 120, using: &generator))
                let pieces = Self.pieces(of: row, segment: segment)
                var texts = Array(repeating: "", count: count)
                for (number, piece) in pieces.enumerated() {
                    let label = "\(seed)번 배치, \(segment)pt 조각 \(number)"
                    for paragraph in piece.paragraphs {
                        let index = Int(paragraph.paragraphId)
                        if texts[index].isEmpty {
                            expect(piece.shapes.map(\.sourceOrder))
                                .to(contain(index), description: label)
                        }
                        texts[index] += paragraph.attributedString.string
                        expect(paragraph.rect.minY)
                            .to(beGreaterThanOrEqualTo(piece.top - 0.5), description: label)
                    }
                }
                expect(texts).to(
                    equal(paragraphs.map(\.attributedString.string)), description: "\(seed)번 배치"
                )
                expect(pieces.flatMap(\.shapes).map(\.sourceOrder).sorted())
                    .to(equal(Array(0 ..< count)), description: "\(seed)번 배치")
            }
        }

        /// 제자리로 가른 아래 조각은 문단 번호를 새로 매긴다 — 앞에서부터 통째로 두고 온 것이 아니라서, 줄 안 개체와 겹침
        /// 개체가 딸린 문단을 앞선 문단 수로는 못 찾는다.
        func testObjectsKeepTheirParagraphsAfterRenumbering() throws {
            let paragraphs = [(0, 1), (48, 1), (16, 1), (32, 3)].enumerated().map { index, place in
                Self.paragraph(index, top: CGFloat(place.0), lineCount: place.1)
            }
            // 절단선에 걸친 그림 하나(순서 0)와 도형들 — 0번 그림은 넷째 문단의 첫 줄에 놓였다.
            let row = try HwpTableForcedSplitTests.row(
                paragraphs: paragraphs, images: [CGRect(x: 0, y: 32, width: 5, height: 32)],
                shapes: [10, 50, 18, 34, 52, 66].map { CGRect(x: 0, y: $0, width: 5, height: 5) }
            )
            var placement = HwpTableCellContentPlacement()
            placement.freeOverlays = [1: 0, 2: 1, 3: 2, 4: 3]
            placement.lineObjects = [
                0: .init(paragraph: 3, line: 0), 5: .init(paragraph: 1, line: 0),
                6: .init(paragraph: 3, line: 2),
            ]
            var cut = try HwpTableCellForcedCut(
                XCTUnwrap(row.cells.first).withContentPlacement(placement)
            )
            // 둘째 문단은 통째로, 넷째 문단은 둘째 줄부터 아래로 간다.
            let pieces = cut.divided(at: 48)
            expect(pieces.top.paragraphs.map(\.paragraphId)) == [0, 2, 3]
            expect(pieces.bottom.paragraphs.map(\.paragraphId)) == [1, 3]
            expect(pieces.top.shapes.map(\.sourceOrder)) == [1, 3, 4]
            expect(pieces.bottom.shapes.map(\.sourceOrder)) == [2, 5, 6]
            let moved = pieces.bottom.contentPlacement
            expect(moved.isContinuation) == true
            expect(moved.overlayPosition(of: 2)) == .init(paragraph: 0, line: 0)
            expect(moved.linePosition(of: 5)) == .init(paragraph: 0, line: 0)
            expect(moved.linePosition(of: 6)) == .init(paragraph: 1, line: 1)
            // 앞 조각에 있는 줄의 그림이 잘려 이어졌다.
            expect(pieces.bottom.images.count) == 1
            expect(moved.linePosition(of: 0)).to(beNil())
            expect(moved.isLineRemainder(0)) == true
            // 앵커를 두고 온 겹침 개체는 첫 문단보다 앞에 딸린다.
            expect(placement.renumbered(3, below: { $0.paragraph == 1 ? $0 : nil })) == 0
        }

        /// 쪽에 쌓이는 위 조각은 제 개체의 자리만 든다 (PR 리뷰) — 번호를 조각마다 새로 매기는 칸에서 남은 칸 전체의 자리를
        /// 들면 쪽 수 × 개체 수만큼 쌓인다.
        func testEmittedPiecesHoldOnlyTheirOwnPlaces() throws {
            let count = 120
            for isReversed in [true, false] {
                let tops = (0 ..< count).map { CGFloat(isReversed ? count - 1 - $0 : $0) * 16 }
                var row = try HwpTableForcedSplitTests.row(
                    height: CGFloat(count) * 16,
                    paragraphs: tops.enumerated().map { Self.paragraph($0, top: $1, lineCount: 1) },
                    shapes: (tops + tops).map { CGRect(x: 0, y: $0, width: 5, height: 5) }
                )
                var placement = HwpTableCellContentPlacement()
                for index in 0 ..< count {
                    placement.lineObjects[index] = .init(paragraph: index, line: 0)
                    placement.freeOverlays[count + index] = index
                }
                row = HwpTableRowFrame(
                    rowFrame: row.rowFrame, cells: row.cells.map { $0.withContentPlacement(placement) }
                )
                var rows = HwpTableRows([row])
                var held = 0
                var drawn = 0
                while !rows.isEmpty {
                    let fill = HwpTableSplitter.fillSegment(rows: rows, remaining: 80)
                    for cell in fill.segment.flatMap(\.cells) {
                        held += cell.contentPlacement.lineObjects.count
                            + cell.contentPlacement.freeOverlays.count
                        drawn += cell.shapes.count
                    }
                    fill.advance(&rows)
                }
                expect(drawn).to(equal(2 * count), description: "거꾸로 \(isReversed)")
                // 마지막 조각은 남은 칸을 그대로 든다.
                expect(held).to(beLessThanOrEqualTo(4 * count), description: "거꾸로 \(isReversed)")
            }
        }

        /// 쪽마다 모두 다시 보는 문단은 문서의 몫에서 뗀다 — 거꾸로 놓인 문단 여럿이 쪽 수 × 문단 수만큼 들지 않는다.
        func testScatteredParagraphsCountTowardTheBudget() throws {
            let count = 1600
            for isReversed in [true, false] {
                let paragraphs = (0 ..< count).map { index in
                    Self.paragraph(
                        index, top: CGFloat(isReversed ? count - 1 - index : index) * 16,
                        lineCount: 1
                    )
                }
                var rows = try HwpTableRows([
                    HwpTableForcedSplitTests.row(
                        height: CGFloat(count) * 16, paragraphs: paragraphs
                    ),
                ])
                HwpTableSplitter.fillSegment(rows: rows, remaining: 160).advance(&rows)
                expect(rows.continuedCellCount)
                    .to(equal(isReversed ? 1 + (count - 10) / 16 : 1), description: "\(isReversed)")
            }
        }

        /// 언제나 같은 수를 내는 난수
        struct SplitMix: RandomNumberGenerator {
            var state: UInt64

            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var mixed = state
                mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
                mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
                return mixed ^ (mixed >> 31)
            }
        }

        private struct Piece {
            let top: CGFloat
            let paragraphs: [HwpLaidOutParagraph]
            let shapes: [HwpCellShape]
        }

        /// `row`를 `segment` 높이로 끝까지 자른 조각들 (한 칸 행, 표 좌표)
        private static func pieces(of row: HwpTableRowFrame, segment: CGFloat) -> [Piece] {
            var rows = HwpTableRows([row])
            var pieces: [Piece] = []
            while !rows.isEmpty, pieces.count < 100 {
                let fill = HwpTableSplitter.fillSegment(rows: rows, remaining: segment)
                pieces += fill.segment.map { row in
                    Piece(
                        top: row.rowFrame.minY, paragraphs: row.cells.flatMap(\.paragraphs),
                        shapes: row.cells.flatMap(\.shapes)
                    )
                }
                fill.advance(&rows)
            }
            return pieces
        }

        static func paragraph(
            _ index: Int, top: CGFloat, lineCount: Int
        ) -> HwpLaidOutParagraph {
            HwpLaidOutParagraph(
                attributedString: NSAttributedString(
                    string: String((0 ..< lineCount).map { Character("\($0)") })
                ),
                frame: HwpParagraphFrame(
                    totalHeight: CGFloat(lineCount) * 16,
                    lines: (0 ..< lineCount).map { line in
                        HwpLineFrame(
                            origin: CGPoint(x: 0, y: CGFloat(line) * 16), width: 100, baseline: 10,
                            attributedRange: NSRange(location: line, length: 1)
                        )
                    }
                ),
                rect: CGRect(x: 0, y: top, width: 100, height: CGFloat(lineCount) * 16),
                paragraphId: UInt32(index)
            )
        }
    }
#endif
