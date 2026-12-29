import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸 안의 글 앞으로·글 뒤로 중첩 표 (`HwpTableLayout.NestedOverlay`) — 한글 12.30 실측(2026-12-25):
    /// 문단 상단에서 오프셋과 바깥 여백만큼 들어가 겹쳐 놓이고, 뒤 글은 영향을 받지 않으며, 칸은 표
    /// 바닥 + 아래 바깥 여백까지 자란다.
    final class HwpTableNestedOverlayTests: XCTestCase {
        /// "앞" 문단 / 100pt 중첩 표를 품은 "앵커" 문단 / "뒤" 문단을 담은 1×1 표의 칸
        private static func cell(
            textWrap: CoreHwp.HwpCommonCtrlTextWrap = .inFrontOfText,
            restrictsToPage: Bool = true
        ) throws -> HwpTableCellFrame {
            var nested = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [10000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("안")]]]
                ),
                treatAsChar: false, verticalOffset: 200, textWrap: textWrap,
                margins: [300, 300, 400, 500], horizontalOffset: 700
            )
            nested.commonCtrlProperty.propertyInfo.restrictInPage = restrictsToPage
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = [.table(nested)]
            let table = HwpSynthetic.table(
                cellWidth: 30000, rowHeights: [1000],
                cellParagraphs: [[[
                    try HwpSynthetic.textParagraph("앞"), anchor,
                    try HwpSynthetic.textParagraph("뒤"),
                ]]]
            )
            let frame = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get()
            return try XCTUnwrap(frame.rows.first?.cells.first)
        }

        func testOverlayTableSitsAtItsParagraphTopWithoutMovingText() throws {
            for wrap: CoreHwp.HwpCommonCtrlTextWrap in [.inFrontOfText, .behindText] {
                let cell = try Self.cell(textWrap: wrap)
                expect(cell.paragraphs.map(\.rect.minY)).to(equal([0, 16, 32]))
                let nested = try XCTUnwrap(cell.nestedTables.first)
                expect(nested.rect.minX).to(beCloseTo(10, within: 0.01))
                expect(nested.rect.minY).to(beCloseTo(16 + 6, within: 0.01))
                expect(nested.paintsBehindText) == (wrap == .behindText)
                // 칸 바닥 = 표 바닥(122) + 아래 바깥 여백 5
                expect(cell.cellFrame.height).to(beCloseTo(127, within: 0.01))
            }
        }

        /// 위로 올린 표(음수 세로 오프셋)도 오프셋 0과 같은 자리에 놓인다 — 위 바깥 여백만큼은 내려간다 (한글 12.30 실측
        /// 2026-12-28: −5·−15·−20·−40·−80pt, 바깥 여백 0·15pt, 글 앞·뒤로).
        func testRaisedOverlayTableStaysBelowItsParagraphTop() throws {
            for (offset, margin, expected) in [
                (Int32(-2000), CoreHwp.HWPUNIT16(0), CGFloat(0)), (-8000, 0, 0), (-500, 1500, 15),
                (-4000, 1500, 15), (1000, 1500, 25),
            ] {
                let cell = try Self.cell(controls: [
                    try Self.nested(
                        .inFrontOfText, margins: [0, 0, margin, margin], verticalOffset: offset
                    ),
                ])
                expect(cell.nestedTables.first?.rect.minY)
                    .to(beCloseTo(expected, within: 0.01), description: "\(offset), \(margin)")
            }
        }

        /// 자리 차지 표와 쪽 영역 제한이 없는 글 앞으로 표는 종전대로 문단 아래에 쌓인다.
        func testOtherNestedTablesStillStackBelowTheirParagraph() throws {
            for cell in [
                try Self.cell(textWrap: .topAndBottom), try Self.cell(restrictsToPage: false),
            ] {
                let nested = try XCTUnwrap(cell.nestedTables.first)
                expect(nested.rect.minY) >= cell.paragraphs[1].rect.minY + 10
                expect(cell.paragraphs[2].rect.minY) >= nested.rect.maxY
            }
        }

        // MARK: 그리기 순서와 바깥 여백

        /// 1×1 표의 칸 하나 — 첫 문단에 `controls`를 달고 세로 정렬을 준다.
        private static func cell(
            height: CoreHwp.HWPUNIT = 1000,
            alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top,
            controls: [CoreHwp.HwpCtrlId]
        ) throws -> HwpTableCellFrame {
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = controls
            var table = HwpSynthetic.table(
                cellWidth: 30000, rowHeights: [height],
                cellParagraphs: [[[anchor, try HwpSynthetic.textParagraph("뒤")]]]
            )
            table.cellArray[0].header.propertyInfo.verticalAlignment = alignment
            let frame = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get()
            return try XCTUnwrap(frame.rows.first?.cells.first)
        }

        private static func nested(
            _ wrap: CoreHwp.HwpCommonCtrlTextWrap, height: UInt32 = 2000, zOrder: Int32 = 0,
            margins: [CoreHwp.HWPUNIT16] = [0, 0, 0, 0], verticalOffset: Int32 = 0
        ) throws -> CoreHwp.HwpCtrlId {
            var nested = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [height],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("안")]]]
                ),
                treatAsChar: false, verticalOffset: verticalOffset, textWrap: wrap, margins: margins
            )
            nested.commonCtrlProperty.propertyInfo.restrictInPage = true
            nested.commonCtrlProperty.zOrder = zOrder
            return .table(nested)
        }

        /// 칸 하나를 그리는 순서 — 표·도형·글.
        private static func paintOrder(_ cell: HwpTableCellFrame) -> [String] {
            var order: [String] = []
            HwpBlockContentWalker.walkTable(
                HwpTableFrame(
                    outerFrame: cell.cellFrame,
                    rows: [HwpTableRowFrame(rowFrame: cell.cellFrame, cells: [cell])],
                    borderColor: HwpRGBColor(red: 0, green: 0, blue: 0), borderWidth: 1
                ),
                origin: .zero,
                onParagraphText: { text, _, _ in
                    order.append(text.string.trimmingCharacters(in: .whitespacesAndNewlines))
                },
                onCellShape: { _, _ in order.append("도형") },
                onNestedTable: { _, _ in order.append("표") }
            )
            return order
        }

        /// 글 뒤로 표는 칸 글보다 먼저, 글 앞으로 표는 글 뒤에 그린다.
        func testOverlayTableIsPaintedInItsOwnPlane() throws {
            expect(Self.paintOrder(try Self.cell(controls: [try Self.nested(.behindText)])))
                .to(equal(["표", "안", "앵커", "뒤"]))
            expect(Self.paintOrder(try Self.cell(controls: [try Self.nested(.inFrontOfText)])))
                .to(equal(["앵커", "뒤", "표", "안"]))
        }

        /// 같은 평면의 도형과는 zOrder, 같으면 문서 순서로 겹친다.
        func testOverlayTableIsSortedWithTheObjectsOfItsPlane() throws {
            func shape(zOrder: Int32) -> CoreHwp.HwpCtrlId {
                var object = HwpSynthetic.floatingShapeObject(
                    width: 5000, height: 2000, textWrap: .inFrontOfText
                )
                object.commonCtrlProperty.zOrder = zOrder
                return .genShapeObject(object)
            }
            for (controls, expected) in [
                ([try Self.nested(.inFrontOfText, zOrder: 1), shape(zOrder: 2)], ["표", "도형"]),
                ([shape(zOrder: 1), try Self.nested(.inFrontOfText, zOrder: 2)], ["도형", "표"]),
                ([try Self.nested(.inFrontOfText, zOrder: 2), shape(zOrder: 1)], ["도형", "표"]),
                ([try Self.nested(.inFrontOfText), shape(zOrder: 0)], ["표", "도형"]),
                ([shape(zOrder: 0), try Self.nested(.inFrontOfText)], ["도형", "표"]),
            ] {
                let order = Self.paintOrder(try Self.cell(controls: controls))
                expect(order.filter { $0 == "표" || $0 == "도형" }).to(equal(expected))
            }
        }

        /// 히트도 그 순서다 — 글 뒤로 표가 덮은 칸 글의 링크는 살아 있고, 글 앞으로 표는 가린다.
        func testHitFollowsThePaintOrder() throws {
            for (wrap, isLink) in [
                (CoreHwp.HwpCommonCtrlTextWrap.behindText, true), (.inFrontOfText, false),
            ] {
                let cell = try Self.cell(controls: [try Self.nested(wrap)])
                let linked = HwpTableCellFrame(
                    cellFrame: cell.cellFrame, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
                    paragraphs: cell.paragraphs.map {
                        HwpLaidOutParagraph(
                            attributedString: $0.attributedString, frame: $0.frame, rect: $0.rect,
                            paragraphId: $0.paragraphId,
                            hyperlinkURL: "https://example.com/cell"
                        )
                    },
                    borders: cell.borders, fillColor: nil,
                    nestedTables: cell.nestedTables.map { $0.withTable(Self.filled($0.table)) }
                )
                let table = HwpTableFrame(
                    outerFrame: cell.cellFrame,
                    rows: [HwpTableRowFrame(rowFrame: cell.cellFrame, cells: [linked])],
                    borderColor: HwpRGBColor(red: 0, green: 0, blue: 0), borderWidth: 1
                )
                let page = HwpPage(
                    size: CGSize(width: 595, height: 842),
                    margins: HwpPageMargins(top: 0, left: 0, bottom: 0, right: 0),
                    blocks: [AnyHwpBlock(
                        frame: cell.cellFrame, kind: .table, payload: .table(table)
                    )],
                    pageNumber: 1
                )
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: 5, y: 5))
                expect(hit).to(equal(
                    isLink ? .hyperlink(url: "https://example.com/cell", blockIndex: 0)
                        : .table(blockIndex: 0, row: 0, col: 0)
                ), description: "\(wrap)")
            }
        }

        private static func filled(_ table: HwpTableFrame) -> HwpTableFrame {
            HwpTableFrame(
                outerFrame: table.outerFrame,
                rows: table.rows.map { row in
                    HwpTableRowFrame(rowFrame: row.rowFrame, cells: row.cells.map {
                        HwpTableCellFrame(
                            cellFrame: $0.cellFrame, row: $0.row, column: $0.column,
                            rowSpan: 1, columnSpan: 1, paragraphs: [], borders: $0.borders,
                            fillColor: HwpRGBColor(red: 255, green: 255, blue: 0)
                        )
                    })
                },
                borderColor: table.borderColor, borderWidth: table.borderWidth
            )
        }

        /// 칸 세로 정렬은 표의 아래 바깥 여백까지 내용으로 센다 — 쪽 끝에서 잘라 다시 놓아도 같다.
        func testVerticalAlignmentCountsTheBottomOuterMargin() throws {
            // 칸 100pt, 표 30pt + 아래 여백 10pt
            for (alignment, minY) in [
                (CoreHwp.HwpListHeaderVerticalAlignment.bottom, CGFloat(60)), (.center, 30),
            ] {
                let cell = try Self.cell(height: 10000, alignment: alignment, controls: [
                    try Self.nested(.inFrontOfText, height: 3000, margins: [0, 0, 0, 1000]),
                ])
                expect(cell.nestedTables.first?.rect.minY).to(beCloseTo(minY, within: 0.01))
                // 바닥을 20pt 늘려 다시 놓는다 (쪽 끝에 걸친 병합 칸이 쓰는 길).
                let stretched = cell.stretched(toBottom: 120)
                expect(stretched.nestedTables.first?.rect.minY).to(beCloseTo(
                    alignment == .bottom ? minY + 20 : minY + 10, within: 0.01
                ))
            }
        }

        // MARK: 쪽 끝에서 가르기

        /// 겹쳐 놓는 표는 **앵커 문단**과 함께 움직인다 — 오프셋 때문에 다음 문단보다 아래에 있어도 그
        /// 문단의 표로 세지 않고, 아래 바깥 여백까지 들어가야 위에 남는다.
        func testCutKeepsTheOverlayWithItsAnchorParagraph() throws {
            // 문단은 0·16·32, 표는 앵커(16) + 위 여백 4 + 오프셋 20 = 40부터 20pt, 아래 여백 5까지 65.
            var nested = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [2000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("안")]]]
                ),
                treatAsChar: false, verticalOffset: 2000, textWrap: .inFrontOfText,
                margins: [300, 300, 400, 500]
            )
            nested.commonCtrlProperty.propertyInfo.restrictInPage = true
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = [.table(nested)]
            let table = HwpSynthetic.table(
                cellWidth: 30000, rowHeights: [20000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("앞"), anchor]
                        + (try TablePageBreakSupport.lines("뒤", 6))]]
            )
            let rows = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows
            let whole = try XCTUnwrap(rows[0].cells[0].nestedTables.first)
            expect(whole.rect.minY).to(beCloseTo(40, within: 0.01))
            // 자르는 자리, 위에 남는 문단 수 — 65 + 1.41부터 표가 위에 들어간다.
            for (cut, kept) in [(CGFloat(35), 1), (45, 1), (62, 1), (65, 1), (67, 4)] {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: cut))
                let top = try XCTUnwrap(fill.segment.first?.cells.first)
                let bottom = try XCTUnwrap(fill.replacement?.cells.first)
                expect(top.paragraphs.count).to(equal(kept), description: "\(cut)")
                expect(top.nestedTables.count).to(equal(kept > 1 ? 1 : 0), description: "\(cut)")
                expect(bottom.nestedTables.count).to(equal(kept > 1 ? 0 : 1), description: "\(cut)")
                if let moved = bottom.nestedTables.first {
                    expect(moved.rect.minY - bottom.paragraphs[0].rect.minY)
                        .to(beCloseTo(24, within: 0.01), description: "\(cut)")
                }
            }
        }

        /// 셀 단위 표의 단보다 큰 행을 강제로 자를 때도 겹쳐 놓는 표는 앵커 문단과 함께 움직인다 — 표만 다음 조각으로
        /// 가면 앵커와 떨어진다 (PR 리뷰). 앵커가 칸의 첫 문단이면 옮길 자리가 없어 종전대로 둔다.
        func testForcedCutKeepsTheOverlayWithItsAnchorParagraph() throws {
            var nested = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [2000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("안")]]]
                ),
                treatAsChar: false, verticalOffset: 2000, textWrap: .inFrontOfText,
                margins: [300, 300, 400, 500]
            )
            nested.commonCtrlProperty.propertyInfo.restrictInPage = true
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = [.table(nested)]
            // 문단은 16pt씩, 앵커 앞에 `leading`개 (자르는 자리에 걸친 한 줄 문단은 아래로 간다). 표는 앵커 상단에서 24pt 아래
            // 20pt, 아래 여백 5pt까지다 — 98pt에서는 걸친 문단을 보내면 표도 안 들어간다.
            for (leading, cut, kept) in [
                (3, CGFloat(60), 3), (3, 70, 3), (3, 90, 3), (3, 98, 3),
                (3, 108, 7), (3, 114, 7), (0, 20, 1), (0, 30, 2),
            ] {
                let table = HwpSynthetic.table(
                    cellWidth: 30000, rowHeights: [20000],
                    cellParagraphs: [[(try TablePageBreakSupport.lines("앞", leading)) + [anchor]
                            + (try TablePageBreakSupport.lines("뒤", 6))]]
                )
                let rows = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                    table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
                ).get().rows
                let fill = HwpTableSplitter.fillSegment(rows: rows[...], remaining: cut)
                let top = try XCTUnwrap(fill.segment.first?.cells.first)
                let bottom = try XCTUnwrap(fill.replacement?.cells.first)
                let note = "앞 문단 \(leading)개, \(cut)pt"
                expect(top.paragraphs.count).to(equal(kept), description: note)
                expect(bottom.paragraphs.count).to(equal(leading + 7 - kept), description: note)
                expect(top.nestedTables.count + bottom.nestedTables.count)
                    .to(equal(1), description: note)
                guard leading > 0 else { continue }
                expect(top.nestedTables.count).to(equal(kept > leading ? 1 : 0), description: note)
                expect(fill.segment[0].rowFrame.maxY)
                    .to(beCloseTo(bottom.cellFrame.minY, within: 0.01), description: note)
                if let moved = bottom.nestedTables.first {
                    expect(moved.rect.minY - bottom.paragraphs[0].rect.minY)
                        .to(beCloseTo(24, within: 0.01), description: note)
                    expect(bottom.paragraphs[0].rect.minY)
                        .to(beCloseTo(bottom.cellFrame.minY, within: 0.01), description: note)
                }
            }
        }

        /// 이어지는 행을 내용만큼 늘릴 때도 칸 높이 상한을 지킨다 — 겹친 표의 세로 오프셋이 조작된 작은 문서가
        /// 빈 쪽 수천 장이 된다.
        func testContinuationKeepsTheCellHeightLimit() throws {
            var nested = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [2000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("안")]]]
                ),
                treatAsChar: false, verticalOffset: 200_000_000, textWrap: .inFrontOfText
            )
            nested.commonCtrlProperty.propertyInfo.restrictInPage = true
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = [.table(nested)]
            let table = HwpSynthetic.table(
                cellWidth: 30000, rowHeights: [20000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("앞"), anchor]]]
            )
            let rows = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows
            expect(rows[0].rowFrame.height) <= HwpTableLayout.maximumCellHeight
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 20))
            expect(fill.segment.first?.cells.first?.paragraphs.count) == 1
            expect(fill.replacement?.rowFrame.height) <= HwpTableLayout.maximumCellHeight
        }
    }
#endif
