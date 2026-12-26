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
    }
#endif
