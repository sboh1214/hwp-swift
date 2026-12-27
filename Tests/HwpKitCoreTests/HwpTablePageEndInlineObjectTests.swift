import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 저장본 줄 캐시가 우리 줄들보다 낮은 칸 문단을 쪽 끝에서 가를 때 그 줄 안의 개체 — 절단 자리는 캐시
    /// 비율로 줄지만 개체는 줄과 함께 그려진 자리에 있다. 글줄은 줄 상자 10pt + 간격 6pt다.
    final class HwpTablePageEndInlineObjectTests: XCTestCase {
        private static let lineCount = 8

        /// `marked`번째 줄 끝에 6pt 도형이 있는 여덟 줄 문단 — 저장본은 `cachedLines`줄로 적었다.
        private static func paragraph(
            marked: Int, cachedLines: Int
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.splitParagraphWithControlMarkers(
                lines: (0 ..< lineCount).map { (characters: 3, marker: $0 == marked) },
                segments: (0 ..< cachedLines).map {
                    (location: Int32($0) * 1600, height: 1000, textStart: UInt32($0) * 4)
                },
                markerCode: 11
            )
            paragraph.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 600, height: 600)),
            ]
            return paragraph
        }

        private static func rows(
            _ paragraphs: [CoreHwp.HwpParagraph], rowHeight: CoreHwp.HWPUNIT = 9000,
            index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) throws -> [HwpTableRowFrame] {
            try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [rowHeight], cellParagraphs: [[paragraphs]]
                ),
                availableWidth: 400, index: index
            ).get().rows
        }

        private static func shapes(_ cell: HwpTableCellFrame) -> [CGRect] {
            cell.shapes.map(\.rect) + cell.textboxes.map(\.rect)
        }

        /// 조각마다 (문단이 `앞`·`뒤`가 아닌) 갈린 문단의 상단
        private static func paragraphTop(_ cell: HwpTableCellFrame) -> CGFloat? {
            cell.paragraphs.first { $0.attributedString.string.contains("가") }?.rect.minY
        }

        /// 줄 안 개체는 제 줄이 남은 조각에, 그 줄에서의 자리 그대로 놓인다.
        func testInlineObjectStaysWithItsLine() throws {
            for cachedLines in [3, 5, 8] {
                for marked in 0 ..< Self.lineCount {
                    let rows = try Self.rows([
                        try Self.paragraph(marked: marked, cachedLines: cachedLines),
                        try HwpSynthetic.textParagraph("뒤"),
                    ])
                    let whole = rows[0].cells[0]
                    let label = "캐시 \(cachedLines)줄, 도형 \(marked)번째 줄"
                    expect(whole.paragraphs[0].frame.lines.count).to(equal(Self.lineCount))
                    expect(whole.paragraphs[0].rect.height)
                        .to(beCloseTo(CGFloat(cachedLines) * 16, within: 0.01), description: label)
                    let drawn = try XCTUnwrap(Self.shapes(whole).first, label)
                    let fill = try XCTUnwrap(
                        HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 28), label
                    )
                    let pieces = [fill.segment[0], try XCTUnwrap(fill.replacement)].map(\.cells[0])
                    let counts = pieces.map { $0.paragraphs.filter {
                        $0.attributedString.string.contains("가")
                    }.reduce(0) { $0 + $1.frame.lines.count } }
                    expect(counts).to(equal([2, Self.lineCount - 2]), description: label)
                    let piece = marked < 2 ? 0 : 1
                    expect(pieces.map { Self.shapes($0).count })
                        .to(equal(piece == 0 ? [1, 0] : [0, 1]), description: label)
                    // 줄은 문단 상단에서 16pt마다 선다.
                    let line = CGFloat(marked - (piece == 0 ? 0 : 2)) * 16
                    let top = try XCTUnwrap(Self.paragraphTop(pieces[piece]), label)
                    let offset = drawn.minY - whole.paragraphs[0].rect.minY - CGFloat(marked) * 16
                    expect(Self.shapes(pieces[piece]).first?.minY)
                        .to(beCloseTo(top + line + offset, within: 0.01), description: label)
                }
            }
        }

        /// 캐시보다 아래로 그려진 줄의 개체도 제 줄을 따라간다 — 그려진 자리로만 가르면 남은 문단의 도형이 다음 조각으로 간다.
        /// 저장본의 줄이 들어가는 문단은 통째로 남되, 그 개체가 쪽 끝 아래에 그려지면 우리 줄에서 갈린다.
        func testInlineObjectFollowsItsLineInAnOverrunningParagraph() throws {
            struct Case {
                let marked: Int
                let index: Int
                let remaining: CGFloat
                /// 조각마다 그 문단의 줄 수
                let lines: [Int]
            }
            for expected in [
                Case(marked: 0, index: 0, remaining: 28, lines: [8, 0]),
                Case(marked: 7, index: 0, remaining: 28, lines: [2, 6]),
                Case(marked: 7, index: 1, remaining: 14, lines: [0, 8]),
            ] {
                var paragraphs = [
                    try Self.paragraph(marked: expected.marked, cachedLines: 1),
                    try HwpSynthetic.textParagraph("뒤"), try HwpSynthetic.textParagraph("끝"),
                ]
                paragraphs.swapAt(0, expected.index)
                let rows = try Self.rows(paragraphs)
                let whole = rows[0].cells[0]
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                    rows: rows[...], remaining: expected.remaining
                ))
                let pieces = [fill.segment[0], try XCTUnwrap(fill.replacement)].map(\.cells[0])
                let label = "\(expected)"
                expect(pieces.map { $0.paragraphs.filter {
                    $0.attributedString.string.contains("가")
                }.reduce(0) { $0 + $1.frame.lines.count } })
                    .to(equal(expected.lines), description: label)
                let piece = expected.marked < expected.lines[0] ? 0 : 1
                expect(pieces.map { Self.shapes($0).count })
                    .to(equal(piece == 0 ? [1, 0] : [0, 1]), description: label)
                // 줄은 문단 상단에서 16pt마다 선다.
                let original = try XCTUnwrap(Self.shapes(whole).first).minY
                    - whole.paragraphs[expected.index].rect.minY
                let dropped = CGFloat(piece == 0 ? 0 : expected.lines[0]) * 16
                expect(Self.shapes(pieces[piece]).first.map {
                    $0.minY - (Self.paragraphTop(pieces[piece]) ?? 0)
                }).to(beCloseTo(original - dropped, within: 0.01), description: label)
            }
        }

        /// 세 조각으로 이어 갈려도 줄마다 제 도형을 지킨다.
        func testInlineObjectSurvivesRepeatedCuts() throws {
            for marked in 0 ..< Self.lineCount {
                var rest = try Self.rows([
                    try HwpSynthetic.textParagraph("앞"),
                    try Self.paragraph(marked: marked, cachedLines: 5),
                ])[...]
                var line = 0
                var found: [Int] = []
                for _ in 0 ..< 8 where !rest.isEmpty {
                    let fill = try XCTUnwrap(
                        HwpTableSplitter.fillToPageEnd(rows: rest, remaining: 28)
                    )
                    let cell = fill.segment[0].cells[0]
                    let lines = cell.paragraphs.filter { $0.attributedString.string.contains("가") }
                        .reduce(0) { $0 + $1.frame.lines.count }
                    if let shape = Self.shapes(cell).first, let top = Self.paragraphTop(cell) {
                        found.append(line + Int(((shape.minY - top) / 16).rounded(.down)))
                    }
                    line += lines
                    fill.advance(&rest)
                }
                expect(found).to(equal([marked]), description: "도형 \(marked)번째 줄")
                expect(line).to(equal(Self.lineCount))
            }
        }

        /// 줄 간격이 글자보다 좁으면 줄 안 개체가 다음 줄이 시작하는 자리보다 아래에 그려진다 — 그려진 자리가 아니라
        /// 제 줄로 가른다. 줄 상자 10pt가 5pt마다 선다.
        func testInlineObjectStaysWithItsLineWhenLinesOverlap() throws {
            let index = try HwpTablePageEndPieceTests.index(lineSpacing: 50)
            for marked in 0 ..< Self.lineCount {
                var paragraph = try HwpSynthetic.splitParagraphWithControlMarkers(
                    lines: (0 ..< Self.lineCount).map { (characters: 3, marker: $0 == marked) },
                    segments: (0 ..< Self.lineCount).map {
                        (location: Int32($0) * 500, height: 1000, textStart: UInt32($0) * 4)
                    },
                    markerCode: 11
                )
                paragraph.ctrlHeaderArray = [
                    .genShapeObject(HwpSynthetic.inlineShapeObject(width: 200, height: 200)),
                ]
                let rows = try Self.rows([paragraph], index: index)
                let whole = rows[0].cells[0]
                let label = "도형 \(marked)번째 줄"
                expect(whole.paragraphs[0].frame.lines.count).to(equal(Self.lineCount))
                let drawn = try XCTUnwrap(Self.shapes(whole).first, label)
                expect(drawn.minY - whole.paragraphs[0].rect.minY)
                    .to(beGreaterThan(CGFloat(marked) * 5 + 5), description: label)
                for kept in 1 ..< Self.lineCount {
                    let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                        rows: rows[...], remaining: CGFloat(kept) * 5 + 7
                    ), label)
                    let pieces = [fill.segment[0], try XCTUnwrap(fill.replacement)].map(\.cells[0])
                    expect(pieces[0].paragraphs.reduce(0) { $0 + $1.frame.lines.count })
                        .to(equal(kept), description: label)
                    expect(pieces.map { Self.shapes($0).count })
                        .to(equal(marked < kept ? [1, 0] : [0, 1]), description: "\(label), \(kept)줄")
                }
            }
        }

        /// 줄마다 이어지는 긴 칸도 조각마다 제 개체의 자리만 싣는다 — 남은 칸 전체의 자리를 조각마다 싣고 쪽에
        /// 쌓이면 메모리가 개체 수의 제곱으로 는다.
        func testPiecesCarryOnlyTheirOwnObjects() throws {
            let count = 40
            var rest = try Self.rows((0 ..< count).map { _ in
                try Self.paragraph(marked: 0, cachedLines: Self.lineCount)
            })[...]
            var carried = 0
            var drawn = 0
            for _ in 0 ..< count * Self.lineCount where !rest.isEmpty {
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rest, remaining: 28)
                )
                let cell = fill.segment[0].cells[0]
                carried += cell.contentPlacement.lineObjects.count
                drawn += Self.shapes(cell).count
                fill.advance(&rest)
            }
            expect(rest).to(beEmpty())
            expect(drawn).to(equal(count))
            // 칸이 끝나는 조각은 나누기 전 칸의 자리를 통째로 들고 있을 수 있다 — 칸마다 한 벌이다.
            expect(carried).to(beLessThanOrEqualTo(2 * count))
        }
    }
#endif
