import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 단보다 큰 행을 그 자리에서 자를 때(`HwpTableCellForcedCut`) 단보다 큰 줄의 글이 실리는 조각 (PR 리뷰).
    final class HwpTableForcedSplitLineTests: XCTestCase {
        private static let text = "가나다라마바사아자차카타"

        /// 고정 줄 간격이 단보다 크면 글은 줄 자리의 맨 위에 있다 — 줄을 제자리 그대로 아래로 보내면 조각 위로 나간다.
        func testLinesSpacedWiderThanTheColumnStayInTheirPieces() throws {
            let index = try Self.fixedSpacing(300)
            for margin in [0, 500] as [CoreHwp.HWPUNIT16] {
                for prefix in [[], ["앞"]] {
                    let paragraphs = try (prefix + [Self.text]).map(HwpSynthetic.textParagraph)
                    let pieces = try Self.pieces(of: [paragraphs], margin: margin, index: index)
                    let label = "여백 \(margin), 앞 문단 \(prefix.count)개"
                    try Self.expectLinesInside(
                        pieces, text: (prefix + [Self.text]).joined(), label: label
                    )
                    // 칸 여백만 담은 조각은 없다.
                    expect(pieces.first?.rowFrame.height)
                        .to(beCloseTo(200, within: 0.5), description: label)
                }
            }
        }

        /// 단보다 큰 개체가 든 줄은 글이 맨 아래에 있다 — 줄이 하나뿐인 문단도 글은 개체의 끝을 따라간다.
        func testTextBesideAnObjectTallerThanTheColumnFollowsItsBaseline() throws {
            let index = try HwpTablePageEndPieceTests.index(lineSpacing: 160)
            for height in [19000, 19600, 20000, 20400, 25000, 39800, 40300, 45000] as [CoreHwp.HWPUNIT] {
                for suffix in ["가", Self.text] {
                    var picture = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: suffix)
                    picture.ctrlHeaderArray = [.genShapeObject(HwpSynthetic.inlinePictureObject(
                        width: 1000, height: height, binItemId: 1
                    ))]
                    let pieces = try Self.pieces(
                        of: [[picture, HwpSynthetic.textParagraph("뒤")]], index: index
                    )
                    let label = "그림 \(height), 글 \(suffix.count)자"
                    try Self.expectLinesInside(pieces, text: suffix + "뒤", label: label)
                    let shown = pieces.flatMap(\.cells).flatMap(\.images).map(\.visibleRect.height)
                    expect(shown.reduce(0, +))
                        .to(beCloseTo(CGFloat(height) / 100, within: 0.5), description: label)
                }
            }
        }

        /// 절단선에 걸친 한 줄 문단은 통째로 다음 조각에 온다 — 위에 남기면 글이 조각 밖에 그려진다 (PR 리뷰).
        func testSingleLineParagraphsAreNotCrossedByTheCut() throws {
            let lines = (0 ..< 40).map { "\($0)줄" }
            for spacing in [160, 163, 170, 175] as [CGFloat] {
                let pieces = try Self.pieces(
                    of: [lines.map(HwpSynthetic.textParagraph)],
                    index: HwpTablePageEndPieceTests.index(shapes: [
                        0: LineBoxFixtures.paraShape(rule: .init(kind: .percent, value: spacing)),
                    ])
                )
                try Self.expectLinesInside(pieces, text: lines.joined(), label: "\(spacing)%")
                expect(pieces.count).to(beLessThanOrEqualTo(4), description: "\(spacing)%")
            }
        }

        /// 옆 칸 때문에 줄 사이에서 자르지 못해도 그 줄은 글이 놓인 조각에 있다.
        func testLinesCrossedByAnUnalignedCutStayInTheirPieces() throws {
            let index = try HwpTablePageEndPieceTests.index(shapes: [
                0: LineBoxFixtures.paraShape(rule: .init(kind: .fixed, value: 300)),
                1: LineBoxFixtures.paraShape(rule: .init(kind: .fixed, value: 17)),
            ])
            let long = String(repeating: Self.text, count: 10)
            let beside = try HwpSynthetic.styledParagraph(long, paraShapeId: 1)
            let pieces = try Self.pieces(
                of: [[HwpSynthetic.textParagraph(Self.text)], [beside]], index: index
            )
            for column in 0 ... 1 {
                try Self.expectLinesInside(
                    pieces, column: column,
                    text: column == 0 ? Self.text : long, label: "\(column)열"
                )
            }
        }

        /// 쪽보다 넓은 줄 간격의 셀 단위 표도 글을 모두 그린다.
        func testPagesDrawEveryLineSpacedWiderThanThePage() async throws {
            let index = try Self.fixedSpacing(300)
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                let paginator = try HwpPaginator(
                    sections: [HwpSynthetic.section(
                        firstParagraphControls: [
                            .section(HwpSynthetic.sectionDef(pageHeight: 30000)),
                        ],
                        bodyParagraphs: [TablePageBreakSupport.host(
                            rowHeights: [1000],
                            cells: [[HwpSynthetic.textParagraph(
                                String(repeating: Self.text, count: 3)
                            )]],
                            pageBreakProperty: 1, textWrap: wrap
                        )]
                    )],
                    index: index, fontResolver: .testDeterministic
                )
                var pieces: [HwpTableRowFrame] = []
                var count = 0
                while count < 20, let page = try await paginator.page(at: count) {
                    count += 1
                    pieces += TablePageBreakSupport.tables(on: page).flatMap(\.table.rows)
                }
                try Self.expectLinesInside(
                    pieces, text: String(repeating: Self.text, count: 3), label: "\(wrap)"
                )
            }
        }

        // MARK: 도우미

        private static func fixedSpacing(_ points: CGFloat) throws -> HwpIndex {
            try HwpTablePageEndPieceTests.index(shapes: [
                0: LineBoxFixtures.paraShape(rule: .init(kind: .fixed, value: points)),
            ])
        }

        /// 200pt 단마다 가른 한 행의 조각들
        static func pieces(
            of cells: [[CoreHwp.HwpParagraph]], rowHeight: CoreHwp.HWPUNIT = 1000,
            margin: CoreHwp.HWPUNIT16 = 0, index: HwpIndex
        ) throws -> [HwpTableRowFrame] {
            var table = HwpSynthetic.table(
                cellWidth: 5000, rowHeights: [rowHeight], cellParagraphs: [cells]
            )
            table.tableProperty.topInnerMargin = margin
            var rows = try HwpTableRows(HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: index
            ).get().rows)
            var pieces: [HwpTableRowFrame] = []
            while !rows.isEmpty, pieces.count < 20 {
                let fill = HwpTableSplitter.fillSegment(rows: rows, remaining: 200)
                pieces += fill.segment
                fill.advance(&rows)
            }
            return pieces
        }

        private static func expectLinesInside(
            _ pieces: [HwpTableRowFrame], column: Int = 0, text: String, label: String
        ) throws {
            try expectLinesInside(
                pieces.flatMap(\.cells).filter { $0.column == column }, text: text, label: label
            )
        }

        /// 글이 차례대로 한 번씩 실리고, 글이 있는 줄마다 글자 상단과 베이스라인이 제 조각 안에 있다.
        static func expectLinesInside(
            _ pieces: [HwpTableCellFrame], text: String, label: String
        ) throws {
            var drawn = ""
            for cell in pieces {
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
                        guard string != "\u{FFFC}" else { continue }
                        // 글자(10pt)의 위도 조각 안이다.
                        expect(baseline - 8.5).to(
                            beGreaterThan(cell.cellFrame.minY - 0.5),
                            description: "\(label): \(string)"
                        )
                        expect(baseline).to(
                            beLessThan(cell.cellFrame.maxY + 0.5), description: "\(label): \(string)"
                        )
                    }
                }
            }
            expect(drawn.filter { $0 != "\u{FFFC}" }).to(equal(text), description: label)
        }
    }
#endif
