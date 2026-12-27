import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽보다 큰 행을 그 자리에서 자른 아래 조각(`HwpTableCellForcedCut`)은 위 여백을 앞 조각에 두고 온다 — 그 조각을 다시
    /// 자를 때 여백이 온전히 있는 것으로 치지 않는다 (PR 리뷰).
    final class HwpTableForcedCutMarginTests: XCTestCase {
        /// 쪽 끝을 조금 넘는 행이 갈린 뒤 행 경계에서 다시 갈리는 병합 칸의 글·그림·중첩 표는 조각 상단 위로 올라가지 않는다.
        func testContentsOfACellCutTwiceStayInsideThePieces() async throws {
            for row in stride(from: 201, through: 231, by: 5) {
                for (label, last, isTextLine) in try [
                    ("중첩 표", Self.nestedTable(height: 190), true),
                    ("그림", Self.picture(height: 420), false),
                ] {
                    let pieces = try await Self.pieces(
                        rows: [row, 220], margin: 20, Support.lines("줄", 11) + [last]
                    )
                    let label = "\(label), 행 \(row)pt"
                    expect(pieces.count).to(beGreaterThan(2), description: label)
                    for piece in pieces {
                        // 큰 그림과 한 줄에 놓인 글은 문단 상자가 줄 상단부터라 보지 않는다 — 글자는 베이스라인에 그려진다.
                        let lines = piece.paragraphs
                            .filter { isTextLine || $0.attributedString.string.hasPrefix("줄") }
                        let tops = lines.map(\.rect.minY)
                            + piece.nestedTables.map(\.rect.minY)
                            + piece.images.map { ($0.clipRect ?? $0.rect).minY }
                        expect(tops.min() ?? .infinity).to(
                            beGreaterThanOrEqualTo(piece.cellFrame.minY - 0.5), description: label
                        )
                    }
                }
            }
        }

        /// 여백이 줄보다 커도 이어진 조각의 앞줄들 사이에서 자른다 — 여백 자리로 보고 줄 가운데를 지나지 않는다.
        func testTheTopOfAContinuedPieceIsCutBetweenItsLines() throws {
            let table = try HwpSynthetic.table(
                cellWidth: 10000, rowHeights: [22000], cellParagraphs: [[Support.lines("줄", 10)]]
            )
            let frame = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: Self.withMargin(40, table), availableWidth: 400,
                index: HwpTablePageEndPieceTests.index(shapes: [:])
            ).get()
            let first = HwpTableSplitter.fillSegment(rows: HwpTableRows(frame.rows), remaining: 100)
            let rest = try XCTUnwrap(first.rest)
            for remaining in [20, 28, 36, 40, 44] as [CGFloat] {
                let next = HwpTableSplitter.fillSegment(rows: rest, remaining: remaining)
                let cell = try XCTUnwrap(next.segment.first?.cells.first)
                expect(cell.paragraphs.count)
                    .to(equal(Int(remaining / 16)), description: "\(remaining)pt")
                expect(cell.paragraphs.map(\.rect.maxY).max() ?? .infinity).to(
                    beLessThanOrEqualTo(cell.cellFrame.maxY + 0.5), description: "\(remaining)pt"
                )
            }
        }

        /// 앞 조각과 함께 넘어온 내용이 조각 상단보다 아래에서 시작하면 그 빈 높이만 여백으로 친다 — 없는 것으로 치면 쪽에 거의
        /// 들어가는 그림을 통째로 넘겨 빈 조각을 남기고, 그 줄의 글을 조각 밖에 둔다.
        func testAPictureMovedWholeKeepsItsGapAtTheTopOfThePiece() throws {
            for (first, room) in [(16, 100), (19, 100), (22, 100), (16, 160), (19, 160)] as [(CGFloat, CGFloat)] {
                let table = try HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [2400],
                    cellParagraphs: [[Support.lines("줄", 1) + [Self.picture(height: 197)]]]
                )
                var rows = try HwpTableRows(HwpTableLayout(fontResolver: .testDeterministic).layout(
                    table: Self.withMargin(3, table), availableWidth: 400,
                    index: HwpTablePageEndPieceTests.index(shapes: [:])
                ).get().rows)
                var pieces: [HwpTableCellFrame] = []
                while !rows.isEmpty, pieces.count < 9 {
                    let fill = HwpTableSplitter.forcedPageEndFill(
                        rows: rows, remaining: pieces.isEmpty ? first : room
                    )
                    pieces += fill.segment.flatMap(\.cells)
                    guard let rest = fill.rest else { break }
                    rows = rest
                }
                let label = "앞 \(first)pt, 단 \(room)pt"
                let next = try XCTUnwrap(pieces.dropFirst().first, label)
                expect(next.cellFrame.height).to(equal(room), description: label)
                expect(next.images.first.map { $0.rect.minY - next.cellFrame.minY })
                    .to(beCloseTo(3, within: 0.1), description: label)
            }
        }

        /// 행의 나머지가 몇 pt뿐이어도, 쪽보다 큰 그림과 한 줄에 놓인 글은 베이스라인이 있는 조각에 온다 — 그 좁은 조각에 두면
        /// 글이 쪽 밖에 그려진다.
        func testTextBesideAnOversizedPictureLeavesAShortRowRemainder() async throws {
            for row in stride(from: 279, through: 300, by: 3) {
                let pieces = try await Self.pieces(
                    rows: [row, 420], margin: 0, Support.lines("줄", 5) + [Self.picture(height: 600)]
                )
                var found = 0
                for piece in pieces {
                    for paragraph in piece.paragraphs
                        where paragraph.attributedString.string.hasPrefix("옆")
                    {
                        found += 1
                        let baseline = paragraph.rect.minY + (paragraph.frame.lines.first?.baseline ?? 0)
                        expect(baseline).to(
                            beLessThanOrEqualTo(piece.cellFrame.maxY + 0.5), description: "행 \(row)pt"
                        )
                    }
                }
                expect(found).to(equal(1), description: "행 \(row)pt")
            }
        }

        // MARK: 도우미

        private typealias Support = TablePageBreakSupport

        /// 두 행을 덮는 병합 칸에 `contents`를 담은 '셀 단위로 나눔' 표를 앉힌 문서에서, 그 칸의 조각들
        private static func pieces(
            rows: [Int], margin: CoreHwp.HWPUNIT16, _ contents: [CoreHwp.HwpParagraph]
        ) async throws -> [HwpTableCellFrame] {
            var table = try HwpSynthetic.table(
                cellWidth: 10000, rowHeights: rows.map { UInt32($0 * 100) }, property: 1,
                cellParagraphs: [
                    [contents, Support.lines("위", 1)], [Support.lines("빈", 1), Support.lines("아래", 1)],
                ]
            )
            table.cellArray[0].header.cellProperty?.rowSpan = 2
            table.cellArray[0].header.cellProperty?.height = UInt32(rows.reduce(0, +) * 100)
            table.cellArray.remove(at: 2)
            table = HwpSynthetic.placed(
                withMargin(margin, table), treatAsChar: false, textWrap: .topAndBottom
            )
            var host = try HwpSynthetic.textParagraph("앵커")
            host.ctrlHeaderArray = [.table(table)]
            return try await Support.pages(bodyParagraphs: [host])
                .flatMap { Support.tables(on: $0) }
                .flatMap { $0.table.rows.flatMap(\.cells) }
                .filter { $0.column == 0 }
        }

        /// 첫 칸의 위·아래 안쪽 여백을 `margin`pt로 바꾼 표
        private static func withMargin(
            _ margin: CoreHwp.HWPUNIT16, _ table: CoreHwp.HwpTable
        ) -> CoreHwp.HwpTable {
            var table = table
            table.cellArray[0].header.cellPropertyInfo.appliesInnerMargin = true
            table.cellArray[0].header.cellProperty?.marginArray = [0, 0, margin * 100, margin * 100]
            return table
        }

        private static func nestedTable(height: UInt32) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.textParagraph("옆")
            paragraph.ctrlHeaderArray = try [.table(HwpSynthetic.table(
                cellWidth: 5000, rowHeights: [height * 100], cellParagraphs: [[Support.lines("속", 1)]]
            ))]
            return paragraph
        }

        private static func picture(height: UInt32) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.textParagraph("옆")
            paragraph.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
            paragraph.ctrlHeaderArray = [.genShapeObject(HwpSynthetic.inlinePictureObject(
                width: 1000, height: height * 100, binItemId: 1
            ))]
            return paragraph
        }
    }
#endif
