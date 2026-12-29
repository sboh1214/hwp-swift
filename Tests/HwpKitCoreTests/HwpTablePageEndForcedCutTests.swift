import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 병합 칸을 쪽 끝에서 강제로 가를 때 막은 중첩 표를 다음 조각으로 보내기 — 도형·그림은
    /// `HwpTablePageEndSpanCutTests`가 본다.
    final class HwpTablePageEndForcedCutTests: XCTestCase {
        /// 문단 하나에 쪽보다 낮은 중첩 표 둘이 쌓이면 한 조각에 하나씩 선다. 둘째 표는 뒤 문단보다 위에 있어도 조각의
        /// 맨 위가 아니므로 다시 보낸다 — 첫 문단이 시작하는 자리만 보면 조각 밖에 남아 사라진다.
        func testStackedTablesTakeOneFragmentEach() throws {
            let pieces = try Self.pieces(of: Self.rows(
                rowHeights: [8000, 20000, 20000, 20000],
                nested: [Self.nestedTable(height: 15000), Self.nestedTable(height: 15000)]
            ))
            expect(pieces.map(\.nestedTables.count).filter { $0 > 0 }) == [1, 1]
            Self.expectTablesInside(pieces)
        }

        /// 표를 단 문단이 칸의 마지막이라 이어진 조각에 문단이 없어도 같다 — 표를 하나씩 담지 않으면 둘째 표가 조각 밖에
        /// 그려진다 (PR 리뷰).
        func testStackedTablesWithoutAFollowingParagraphTakeOneFragmentEach() throws {
            for (heights, tableCount) in [([8000, 42000], 2), ([8000, 20000, 42000], 3)] {
                var anchor = try HwpSynthetic.textParagraph("앵커")
                anchor.ctrlHeaderArray = (0 ..< tableCount).map { _ in
                    .table(Self.nestedTable(height: 19000))
                }
                let pieces = try Self.pieces(of: Self.rows(
                    rowHeights: heights.map(UInt32.init), span: [anchor]
                ))
                let label = "표 \(tableCount)개"
                expect(pieces.flatMap(\.paragraphs).count).to(equal(1), description: label)
                expect(pieces.map(\.nestedTables.count).filter { $0 > 0 })
                    .to(equal(Array(repeating: 1, count: tableCount)), description: label)
                Self.expectTablesInside(pieces)
            }
        }

        /// 글 없이 개체만 남은 이어진 칸도 저작 정렬로 놓는다 — 가운데·아래 정렬이면 남는 높이의 가운데·아래다 (12.30 실측
        /// 2026-12-26, PR 리뷰).
        func testPiecesHoldingOnlyObjectsKeepTheirAlignment() throws {
            for (alignment, share) in [
                (CoreHwp.HwpListHeaderVerticalAlignment.top, CGFloat(0)), (.center, 0.5), (.bottom, 1),
            ] {
                var anchor = try HwpSynthetic.textParagraph("앵커")
                anchor.ctrlHeaderArray = (0 ..< 2).map { _ in
                    .table(Self.nestedTable(height: 12000))
                }
                let pieces = try Self.pieces(of: Self.rows(
                    rowHeights: [8000, 32000], span: [anchor], alignment: alignment
                ))
                let label = "\(alignment)"
                let piece = try XCTUnwrap(pieces.first {
                    $0.paragraphs.isEmpty && !$0.nestedTables.isEmpty
                }, label)
                let table = try XCTUnwrap(piece.nestedTables.first).rect
                let slack = piece.cellFrame.height - table.height
                expect(slack).to(beGreaterThan(40), description: label)
                expect(table.minY - piece.cellFrame.minY)
                    .to(beCloseTo(slack * share, within: 3), description: label)
                Self.expectTablesInside(pieces)
            }
        }

        /// 앵커에서 멀리 내려 겹쳐 놓은 표는 앵커가 아니라 그려진 자리로 보고, 다음 조각의 맨 위로 온다. 병합 칸이 쪽
        /// 끝에 걸린 바로 그 행에서 시작해도 같다 (12.30 실측 2026-12-26).
        func testOverlayTableFarBelowItsAnchorStartsAtTheTop() throws {
            var overlay = HwpSynthetic.placed(
                Self.nestedTable(height: 15000), treatAsChar: false, verticalOffset: 18000,
                textWrap: .inFrontOfText
            )
            overlay.commonCtrlProperty.propertyInfo.restrictInPage = true
            for first in [UInt32(8000), 22000] {
                let pieces = try Self.pieces(of: Self.rows(
                    rowHeights: [first, 20000, 20000], nested: [overlay]
                ))
                let label = "첫 행 \(first)"
                expect(pieces.map(\.nestedTables.count).filter { $0 > 0 })
                    .to(equal([1]), description: label)
                expect(pieces[0].nestedTables).to(beEmpty(), description: label)
                expect(pieces[0].paragraphs.count).to(equal(3), description: label)
                expect(pieces[1].nestedTables.first?.rect.minY)
                    .to(beCloseTo(pieces[1].cellFrame.minY, within: 0.01), description: label)
                Self.expectTablesInside(pieces)
            }
        }

        /// 쪽 끝에 걸린 행에서 병합 칸과 보통 칸이 함께 막히면 두 칸 모두 개체를 다음 조각으로 보낸다 (12.30 실측
        /// 2026-12-26) — 어느 칸의 글도 잃지 않는다.
        func testBlockedCellsOfTheCrossingRowSendTheirObjectsTogether() throws {
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = [.table(Self.nestedTable(height: 19000))]
            var remaining = try Self.rows(rowHeights: [24000, 8000], span: [anchor], own: [anchor])[...]
            var fragments: [[HwpTableCellFrame]] = []
            while !remaining.isEmpty, fragments.count < 10 {
                let fill = HwpTableSplitter.forcedPageEndFill(rows: remaining, remaining: 200)
                fragments.append(fill.segment.flatMap(\.cells))
                fill.advance(&remaining)
            }
            for column in 0 ... 1 {
                let pieces = fragments.map { $0.filter { $0.column == column } }
                expect(pieces.map { $0.flatMap(\.nestedTables).count }.prefix(2)) == [0, 1]
                expect(pieces[0].flatMap(\.paragraphs).map(\.attributedString.string)) == ["앵커"]
                Self.expectTablesInside(pieces.flatMap { $0 })
            }
        }

        /// 표가 쪽보다 커도 앵커 글은 첫 조각에 남고, 뒤 글은 표가 다 선 다음에 온다 — 표를 단 문단을 통째로 미루면
        /// 행이 끝날 때까지 빈 칸만 이어지다가 글이 표에 겹친다.
        func testTextNeverOverlapsAStackedTableTallerThanThePage() throws {
            let pieces = try Self.pieces(of: Self.rows(
                rowHeights: [8000, 20000, 20000, 20000], nested: [Self.nestedTable(height: 25000)]
            ))
            expect(pieces[0].paragraphs.map(\.attributedString.string)).to(equal(["앵커"]))
            expect(pieces.flatMap(\.paragraphs).map(\.attributedString.string))
                .to(equal(["앵커", "뒤", "뒤"]))
            for piece in pieces {
                for table in piece.nestedTables {
                    for paragraph in piece.paragraphs {
                        expect(table.rect.insetBy(dx: 0, dy: 0.5).intersects(paragraph.rect)) == false
                    }
                }
            }
        }

        /// 줄에 놓인 쪽보다 큰 그림은 이어진 조각에서 잘라 잇고, 뒤 글은 그 나머지 아래에 온다.
        func testInlineImageTallerThanThePageIsSliced() throws {
            var picture = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            picture.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlinePictureObject(
                    width: 5000, height: 45000, binItemId: 1
                )),
            ]
            let pieces = try Self.pieces(of: Self.rows(
                rowHeights: [8000, 20000, 20000, 20000],
                span: [
                    HwpSynthetic.textParagraph("앞"), picture, HwpSynthetic.textParagraph("뒤"),
                ]
            ))
            let shown = pieces.flatMap(\.images).map(\.visibleRect.height)
            expect(shown.reduce(0, +)).to(beCloseTo(450, within: 0.5))
            let last = try XCTUnwrap(pieces.firstIndex {
                $0.paragraphs.contains { $0.attributedString.string == "뒤" }
            })
            expect(last) == pieces.lastIndex { !$0.images.isEmpty }
            for piece in pieces {
                for image in piece.images {
                    expect(image.visibleRect.maxY).to(beLessThan(piece.cellFrame.maxY + 0.5))
                    for paragraph in piece.paragraphs where paragraph.attributedString.string == "뒤" {
                        expect(paragraph.rect.minY) > image.visibleRect.maxY - 0.5
                    }
                }
            }
        }

        // MARK: 도우미

        private static func expectTablesInside(_ pieces: [HwpTableCellFrame]) {
            for (index, piece) in pieces.enumerated() {
                for table in piece.nestedTables {
                    expect(table.rect.minY)
                        .to(beGreaterThan(piece.cellFrame.minY - 0.5), description: "\(index)")
                    expect(table.rect.maxY)
                        .to(beLessThan(piece.cellFrame.maxY + 0.5), description: "\(index)")
                }
            }
        }

        /// 200pt 쪽마다 강제로 가른 병합 칸의 조각들
        private static func pieces(of rows: [HwpTableRowFrame]) -> [HwpTableCellFrame] {
            var remaining = rows[...]
            var pieces: [HwpTableCellFrame] = []
            while !remaining.isEmpty, pieces.count < 10 {
                let fill = HwpTableSplitter.forcedPageEndFill(rows: remaining, remaining: 200)
                pieces.append(contentsOf: fill.segment.flatMap(\.cells).filter { $0.column == 0 })
                fill.advance(&remaining)
            }
            return pieces
        }

        private static func nestedTable(height: UInt32) -> CoreHwp.HwpTable {
            HwpSynthetic.table(
                cellWidth: 5000, rowHeights: [height], cellParagraphs: [[[]]]
            )
        }

        /// 첫 열이 모든 행을 병합한 표의 행들 — 그 칸은 `nested`를 단 문단과 글 두 줄이다.
        private static func rows(
            rowHeights: [UInt32], nested: [CoreHwp.HwpTable]
        ) throws -> [HwpTableRowFrame] {
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = nested.map { .table($0) }
            return try rows(rowHeights: rowHeights, span: [
                anchor, HwpSynthetic.textParagraph("뒤"), HwpSynthetic.textParagraph("뒤"),
            ])
        }

        /// 첫 열이 모든 행을 병합한 표의 행들 — 그 칸이 `span`이고 첫 행의 둘째 칸이 `own`이다.
        private static func rows(
            rowHeights: [UInt32], span: [CoreHwp.HwpParagraph], own: [CoreHwp.HwpParagraph]? = nil,
            alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top
        ) throws -> [HwpTableRowFrame] {
            let line = [try HwpSynthetic.textParagraph("줄")]
            var table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: rowHeights, cellParagraphs: rowHeights.indices.map {
                    $0 == 0 ? [span, own ?? line] : [line, line]
                }
            )
            table.cellArray[0].header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 0, rowAddress: 0, rowSpan: UInt16(rowHeights.count),
                width: 20000, height: rowHeights.reduce(0, +)
            )
            table.cellArray[0].header.propertyInfo.verticalAlignment = alignment
            for row in rowHeights.indices.dropFirst().reversed() {
                table.cellArray.remove(at: row * 2)
            }
            return try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get().rows
        }
    }
#endif
