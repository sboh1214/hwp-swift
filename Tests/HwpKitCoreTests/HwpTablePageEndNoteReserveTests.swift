import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// '셀 단위로 나눔' 표의 앞 단이 뒤 단에서 시작할 행의 각주 자리까지 비우는가 (PR 리뷰).
    final class HwpTablePageEndNoteReserveTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 각주는 쪽 전체 폭이라 앞 단을 꽉 채우면 뒤 단으로 미룬 행이 제 각주 때문에 다음 쪽으로 간다. 앞 행을 뒤 단으로
        /// 옮기면 다 들어가는 표는 한 쪽에 놓인다. 병합 칸이 첫 행부터 안 들어가 미룬 묶음도, 병합 없는 행도 같다.
        func testRowsMoveOnToMakeRoomForTheNotesOfTheNextColumn() async throws {
            for merged in [true, false] {
                for noteLines in 1 ... 5 {
                    let notes = try await Self.reservedHeight(noteLines: noteLines)
                    var moved = 0
                    for lead in 3 ... 6 {
                        for height in stride(from: CoreHwp.HWPUNIT(3000), through: 12000, by: 1000) {
                            let label = "병합 \(merged), 각주 \(noteLines)줄, 앞 \(lead)행, \(height)"
                            let pages = try await Support.pages(columns: 2, bodyParagraphs: [
                                Self.host(lead: lead, height: height, merged: merged, noteLines: noteLines),
                            ])
                            Self.expectNotesBelowTables(pages, label)
                            let room = Self.columnHeight - notes
                            let fits = (0 ... lead).contains { kept in
                                CGFloat(kept) * Self.leadHeight <= room - Self.textAbove
                                    && CGFloat(lead - kept) * Self.leadHeight + CGFloat(height) / 100 <= room
                            }
                            guard fits else { continue }
                            expect(pages.dropFirst().flatMap { Support.tables(on: $0) }.count)
                                .to(equal(0), description: label)
                            let packed = Int((Self.columnHeight - Self.textAbove) / Self.leadHeight)
                            let kept = Support.tables(on: pages[0]).first?.table.rows.count ?? 0
                            moved += kept < min(lead, packed) ? 1 : 0
                        }
                    }
                    if noteLines > 1 {
                        expect(moved).to(beGreaterThan(0), description: "병합 \(merged), 각주 \(noteLines)줄")
                    }
                }
            }
        }

        /// 어느 단에도 제 각주와 함께 들어가지 않는 행을 위해서는 비우지 않는다 — 앞 단만 덜 찬다.
        func testNothingIsReservedForARowThatCannotShareThePage() async throws {
            for merged in [true, false] {
                let pages = try await Support.pages(columns: 2, bodyParagraphs: [
                    Self.host(lead: 5, height: 18000, merged: merged, noteLines: 4),
                ])
                expect(Support.tables(on: pages[0]).map(\.table.rows.count))
                    .to(equal([5]), description: "병합 \(merged)")
            }
        }

        // MARK: 도우미

        /// 본문 단의 높이, 첫 단에서 표 위에 있는 글의 높이, 각주 없는 앞 행 하나의 높이
        private static let columnHeight: CGFloat = 200.8
        private static let textAbove: CGFloat = 16
        private static let leadHeight: CGFloat = 34

        /// 각주 없는 `lead`행 뒤에 `noteLines`줄의 각주를 단 `height`짜리 행 — `merged`면 병합 칸 하나가 덮는 두 행이다.
        private static func host(
            lead: Int, height: CoreHwp.HWPUNIT, merged: Bool, noteLines: Int
        ) throws -> CoreHwp.HwpParagraph {
            var cells = try Support.lines("행", lead + (merged ? 2 : 1)).map { [$0] }
            cells[lead][0] = try Support.noted(cells[lead][0], "칸", lineCount: noteLines)
            return try Support.host(
                rowHeights: Array(repeating: 3400, count: lead)
                    + (merged ? [height / 2, height / 2] : [height]),
                cells: cells, pageBreakProperty: 1
            ) { table in
                table.commonCtrlProperty.marginArray = [0, 0, 0, 0]
                guard merged else { return }
                var span = table.cellArray[lead]
                span.header.cellProperty = CoreHwp.HwpTableCellProperty(
                    columnAddress: 1, rowAddress: UInt16(lead), rowSpan: 2, width: 10000,
                    height: height
                )
                span.paragraphArray = (try? Support.lines("병합", 1)) ?? []
                table.cellArray.append(span)
                table.tableProperty.columnCount = 2
            }
        }

        /// `noteLines`줄의 각주가 쪽에서 차지하는 높이 — 그 각주를 단 행만 있는 쪽에서 표가 쓸 수 있는 가장 큰 높이로 잰다.
        private static func reservedHeight(noteLines: Int) async throws -> CGFloat {
            var low: CoreHwp.HWPUNIT = 3000
            var high: CoreHwp.HWPUNIT = 20000
            while high - low > 20 {
                let height = (low + high) / 2
                let pages = try await Support.pages(columns: 2, bodyParagraphs: [
                    host(lead: 1, height: height, merged: false, noteLines: noteLines),
                ])
                // 각주까지 안 들어가는 행은 갈리거나 다음 쪽으로 간다.
                let fits = pages.map { Support.tables(on: $0).flatMap(\.table.rows).count }
                    .filter { $0 > 0 } == [2]
                if fits { low = height } else { high = height }
            }
            return columnHeight - CGFloat(low) / 100
        }

        private static func expectNotesBelowTables(_ pages: [HwpPage], _ label: String) {
            for page in pages {
                let top = page.blocks.compactMap { block -> CGFloat? in
                    guard case let .footnote(note)? = block.payload else { return nil }
                    return note.separatorLine.minY
                }.min() ?? .infinity
                for table in Support.tables(on: page) {
                    expect(table.frame.maxY)
                        .to(beLessThanOrEqualTo(top + 0.01), description: label)
                }
            }
        }
    }
#endif
