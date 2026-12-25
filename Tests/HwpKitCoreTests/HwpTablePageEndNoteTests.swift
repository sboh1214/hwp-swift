import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에 걸린 '나눔' 표의 **칸 각주** — 한글 12.30 미리보기 실측(2026-12-25)은 칸 각주를 모두 표의
    /// 마지막 조각이 놓인 쪽에 싣고, 앞 쪽들은 각주 자리를 비우지 않고 쪽 끝까지 채운다.
    ///
    /// 쪽 300pt의 본문은 200.8pt, 첫 빈 줄이 16pt, 표의 바깥 여백이 위·아래 2.83pt라 첫 쪽에서 표가 쓸
    /// 높이는 179.14pt다.
    final class HwpTablePageEndNoteTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 표와 각주가 겹치지 않는가 — 이 쪽의 표 조각 모두가 각주 영역 위에서 끝난다.
        private static func expectNoOverlap(on page: HwpPage, line: UInt = #line) {
            let noteTop = Support.notes(on: page).map(\.frame.minY).min() ?? .greatestFiniteMagnitude
            for table in Support.tables(on: page) {
                expect(line: line, table.frame.maxY) <= noteTop + 0.01
            }
        }

        /// 잘린 행의 각주는 자른 쪽이 아니라 표가 끝나는 쪽에 놓인다 — 자른 쪽은 쪽 끝까지 찬다.
        func testNotesComeWithTheLastFragment() async throws {
            // 각주 참조가 잘린 행의 첫 줄(윗조각)에 있든 마지막 줄(아랫조각)에 있든 같다.
            for noteLine in [0, 8] {
                var cell = try Support.lines("줄", 9)
                cell[noteLine] = try Support.noted(cell[noteLine], lineCount: 5)
                let pages = try await Support.pages(bodyParagraphs: [try Support.host(
                    rowHeights: [8000, 15000], cells: [try Support.lines("행", 1), cell]
                )])
                expect(pages.count) == 2
                guard pages.count == 2 else { return }
                expect(pages.map { !Support.notes(on: $0).isEmpty })
                    .to(equal([false, true]), description: "각주 줄 \(noteLine)")
                expect(Support.tables(on: pages[0]).first?.frame.maxY)
                    .to(beCloseTo(Support.bodyBottom(of: pages[0]) - 2.83, within: 0.01))
                Self.expectNoOverlap(on: pages[1])
            }
        }

        /// 첫 행에 각주가 있어도 표는 이 쪽에서 시작한다 — 종전에는 행이 통째로 다음 쪽으로 갔다.
        func testRowWithANoteStartsOnThisPage() async throws {
            var cell = try Support.lines("줄", 12)
            cell[0] = try Support.noted(cell[0])
            let pages = try await Support.pages(bodyParagraphs: [
                try Support.host(rowHeights: [19500], cells: [cell]),
            ])
            expect(pages.count) == 2
            expect(pages.map { Support.tables(on: $0).count }).to(equal([1, 1]))
            expect(pages.map { !Support.notes(on: $0).isEmpty }).to(equal([false, true]))
        }

        /// 표와 각주가 함께 들어가는 쪽이면 그 쪽이다.
        func testNotesThatFitStayWithTheTable() async throws {
            var rows = try Support.lines("행", 3).map { [$0] }
            rows[0][0] = try Support.noted(rows[0][0])
            let pages = try await Support.pages(bodyParagraphs: [
                try Support.host(rowHeights: [3000, 3000, 3000], cells: rows),
            ])
            expect(pages.count) == 1
            expect(Support.notes(on: pages[0]).count) == 1
            Self.expectNoOverlap(on: pages[0])
        }

        /// 표는 들어가는데 각주 자리가 모자라면 각주만큼 비우고 자른다 — 각주는 표가 끝나는 쪽에 한 번만
        /// 실리고 어느 쪽에서도 겹치지 않는다.
        func testTableIsCutAboveNotesThatDoNotFit() async throws {
            var rows = try Support.lines("행", 5).map { [$0] }
            rows[0][0] = try Support.noted(rows[0][0], lineCount: 4)
            let pages = try await Support.pages(bodyParagraphs: [
                try Support.host(rowHeights: Array(repeating: 3000, count: 5), cells: rows),
            ])
            expect(pages.count) == 2
            expect(pages.map { !Support.notes(on: $0).isEmpty }).to(equal([false, true]))
            pages.forEach { Self.expectNoOverlap(on: $0) }
            expect(pages.flatMap { Support.cellTexts(on: $0) }).to(equal((0 ..< 5).map { "행 \($0)" }))
        }

        /// 여러 단이면 각주가 쪽 하단 전체 폭이라, 표가 이 쪽 뒤 단에서 끝날 때 앞 단 조각도 그 위에서
        /// 끝난다.
        func testNotesDoNotCoverTheFragmentInAnEarlierColumn() async throws {
            var rows = try Support.lines("행", 8).map { [$0] }
            rows[0][0] = try Support.noted(rows[0][0], lineCount: 2)
            let pages = try await Support.pages(columns: 2, bodyParagraphs: [
                try Support.host(rowHeights: Array(repeating: 3000, count: 8), cells: rows),
            ])
            expect(pages.count) == 1
            expect(Support.tables(on: pages[0]).count) == 2
            expect(Support.notes(on: pages[0])).toNot(beEmpty())
            Self.expectNoOverlap(on: pages[0])
        }

        /// 한 쪽을 거의 채우는 각주도 표를 끝없이 자르지 않는다.
        func testHugeNotesDoNotShredTheTable() async throws {
            var rows = try Support.lines("행", 6).map { [$0] }
            rows[0][0] = try Support.noted(rows[0][0], lineCount: 16)
            let pages = try await Support.pages(bodyParagraphs: [
                try Support.host(rowHeights: Array(repeating: 3000, count: 6), cells: rows),
            ])
            expect(pages.count) <= 6
            expect(pages.flatMap { Support.cellTexts(on: $0) }).to(equal((0 ..< 6).map { "행 \($0)" }))
            // 참조 하나에 각주 하나 — 16줄이 순서대로 한 번씩 나온다.
            let noteLines = pages.flatMap { Support.notes(on: $0) }
                .compactMap { $0.attributedString?.string }.joined()
            expect(noteLines.components(separatedBy: "각주 ").count - 1) == 16
        }

        /// 셀 단위 나눔은 종전 규칙 그대로다 — 각주는 그 행이 놓인 쪽에 있고 표는 그 위에서 넘긴다.
        func testRowModeKeepsNotesWithTheirRows() async throws {
            var rows = try Support.lines("행", 8).map { [$0] }
            rows[0][0] = try Support.noted(rows[0][0])
            let pages = try await Support.pages(bodyParagraphs: [try Support.host(
                rowHeights: Array(repeating: 3000, count: 8), cells: rows, pageBreakProperty: 1
            )])
            expect(pages.map { !Support.notes(on: $0).isEmpty }).to(equal([true, false]))
            Self.expectNoOverlap(on: pages[0])
        }

        /// 조각 상한에 걸려도 그려진 행의 각주는 남는다.
        func testSegmentCapKeepsTheNotesOfTheDrawnRows() async throws {
            var rows = try Support.lines("행", 20).map { [$0] }
            rows[0][0] = try Support.noted(rows[0][0])
            rows[19][0] = try Support.noted(rows[19][0], "안 그린 행")
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: [try Support.host(
                    rowHeights: Array(repeating: 3000, count: 20), cells: rows
                )]
            )
            await paginator.overrideMaximumTableSegments(2)
            var notes: [String] = []
            for index in await 0 ..< paginator.totalPages() {
                let page = try await paginator.page(at: index)
                guard let page else { continue }
                notes += Support.notes(on: page).compactMap { $0.attributedString?.string }
                Self.expectNoOverlap(on: page)
            }
            expect(notes.count) == 1
            expect(notes.first).to(contain("각주 0"))
        }
    }
#endif
