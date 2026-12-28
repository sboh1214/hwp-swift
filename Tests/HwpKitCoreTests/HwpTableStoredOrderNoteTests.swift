import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸이 행 차례로 저장되지 않은 '셀 단위로 나눔' 표의 각주 — 절대 캐시 문서의 각주는 저장된 분할 지점에서 멈추고 그 뒤에
    /// 저장된 칸의 각주는 다음 쪽으로 간다. 그래서 행을 더 담으면 예약이 도리어 줄 수 있다 (PR 리뷰).
    final class HwpTableStoredOrderNoteTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        private typealias Notes = FootnoteContinuationSupport

        /// `longRow`행의 각주는 통째로 `longLines`줄이고, `splitRow`행의 각주는 `splitLines`줄 뒤에서 갈려 있다.
        static func pages(
            columns: Int, pageHeight: UInt32 = 84188, rowHeight: CoreHwp.HWPUNIT, rowCount: Int,
            longRow: Int, splitRow: Int,
            longLines: Int, splitLines: Int = 1, storesInRowOrder: Bool
        ) async throws -> [HwpPage] {
            var cells = try Support.lines("행", rowCount).map { [$0] }
            func attach(_ note: CoreHwp.HwpParagraph, to row: Int) {
                cells[row][0].ctrlHeaderArray = [.footnote(HwpSynthetic.listControl(
                    ctrlId: .footnote, paragraphs: [note]
                ))]
            }
            attach(try Notes.note(
                lines: (0 ..< longLines).map { "긴 \($0)" },
                locations: (0 ..< longLines).map { Int32($0) * 1172 }
            ), to: longRow)
            attach(try Notes.note(
                lines: (0 ... splitLines).map { "짧은 \($0)" },
                locations: (0 ..< splitLines).map { Int32($0) * 1172 } + [0]
            ), to: splitRow)
            let source = try Support.host(
                rowHeights: Array(repeating: rowHeight, count: rowCount), cells: cells,
                pageBreakProperty: 1
            ) { table in
                if !storesInRowOrder {
                    table.cellArray.swapAt(longRow, splitRow)
                }
            }
            // 절대 캐시 판정은 첫 줄 위치가 0보다 큰 문단이 다수일 때다.
            var host = try HwpSynthetic.lineSegParagraph(
                "", segments: [(location: 1600, height: 1000)]
            )
            host.ctrlHeaderArray = source.ctrlHeaderArray
            let tail = try (1 ... 3).map {
                try HwpSynthetic.lineSegParagraph(
                    "꼬리 \($0)", segments: [(location: 1600 * Int32($0), height: 1000)]
                )
            }
            return try await Support.pages(
                columns: columns, pageHeight: pageHeight, bodyParagraphs: [host] + tail
            )
        }

        private static func rows(_ pages: [HwpPage]) -> [[Int]] {
            pages.map { page in
                Support.tables(on: page).flatMap(\.table.rows).flatMap(\.cells).map(\.row)
            }.filter { !$0.isEmpty }
        }

        /// 셋째 행까지 담으면 그 각주의 첫 줄만 이 쪽에 실리고 둘째 행의 긴 각주는 다음 쪽으로 간다 — 셋 다 들어간다.
        func testTheLastRowMayFitWhenAnEarlierOneDoesNot() async throws {
            for longLines in [30, 36] {
                let pages = try await Self.pages(
                    columns: 1, rowHeight: 20000, rowCount: 3, longRow: 1, splitRow: 2,
                    longLines: longLines, storesInRowOrder: false
                )
                expect(Self.rows(pages)).to(equal([[0, 1, 2]]), description: "\(longLines)줄")
                // 행 차례로 저장됐으면 둘째 행의 각주가 먼저다 — 행 둘과 그 각주는 한 쪽에 안 들어가 행마다 쪽을 넘긴다.
                let ordered = try await Self.pages(
                    columns: 1, rowHeight: 20000, rowCount: 3, longRow: 1, splitRow: 2,
                    longLines: longLines, storesInRowOrder: true
                )
                expect(Self.rows(ordered)).to(equal([[0], [1], [2]]), description: "\(longLines)줄")
            }
        }

        /// 뒤 단에 놓일 행까지 셀 때도 같다.
        func testTheLastRowOfThePageMayFitWhenAnEarlierOneDoesNot() async throws {
            let pages = try await Self.pages(
                columns: 2, rowHeight: 20000, rowCount: 6, longRow: 4, splitRow: 5,
                longLines: 36, storesInRowOrder: false
            )
            expect(Self.rows(pages)).to(equal([[0, 1, 2, 3, 4, 5]]))
        }

        /// 각주를 비우면 단 경계가 당겨져 두 행이 한 조각에 담기기도 한다 — 그러면 갈린 각주가 먼저 실려 비울 자리가 준다.
        /// 경계가 그대로일 때의 큰 자리만 보고 그만두면 앞 단을 덜 비워 뒤 단이 통째로 빈다 (PR 리뷰).
        func testAColumnBreakThatMovesMayNeedLessRoom() async throws {
            for splitLines in [8, 12] {
                let pages = try await Self.pages(
                    columns: 2, rowHeight: 5000, rowCount: 20, longRow: 13, splitRow: 14,
                    longLines: 36, splitLines: splitLines, storesInRowOrder: false
                )
                expect(Self.rows(pages))
                    .to(equal([Array(0 ..< 20)]), description: "\(splitLines)줄")
            }
        }

        /// 먼저 저장된 뒤 행의 각주가 번호를 하나 가져가면 앞 행의 각주는 `VIII`에서 `IX`로 라벨이 좁아져 줄이 준다 (PR
        /// 리뷰) — 저장된 분할 지점이 없어도 행을 더 담은 쪽이 들어가기도 한다.
        func testANarrowerNumberMayMakeRoomForTheLastRow() async throws {
            for columns in 1 ... 2 {
                let count = 3 * columns
                func pages(storesInRowOrder: Bool) async throws -> [HwpPage] {
                    var cells = try Support.lines("행", count).map { [$0] }
                    cells[count - 2][0].ctrlHeaderArray = [Self.romanNote(
                        Array(repeating: Self.borderlineNote, count: 10)
                    )]
                    cells[count - 1][0].ctrlHeaderArray = [Self.romanNote(["짧은 각주"])]
                    let host = try Support.host(
                        rowHeights: (0 ..< count).map { [26000, 14000, 5000][$0 % 3] },
                        cells: cells, pageBreakProperty: 1
                    ) { table in
                        if !storesInRowOrder {
                            table.cellArray.swapAt(count - 2, count - 1)
                        }
                    }
                    return try await Self.pages(columns: columns, firstNumber: 8, host)
                }
                let label = "\(columns)단"
                let reordered = try await pages(storesInRowOrder: false)
                expect(Self.rows(reordered)).to(equal([Array(0 ..< count)]), description: label)
                // 행 차례로 저장됐으면 앞 행의 각주가 `VIII`이라 두 줄씩이다.
                let ordered = try await pages(storesInRowOrder: true)
                expect(ordered.count).to(equal(2), description: label)
            }
        }

        /// `VIII)`에 이으면 두 줄, `IX)`에 이으면 한 줄이 되는 글
        private static let borderlineNote = String(repeating: "i", count: 70)

        /// 문단마다 제 번호를 로마 숫자로 붙이는 각주
        private static func romanNote(_ texts: [String]) -> CoreHwp.HwpCtrlId {
            .footnote(HwpSynthetic.listControl(ctrlId: .footnote, paragraphs: texts.map {
                HwpSynthetic.noteParagraph($0, autoNumber: HwpSynthetic.autoNumberControl(
                    kind: 1, numberShape: 2, decorationTail: ")"
                ))
            }))
        }

        /// `firstNumber`번부터 각주를 매기는 문서
        private static func pages(
            columns: Int, firstNumber: UInt16, _ host: CoreHwp.HwpParagraph
        ) async throws -> [HwpPage] {
            let section = CoreHwp.HwpCtrlId.section(HwpSynthetic.sectionDef(
                footnoteNumberingMode: 1, footnoteStartingNumber: firstNumber
            ))
            let column = CoreHwp.HwpCtrlId.column(HwpSynthetic.column(count: columns, spacing: 1134))
            let paginator = HwpPaginator(
                sections: [HwpSynthetic.section(
                    firstParagraphControls: columns > 1 ? [section, column] : [section],
                    bodyParagraphs: [host]
                )],
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            var pages: [HwpPage] = []
            while pages.count < 10, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        /// 몇 행이 들어가는지 볼 때는 남은 자리를 넘은 각주에서 그친다 (PR 리뷰) — 한 칸에 각주 달린 문단이 많거나 한 각주가 여러
        /// 문단이어도, 후보 행마다 뒤 각주를 모두 다시 재지 않는다.
        func testMeasuringStopsInsideACellOnceTheRoomIsGone() throws {
            func note(_ range: Range<Int>) throws -> CoreHwp.HwpCtrlId {
                try .footnote(HwpSynthetic.listControl(
                    ctrlId: .footnote,
                    paragraphs: range.map { try HwpSynthetic.textParagraph("각주 \($0)") }
                ))
            }
            func noted(_ controls: [CoreHwp.HwpCtrlId]) -> CoreHwp.HwpParagraph {
                var paragraph = CoreHwp.HwpParagraph()
                paragraph.ctrlHeaderArray = controls
                return paragraph
            }
            let cells: [(name: String, paragraphs: [CoreHwp.HwpParagraph])] = try [
                ("문단마다", (0 ..< 200).map { try noted([note($0 ..< $0 + 1)]) }),
                ("한 문단에", [noted((0 ..< 200).map { try note($0 ..< $0 + 1) })]),
                ("각주 하나에", [noted([note(0 ..< 200)])]),
            ]
            for (name, paragraphs) in cells {
                let table = HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [3000], cellParagraphs: [[paragraphs]]
                )
                func height(room: CGFloat) -> (height: CGFloat, measured: Int) {
                    var coordinator = HwpFootnoteCoordinator(
                        index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
                    )
                    let height = coordinator.anticipatedTableCellFootnoteHeight(
                        cellsByRow: [0: [(index: 0, cell: table.cellArray[0])]], rows: [0 ... 0],
                        environment: .init(contentWidth: 300, footnoteShape: nil),
                        childParagraphs: { _ in [] }, room: room
                    )
                    return (height, coordinator.footnoteHeightCache.count)
                }
                let whole = height(room: .greatestFiniteMagnitude)
                expect(whole.measured).to(equal(200), description: name)
                let cut = height(room: 100)
                expect(cut.height).to(beGreaterThan(100), description: name)
                expect(cut.measured).to(beLessThan(20), description: name)
                // 남은 자리에 들어가면 높이가 그대로다.
                expect(height(room: whole.height).height).to(equal(whole.height), description: name)
            }
        }
    }
#endif
