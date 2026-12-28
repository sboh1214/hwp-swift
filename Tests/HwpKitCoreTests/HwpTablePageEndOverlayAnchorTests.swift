import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸 안 겹침 개체와 겹쳐 그리는 중첩 표는 쪽 끝에서 **앵커 문단**이 간 조각에 실린다. 음수 문단 간격으로 높이가
    /// 0이 된 문단은 다음 문단과 상단이 같아 자리만으로는 앵커를 가릴 수 없다 (PR 리뷰).
    final class HwpTablePageEndOverlayAnchorTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 겹침 도형이 쪽 영역 제한 없이 `offset`만큼 옮겨 놓인 것
        private static func shape(offset: Int32) -> CoreHwp.HwpCtrlId {
            var shape = HwpSynthetic.floatingShapeObject(
                width: 5000, height: 500, verticalOffset: offset, textWrap: .inFrontOfText
            )
            shape.commonCtrlProperty.propertyInfo.restrictInPage = false
            return .genShapeObject(shape)
        }

        /// 겹쳐 그리는 낮은 중첩 표
        private static func table(offset: Int32, height: UInt32 = 500) -> CoreHwp.HwpCtrlId {
            var table = HwpSynthetic.placed(
                HwpSynthetic.table(cellWidth: 5000, rowHeights: [height], cellParagraphs: [[[]]]),
                treatAsChar: false, verticalOffset: offset, textWrap: .inFrontOfText
            )
            table.commonCtrlProperty.propertyInfo.restrictInPage = true
            return .table(table)
        }

        /// 글 한 줄, 높이가 0인 문단 `flatCount`개, 첫 줄에 30pt 도형이 놓인 여러 줄 문단. `anchor`번째 문단에
        /// `control`을 단다.
        private static func rows(
            flatCount: Int, anchor: Int, control: CoreHwp.HwpCtrlId
        ) throws -> [HwpTableRowFrame] {
            // 저장값은 두 배다 — 캐시 한 줄 16pt에서 문단 아래 -16pt를 빼면 높이가 0이다.
            let index = try HwpTablePageEndPieceTests.index(shapes: [0, 1].reduce(into: [:]) {
                $0[$1] = CoreHwp.HwpParaShape(
                    property1: 0, marginLeft: 0, paragraphSpacingBottom: Int32($1) * -3200,
                    tabDefId: 0, lineSpacing2: 160
                )
            })
            var flat = try HwpSynthetic.lineSegParagraph("낮음", segments: [(location: 0, height: 1000)])
            flat.paraHeader = try HwpSynthetic.outlineParaHeader(paraShapeId: 1, paraStyleId: 0)
            var tall = HwpSynthetic.paragraphWithInlineControl(
                prefix: "", suffix: String(repeating: "가", count: 60)
            )
            tall.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 3000, height: 3000)),
            ]
            var paragraphs = try Support.lines("앞", 1) + Array(repeating: flat, count: flatCount)
                + [tall]
            paragraphs[anchor].ctrlHeaderArray = (paragraphs[anchor].ctrlHeaderArray ?? []) + [control]
            let rows = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [8000], cellParagraphs: [[paragraphs]]
                ), availableWidth: 400, index: index
            ).get().rows
            let placed = try XCTUnwrap(rows.first?.cells.first?.paragraphs)
            for flat in placed[1 ... flatCount] {
                expect(flat.rect.height).to(beCloseTo(0, within: 0.01))
                expect(flat.rect.minY).to(beCloseTo(placed[flatCount + 1].rect.minY, within: 0.01))
            }
            return rows
        }

        /// 높이가 0인 문단의 줄까지 들어가고 그 뒤 문단의 첫 줄은 안 들어가는 자리에서 가른 위·아래 칸
        private static func pieces(
            of rows: [HwpTableRowFrame], forced: Bool
        ) throws -> [HwpTableCellFrame] {
            let fill = forced
                ? HwpTableSplitter.fillSegment(rows: rows[...], remaining: 35)
                : try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 35))
            return [
                try XCTUnwrap(fill.segment.first?.cells.first),
                try XCTUnwrap(fill.replacements.first?.cells.first),
            ]
        }

        private static func objectCount(_ cell: HwpTableCellFrame) -> Int {
            cell.shapes.count + cell.textboxes.count + cell.nestedTables.count
        }

        func testOverlaysStayWithAnAnchorThatHasNoHeight() throws {
            let controls: [(name: String, control: (Int32) -> CoreHwp.HwpCtrlId)] = [
                ("도형", Self.shape), ("표", { Self.table(offset: $0) }),
            ]
            for (name, control) in controls {
                for (flatCount, anchor) in [(1, 1), (1, 2), (2, 1), (2, 2), (2, 3)] {
                    // 위로 올린 개체와 상단에 놓인 개체
                    for offset in [Int32(-1000), 0] {
                        let rows = try Self.rows(
                            flatCount: flatCount, anchor: anchor, control: control(offset)
                        )
                        for forced in [false, true] {
                            let pieces = try Self.pieces(of: rows, forced: forced)
                            let label = "\(name) \(flatCount)개 중 \(anchor)번째, \(offset), 강제 \(forced)"
                            // 강제로 자르면 절단선은 뒤 문단의 상단이다. 높이가 없는 문단의 글도 거기서부터 그려지므로
                            // 앵커와 함께 아래로 보낸다 (`HwpTableCellForcedCut`).
                            let above = forced ? 1 : 1 + flatCount
                            expect(pieces.map(\.paragraphs.count))
                                .to(equal([above, 2 + flatCount - above]), description: label)
                            let stays = anchor < above
                            expect(pieces.map(Self.objectCount))
                                .to(equal(stays ? [1, 1] : [0, 2]), description: label)
                        }
                    }
                }
            }
        }

        /// 겹쳐 그리는 표는 앵커 문단의 위 간격을 두기 전에 놓이므로 글보다 위에서 시작한다. 절단선이 그 간격이나 첫 줄의
        /// 베이스라인 위를 지나면 표와 글을 함께 아래로 보낸다 — 글만 따라가면 표가 아래 조각의 상단 위에 그려진다 (PR 리뷰).
        func testOverlayTablesInTheSpacingAboveTheirAnchorAreNotLeftBehind() throws {
            // 저장값은 두 배다 — 둘째 문단의 위 간격 60pt.
            let index = try HwpTablePageEndPieceTests.index(shapes: [0, 1].reduce(into: [:]) {
                $0[$1] = CoreHwp.HwpParaShape(
                    property1: 0, marginLeft: 0, paragraphSpacingTop: Int32($1) * 12000,
                    tabDefId: 0, lineSpacing2: 160
                )
            })
            for height in [UInt32(500), 3000, 9000] {
                for lineCount in [1, 6] {
                    var anchor = try HwpSynthetic.lineSegParagraph(
                        "앵커", segments: Array(repeating: (location: 0, height: 1000), count: lineCount)
                    )
                    anchor.paraHeader = try HwpSynthetic.outlineParaHeader(
                        paraShapeId: 1, paraStyleId: 0
                    )
                    anchor.ctrlHeaderArray = [Self.table(offset: 0, height: height)]
                    let paragraphs = try Support.lines("앞", 1) + [anchor] + Support.lines("뒤", 1)
                    let rows = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                        table: HwpSynthetic.table(
                            cellWidth: 20000, rowHeights: [40000], cellParagraphs: [[paragraphs]]
                        ), availableWidth: 400, index: index
                    ).get().rows
                    let placed = try XCTUnwrap(rows.first?.cells.first)
                    let table = try XCTUnwrap(placed.nestedTables.first).rect
                    expect(placed.paragraphs[1].rect.minY - table.minY).to(beCloseTo(60, within: 0.01))
                    for remaining in stride(from: table.minY + 2, to: table.minY + 68, by: 5) {
                        let fill = HwpTableSplitter.fillSegment(rows: rows[...], remaining: remaining)
                        let label = "표 \(height), \(lineCount)줄, \(remaining)pt"
                        let above = try XCTUnwrap(fill.segment.first?.cells.first)
                        let below = try XCTUnwrap(fill.replacements.first?.cells.first)
                        expect(above.nestedTables).to(beEmpty(), description: label)
                        expect(above.paragraphs.count).to(equal(1), description: label)
                        expect(below.nestedTables.map(\.rect.minY)).to(
                            allPass { $0 >= below.cellFrame.minY - 0.01 }, description: label
                        )
                        expect(below.nestedTables.count).to(equal(1), description: label)
                    }
                }
            }
        }
    }
#endif
