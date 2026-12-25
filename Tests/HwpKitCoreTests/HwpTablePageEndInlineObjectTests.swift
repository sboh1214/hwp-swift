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
            _ paragraphs: [CoreHwp.HwpParagraph], rowHeight: CoreHwp.HWPUNIT = 9000
        ) throws -> [HwpTableRowFrame] {
            try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [rowHeight], cellParagraphs: [[paragraphs]]
                ),
                availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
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

        /// 캐시보다 아래로 그려진 줄의 개체도 문단째 남거나 문단째 옮겨진다 — 그려진 자리로만 가르면 남은
        /// 문단의 도형이 다음 조각으로 간다.
        func testInlineObjectFollowsItsWholeParagraph() throws {
            for (index, remaining) in [(0, CGFloat(28)), (1, 14)] {
                var paragraphs = [
                    try Self.paragraph(marked: 7, cachedLines: 1),
                    try HwpSynthetic.textParagraph("뒤"), try HwpSynthetic.textParagraph("끝"),
                ]
                paragraphs.swapAt(0, index)
                let rows = try Self.rows(paragraphs)
                let whole = rows[0].cells[0]
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: remaining)
                )
                let pieces = [fill.segment[0], try XCTUnwrap(fill.replacement)].map(\.cells[0])
                let label = "\(index)번째 문단"
                expect(pieces.map { Self.paragraphTop($0) != nil })
                    .to(equal(index == 0 ? [true, false] : [false, true]), description: label)
                expect(pieces.map { Self.shapes($0).count })
                    .to(equal(index == 0 ? [1, 0] : [0, 1]), description: label)
                let original = try XCTUnwrap(Self.shapes(whole).first)
                expect(Self.shapes(pieces[index]).first.map {
                    $0.minY - (Self.paragraphTop(pieces[index]) ?? 0)
                }).to(beCloseTo(
                    original.minY - whole.paragraphs[index].rect.minY, within: 0.01
                ), description: label)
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
    }
#endif
