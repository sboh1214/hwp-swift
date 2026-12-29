import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 문단 상자의 높이와 줄들이 실제로 놓인 자리가 다른 칸을 그 자리에서 자를 때.
    final class HwpTableForcedCutExtentTests: XCTestCase {
        private typealias Lines = HwpTableForcedSplitLineTests

        /// 음수 문단 간격으로 상자가 사라진 문단도 글이 놓인 조각에 있다 (PR 리뷰) — 상자의 바닥으로 고르면 절단선에서
        /// 시작하는 글이 위 조각에 남아 통째로 그 밖에 그려진다.
        func testParagraphsCollapsedByNegativeSpacingStayWithTheirText() throws {
            // 저장본 줄 캐시의 한 줄은 16pt다. 캐시가 없으면 문단 높이는 1pt 아래로 줄지 않는다.
            for (after, lineCount) in [(-12, 1), (-16, 1), (-12, 3), (-24, 3), (-40, 3)] {
                let index = try HwpTablePageEndPieceTests.index(shapes: [
                    0: LineBoxFixtures.paraShape(rule: .init(kind: .percent, value: 160)),
                    1: LineBoxFixtures.paraShape(
                        rule: .init(kind: .percent, value: 160),
                        spacing: .init(after: CGFloat(after))
                    ),
                ])
                for isCached in [true, false] {
                    for lead in 0 ... 14 {
                        let text = String(repeating: "긴", count: lineCount * 5 - 1)
                        var flat = try HwpSynthetic.styledParagraph(text, paraShapeId: 1)
                        if isCached {
                            flat.paraLineSeg = try HwpSynthetic.lineSegParagraph(
                                text, segments: (0 ..< lineCount).map { (Int32($0) * 1600, 1000) }
                            ).paraLineSeg
                        }
                        let leading = (0 ..< lead).map { "\($0)줄" }
                        let trailing = (0 ..< 14).map { "뒤\($0)" }
                        let paragraphs = try leading.map(HwpSynthetic.textParagraph) + [flat]
                            + trailing.map(HwpSynthetic.textParagraph)
                        let pieces = try Lines.pieces(of: [paragraphs], index: index)
                        try Lines.expectLinesInside(
                            pieces.flatMap(\.cells),
                            text: (leading + [text] + trailing).joined(),
                            label: "\(after)pt \(lineCount)줄, 캐시 \(isCached), 앞 \(lead)줄"
                        )
                    }
                }
            }
        }

        /// 줄 간격이 글자보다 좁은 한 줄 문단들은 상자끼리 겹친다 — 겹친 만큼 절단선을 올리고 또 올리면 옆 칸까지 줄
        /// 사이에서 자르지 못한다.
        func testTightlySpacedParagraphsDoNotPushTheCutToTheTop() throws {
            for spacing in [60, 70, 80, 90] as [CGFloat] {
                let index = try HwpTablePageEndPieceTests.index(shapes: [
                    0: LineBoxFixtures.paraShape(rule: .init(kind: .percent, value: 160)),
                    1: LineBoxFixtures.paraShape(rule: .init(kind: .percent, value: spacing)),
                ])
                let tight = (0 ..< 80).map { "\($0)줄" }
                let long = String(repeating: "긴글", count: 90)
                let pieces = try Lines.pieces(
                    of: [
                        tight.map { try HwpSynthetic.styledParagraph($0, paraShapeId: 1) },
                        [HwpSynthetic.textParagraph(long)],
                    ], index: index
                )
                for piece in pieces {
                    let bottom = piece.rowFrame.maxY
                    for paragraph in piece.cells[1].paragraphs {
                        expect(paragraph.lastLineBottom)
                            .to(beLessThanOrEqualTo(bottom + 0.5), description: "\(spacing)%")
                    }
                }
                // 두 칸의 줄 경계가 함께 맞는 자리까지만 올라간다 (70%면 7pt와 16pt의 공배수인 112pt).
                expect(pieces.dropLast().map(\.rowFrame.height).min())
                    .to(beGreaterThan(100), description: "\(spacing)%")
                let texts = pieces.map { $0.cells[0].paragraphs.map(\.attributedString.string) }
                expect(texts.flatMap { $0 }).to(equal(tight), description: "\(spacing)%")
            }
        }

        /// 칸마다 줄이 어긋나 모든 칸의 줄 사이를 지나는 자리가 없어도 조각을 채운다 — 한 칸에 맞추고 옆 칸에 맞추기를
        /// 되풀이하면 절단선이 칸의 맨 위까지 올라가 한 줄도 안 되는 조각이 쪽마다 이어진다.
        func testLinesThatNeverLineUpStillFillThePieces() throws {
            for offset in [3, 5, 8, 11] as [CGFloat] {
                for isSplittable in [false, true] {
                    let index = try HwpTablePageEndPieceTests.index(shapes: [
                        0: LineBoxFixtures.paraShape(rule: .init(kind: .percent, value: 160)),
                        1: LineBoxFixtures.paraShape(
                            rule: .init(kind: .percent, value: 160), spacing: .init(before: offset)
                        ),
                    ])
                    let texts = (0 ..< 2).map { column in
                        (0 ..< 60).map { "\(column)칸\($0 % 10)줄" }
                    }
                    let cells = try texts.enumerated().map { column, texts in
                        let lines = isSplittable && column == 1 ? [texts.joined(separator: " ")] : texts
                        return try lines.enumerated().map { row, text in
                            try HwpSynthetic.styledParagraph(
                                text, paraShapeId: row == 0 ? UInt16(column) : 0
                            )
                        }
                    }
                    let pieces = try Lines.pieces(of: cells, index: index)
                    let label = "\(offset)pt, 긴 문단 \(isSplittable)"
                    expect(pieces.dropLast().map(\.rowFrame.height).min())
                        .to(beGreaterThan(150), description: label)
                    for (index, cell) in pieces.enumerated().flatMap({ index, row in
                        row.cells.map { (index, $0) }
                    }) {
                        for paragraph in cell.paragraphs {
                            var top = paragraph.rect.minY
                            for (line, advance) in zip(
                                paragraph.frame.lines, HwpTableSplitter.lineAdvances(of: paragraph)
                            ) {
                                let baseline = top + line.baseline
                                top += advance
                                // 글자(10pt)가 조각 밖으로 나가는 것은 1pt 안이다.
                                expect(baseline - 8.5).to(
                                    beGreaterThan(cell.cellFrame.minY - 1), description: "\(label), \(index)"
                                )
                                expect(baseline).to(
                                    beLessThan(cell.cellFrame.maxY + 1), description: "\(label), \(index)"
                                )
                            }
                        }
                    }
                    for (column, texts) in texts.enumerated() {
                        let drawn = pieces.flatMap(\.cells).filter { $0.column == column }
                            .flatMap(\.paragraphs).map(\.attributedString.string).joined()
                        expect(drawn.filter { $0 != " " }).to(equal(texts.joined()), description: label)
                    }
                }
            }
        }

        /// 큰 첫 줄을 위에 남기고 가른 아래 조각도 높이가 음수가 되지 않는다 (PR 리뷰) — 우리 줄들이 저장본 줄 캐시보다
        /// 길면 첫 줄의 전진량만으로 문단 바닥을 넘는다.
        func testLinesLongerThanTheCachedHeightLeaveAValidRemainder() throws {
            for (height, cut) in [(250, 200), (250, 249), (301, 200), (290, 40)] as [(CGFloat, CGFloat)] {
                let paragraph = HwpLaidOutParagraph(
                    attributedString: NSAttributedString(string: "가나"),
                    frame: HwpParagraphFrame(totalHeight: height, lines: [0, 300].map { top in
                        HwpLineFrame(
                            origin: CGPoint(x: 0, y: top), width: 100, baseline: 10,
                            attributedRange: NSRange(location: top > 0 ? 1 : 0, length: 1)
                        )
                    }),
                    rect: CGRect(x: 0, y: 0, width: 100, height: height), paragraphId: 0,
                    heightIsMeasured: false
                )
                let row = try HwpTableForcedSplitTests.row(height: height, paragraphs: [paragraph])
                var division = try HwpTableCellForcedCut(XCTUnwrap(row.cells.first))
                let pieces = division.divided(at: cut)
                let label = "높이 \(height), \(cut)에서"
                expect(pieces.top.paragraphs.map(\.attributedString.string))
                    .to(equal(["가"]), description: label)
                expect(pieces.bottom.paragraphs.map(\.attributedString.string))
                    .to(equal(["나"]), description: label)
                let rest = try XCTUnwrap(pieces.bottom.paragraphs.first).rect
                expect(rest.size.height).to(beGreaterThan(0), description: label)
                expect(rest.origin.y).to(beGreaterThanOrEqualTo(cut), description: label)
                expect(rest.maxY).to(beCloseTo(height, within: 0.01), description: label)
            }
        }
    }
#endif
