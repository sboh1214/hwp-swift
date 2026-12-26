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

            init(continues: Bool = false, notes: [CoreHwp.HwpParagraph]) throws {
                cells = HwpTableLayout.cellRowIndex(for: HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: Array(repeating: 100, count: notes.count),
                    cellParagraphs: try notes.map { [[try Support.noted("", note: [$0])]] }
                ))
                environment = .init(contentWidth: 400, footnoteShape: nil, continuesAtCacheBreaks: continues)
            }

            mutating func room(_ rows: ClosedRange<Int>) -> CGFloat {
                coordinator.anticipatedTableCellFootnoteRoom(
                    cellsByRow: cells, rows: rows, isCaptioned: true, environment: environment,
                    childParagraphs: { _ in [] }
                ).fresh
            }

            /// `visit`은 각주를 잴 때마다 불린다.
            mutating func floor(
                _ rows: ClosedRange<Int>, _ floor: HwpFootnoteCoordinator.TableNoteFloor,
                visit: () -> Void = {}
            ) -> CGFloat {
                coordinator.minimumTableCellFootnoteHeight(
                    cellsByRow: cells, rows: rows, floor: floor, environment: environment,
                    childParagraphs: { _ in
                        visit()
                        return []
                    }, numbering: nil
                )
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

        /// 하한은 어느 행들에서도 실제 번호로 잰 것을 넘지 않고, 어느 행부터 묻든 각주를 한 번씩만 잰다. 넓어진
        /// 번호가 줄을 늘린 각주가 없으면 같다.
        func testFloorMeasuresEachRowOnce() throws {
            for length in [3, 38] {
                var sample = try Sample(notes: (0 ..< 120).map {
                    Support.numbered(String(repeating: "가", count: length + $0 % 10), kind: 1)
                })
                let floor = HwpFootnoteCoordinator.TableNoteFloor()
                var heights: [ClosedRange<Int>: CGFloat] = [:]
                var visits = 0
                for start in stride(from: 0, to: 120, by: 7) {
                    for rows in [start ... start, start ... 119] {
                        heights[rows] = sample.floor(rows, floor) { visits += 1 }
                    }
                }
                expect(visits) == 120
                var wrapped = 0
                for (rows, height) in heights {
                    let exact = sample.room(rows)
                    expect(height).to(beLessThanOrEqualTo(exact + 0.01), description: "\(length) \(rows)")
                    wrapped += exact > height + 0.01 ? 1 : 0
                }
                expect(wrapped > 0).to(equal(length == 38), description: "\(length)")
            }
        }

        /// 다음 쪽으로 이어지는 각주 뒤의 각주는 이 쪽에 실리지 않으므로 하한에도 들지 않는다.
        func testFloorStopsWhereANoteContinuesOnTheNextPage() throws {
            for continues in [false, true] {
                var sample = try Sample(continues: continues, notes: (0 ..< 8).map { row in
                    try HwpSynthetic.lineSegParagraph(
                        "각주", segments: row % 3 == 2 ? [(0, 1000), (0, 1000)] : [(0, 1000)]
                    )
                })
                let floor = HwpFootnoteCoordinator.TableNoteFloor()
                for start in 0 ..< 8 {
                    let rows = start ... 7
                    expect(sample.floor(rows, floor)).to(
                        beCloseTo(sample.room(rows), within: 0.01), description: "\(continues) \(start)"
                    )
                }
                expect(sample.room(0 ... 7) > sample.room(0 ... 2) + 1) == !continues
            }
        }
    }
#endif
