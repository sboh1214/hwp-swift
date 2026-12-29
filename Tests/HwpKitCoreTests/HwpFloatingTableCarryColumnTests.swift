import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 여러 단에서 표의 조각이 어느 단에 놓이는가 — 글 앞·뒤로 표와 자리 차지 표가 같다.
    final class HwpFloatingTableCarryColumnTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 바깥 여백까지는 단에 안 들어가는 행이나 제목 묶음은 다음 단이 같은 높이면 거기서 여백을 버리고 놓는다 —
        /// 여백 없이는 다음 쪽에 들어간다고 단을 비워 두지 않는다 (PR 리뷰, 한글 12.30 실측 2026-12-26).
        func testRowsThatFitOnlyWithoutMarginsUseTheNextColumn() async throws {
            for (columns, wrap) in [
                (2, .inFrontOfText), (3, .inFrontOfText), (2, .topAndBottom), (3, .topAndBottom),
            ] as [(Int, CoreHwp.HwpCommonCtrlTextWrap)] {
                // (행 높이, 쪽 경계 나눔) — 높이가 같은 두 행은 제목 묶음이다.
                for (heights, mode) in [
                    ([19700], 1), ([3000, 19700], 1),
                    ([9850, 9850, 3000], 1), ([9850, 9850, 3000], 2),
                ] as [([CoreHwp.HWPUNIT], UInt32)] {
                    let headerRowCount = heights.filter { $0 == 9850 }.count
                    let label = "\(wrap) \(columns)단, 행 \(heights), 나눔 \(mode)"
                    let host = try Support.host(
                        rowHeights: heights,
                        cells: heights.indices.map { try Support.lines("행 \($0)", 1) },
                        pageBreakProperty: mode, headerRowCount: headerRowCount,
                        textWrap: wrap
                    )
                    let pages = try await Support.pages(
                        columns: columns, bodyParagraphs: Support.lines("글", 3) + [host]
                    )
                    let first = try XCTUnwrap(pages.first)
                    let tables = Support.tables(on: first)
                    let tall = try XCTUnwrap(
                        tables.first { $0.table.rows.map(\.rowFrame.height).reduce(0, +) > 190 },
                        label
                    )
                    // 둘째 단의 맨 위에 여백 없이 놓인다.
                    expect(tall.frame.minY)
                        .to(beCloseTo(Support.bodyTop(of: first), within: 0.5), description: label)
                    let left = first.margins.left
                    let pitch = (first.size.width - left - first.margins.right + 11.34)
                        / CGFloat(columns)
                    expect(tall.frame.minX)
                        .to(beCloseTo(left + pitch, within: 3), description: label)
                }
            }
        }

        /// 제목과 함께는 그대로 안 들어가는 이월 조각 하나 — 길이는 HWPUNIT이다.
        private struct Piece {
            let label: String
            let row: CoreHwp.HWPUNIT
            /// 행에 든 줄 안 개체의 높이 — 있으면 '나눔', 없으면 '셀 단위로 나눔' 표다.
            let object: UInt32?
            let margin: CoreHwp.HWPUNIT16
            let noteLines: Int

            init(
                _ label: String, row: CoreHwp.HWPUNIT, object: UInt32? = nil,
                margin: CoreHwp.HWPUNIT16 = 283, noteLines: Int = 0
            ) {
                self.label = label
                self.row = row
                self.object = object
                self.margin = margin
                self.noteLines = noteLines
            }
        }

        /// 각주에 겹쳐 놓거나 여백을 버려 놓거나 강제로 가른 조각에도 제목을 되풀이한다 (PR 리뷰) — 한글은 이월한 조각마다
        /// 언제나 되풀이한다 (12.30 실측 2026-12-26).
        func testHeaderIsRepeatedOnPiecesThatDoNotFitAsTheyAre() async throws {
            let cases = [
                Piece("각주에 겹친 행", row: 16000, noteLines: 3),
                Piece("각주에 겹친 개체", row: 16000, object: 15600, noteLines: 3),
                Piece("여백을 버린 행", row: 16500, margin: 2000),
                Piece("여백을 버린 개체", row: 16500, object: 16100, margin: 2000),
                Piece("쪽보다 큰 개체", row: 30000, object: 29600),
            ]
            for item in cases {
                let heights = [2000, item.margin > 283 ? 8000 : 10000, item.row]
                var cells = try heights.indices.map { try Support.lines("행 \($0)", 1) }
                if let height = item.object {
                    var object = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
                    object.ctrlHeaderArray = [
                        .genShapeObject(HwpSynthetic.inlineShapeObject(width: 5000, height: height)),
                    ]
                    cells[2] = [object]
                }
                let host = try Support.host(
                    rowHeights: heights, cells: cells,
                    pageBreakProperty: item.object == nil ? 1 : 2,
                    headerRowCount: 1, textWrap: .inFrontOfText
                ) { table in
                    table.commonCtrlProperty.marginArray = [283, 283, item.margin, item.margin]
                }
                let notes = item.noteLines == 0 ? [] : [try Support.noted(
                    HwpSynthetic.textParagraph("참조"), lineCount: item.noteLines
                )]
                // 앵커 쪽을 글로 채워 각주는 다음 쪽에 온다.
                let pages = try await Support.pages(
                    bodyParagraphs: [host] + Support.lines("글", 11) + notes
                )
                let second = try XCTUnwrap(pages.dropFirst().first)
                expect(Support.notes(on: second).isEmpty)
                    .to(equal(item.noteLines == 0), description: item.label)
                let continued = pages.dropFirst().flatMap { Support.tables(on: $0) }
                expect(continued).toNot(beEmpty(), description: item.label)
                for piece in continued {
                    let first = piece.table.rows.first?.cells.first?.paragraphs.first
                    expect(first?.attributedString.string)
                        .to(equal("행 0 0"), description: item.label)
                }
                let whole = try XCTUnwrap(continued.first)
                if item.row < 20000 {
                    expect(continued.count).to(equal(1), description: item.label)
                    expect(whole.table.rows.map { $0.rowFrame.height.rounded() })
                        .to(equal([20, CGFloat(item.row) / 100]), description: item.label)
                }
            }
        }

        /// 쪽보다 큰 병합 묶음을 행 경계에서 가른 조각마다 제목을 되풀이한다 (PR 리뷰, 실측).
        func testHeaderIsRepeatedOnEveryPieceOfAnOversizedGroup() async throws {
            let host = try Support.host(
                rowHeights: [2000, 10000] + Array(repeating: 4000, count: 8),
                cells: try (0 ..< 10).map { try Support.lines("행 \($0)", 1) },
                pageBreakProperty: 1, headerRowCount: 1, textWrap: .inFrontOfText
            ) { table in
                var span = table.cellArray[1]
                span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                    columnAddress: 1, rowAddress: 1, rowSpan: 9, width: 10000, height: 42000
                )
                table.cellArray.append(span)
                table.tableProperty.columnCount = 2
            }
            let pages = try await Support.pages(bodyParagraphs: [host])
            let pieces = pages.flatMap { Support.tables(on: $0) }
            expect(pieces.count) >= 3
            for piece in pieces {
                let first = piece.table.rows.first?.cells.first?.paragraphs.first
                expect(first?.attributedString.string) == "행 0 0"
            }
            // 본문 행은 저마다 한 번씩, 갈리지 않고 나온다.
            let body = pieces.flatMap { $0.table.rows.dropFirst() }
            expect(body.map { $0.rowFrame.height.rounded() })
                .to(equal([100] + Array(repeating: 40, count: 8)))
        }
    }
#endif
