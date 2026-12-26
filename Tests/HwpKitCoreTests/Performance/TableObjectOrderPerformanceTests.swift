import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 놓인 차례와 조각에 실리는 차례가 다른 개체가 많은 칸을 쪽마다 가르는 비용 (PR 리뷰). 어느 한 차례로 늘어놓은
    /// 목록은 다른 차례로 가를 때 앞이 막혀 남은 개체를 쪽마다 다시 본다 — 그 일도 문서의 몫에서 뗀다.
    ///
    /// 기본 (CI): 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 큰 크기 실측.
    final class TableObjectOrderPerformanceTests: XCTestCase {
        private static let isFull = ProcessInfo.processInfo.environment["HWP_PERF"] != nil

        /// 개체가 놓인 모양
        private enum Arrangement: CaseIterable {
            /// 위에서 시작하는 큰 도형들과 흩어진 작은 도형들
            case tallShapes
            /// 큰 도형들이 첫 줄에 놓였다.
            case tallLineShapes
            /// 앞 문단들에 걸고 멀리 내려 놓은 겹침 중첩 표들
            case loweredTables
            /// 위에 내려 놓은 표들과, 제 문단 곁에 둔 겹침 중첩 표들
            case mixedTables
            /// 문단이 거꾸로 놓이고 저마다 겹침 도형이 딸렸다.
            case reversedParagraphs
        }

        /// 쪽 끝 자르기의 강제 절단과 셀 단위 표의 절단
        private static let cuts: [(name: String, fill: (HwpTableRows) -> HwpTableSplitter.SegmentFill)] = [
            ("fillSegment", { HwpTableSplitter.fillSegment(rows: $0, remaining: 50) }),
            ("forcedPageEndFill", { HwpTableSplitter.forcedPageEndFill(rows: $0, remaining: 50) }),
        ]

        func testMovingObjectsOneByOneSpendsTheBudget() throws {
            let count = Self.isFull ? 20000 : 4000
            var stopped = 0
            for arrangement in Arrangement.allCases {
                let row = try Self.row(count: count, arrangement)
                let total = row.cells.reduce(0) { $0 + $1.shapes.count + $1.nestedTables.count }
                expect(total) == count
                for (name, fill) in Self.cuts {
                    let label = "\(arrangement) \(name)"
                    var budget = HwpTableContinuationBudget()
                    if !Self.isFull {
                        budget.continuedCells /= 32
                    }
                    var rows = HwpTableRows([row])
                    var drawn = 0
                    var fragments = 0
                    let clock = ContinuousClock()
                    let start = clock.now
                    while !rows.isEmpty, budget.continues(rows) {
                        let filled = fill(rows)
                        for cell in filled.segment.flatMap(\.cells) {
                            drawn += cell.shapes.count + cell.nestedTables.count
                        }
                        fragments += 1
                        budget.charge(rows, headerCells: 0)
                        filled.advance(&rows)
                    }
                    let seconds = (clock.now - start) / .seconds(1)
                    print("HWP_PERF object order: \(label) fragments=\(fragments) time=\(seconds)s")
                    // 보통 문서에서는 모자라지 않을 만큼 낸 뒤에 그친다. 거꾸로 놓인 문단은 개체와 함께 모두 하나씩 옮긴다.
                    let leastFragments = arrangement == .reversedParagraphs ? 8 : 30
                    expect(fragments).to(beGreaterThan(leastFragments), description: label)
                    if rows.isEmpty {
                        expect(drawn).to(equal(total), description: label)
                    } else {
                        stopped += 1
                    }
                    expect(seconds).to(beLessThan(Self.isFull ? 60 : 4), description: label)
                }
            }
            expect(stopped) > 0
        }

        /// 문단마다 제 자리에 붙은 개체는 통째로 넘어가므로, 조각마다 칸 하나의 몫만 든다.
        func testObjectsBesideTheirParagraphsSpendNothing() throws {
            typealias Support = TablePageEndCutPerformanceTests
            for content in [Support.CellContent.nestedTables, .lineImages, .floatingImages] {
                for (name, fill) in Self.cuts {
                    var rows = try HwpTableRows([Support.row(paragraphCount: 400, content: content)])
                    var fragments = 0
                    var spent = 0
                    while !rows.isEmpty {
                        fill(rows).advance(&rows)
                        fragments += 1
                        // 절단선에 걸쳐 잘린 그림 하나까지는 든다.
                        expect(rows.continuedCellCount) <= 2
                        spent += rows.continuedCellCount
                    }
                    expect(fragments).to(beGreaterThan(100), description: "\(content) \(name)")
                    expect(spent).to(beLessThan(fragments * 2), description: "\(content) \(name)")
                }
            }
        }

        /// 20pt 문단 `count`개와 개체 `count`개를 담은 한 칸 행
        private static func row(count: Int, _ arrangement: Arrangement) throws -> HwpTableRowFrame {
            let row = try TablePageEndCutPerformanceTests.row(paragraphCount: count, content: .text)
            let cell = try XCTUnwrap(row.cells.first)
            let height = cell.cellFrame.height
            // 아래쪽에 고루 흩어 놓은 자리
            func scattered(_ index: Int) -> CGFloat {
                CGFloat((index * 7919) % count) / CGFloat(count) * (height - 20)
            }
            var placement = cell.contentPlacement
            var shapes: [HwpCellShape] = []
            var tables: [HwpNestedTableFrame] = []
            for index in 0 ..< count {
                let isOutOfOrder = index < count / 2
                switch arrangement {
                case .tallShapes, .tallLineShapes:
                    let top = isOutOfOrder ? 1 : scattered(index)
                    // 큰 도형의 가운데는 칸의 아래 절반에 있다.
                    shapes.append(shape(
                        CGRect(x: 0, y: top, width: 5, height: isOutOfOrder ? height * 2 : 5), index
                    ))
                    if isOutOfOrder, arrangement == .tallLineShapes {
                        placement.lineObjects[index] = .init(paragraph: 0, line: 0)
                    }
                case .loweredTables:
                    tables.append(table(paragraph: index, top: height - 20 - scattered(index), index))
                case .mixedTables:
                    let top = isOutOfOrder ? height - 20 : CGFloat(index) * 20 + 1
                    tables.append(table(paragraph: index, top: top, index))
                case .reversedParagraphs:
                    shapes.append(shape(
                        CGRect(x: 0, y: height - CGFloat(index + 1) * 20, width: 5, height: 5), index
                    ))
                    placement.freeOverlays[index] = index
                }
            }
            return HwpTableRowFrame(rowFrame: row.rowFrame, cells: [HwpTableCellFrame(
                cellFrame: cell.cellFrame, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                paragraphs: cell.paragraphs.map { paragraph in
                    arrangement == .reversedParagraphs ? paragraph.offsetBy(
                        deltaY: height - paragraph.rect.minY - paragraph.rect.maxY
                    ) : paragraph
                }, borders: cell.borders, fillColor: nil,
                nestedTables: tables, images: [], shapes: shapes, textboxes: []
            ).withContentPlacement(placement)])
        }

        private static func shape(_ rect: CGRect, _ order: Int) -> HwpCellShape {
            HwpCellShape(
                rect: rect, geometry: HwpShapeGeometry(
                    path: CGPath(rect: rect, transform: nil), fillColor: nil, strokeColor: nil,
                    strokeWidth: 0
                ), sourceOrder: order, controlInstanceId: 0
            )
        }

        /// `paragraph`번째 문단에 걸고 `top`에 그리는 겹침 중첩 표
        private static func table(
            paragraph: Int, top: CGFloat, _ order: Int
        ) -> HwpNestedTableFrame {
            var table = HwpNestedTableFrame(
                rect: CGRect(x: 0, y: top, width: 10, height: 4),
                table: HwpTableFrame(
                    outerFrame: CGRect(x: 0, y: 0, width: 10, height: 4), rows: [],
                    borderColor: HwpRGBColor(red: 0, green: 0, blue: 0), borderWidth: 0
                ),
                controlInstanceId: 0, sourceOrder: order, controlIndex: 0,
                paragraphId: UInt32(paragraph)
            )
            table.overlay = .init(
                paragraph: paragraph, offsetY: top - CGFloat(paragraph) * 20, bottomMargin: 0
            )
            return table
        }
    }
#endif
