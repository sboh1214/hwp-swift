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
    }
#endif
