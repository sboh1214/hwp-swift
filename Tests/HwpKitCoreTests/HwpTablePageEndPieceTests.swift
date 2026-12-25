import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에서 가른 칸 조각의 내용 기하 (`HwpTableCellPieces`) — 문단 위 간격과, 저장본 줄 캐시가 우리 줄
    /// 나눔과 다른 문단. 글줄은 줄 상자 10pt + 간격 6pt다.
    final class HwpTablePageEndPieceTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 통째로 다음 조각으로 가는 문단은 문단 위 간격을 조각 맨 위에서도 지킨다 — 한글 12.30 실측
        /// (2026-12-25, 간격 20pt). 문단 안에서 갈린 나머지 줄에는 간격이 없다.
        func testMovedParagraphKeepsItsSpacingBefore() throws {
            let index = HwpIndex(
                charShapes: [0: try HwpNumberingHeadingRenderTests.charShape(baseSize: 1000)],
                // 저장값은 두 배다 — 1번은 문단 위 10pt
                paraShapes: [0, 1].reduce(into: [:]) {
                    $0[$1] = CoreHwp.HwpParaShape(
                        property1: 0, marginLeft: 0, paragraphSpacingTop: Int32($1) * 2000,
                        tabDefId: 0, lineSpacing2: 160
                    )
                },
                borderFills: [:], tabDefs: [:], styles: [:], bullets: [:], numberings: [:],
                binData: [:], faceNamesKorean: [:], faceNamesEnglish: [:], faceNamesChinese: [:],
                faceNamesJapanese: [:], faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
            for (text, movesWhole) in [("간격", true), (String(repeating: "가", count: 60), false)] {
                var spaced = try HwpSynthetic.textParagraph(text)
                spaced.paraHeader = try HwpSynthetic.outlineParaHeader(
                    paraShapeId: 1, paraStyleId: 0
                )
                let rows = try Self.rows([try HwpSynthetic.textParagraph("앞"), spaced], index: index)
                let paragraphs = rows[0].cells[0].paragraphs
                expect(paragraphs[1].rect.minY - paragraphs[0].rect.maxY)
                    .to(beCloseTo(10, within: 0.01))
                // 앞 16 + 간격 10 + 줄 상자 10 = 36
                let cut: CGFloat = movesWhole ? 30 : 40
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: cut)
                )
                let next = try XCTUnwrap(fill.replacement)
                let first = try XCTUnwrap(next.cells[0].paragraphs.first)
                let lead: CGFloat = movesWhole ? 10 : 0
                expect(first.rect.minY - next.rowFrame.minY).to(beCloseTo(lead, within: 0.01))
                if movesWhole {
                    // 행 높이에도 든다: 간격 10 + 줄 상자 10
                    expect(next.rowFrame.height).to(beGreaterThanOrEqualTo(20 - 0.01))
                }
            }
        }

        /// 저장본 줄 캐시로 잰 높이가 우리 줄 수보다 작은 문단은, 캐시 높이가 들어가면 가르지 않고 갈라도 두
        /// 조각의 높이가 양수다 — 줄 전진량만 더하면 아래 조각의 높이가 음수가 된다.
        func testParagraphShorterThanItsLinesKeepsValidPieces() throws {
            let text = String(repeating: "가", count: 80)
            for (cachedLines, cut, splits) in [(1, CGFloat(28), false), (2, 28, false), (3, 28, true)] {
                let paragraph = try HwpSynthetic.lineSegParagraph(
                    text, segments: (0 ..< cachedLines).map { (Int32($0) * 1600, 1000) }
                )
                let rows = try Self.rows([paragraph, try HwpSynthetic.textParagraph("뒤")])
                let whole = rows[0].cells[0].paragraphs[0]
                expect(whole.frame.lines.count) > cachedLines
                expect(whole.rect.height).to(beCloseTo(CGFloat(cachedLines) * 16, within: 0.5))
                let label = "캐시 \(cachedLines)줄"
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: cut), label
                )
                let top = try XCTUnwrap(fill.segment.first?.cells.first?.paragraphs)
                let next = try XCTUnwrap(fill.replacement)
                let bottom = next.cells[0].paragraphs
                expect(top.count + bottom.count).to(equal(splits ? 3 : 2), description: label)
                expect((top + bottom).allSatisfy { $0.rect.height > 0 })
                    .to(beTrue(), description: label)
                expect((top + bottom).filter { $0.attributedString.string != "뒤" }
                    .reduce(0) { $0 + $1.rect.height })
                    .to(beCloseTo(whole.rect.height, within: 0.01), description: label)
                // 아래 조각의 문단들은 행 안에서 위부터 겹치지 않고 선다.
                var cursor = next.rowFrame.minY
                for paragraph in bottom {
                    expect(paragraph.rect.minY)
                        .to(beGreaterThanOrEqualTo(cursor - 0.01), description: label)
                    cursor = paragraph.rect.maxY
                }
            }
        }

        private static func rows(
            _ paragraphs: [CoreHwp.HwpParagraph],
            index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) throws -> [HwpTableRowFrame] {
            try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [8000], cellParagraphs: [[paragraphs]]
                ),
                availableWidth: 400, index: index
            ).get().rows
        }
    }
#endif
