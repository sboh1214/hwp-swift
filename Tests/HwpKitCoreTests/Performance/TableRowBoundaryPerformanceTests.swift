@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 병합 칸을 가를 행 경계를 찾는 비용(`HwpTableSplitter.lastRowBottom`)은 경계 수와 칸의 내용(개체·칸·문단) 수를 곱한
    /// 만큼 들지 않아야 한다 (PR 리뷰) — 막힌 경계는 어디에나 있을 수 있어 하나씩 보는데, 그때마다 칸의 내용을 모두 다시
    /// 늘어놓으면 그만큼 든다.
    ///
    /// 기본 (CI): 스모크 + 폭주 방지 상한. `HWP_PERF=1`: 네 배 안팎의 실측.
    final class TableRowBoundaryPerformanceTests: XCTestCase {
        private static let isFull = ProcessInfo.processInfo.environment["HWP_PERF"] != nil

        /// 첫 행의 칸들(`spans`)이 모든 행에 걸치고, 마지막 열은 행마다 한 칸인 표의 행들
        private static func rows(
            spans: [[CoreHwp.HwpParagraph]], rowCount: Int, rowHeight: CoreHwp.HWPUNIT
        ) throws -> HwpTableRows {
            var table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: Array(repeating: rowHeight, count: rowCount),
                cellParagraphs: (0 ..< rowCount).map { row in
                    spans.map { row == 0 ? $0 : [] } + [[]]
                }
            )
            let columnCount = spans.count + 1
            for column in spans.indices {
                table.cellArray[column].header.cellProperty = CoreHwp.HwpTableCellProperty(
                    columnAddress: UInt16(column), rowAddress: 0, rowSpan: UInt16(rowCount),
                    width: 20000, height: UInt32(rowCount) * UInt32(rowHeight)
                )
            }
            table.cellArray = table.cellArray.enumerated()
                .filter { $0.offset < columnCount || $0.offset % columnCount == spans.count }
                .map(\.element)
            return try HwpTableRows(HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows)
        }

        private static func shape(height: UInt32) -> CoreHwp.HwpCtrlId {
            var shape = HwpSynthetic.floatingShapeObject(
                width: 500, height: height, textWrap: .inFrontOfText
            )
            shape.commonCtrlProperty.propertyInfo.restrictInPage = true
            return .genShapeObject(shape)
        }

        private static func seconds(_ name: String, _ work: () throws -> Void) rethrows -> Double {
            let clock = ContinuousClock()
            let elapsed = try clock.measure(work)
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            print("HWP_PERF table row boundary: \(name) "
                + "time=\(String(format: "%.3f", seconds))s")
            return seconds
        }

        func testFindingARowBoundaryDoesNotRelistTheObjects() throws {
            let count = Self.isFull ? 8000 : 2000
            // 큰 도형 하나가 모든 경계에 걸친다.
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = (0 ..< count).map { _ in Self.shape(height: 10) }
                + [Self.shape(height: 60000)]
            let rows = try Self.rows(spans: [[anchor]], rowCount: 1200, rowHeight: 50)
            let height: CGFloat = 500
            expect(rows.rowBottoms(within: height).count) == 1000
            var bottom: CGFloat? = 0
            let seconds = Self.seconds("objects=\(count)") {
                bottom = HwpTableSplitter.lastRowBottom(rows, within: height)
            }
            expect(bottom).to(beNil())
            expect(seconds) < (Self.isFull ? 2.0 : 1.0)
        }

        /// 뒤쪽 칸 하나가 모든 경계를 막아도 앞 칸들을 경계마다 가르지 않는다 (PR 리뷰).
        func testABlockingCellIsRecheckedFirst() throws {
            let count = Self.isFull ? 200 : 60
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = [Self.shape(height: 60000)]
            let text = try (0 ..< 30).map { try HwpSynthetic.textParagraph("칸 \($0)") }
            let rows = try Self.rows(
                spans: Array(repeating: text, count: count) + [[anchor]], rowCount: 1200,
                rowHeight: 50
            )
            var bottom: CGFloat? = 0
            let seconds = Self.seconds("spans=\(count)") {
                bottom = HwpTableSplitter.lastRowBottom(rows, within: 500)
            }
            expect(bottom).to(beNil())
            expect(seconds) < (Self.isFull ? 2.0 : 1.0)
        }

        /// 문단이 많은 병합 칸을 조각마다 행 경계에서 갈라도 남은 문단을 훑거나 베끼지 않는다 (PR 리뷰) — 문단 한 쌍이 겹쳐 칸이
        /// 차례대로가 아니어도 같다.
        func testCarryingATallSpanDoesNotRescanItsParagraphs() throws {
            let count = Self.isFull ? 40000 : 20000
            let paragraph = try HwpSynthetic.textParagraph("문단")
            let frames = try Array(Self.rows(
                spans: [Array(repeating: paragraph, count: count)], rowCount: count / 10,
                rowHeight: 16000
            ))
            for overlap in [0, 5] as [CGFloat] {
                var rows = HwpTableRows(Self.overlappingSecondParagraph(of: frames, by: overlap))
                var paragraphCount = 0
                var pieceCount = 0
                let seconds = Self.seconds("paragraphs=\(count) overlap=\(overlap)") {
                    while !rows.isEmpty, pieceCount < count {
                        let fill = HwpTableSplitter.fillWholeRows(rows: rows, remaining: 200) { _ in
                            .tooTall
                        }
                        paragraphCount += fill.segment.flatMap(\.cells).filter { $0.column == 0 }
                            .map(\.paragraphList.count).reduce(0, +)
                        fill.advance(&rows)
                        pieceCount += 1
                    }
                }
                expect(paragraphCount).to(equal(count), description: "겹침 \(overlap)")
                expect(pieceCount).to(equal(count / 10), description: "겹침 \(overlap)")
                expect(seconds).to(beLessThan(Self.isFull ? 5.0 : 2.5), description: "겹침 \(overlap)")
            }
        }

        /// 첫 칸의 둘째 문단을 `overlap`만큼 올려 첫 문단과 겹친 행들
        private static func overlappingSecondParagraph(
            of rows: [HwpTableRowFrame], by overlap: CGFloat
        ) -> [HwpTableRowFrame] {
            guard overlap > 0, let first = rows.first, let cell = first.cells.first else { return rows }
            var paragraphs = cell.paragraphs
            paragraphs[1] = paragraphs[1].offsetBy(deltaY: -overlap)
            let edited = cell.replacingContents(
                frame: cell.cellFrame, paragraphs: .init(paragraphs), objects: cell.objects
            )
            return [HwpTableRowFrame(
                rowFrame: first.rowFrame, cells: [edited] + first.cells.dropFirst()
            )] + rows.dropFirst()
        }
    }
#endif
