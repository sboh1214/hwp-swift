import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸이 행 차례로 저장되지 않은 표의 각주 자리.
    final class HwpTableTruncationNoteOrderTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 각주의 번호와 차례는 저장된 칸의 차례다 — 표의 각주 자리를 미리 잴 때도 그 차례로 잰다 (PR 리뷰).
        /// 행마다 이어 재면 번호가 바뀌어, 두 자리 번호에서만 한 줄 더 도는 각주의 자리를 덜 비운다.
        func testNotesOfRowsStoredOutOfOrderDoNotCoverTheTable() async throws {
            var lineCounts: Set<Int> = []
            for length in stride(from: 36, through: 60, by: 1) {
                // 첫 행의 각주는 뒤에 저장돼 10번이고, 둘째 행의 각주가 9번이다.
                let text = String(repeating: "가", count: length)
                // 각주와 함께 한 쪽에 꼭 들어가는 행 수의 앞뒤
                for rowCount in 36 ... 50 {
                    var rows = try Support.lines("행", rowCount).map { [$0] }
                    rows[0][0].ctrlHeaderArray = [Self.note(text)]
                    rows[1][0].ctrlHeaderArray = [Self.note("짧다")]
                    let host = try Support.host(
                        rowHeights: Array(repeating: 300, count: rows.count), cells: rows
                    ) { table in
                        table.cellArray.swapAt(0, 1)
                        for index in table.cellArray.indices.dropFirst(2) {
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
                    var notes: [String] = []
                    for index in await 0 ..< paginator.totalPages() {
                        let label = "\(length)자 \(rowCount)행, \(index)쪽"
                        let next = try await paginator.page(at: index)
                        let page = try XCTUnwrap(next)
                        expect(HwpTablePageEndGroupCutTests.overlap([page]))
                            .to(beLessThanOrEqualTo(0.5), description: label)
                        let placed = Support.notes(on: page)
                        notes += placed.compactMap { ($0.attributedString?.string.prefix(3)).map(String.init) }
                        guard case let .footnote(note)? = placed.last?.payload else { continue }
                        lineCounts.insert(note.paragraphs.reduce(0) { $0 + $1.frame.lines.count })
                    }
                    expect(notes).to(equal(["9) ", "10)"]), description: "\(length)자 \(rowCount)행")
                }
            }
            // 한 줄인 길이와 두 줄인 길이가 모두 있다.
            expect(lineCounts) == [1, 2]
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
