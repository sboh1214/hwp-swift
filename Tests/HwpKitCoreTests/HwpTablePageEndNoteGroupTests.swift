import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// '셀 단위로 나눔' 표의 병합 묶음에 각주가 달렸을 때 묶음이 시작하는 단과, 넘긴 쪽에서 드는 자리.
    final class HwpTablePageEndNoteGroupTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 병합 칸 둘이 엇갈려 이어 붙인 `height`짜리 세 행 — 그 앞에 `lead`(20pt)행들이 있을 수 있다. `notedRow`번째
        /// 묶음 행에 `noteLines`줄의 각주를 단다.
        private static func host(
            height: CoreHwp.HWPUNIT, lead: Int = 0, notedRow: Int = 2, noteLines: Int,
            wrap: CoreHwp.HwpCommonCtrlTextWrap = .topAndBottom
        ) throws -> CoreHwp.HwpParagraph {
            var cells = try Support.lines("행", lead + 3).map { [$0] }
            if noteLines > 0 {
                cells[lead + notedRow][0] = try Support.noted(
                    cells[lead + notedRow][0], "칸", lineCount: noteLines
                )
            }
            return try Support.host(
                rowHeights: Array(repeating: 2000, count: lead) + Array(repeating: height, count: 3),
                cells: cells, pageBreakProperty: 1, textWrap: wrap
            ) { table in
                for column in 1 ... 2 {
                    var span = table.cellArray[lead]
                    span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: UInt16(column), rowAddress: UInt16(lead + column - 1),
                        rowSpan: 2, width: 10000, height: height * 2
                    )
                    span.paragraphArray = (try? Support.lines("병합 \(column)", 1)) ?? []
                    table.cellArray.append(span)
                }
                table.tableProperty.columnCount = 3
            }
        }

        /// 넘긴 쪽에 드는 각주 자리는 그 쪽의 것으로 잰다 (PR 리뷰) — 쪽의 첫 각주에는 구분선과 위 간격이 붙는다. 이 쪽에
        /// 이미 있는 각주에 이어 놓는 높이로 재면, 묶음이 다음 쪽에 제 각주와 함께 들어간다고 보고 가르지 않아 각주를 덮는다.
        func testNotesOfAMovedGroupAreMeasuredOnTheNextPage() async throws {
            for (columns, notedRow, noteLines) in [
                (1, 1, 3), (1, 2, 3), (1, 1, 4), (1, 2, 4), (2, 1, 3), (2, 2, 3), (2, 1, 4), (2, 2, 4),
            ] {
                for height in stride(from: CoreHwp.HWPUNIT(4000), through: 5200, by: 100) {
                    let before = try Support.noted(HwpSynthetic.textParagraph("앞"), "앞")
                    let pages = try await Support.pages(columns: columns, bodyParagraphs: [
                        before, Self.host(height: height, notedRow: notedRow, noteLines: noteLines),
                    ])
                    let label = "\(columns)단, \(notedRow)행의 각주 \(noteLines)줄, \(height)"
                    for page in pages {
                        let separators = page.blocks.compactMap { block -> CGFloat? in
                            guard case let .footnote(note)? = block.payload else { return nil }
                            return note.separatorLine.minY
                        }
                        let noteTop = separators.min() ?? .infinity
                        for table in Support.tables(on: page) {
                            expect(table.frame.maxY)
                                .to(beLessThanOrEqualTo(noteTop + 0.01), description: label)
                        }
                    }
                    let rows = pages.flatMap { Support.tables(on: $0) }.flatMap(\.table.rows)
                    expect(rows.map { ($0.rowFrame.height * 100).rounded() })
                        .to(equal(Array(repeating: CGFloat(height), count: 3)), description: label)
                }
            }
        }

        /// 한글 12.30은 묶음을 높이로만 옮긴다 — 제 각주까지는 빈 단에도 안 들어가는 묶음도 남은 자리에서 가르지 않고 다음
        /// 단에서 시작한다 (실측 2026-12-26: 묶음으로 시작하는 표와 앞에 행이 있는 표, 각주 0·4·6줄이 모두 같다).
        func testGroupStartsTheNextColumnWhateverItsNotes() async throws {
            for (lead, wrap) in [
                (0, CoreHwp.HwpCommonCtrlTextWrap.topAndBottom), (1, .topAndBottom), (1, .inFrontOfText),
            ] {
                for noteLines in [0, 2, 4, 6] {
                    let pages = try await Support.pages(
                        columns: 2, bodyParagraphs: Support.lines("앞", 3)
                            + [Self.host(height: 5000, lead: lead, noteLines: noteLines, wrap: wrap)]
                    )
                    let pieces = pages.flatMap { Support.tables(on: $0) }
                    let label = "\(lead) \(wrap), 각주 \(noteLines)줄"
                    if lead > 0 {
                        expect(pieces.first?.table.rows.count).to(equal(lead), description: label)
                    }
                    let start = try XCTUnwrap(pieces.dropFirst(lead).first, label)
                    expect(start.frame.minX).to(beGreaterThan(200), description: label)
                    expect(pages.flatMap { Support.cellTexts(on: $0) }.count)
                        .to(equal(lead + 5), description: label)
                }
            }
        }

        /// '나누지 않음' 표가 제 각주까지는 빈 쪽에도 안 들어가도, 앞에서 이어진 각주 옆이 아니라 그 각주가 끝난 쪽에
        /// 놓인다 — 이어진 각주 옆에 놓으면 제 각주보다 더 많이 덮는다.
        func testAnUnsplittableTableWaitsForTheContinuedNotesToEnd() async throws {
            for height in stride(from: CoreHwp.HWPUNIT(17600), through: 19600, by: 400) {
                for lineCount in 6 ... 12 {
                    var cells = try Support.lines("칸", 1).map { [$0] }
                    cells[0][0] = try Support.noted(cells[0][0], "칸 각주")
                    let pages = try await Support.pages(bodyParagraphs: [
                        Support.noted(HwpSynthetic.textParagraph("앞"), "앞", lineCount: lineCount),
                        Support.host(rowHeights: [height], cells: cells, pageBreakProperty: 0),
                    ])
                    let label = "\(height), 각주 \(lineCount)줄"
                    let page = try XCTUnwrap(pages.first { !Support.tables(on: $0).isEmpty }, label)
                    expect(Support.notes(on: page).count).to(equal(1), description: label)
                    expect(Support.tables(on: page).first?.frame.height)
                        .to(beCloseTo(CGFloat(height) / 100, within: 0.01), description: label)
                }
            }
        }
    }
#endif
