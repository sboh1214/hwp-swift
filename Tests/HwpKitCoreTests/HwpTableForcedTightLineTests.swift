import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 고정 줄 간격이 줄 안 개체보다 좁은 줄을 그 자리에서 가를 때(`HwpTableCellForcedCut`) 글이 실리는 조각 (PR 리뷰).
    ///
    /// 줄의 전진량은 절단선 위에서 끝나는데 글은 개체의 끝을 따라 그 아래에 그려진다.
    final class HwpTableForcedTightLineTests: XCTestCase {
        private static let long = "가나다라마바사아자차카타파하"

        func testTextDrawnBelowItsAdvanceIsCarried() throws {
            for spacing in [20, 100, 150, 180, 195] as [CGFloat] {
                for height in [22000, 25000, 30000, 45000, 70000] as [CoreHwp.HWPUNIT] {
                    for prefix in [[], ["앞"]] {
                        try Self.expectTextInside(
                            spacing: spacing, height: height, prefix: prefix, suffix: "가"
                        )
                    }
                }
            }
            // 여러 줄이면 둘째 줄부터는 개체 위에 겹쳐 놓인다.
            for (spacing, height) in [(20, 21000), (150, 30000), (180, 30000), (195, 25000)]
                as [(CGFloat, CoreHwp.HWPUNIT)]
            {
                for prefix in [[], ["앞"]] {
                    try Self.expectTextInside(
                        spacing: spacing, height: height, prefix: prefix, suffix: Self.long
                    )
                }
            }
        }

        /// 개체의 글과 그 위에 겹친 뒤 줄들이 한 조각에 다 안 들어가면 뒤 줄들은 잃지 않는다 — 줄은 차례대로만 나눈다.
        func testOverlappedLinesAreKeptWhenTheObjectLineDoesNotFit() throws {
            for spacing in [20, 100] as [CGFloat] {
                for height in [25000, 45000, 70000] as [CoreHwp.HWPUNIT] {
                    try Self.expectTextInside(
                        spacing: spacing, height: height, prefix: [], suffix: Self.long,
                        checksObjectLine: false
                    )
                }
            }
        }

        /// 쪽보다 조금 큰 그림 옆의 줄들이 모두 쪽에 들어가면 마지막 줄도 함께 둔다 — 그 줄만 넘기면 그림의 나머지가 줄이
        /// 놓였던 만큼 아래로 밀린다.
        func testLinesBesideASlicedObjectStayWithIt() throws {
            for (spacing, height) in [(20, 22000), (100, 21000)] as [(CGFloat, CoreHwp.HWPUNIT)] {
                var picture = HwpSynthetic.paragraphWithInlineControl(
                    prefix: "", suffix: "가나다라마바사아자"
                )
                picture.ctrlHeaderArray = [.genShapeObject(
                    HwpSynthetic.inlinePictureObject(width: 1000, height: height, binItemId: 1)
                )]
                let pieces = try HwpTableForcedSpanLineTests.pieces(
                    span: [picture], index: HwpTablePageEndPieceTests.index(shapes: [
                        0: LineBoxFixtures.paraShape(rule: .init(kind: .fixed, value: spacing)),
                    ])
                ).filter { !$0.images.isEmpty }
                expect(pieces.map { $0.paragraphs.map(\.frame.lines.count) })
                    .to(equal([[2], []]), description: "간격 \(spacing)")
                for piece in pieces {
                    expect(piece.images.first?.visibleRect.minY).to(
                        beCloseTo(piece.cellFrame.minY, within: 0.5), description: "간격 \(spacing)"
                    )
                }
            }
        }

        /// 줄 간격이 글꼴보다 조금 좁은 글은 줄 경계에서 가른다 — 글자가 조금 나가도 절단선을 올리지 않는다.
        func testLinesSlightlyTighterThanTheirFontAreCutAtTheirBoundary() throws {
            let text = String(repeating: Self.long, count: 40)
            for spacing in [6, 7, 8, 9] as [CGFloat] {
                let index = try HwpTablePageEndPieceTests.index(shapes: [
                    0: LineBoxFixtures.paraShape(rule: .init(kind: .fixed, value: spacing)),
                ])
                let pieces = try HwpTableForcedSplitLineTests.pieces(
                    of: [[HwpSynthetic.styledParagraph(text, paraShapeId: 0)]], index: index
                ).flatMap(\.cells)
                let counts = pieces.map { $0.paragraphs.map(\.frame.lines.count).reduce(0, +) }
                expect(counts.count).to(beGreaterThan(2), description: "간격 \(spacing)")
                expect(Set(counts.dropLast()))
                    .to(equal([Int(200 / spacing)]), description: "간격 \(spacing)")
                expect(pieces.flatMap(\.paragraphs).map(\.attributedString.string).joined()) == text
            }
        }

        private static func expectTextInside(
            spacing: CGFloat, height: CoreHwp.HWPUNIT, prefix: [String], suffix: String,
            checksObjectLine: Bool = true
        ) throws {
            let index = try HwpTablePageEndPieceTests.index(shapes: [
                0: LineBoxFixtures.paraShape(rule: .init(kind: .fixed, value: spacing)),
                1: LineBoxFixtures.paraShape(rule: .init(kind: .percent, value: 160)),
            ])
            var picture = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: suffix)
            picture.ctrlHeaderArray = [.genShapeObject(
                HwpSynthetic.inlinePictureObject(width: 1000, height: height, binItemId: 1)
            )]
            let paragraphs = try prefix.map { try HwpSynthetic.styledParagraph($0, paraShapeId: 1) }
                + [picture, HwpSynthetic.styledParagraph("뒤", paraShapeId: 1)]
            // 병합 칸을 가르는 길과 단보다 큰 행을 가르는 길
            for (name, pieces) in try [
                ("묶음", HwpTableForcedSpanLineTests.pieces(span: paragraphs, index: index)),
                ("행", HwpTableForcedSplitLineTests.pieces(
                    of: [paragraphs], rowHeight: max(68000, height + 8000), index: index
                ).flatMap(\.cells)),
            ] {
                let label = "\(name), 간격 \(spacing), 그림 \(height), 글 \(suffix.count)자, "
                    + "앞 문단 \(prefix.count)개"
                try expectTextInside(
                    pieces, text: prefix.joined() + suffix + "뒤", label: label,
                    checksObjectLine: checksObjectLine
                )
                let shown = pieces.flatMap(\.images).map(\.visibleRect.height)
                expect(shown.reduce(0, +))
                    .to(beCloseTo(CGFloat(height) / 100, within: 0.5), description: label)
            }
        }

        /// 글이 한 번씩 실리고 저마다 제 조각 안에 있다. 겹쳐 놓인 줄은 뒤 문단이 앞 조각에 실릴 수 있어 차례는 보지 않는다.
        private static func expectTextInside(
            _ pieces: [HwpTableCellFrame], text: String, label: String, checksObjectLine: Bool
        ) throws {
            var drawn = ""
            for (number, cell) in pieces.enumerated() {
                for paragraph in cell.paragraphs {
                    var top = paragraph.rect.minY
                    for (line, advance) in zip(
                        paragraph.frame.lines, HwpTableSplitter.lineAdvances(of: paragraph)
                    ) {
                        let string = (paragraph.attributedString.string as NSString)
                            .substring(with: line.attributedRange)
                        let baseline = top + line.baseline
                        drawn += string
                        top += advance
                        guard string != "\u{FFFC}",
                              checksObjectLine || !string.contains("\u{FFFC}")
                        else { continue }
                        let place = "\(label): \(string) 조각 \(number)"
                        expect(baseline - 8.5).to(
                            beGreaterThan(cell.cellFrame.minY - 0.5), description: place
                        )
                        expect(baseline).to(
                            beLessThan(cell.cellFrame.maxY + 0.5), description: place
                        )
                    }
                }
            }
            expect(String(drawn.filter { $0 != "\u{FFFC}" }.sorted()))
                .to(equal(String(text.sorted())), description: label)
        }
    }
#endif
