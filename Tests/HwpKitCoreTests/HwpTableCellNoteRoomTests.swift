import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 표를 어느 행에서 끊을지 정하려고 셀 각주를 미리 재는 셈.
    final class HwpTableCellNoteRoomTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 행마다 각주가 하나씩 달린 표.
        private struct Sample {
            let cells: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]]
            let environment: HwpFootnoteCoordinator.Environment
            var coordinator = HwpFootnoteCoordinator(
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )

            init(notes: [CoreHwp.HwpParagraph]) throws {
                cells = HwpTableLayout.cellRowIndex(for: HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: Array(repeating: 100, count: notes.count),
                    cellParagraphs: try notes.map { [[try Support.noted("", note: [$0])]] }
                ))
                environment = .init(contentWidth: 400, footnoteShape: nil)
            }

            /// `visit`은 각주를 잴 때마다 불린다.
            mutating func room(
                _ rows: ClosedRange<Int>, limit: CGFloat = .infinity, visit: @escaping () -> Void = {}
            ) -> CGFloat {
                coordinator.anticipatedTableCellFootnoteRoom(
                    cellsByRow: cells, rows: rows, isCaptioned: true, freshLimit: limit, environment: environment,
                    childParagraphs: { _ in
                        visit()
                        return []
                    }
                ).fresh
            }
        }

        /// 칸이 거꾸로 저장된 큰 표에서도 칸을 거듭 훑지 않는다.
        func testCellsAreVisitedOnceWhateverTheirOrder() throws {
            let count = 400
            var visits = 0
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: Array(repeating: 100, count: count),
                cellParagraphs: try (0 ..< count).map { _ in [[try Support.bookmarked("칸")]] }
            )
            for isReversed in [false, true] {
                visits = 0
                var cells: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]] = [:]
                for row in 0 ..< count {
                    cells[row] = [(isReversed ? count - row : row, table.cellArray[row])]
                }
                var coordinator = HwpFootnoteCoordinator(
                    index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
                )
                var tally = coordinator.tableNoteTally(from: 0)
                for row in 0 ..< count {
                    let height = coordinator.extend(
                        &tally, through: row, cellsByRow: cells,
                        environment: .init(contentWidth: 400, footnoteShape: nil),
                        childParagraphs: { _ in
                            visits += 1
                            return []
                        }, numbering: nil
                    )
                    expect(height) == 0
                }
                expect(visits).to(equal(count), description: "\(isReversed)")
            }
        }

        /// 이어서 잰 각주는 한꺼번에 잰 것과 같다.
        func testNotesMeasuredRowByRowMatchTheWhole() throws {
            var sample = try Sample(notes: (0 ..< 50).map { try HwpSynthetic.textParagraph("각주 \($0)") })
            let total = sample.room(0 ... 49)
            var tally = sample.coordinator.tableNoteTally(from: 0)
            for row in [9, 9, 30, 49] {
                let height = sample.coordinator.extend(
                    &tally, through: row, cellsByRow: sample.cells, environment: sample.environment,
                    childParagraphs: { _ in [] }, numbering: nil
                )
                expect(height).to(row == 49 ? beCloseTo(total, within: 0.01) : beLessThan(total - 100))
            }
        }

        /// 한도를 주면 넘은 데서 멈추고, 넘지 않으면 끝까지 잰 것과 같다.
        func testNotesAreMeasuredOnlyUpToTheLimit() throws {
            var sample = try Sample(notes: (0 ..< 120).map {
                Support.numbered(String(repeating: "가", count: 38 + $0 % 10), kind: 1)
            })
            for rows in [0 ... 119, 40 ... 119, 90 ... 99] {
                let whole = sample.room(rows)
                for limit in [0, whole / 4, whole - 1, whole, whole + 1] {
                    var visits = 0
                    let room = sample.room(rows, limit: limit) { visits += 1 }
                    if whole <= limit {
                        expect(room) == whole
                        expect(visits) == rows.count
                    } else {
                        expect(room) > limit
                        // 한 줄짜리 각주도 10pt다.
                        expect(visits).to(beLessThanOrEqualTo(Int(limit / 10) + 1), description: "\(rows) \(limit)")
                    }
                }
            }
        }
    }
#endif
