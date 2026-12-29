import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 조각으로 나누는 표의 남은 행(`HwpTableRows`) — 바뀐 첫 행과 늘어난 높이만 적어도, 조각마다 남은 행을 모두 만들어
    /// 둔 것과 같은 자리에 놓인다.
    final class HwpTableRowsTests: XCTestCase {
        /// 20pt 행 `rowCount`개 — 첫 열은 행마다 한 칸(글은 일곱 행마다)이고, `spans`(덮는 행 수, 줄 높이, 줄 수)는
        /// 저마다 한 열에서 첫 행부터 뻗은 칸이다. 그 뒤 열은 여섯째 행부터 아홉 행씩 덮는 칸들이다.
        private static func rows(
            count rowCount: Int, spans: [(rows: Int, pitch: CGFloat, lines: Int)],
            alignment: CoreHwp.HwpListHeaderVerticalAlignment
        ) throws -> [HwpTableRowFrame] {
            let model = try XCTUnwrap(try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [1000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("줄")]]]
                ), availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows.first?.cells.first)
            let line = try XCTUnwrap(model.paragraphs.first)
            func cell(
                _ row: Int, _ column: Int, span: (rows: Int, pitch: CGFloat, lines: Int)
            ) -> HwpTableCellFrame {
                let frame = CGRect(
                    x: CGFloat(column) * 50, y: CGFloat(row) * 20,
                    width: 50, height: CGFloat(span.rows) * 20
                )
                var placement = HwpTableCellContentPlacement()
                placement.alignment = alignment
                return HwpTableCellFrame(
                    cellFrame: frame, row: row, column: column, rowSpan: span.rows, columnSpan: 1,
                    paragraphs: (0 ..< span.lines).map { index in
                        HwpLaidOutParagraph(
                            attributedString: line.attributedString, frame: line.frame,
                            rect: CGRect(origin: frame.origin, size: line.rect.size)
                                .offsetBy(dx: 0, dy: CGFloat(index) * span.pitch),
                            paragraphId: UInt32(row + index), heightIsMeasured: true
                        )
                    },
                    borders: model.borders, fillColor: nil
                ).withContentPlacement(placement)
            }
            let spanning = spans.enumerated().map { cell(0, $0.offset + 1, span: $0.element) }
            return (0 ..< rowCount).map { row in
                var cells = [cell(row, 0, span: (1, 20, row % 7 == 0 ? 1 : 0))] + (row == 0 ? spanning : [])
                if row % 9 == 5 {
                    cells.append(cell(row, spans.count + 1, span: (min(9, rowCount - row), 20, 2)))
                }
                return HwpTableRowFrame(
                    rowFrame: CGRect(x: 0, y: CGFloat(row) * 20, width: 400, height: 20), cells: cells
                )
            }
        }

        /// 행·칸·문단의 자리를 한 줄로 편 것
        private static func places(_ rows: [HwpTableRowFrame]) -> [CGFloat] {
            func numbers(_ rect: CGRect) -> [CGFloat] {
                [rect.minX, rect.minY, rect.width, rect.height]
            }
            return rows.flatMap { row in
                numbers(row.rowFrame) + row.cells.flatMap { cell in
                    numbers(cell.cellFrame) + [CGFloat(cell.column), CGFloat(cell.paragraphs.count)]
                        + cell.paragraphs.flatMap { [CGFloat($0.paragraphId)] + numbers($0.rect) }
                }
            }
        }

        func testRecordedGrowthMatchesRebuiltRows() throws {
            for alignment in [CoreHwp.HwpListHeaderVerticalAlignment.top, .center, .bottom] {
                for room in [CGFloat(48), 90, 100, 230] {
                    let label = "\(alignment) \(room)"
                    // 끝나는 행이 다른 병합 칸들 — 조각마다 줄이 자리보다 8pt 덜 나가, 여러 행이 자란다.
                    let spans = [(120, 20), (90, 20), (90, 45), (60, 30), (119, 25)].map { rows, height in
                        let perPage = max(1, Int(room) / height)
                        let pitch = (room - 8) / CGFloat(perPage)
                        return (rows: rows, pitch: pitch, lines: Int(CGFloat(rows) * 20 / pitch))
                    }
                    let source = try Self.rows(count: 120, spans: spans, alignment: alignment)
                    var recorded = HwpTableRows(source)
                    var rebuilt = source[...]
                    var grew = 0
                    while !recorded.isEmpty {
                        let fill = HwpTableSplitter.forcedPageEndFill(
                            rows: recorded, remaining: room
                        )
                        let expected = HwpTableSplitter.forcedPageEndFill(
                            rows: rebuilt, remaining: room
                        )
                        expect(Self.places(fill.segment)).to(
                            beCloseTo(Self.places(expected.segment), within: 0.001),
                            description: label
                        )
                        grew += expected.replacements.count > 1 ? 1 : 0
                        fill.advance(&recorded)
                        expected.advance(&rebuilt)
                        expect(recorded.count).to(equal(rebuilt.count), description: label)
                        guard recorded.count == rebuilt.count else { return }
                        expect(Self.places(Array(recorded))).to(
                            beCloseTo(Self.places(Array(rebuilt)), within: 0.001),
                            description: label
                        )
                        expect(recorded.indices.map { recorded.rowFrame(at: $0) })
                            .to(equal(recorded.map(\.rowFrame)), description: label)
                        expect(recorded.indices.map { recorded.extent(at: $0) }).to(
                            beCloseTo(rebuilt.map(\.extent), within: 0.001), description: label
                        )
                        // 앞의 몇 행만 떼어 내도 같다 — 칸이 덮는 마지막 행이 그 밖에 있어도 그렇다 (PR 리뷰).
                        for count in [2, 10] where count < recorded.count {
                            expect(Self.places(Array(recorded.prefix(count)))).to(
                                beCloseTo(Self.places(Array(rebuilt.prefix(count))), within: 0.001),
                                description: "\(label), 앞 \(count)행"
                            )
                        }
                    }
                    expect(grew).to(beGreaterThan(1), description: label)
                }
            }
        }
    }
#endif
