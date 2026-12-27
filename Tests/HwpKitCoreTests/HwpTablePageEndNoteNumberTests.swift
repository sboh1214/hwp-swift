import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 다음 쪽에 드는 셀 각주의 자리는 **거기서 받을 번호**로 잰다 (PR 리뷰) — `9)`와 `10)`은 라벨의 폭이 달라 줄바꿈
    /// 경계에 선 각주가 한 줄 더 길어진다.
    final class HwpTablePageEndNoteNumberTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// `9)`에 이으면 네 줄, `10)`에 이으면 다섯 줄이 되는 글
        private static let borderlineNote = String(repeating: "i", count: 278)

        private static func noted(
            _ paragraph: CoreHwp.HwpParagraph, _ note: String
        ) -> CoreHwp.HwpParagraph {
            var paragraph = paragraph
            paragraph.ctrlHeaderArray = [.footnote(HwpSynthetic.listControl(
                ctrlId: .footnote, paragraphs: [HwpSynthetic.noteParagraph(
                    note, autoNumber: HwpSynthetic.autoNumberControl(kind: 1, decorationTail: ")")
                )]
            ))]
            return paragraph
        }

        /// 9번부터 매기는 각주. `restarts`면 쪽마다 새로 시작한다.
        private static func pages(
            restarts: Bool, columns: Int = 1, _ body: [CoreHwp.HwpParagraph]
        ) async throws -> [HwpPage] {
            let section = CoreHwp.HwpCtrlId.section(HwpSynthetic.sectionDef(
                pageHeight: 30000, footnoteNumberingMode: restarts ? 2 : 1,
                footnoteStartingNumber: 9
            ))
            let column = CoreHwp.HwpCtrlId.column(HwpSynthetic.column(count: columns, spacing: 1134))
            let paginator = HwpPaginator(
                sections: [HwpSynthetic.section(
                    firstParagraphControls: columns > 1 ? [section, column] : [section],
                    bodyParagraphs: body
                )],
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            var pages: [HwpPage] = []
            while pages.count < 10, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        /// 셀 단위 나눔 표 — `spans`(시작 행)마다 두 행짜리 병합 칸을 한 열씩 세운다.
        private static func host(
            rowHeights: [CoreHwp.HWPUNIT], notes: [Int: String], spans: [Int]
        ) throws -> CoreHwp.HwpParagraph {
            var cells = try Support.lines("행", rowHeights.count).map { [$0] }
            for (row, note) in notes {
                cells[row][0] = noted(cells[row][0], note)
            }
            return try Support.host(
                rowHeights: rowHeights, cells: cells, pageBreakProperty: 1
            ) { table in
                for (index, row) in spans.enumerated() {
                    var span = table.cellArray[row]
                    span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: UInt16(index + 1), rowAddress: UInt16(row), rowSpan: 2,
                        width: 6000, height: rowHeights[row] * 2
                    )
                    span.paragraphArray = (try? Support.lines("병합 \(index)", 1)) ?? []
                    table.cellArray.append(span)
                }
                table.tableProperty.columnCount = UInt16(spans.count + 1)
            }
        }

        private static func rowCounts(_ pages: [HwpPage]) -> [Int] {
            pages.flatMap { Support.tables(on: $0) }.map(\.table.rows.count)
        }

        /// '쪽마다 새로 시작'이면 다음 쪽의 각주는 시작 번호로 돌아간다 — 이 쪽의 다음 번호(10)로 재면 거기 들어가는 묶음을
        /// 안 들어간다고 보고 이 쪽에서 가른다.
        func testNotesRestartingOnEachPageAreMeasuredWithTheStartingNumber() async throws {
            for height in stride(from: CoreHwp.HWPUNIT(5800), through: 6400, by: 100) {
                let body = try Self.noted(HwpSynthetic.textParagraph("본문"), "각주")
                let host = try Self.host(
                    rowHeights: [height, height], notes: [1: Self.borderlineNote], spans: [0]
                )
                let restarted = try await Self.pages(restarts: true, [body, host])
                expect(Self.rowCounts(restarted)).to(equal([2]), description: "\(height)")
                // 번호가 이어지면 다음 쪽에서도 10번이라 어디서든 갈린다.
                let continued = try await Self.pages(restarts: false, [body, host])
                expect(Self.rowCounts(continued)).to(equal([1, 1]), description: "\(height)")
            }
        }

        /// 이 쪽에 남는 앞 행의 각주가 9번을 가져가므로 묶음의 각주는 10번이다 — 9번으로 재면 다음 쪽에 제 각주와 함께
        /// 들어간다고 보고 넘기지만, 거기서도 갈려 이 쪽만 빈다.
        func testNotesOfEarlierRowsTakeTheirNumbersFirst() async throws {
            for height in stride(from: CoreHwp.HWPUNIT(3900), through: 4200, by: 100) {
                let rowHeights = [1500, height, height, height]
                let host = try Self.host(
                    rowHeights: rowHeights, notes: [0: "앞", 3: Self.borderlineNote], spans: [1, 2]
                )
                let pages = try await Self.pages(restarts: false, [host])
                expect(Self.rowCounts(pages)).to(equal([3, 1]), description: "\(height)")
                // 앞 행에 각주가 없으면 9번이라 묶음이 통째로 넘어간다.
                let alone = try await Self.pages(restarts: false, [Self.host(
                    rowHeights: rowHeights, notes: [3: Self.borderlineNote], spans: [1, 2]
                )])
                expect(Self.rowCounts(alone)).to(equal([1, 3]), description: "\(height)")
            }
        }

        /// 각주는 조각마다 실리고 그 안에서만 칸이 저장된 차례다 — 뒤 단에 놓일 행의 칸이 먼저 저장돼 있어도 번호는 앞 단의
        /// 행이 먼저 받는다. 한꺼번에 재면 `9)`와 `10)`이 뒤바뀌어 비우는 자리가 한 줄 어긋난다 (PR 리뷰).
        func testNotesOfLaterColumnsAreMeasuredInTheOrderTheyArePlaced() async throws {
            for height in stride(from: CoreHwp.HWPUNIT(2000), through: 3000, by: 50) {
                for (first, second) in [("앞", Self.borderlineNote), (Self.borderlineNote, "앞")] {
                    for later in 8 ... 11 {
                        var host = try Self.host(
                            rowHeights: Array(repeating: height, count: 16),
                            notes: [0: first, later: second], spans: []
                        )
                        let ordered = try await Self.pages(restarts: false, columns: 2, [host])
                        guard case var .table(table)? = host.ctrlHeaderArray?.first else {
                            return fail("표가 없다")
                        }
                        table.cellArray.reverse()
                        host.ctrlHeaderArray = [.table(table)]
                        let reversed = try await Self.pages(restarts: false, columns: 2, [host])
                        expect(Self.rowCounts(reversed)).to(
                            equal(Self.rowCounts(ordered)),
                            description: "\(height), \(later)행, 앞 각주 \(first.count)자"
                        )
                    }
                }
            }
        }
    }
#endif
