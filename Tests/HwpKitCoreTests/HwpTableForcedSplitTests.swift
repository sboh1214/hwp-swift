import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽보다 큰 물리 행을 그 자리에서 자를 때(`HwpTableSplitter.fillSegment`) 두 조각에 실리는 것.
    final class HwpTableForcedSplitTests: XCTestCase {
        /// 이어진 칸은 언제나 문서의 몫에서 뗀다 (PR 리뷰) — 그림이 두 조각 어디에도 안 남는다고 칸 수에서 빼면, 얇은 그림을
        /// 걸쳐 둔 칸이 몫 없이 이어지거나 몫을 도로 채운다.
        func testContinuedCellsAreCountedWhateverHappensToThinImages() throws {
            for height in [0.2, 0.4, 0.8, 1.2, 20] as [CGFloat] {
                for count in [1, 3] {
                    let row = try Self.row(images: (0 ..< count).map { _ in
                        CGRect(x: 0, y: 50 - height / 2, width: 5, height: height)
                    })
                    let rows = HwpTableRows([row])
                    let fill = HwpTableSplitter.fillSegment(rows: rows, remaining: 50)
                    var rest = rows
                    fill.advance(&rest)
                    let label = "\(height)pt \(count)개"
                    let shown = [fill.segment, Array(rest)].map {
                        $0.flatMap(\.cells).flatMap(\.images).count
                    }
                    // 잘린 그림만 두 조각에 모두 있다 — 얇은 그림도 한 조각에는 남는다.
                    expect(shown.reduce(0, +)).to(beGreaterThanOrEqualTo(count), description: label)
                    expect(rest.continuedCellCount)
                        .to(equal(1 + shown.reduce(0, +) - count), description: label)
                }
            }
        }

        /// 줄 경계로 내린 절단선은 그 줄까지 담는다 (PR 리뷰) — 좌표의 반올림 오차로 한 줄을 덜 세면 그 줄이 절단선
        /// 위에 있으면서 아래 조각에 실려 조각 밖에 그려진다.
        func testLineOnTheCutStaysAboveWhereverTheTextStands() throws {
            let lines = (0 ..< 10).map { index in
                HwpLineFrame(
                    origin: CGPoint(x: 0, y: CGFloat(index) * 16), width: 100, baseline: 10,
                    attributedRange: NSRange(location: index, length: 1)
                )
            }
            var misplaced: [CGFloat] = []
            for step in 0 ..< 1000 {
                let top = 1000 + CGFloat(step) * 0.013
                let rows = try HwpTableRows([Self.row(top: 990, height: 200, paragraphs: [
                    HwpLaidOutParagraph(
                        attributedString: NSAttributedString(string: "가나다라마바사아자차"),
                        frame: HwpParagraphFrame(totalHeight: 160, lines: lines),
                        rect: CGRect(x: 0, y: top, width: 100, height: 160), paragraphId: 0
                    ),
                ])])
                let fill = HwpTableSplitter.fillSegment(rows: rows, remaining: top - 990 + 55)
                var rest = rows
                fill.advance(&rest)
                let below = try XCTUnwrap(rest.first)
                let text = try XCTUnwrap(below.cells.first?.paragraphs.first)
                if fill.segment.first?.cells.first?.paragraphs.first?.lineCount != 3
                    || text.rect.minY < below.rowFrame.minY - 0.01
                {
                    misplaced.append(top)
                }
            }
            expect(misplaced) == []
        }

        /// 하나씩 아래로 옮긴 개체도 문서의 몫에서 떼고, 뒤 단을 내다보는 어림에도 든다 (PR 리뷰).
        func testObjectsMovedOneByOneCountTowardTheBudgetAndItsEstimate() throws {
            // 도형은 가운데로 배정한다 — 큰 도형 뒤의 작은 도형이 위에 남아 하나씩 본다.
            let tall = CGRect(x: 0, y: 1, width: 5, height: 900)
            let small = CGRect(x: 0, y: 2, width: 5, height: 5)
            let row = try Self.row(
                height: 1000, shapes: Array(repeating: tall, count: 160) + [small]
            )
            for budget in 1 ... 40 {
                var limits = HwpTableSegmentLimits(
                    segments: 100, budget: .init(continuedCells: budget), header: [], rows: [row]
                )
                var rows = HwpTableRows([row])
                var largest = 0
                while !rows.isEmpty, limits.allows(rows) {
                    let fill = HwpTableSplitter.fillSegment(rows: rows, remaining: 100)
                    let mayStop = limits.mayStop(within: 1)
                    limits.charge(rows, repeatsHeader: false)
                    fill.advance(&rows)
                    if !rows.isEmpty, !limits.allows(rows) {
                        expect(mayStop).to(beTrue(), description: "몫 \(budget)")
                    }
                    largest = max(largest, rows.continuedCellCount)
                }
                expect(largest).to(equal(1 + 160 / 16), description: "몫 \(budget)")
            }
        }

        /// 한 칸 행
        static func row(
            top: CGFloat = 0, height: CGFloat = 100, paragraphs: [HwpLaidOutParagraph] = [],
            images: [CGRect] = [], shapes: [CGRect] = []
        ) throws -> HwpTableRowFrame {
            let model = try XCTUnwrap(
                TablePageEndCutPerformanceTests.row(paragraphCount: 1).cells.first
            )
            let frame = CGRect(x: 0, y: top, width: 400, height: height)
            return HwpTableRowFrame(rowFrame: frame, cells: [HwpTableCellFrame(
                cellFrame: frame, row: 0, column: 0, rowSpan: 1, columnSpan: 1, paragraphs: paragraphs,
                borders: model.borders, fillColor: nil, nestedTables: [],
                images: images.enumerated().map { order, rect in
                    HwpCellImage(
                        rect: rect, binItemId: 1, style: nil, sourceOrder: order,
                        controlInstanceId: 0, controlIndex: order, paragraphId: 0
                    )
                },
                shapes: shapes.enumerated().map { order, rect in
                    HwpCellShape(
                        rect: rect, geometry: HwpShapeGeometry(
                            path: CGPath(rect: rect, transform: nil), fillColor: nil,
                            strokeColor: nil, strokeWidth: 0
                        ), sourceOrder: images.count + order, controlInstanceId: 0
                    )
                },
                textboxes: []
            )])
        }
    }
#endif
