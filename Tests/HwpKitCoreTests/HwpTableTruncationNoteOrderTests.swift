import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸이 행 차례로 저장되지 않은 표가 중간에서 그칠 때의 각주 자리.
    final class HwpTableTruncationNoteOrderTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 각주의 번호와 차례는 저장된 칸의 차례다 — 그 행까지의 각주 자리를 미리 잴 때도 그 차례로 잰다 (PR 리뷰).
        /// 행마다 이어 재면 번호가 바뀌어, 두 자리 번호에서만 한 줄 더 도는 각주의 자리를 덜 비운다.
        func testNotesOfRowsStoredOutOfOrderDoNotCoverTheTable() async throws {
            // 10번 각주의 줄 수마다, 표가 그린 행 수들
            var rowCounts: [Int: Set<Int>] = [:]
            for length in stride(from: 30, through: 60, by: 1) {
                // 첫 행의 각주는 뒤에 저장돼 10번이고, 둘째 행의 각주가 9번이다.
                let text = String(repeating: "가", count: length)
                var rows = try Support.lines("행", 80).map { [$0] }
                rows[0][0].ctrlHeaderArray = [Self.note(text)]
                rows[1][0].ctrlHeaderArray = [Self.note("짧다")]
                rows[70][0] = try Support.noted(rows[70][0], lineCount: 40)
                let host = try Support.host(
                    rowHeights: Array(repeating: 300, count: rows.count), cells: rows
                ) { table in
                    table.cellArray.swapAt(0, 1)
                    for index in table.cellArray.indices where !(0 ... 1 ~= index || index == 70) {
                        table.cellArray[index].paragraphArray = []
                    }
                }
                let paginator = HwpPaginator(
                    sections: [HwpSynthetic.section(
                        firstParagraphControls: [.section(HwpSynthetic.sectionDef(
                            pageHeight: 30000, footnoteStartingNumber: 9
                        ))],
                        bodyParagraphs: [host]
                    )],
                    index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
                )
                await paginator.overrideMaximumPages(1)
                let first = try await paginator.page(at: 0)
                let page = try XCTUnwrap(first)
                let notes = Support.notes(on: page)
                expect(notes.compactMap { $0.attributedString?.string.prefix(3) })
                    .to(equal(["9) ", "10)"]), description: "\(length)자")
                let lineCount = notes.last.map { block -> Int in
                    guard case let .footnote(note)? = block.payload else { return 0 }
                    return note.paragraphs.reduce(0) { $0 + $1.frame.lines.count }
                }
                let table = try XCTUnwrap(Support.tables(on: page).first)
                rowCounts[try XCTUnwrap(lineCount), default: []].insert(table.table.rows.count)
                let top = try XCTUnwrap(notes.map(\.frame.minY).min())
                expect(table.frame.maxY).to(beLessThanOrEqualTo(top), description: "\(length)자")
            }
            // 각주의 높이가 같으면 그리는 행 수도 같다 — 한 줄인 길이와 두 줄인 길이가 모두 있다.
            expect(rowCounts.keys.sorted()) == [1, 2]
            for (lineCount, counts) in rowCounts {
                expect(counts).to(haveCount(1), description: "\(lineCount)줄")
            }
        }

        private static func note(_ text: String) -> CoreHwp.HwpCtrlId {
            .footnote(HwpSynthetic.listControl(ctrlId: .footnote, paragraphs: [
                HwpSynthetic.noteParagraph(
                    " " + text,
                    autoNumber: HwpSynthetic.autoNumberControl(kind: 1, decorationTail: ")")
                ),
            ]))
        }
    }
#endif
