@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸이 행 차례로 저장되지 않은 '셀 단위로 나눔' 표는 행을 더 담을 때 각주가 줄기도 해서 아래 행부터 하나씩 본다 (PR 리뷰) —
    /// 각주 행이 수백 개인 큰 쪽에서 행마다 앞 행들의 각주를 다시 재면 그 제곱이 든다.
    ///
    /// 기본 (CI): 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 네 배 안팎의 실측.
    final class TableStoredOrderNotePerformanceTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        private static let isFull = ProcessInfo.processInfo.environment["HWP_PERF"] != nil

        /// 행마다 각주를 하나씩 달고 거꾸로 저장된 표 — 마지막 행의 각주만 저장된 분할 지점에서 갈린다. 절대 캐시 문서라야 각주가
        /// 거기서 갈린다.
        private static func body(rowCount: Int) throws -> [CoreHwp.HwpParagraph] {
            let cells = try Support.lines("행", rowCount).enumerated().map { row, paragraph in
                var paragraph = paragraph
                let splits = row == rowCount - 1
                paragraph.ctrlHeaderArray = [.footnote(HwpSynthetic.listControl(
                    ctrlId: .footnote, paragraphs: [try FootnoteContinuationSupport.note(
                        lines: splits ? ["앞", "뒤"] : ["각주"], locations: splits ? [0, 0] : [0]
                    )]
                ))]
                return [paragraph]
            }
            var host = try HwpSynthetic.lineSegParagraph("", segments: [(location: 1600, height: 1000)])
            host.ctrlHeaderArray = try Support.host(
                rowHeights: Array(repeating: 1400, count: rowCount), cells: cells, pageBreakProperty: 1
            ) { $0.cellArray.reverse() }.ctrlHeaderArray
            return try [host] + (1 ... 3).map {
                try HwpSynthetic.lineSegParagraph(
                    "꼬리 \($0)", segments: [(location: 1600 * Int32($0), height: 1000)]
                )
            }
        }

        func testFillingATallPageDoesNotRemeasureEveryPrefix() async throws {
            let count = Self.isFull ? 1600 : 600
            let body = try Self.body(rowCount: count)
            for columns in 1 ... 2 {
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    columns: columns, pageHeight: Self.isFull ? 1_400_000 : 500_000,
                    bodyParagraphs: body
                )
                var pageCount = 0
                let elapsed = await ContinuousClock().measure {
                    pageCount = await paginator.totalPages()
                }
                print("HWP_PERF table stored order: rows=\(count) columns=\(columns) \(elapsed)")
                expect(pageCount).to(beGreaterThan(1), description: "\(columns)단")
                expect(elapsed).to(beLessThan(.seconds(Self.isFull ? 8 : 3)), description: "\(columns)단")
            }
        }
    }
#endif
