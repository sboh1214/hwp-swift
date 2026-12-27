import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 우리 줄들이 저장본 줄 캐시보다 아래까지 그려지는 칸 문단을 쪽 끝에서 가를 때, 그 넘친 줄에 놓인 개체 — 캐시의 마지막
    /// 줄까지만 보고 문단을 통째로 위에 남기면 도형·글상자·그림이 쪽 밖에 그려진다. 글줄은 줄 상자 10pt + 간격 6pt다.
    final class HwpTablePageEndOverrunObjectTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        private static let lineCount = 6

        private enum Kind: CaseIterable {
            case shape, textbox, picture

            func object() throws -> CoreHwp.HwpGenShapeObject {
                switch self {
                case .shape: HwpSynthetic.inlineShapeObject(width: 600, height: 600)
                case .textbox:
                    try HwpSynthetic.inlineTextboxObject(width: 600, height: 600, text: "")
                case .picture:
                    HwpSynthetic.inlinePictureObject(width: 600, height: 600, binItemId: 1)
                }
            }
        }

        /// `marked`번째 줄 끝에 6pt 개체가 있는 여섯 줄 문단 — 저장본은 `cachedLines`줄로 적었다.
        private static func paragraph(
            _ kind: Kind = .shape, marked: Int, cachedLines: Int = 1
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.splitParagraphWithControlMarkers(
                lines: (0 ..< lineCount).map { (characters: 3, marker: $0 == marked) },
                segments: (0 ..< cachedLines).map {
                    (location: Int32($0) * 1600, height: 1000, textStart: UInt32($0) * 4)
                },
                markerCode: 11
            )
            paragraph.ctrlHeaderArray = [.genShapeObject(try kind.object())]
            return paragraph
        }

        /// 40pt 도형과 10pt 도형이 나란한 한 줄 문단 — 저장본은 그 줄을 10pt로 적었다.
        private static func shortLine() throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.lineSegParagraph("", segments: [(0, 1000)])
            paragraph.paraText?.charArray = Array(
                repeating: CoreHwp.HwpChar(type: .extended, value: 11), count: 2
            )
            paragraph.ctrlHeaderArray = [4000, 1000].map {
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 1000, height: $0))
            }
            return paragraph
        }

        private static func table(
            _ paragraphs: [CoreHwp.HwpParagraph],
            alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top
        ) -> CoreHwp.HwpTable {
            var table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [15000], cellParagraphs: [[paragraphs]]
            )
            table.cellArray[0].header.propertyInfo.verticalAlignment = alignment
            return table
        }

        private static func rows(_ table: CoreHwp.HwpTable) throws -> HwpTableRows {
            HwpTableRows(try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows)
        }

        private static func objects(_ cell: HwpTableCellFrame) -> [CGRect] {
            cell.shapes.map(\.rect) + cell.textboxes.map(\.rect) + cell.images.map(\.visibleRect)
        }

        /// 쪽마다 이어 가른 조각과 그 조각이 쪽에서 쓸 수 있던 높이
        private static func pieces(
            of table: CoreHwp.HwpTable, first: CGFloat, page: CGFloat
        ) throws -> [(cell: HwpTableCellFrame, room: CGFloat)] {
            var rest = try rows(table)
            var pieces: [(cell: HwpTableCellFrame, room: CGFloat)] = []
            // 첫 쪽에서 시작하지 못하면 다음 쪽이다.
            let starts = HwpTableSplitter.fillToPageEnd(rows: rest, remaining: first) != nil
            while !rest.isEmpty, pieces.count < 60 {
                let room = starts && pieces.isEmpty ? first : page
                let fill = HwpTableSplitter.fillToPageEnd(rows: rest, remaining: room)
                    ?? HwpTableSplitter.forcedPageEndFill(rows: rest, remaining: room)
                pieces.append((fill.segment[0].cells[0], room))
                fill.advance(&rest)
            }
            expect(rest.isEmpty) == true
            return pieces
        }

        /// 넘친 줄의 개체는 제 줄과 함께 다음 조각으로 간다 — 어느 조각에서도 쪽 밖에 그려지지 않는다.
        func testObjectsOnOverrunningLinesStayInsideTheirPiece() throws {
            for kind in Kind.allCases {
                for alignment in [CoreHwp.HwpListHeaderVerticalAlignment.top, .center, .bottom] {
                    for (cachedLines, marked) in [(1, 0), (1, 2), (1, 5), (2, 3), (2, 5), (4, 5)] {
                        for index in 0 ..< 3 {
                            var paragraphs = try Support.lines("줄", 2)
                            paragraphs.insert(
                                try Self.paragraph(kind, marked: marked, cachedLines: cachedLines),
                                at: index
                            )
                            let table = Self.table(paragraphs, alignment: alignment)
                            for first in stride(from: CGFloat(14), through: 110, by: 8) {
                                let label = "\(kind) \(alignment) 캐시 \(cachedLines)줄, "
                                    + "\(index)번째 문단 \(marked)번째 줄, 남은 \(first)"
                                let pieces = try Self.pieces(of: table, first: first, page: 120)
                                expect(pieces.reduce(0) { $0 + Self.objects($1.cell).count })
                                    .to(equal(1), description: label)
                                for (cell, room) in pieces {
                                    expect(Self.objects(cell).map(\.maxY).max() ?? 0).to(
                                        beLessThanOrEqualTo(cell.cellFrame.minY + room + 0.5),
                                        description: label
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        /// 넘친 줄에서 갈린 문단도 줄을 빠뜨리거나 되풀이하지 않는다.
        func testOverrunningParagraphKeepsEveryLine() throws {
            for marked in 0 ..< Self.lineCount {
                let table = Self.table([
                    try HwpSynthetic.textParagraph("앞"), try Self.paragraph(marked: marked),
                    try HwpSynthetic.textParagraph("뒤"),
                ])
                for first in stride(from: CGFloat(30), through: 110, by: 8) {
                    let pieces = try Self.pieces(of: table, first: first, page: 120)
                    let text = pieces.flatMap(\.cell.paragraphs)
                        .map { $0.attributedString.string.filter { "앞가뒤".contains($0) } }.joined()
                    expect(text).to(equal(
                        "앞" + String(repeating: "가", count: 3 * Self.lineCount) + "뒤"
                    ), description: "\(marked)번째 줄, 남은 \(first)")
                }
            }
        }

        /// 저장본이 개체보다 낮게 적은 줄은 그려지는 높이로 본다 — 그 줄이 안 들어가면 표는 다음 쪽에서 시작한다.
        func testLineShorterThanItsObjectDoesNotStartAboveThePageEnd() throws {
            let rows = try Self.rows(Self.table([try Self.shortLine(), try Self.shortLine()]))
            let whole = rows[0].cells[0]
            expect(whole.paragraphs[0].rect.height).to(beCloseTo(16, within: 0.01))
            expect(whole.shapes[0].rect.height).to(beCloseTo(40, within: 0.01))
            expect(HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 26)).to(beNil())
            // 첫 문단(0~40)은 들어가고, 16pt에서 시작하는 둘째 문단은 안 들어간다.
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows, remaining: 50))
            expect(fill.segment[0].cells[0].shapes.count) == 2
            expect(fill.replacement?.cells[0].shapes.count) == 2
        }

        /// 문서로 조판해도 쪽 본문보다 아래에 그려지는 도형이 없다.
        func testPagesHoldEveryObject() async throws {
            for lead in 0 ..< 12 {
                var host = try HwpSynthetic.textParagraph("앵커")
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    Self.table([
                        try Self.shortLine(), try Self.paragraph(marked: 5), try Self.shortLine(),
                    ]),
                    treatAsChar: false, textWrap: .topAndBottom
                ))]
                let pages = try await Support.pages(
                    bodyParagraphs: try Support.lines("채움", lead) + [host]
                )
                let top = try XCTUnwrap(pages.first?.blocks.first?.frame.minY)
                var count = 0
                for page in pages {
                    for (frame, table) in Support.tables(on: page) {
                        for rect in table.rows.flatMap(\.cells).flatMap(Self.objects) {
                            count += 1
                            expect(frame.minY + rect.maxY).to(
                                beLessThanOrEqualTo(top + 200.8 + 0.5), description: "채움 \(lead)"
                            )
                        }
                    }
                }
                expect(count).to(equal(5), description: "채움 \(lead)")
            }
        }
    }
#endif
