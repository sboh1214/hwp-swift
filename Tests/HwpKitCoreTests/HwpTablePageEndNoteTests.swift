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

        /// 상한의 마지막 조각이 각주 자리를 비우느라 행을 덜 실으면, 빠진 행의 각주도 싣지 않는다.
        func testSegmentCapDropsTheNotesOfRowsPushedOutByTheNotes() async throws {
            var rows = try Support.lines("행", 6).map { [$0] }
            rows[5][0] = try Support.noted(rows[5][0], "여섯째", lineCount: 4)
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: [try Support.host(
                    rowHeights: Array(repeating: 3000, count: 6), cells: rows
                )]
            )
            await paginator.overrideMaximumTableSegments(1)
            let page = try await paginator.page(at: 0)
            let first = try XCTUnwrap(page)
            let drawsLastRow = Support.cellTexts(on: first).contains("행 5")
            expect(Support.cellTexts(on: first).count) >= 4
            expect(!Support.notes(on: first).isEmpty) == drawsLastRow
            Self.expectNoOverlap(on: first)
        }

        /// 쪽보다 큰 각주가 **뒤 행**에 있어도 앞 행들을 조금씩 자르지 않는다 — 앞 행은 온전히 놓이고 각주는
        /// 제 행부터 실린다.
        func testHugeNoteInTheLastRowDoesNotShredTheTable() async throws {
            for (mode, count) in [(UInt32(1), 6), (1, 10), (2, 6), (2, 10)] {
                var rows = try Support.lines("행", count).map { [$0] }
                rows[count - 1][0] = try Support.noted(rows[count - 1][0], lineCount: 16)
                let pages = try await Support.pages(bodyParagraphs: [try Support.host(
                    rowHeights: Array(repeating: 3000, count: count), cells: rows,
                    pageBreakProperty: mode
                )])
                let label = "나눔 \(mode), \(count)행"
                expect(pages.count).to(beLessThanOrEqualTo(6), description: label)
                expect(pages.flatMap { Support.cellTexts(on: $0) })
                    .to(equal((0 ..< count).map { "행 \($0)" }), description: label)
                // 쪽 끝에서 한 번 갈리는 행 말고는 조각이 없다.
                let fragments = pages.flatMap { Support.tables(on: $0) }.flatMap(\.table.rows)
                expect(fragments.count).to(beLessThanOrEqualTo(count + 3), description: label)
            }
        }

        /// 표 전체의 각주가 한 쪽을 넘어도 모두 표가 끝나는 쪽부터 실린다 — 앞 쪽들은 각주 없이 쪽 끝까지
        /// 차고, 넘치는 각주는 뒤 쪽들로 이어진다 (한글 12.30 실측: 30줄 각주도 앞 쪽에는 없다).
        func testNotesThatFillMoreThanAPageStartWhereTheTableEnds() async throws {
            let count = 24
            let rows = try Support.lines("행", count).map { [try Support.noted($0)] }
            let pages = try await Support.pages(bodyParagraphs: [try Support.host(
                rowHeights: Array(repeating: 3000, count: count), cells: rows
            )])
            pages.forEach { Self.expectNoOverlap(on: $0) }
            let last = try XCTUnwrap(pages.lastIndex { !Support.tables(on: $0).isEmpty })
            expect(last) == 4
            expect(pages.firstIndex { !Support.notes(on: $0).isEmpty }) == last
            // 한 줄도 못 놓는 자리(줄 10 + 1.41pt 미만)만 남기고 찬다.
            for page in pages.prefix(last - 1) {
                expect(Support.tables(on: page).first?.frame.maxY)
                    .to(beCloseTo(Support.bodyBottom(of: page) - 2.83, within: 11.41))
            }
            expect(pages.flatMap { Support.notes(on: $0) }.count) == count
            expect(pages.count) <= 9
        }

        /// 각주 자리를 비우고도 반복할 제목 행들은 묶여 있다 — 첫 제목 행만 앞 쪽에 남지 않는다.
        func testHeaderRowsStayTogetherAboveTheirNotes() async throws {
            for mode in [UInt32(1), 2] {
                var rows = try Support.lines("제목", 2).map { [$0] }
                    + Support.lines("행", 8).map { [$0] }
                rows[0][0] = try Support.noted(rows[0][0])
                // 앞 글 일곱 줄 뒤에 67.14pt가 남는다 — 제목 두 행(60pt)은 들어가지만 각주까지는 아니다.
                let pages = try await Support.pages(bodyParagraphs:
                    try Support.lines("앞", 7) + [try Support.host(
                        rowHeights: Array(repeating: 3000, count: 10), cells: rows,
                        pageBreakProperty: mode, headerRowCount: 2
                    )])
                let headers = pages.map { page in
                    Support.cellTexts(on: page).filter { $0.hasPrefix("제목") }.count
                }
                expect(headers.filter { $0 > 0 }).to(allPass(equal(2)), description: "나눔 \(mode)")
                pages.forEach { Self.expectNoOverlap(on: $0) }
            }
        }

        /// 표는 뒤 단에 오는 각주와 무관하게 앞 단을 바닥까지 채운다 — 한글은 각주를 참조가 있는 단에만 놓는다.
        /// 우리는 쪽 전체 폭에 놓아 앞 단과 겹치는데, 글만 있는 단도 그렇다(별건).
        func testLaterFootnoteDoesNotMoveTheCutInAnEarlierColumn() async throws {
            let host = try Support.host(rowHeights: [10000], cells: [try Support.lines("줄", 6)])
            var frames: [[CGRect]] = []
            for reference in [
                try HwpSynthetic.textParagraph("참조"),
                try Support.noted(HwpSynthetic.textParagraph("참조"), lineCount: 2),
            ] {
                let pages = try await Support.pages(
                    columns: 2, bodyParagraphs: try Support.lines("앞", 6) + [host, reference]
                )
                expect(pages.count) == 1
                frames.append(Support.tables(on: try XCTUnwrap(pages.first)).map(\.frame))
            }
            expect(frames[0].count) == 2
            expect(frames[1]) == frames[0]
        }

        /// 조각 상한이 뒤 단에서 걸리면 표가 이 쪽에서 끝난다고 보지 않는다 — 안 그린 행의 각주가 실린다.
        func testLookaheadStopsAtTheSegmentCap() async throws {
            var rows = try Support.lines("행", 14).map { [$0] }
            rows[13][0] = try Support.noted(rows[13][0])
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: 3, pageHeight: 30000, bodyParagraphs: [try Support.host(
                    rowHeights: Array(repeating: 3000, count: 14), cells: rows
                )]
            )
            await paginator.overrideMaximumTableSegments(2)
            let page = try await paginator.page(at: 0)
            let first = try XCTUnwrap(page)
            expect(Support.tables(on: first).count) == 2
            expect(Support.cellTexts(on: first)).toNot(contain("행 13"))
            expect(Support.notes(on: first)).to(beEmpty())
        }

        /// 먼저 온 각주 때문에 이 쪽에 다 못 들어가는 제목 묶음은, 각주 없는 다음 쪽에 들어가면 갈리지 않고
        /// 넘어간다. 뒤 단도 같은 각주에 걸리므로 다음 쪽이다.
        func testHeaderRowsMoveToAPageWithoutTheEarlierNotes() async throws {
            for (mode, columns) in [(UInt32(1), 1), (2, 1), (1, 2), (2, 2)] {
                let rows = try Support.lines("제목", 2).map { [$0] }
                    + Support.lines("행", 2).map { [$0] }
                let pages = try await Support.pages(columns: columns, bodyParagraphs: [
                    try Support.noted(HwpSynthetic.textParagraph("참조"), lineCount: 5),
                    try Support.host(
                        rowHeights: [7000, 7000, 3000, 3000], cells: rows,
                        pageBreakProperty: mode, headerRowCount: 2
                    ),
                ])
                let headers = pages.flatMap { Support.tables(on: $0) }.map { table in
                    table.table.rows.flatMap(\.cells).flatMap(\.paragraphs)
                        .filter { $0.attributedString.string.hasPrefix("제목") }.count
                }
                let label = "나눔 \(mode), \(columns)단"
                expect(headers.first).to(equal(2), description: label)
                expect(headers).to(allPass(equal(2)), description: label)
                pages.forEach { Self.expectNoOverlap(on: $0) }
            }
        }

        /// 표가 뒤 단에서 끝나는지 볼 때 그 단의 반복 제목까지 센다 — 못 끝날 쪽에서 각주 자리를 비우면
        /// 앞 단이 덜 찬다.
        func testLookaheadCountsTheRepeatedHeaderOfTheNextColumn() async throws {
            // 첫 단 179.14pt에 제목 30 + 본문 149pt. 남은 181pt는 빈 단(195pt)에 들어가지만 제목 30pt를
            // 되풀이하면 안 들어간다.
            var rows = [[try HwpSynthetic.textParagraph("제목")]]
                + (try Support.lines("행", 11).map { [$0] })
            rows[1][0] = try Support.noted(rows[1][0])
            let pages = try await Support.pages(columns: 2, bodyParagraphs: [try Support.host(
                rowHeights: Array(repeating: 3000, count: 12), cells: rows, headerRowCount: 1
            )])
            expect(pages.map { !Support.notes(on: $0).isEmpty }).to(equal([false, true]))
            for table in Support.tables(on: pages[0]) {
                expect(table.frame.maxY)
                    .to(beCloseTo(Support.bodyBottom(of: pages[0]) - 2.83, within: 0.01))
            }
        }

        /// 앞 문단의 각주가 이 쪽에서 갈라져 새 각주를 못 싣는 쪽에서 시작한 표도, 끝나는 쪽에서는 제 각주
        /// 자리를 비운다 — 첫 쪽에서 잰 예약 0을 "각주 없음"으로 굳히면 각주가 표 다음 쪽으로 밀린다.
        func testNoteRoomIsKeptAfterAPageWhoseNotesWereCut() async throws {
            typealias Notes = FootnoteContinuationSupport
            for rowCount in 40 ... 52 {
                let split = try Notes.host(at: 1600, notes: [[try Notes.note(
                    lines: ["가", "나", "다", "라"], locations: [0, 1172, 0, 1172]
                )]])
                var host = try HwpSynthetic.lineSegParagraph(
                    "앵커", segments: [(location: 3200, height: 1000)]
                )
                var rows = try Support.lines("행", rowCount).map { [$0] }
                rows[0][0] = try Support.noted(rows[0][0], "칸 각주", lineCount: 6)
                host.ctrlHeaderArray = try Support.host(
                    rowHeights: Array(repeating: 3000, count: rowCount), cells: rows
                ).ctrlHeaderArray
                let paginator = Notes.paginate([split, host] + (try Notes.nextPageBody()))
                var pages: [HwpPage] = []
                while pages.count < 10, let page = try await paginator.page(at: pages.count) {
                    pages.append(page)
                }
                let last = pages.lastIndex { !Support.tables(on: $0).isEmpty }
                let noted = pages.firstIndex { page in
                    Support.notes(on: page).contains {
                        $0.attributedString?.string.contains("칸 각주") == true
                    }
                }
                expect(noted).to(equal(last), description: "\(rowCount)행")
            }
        }

        /// 이 단의 남은 자리에서는 각주 위에 시작하지 못해도 다음 단에서 각주와 함께 끝나면 그 단에 놓는다
        /// — 쪽을 넘기지 않는다.
        func testTableMovesToTheNextColumnToEndAboveItsNotes() async throws {
            var rows = try Support.lines("행", 2).map { [$0] }
            rows[1][0] = try Support.noted(rows[1][0], lineCount: 4)
            let pages = try await Support.pages(columns: 2, bodyParagraphs:
                try Support.lines("앞", 6) + [try Support.host(
                    rowHeights: [3000, 3000], cells: rows
                )])
            expect(pages.count) == 1
            let table = try XCTUnwrap(Support.tables(on: pages[0]).first)
            expect(Support.tables(on: pages[0]).count) == 1
            expect(table.frame.minX) > pages[0].size.width / 2
            Self.expectNoOverlap(on: pages[0])
        }

        /// 표의 끝을 다음 쪽에 남길 때는 마지막 행까지만이다 — 여러 단이면 뒤 단도 그만큼 찬다.
        func testOnlyTheLastRowIsHeldForTheNotes() async throws {
            for columns in [1, 2] {
                let count = columns == 1 ? 5 : 11
                var rows = try Support.lines("행", count).map { [$0] }
                rows[0][0] = try Support.noted(rows[0][0], lineCount: 16)
                let pages = try await Support.pages(columns: columns, bodyParagraphs: [try Support.host(
                    rowHeights: Array(repeating: 3000, count: count), cells: rows
                )])
                expect(Support.cellTexts(on: pages[0]).count)
                    .to(equal(count - 1), description: "\(columns)단")
                expect(Support.cellTexts(on: pages[1])).to(equal(["행 \(count - 1)"]))
                expect(pages.map { !Support.notes(on: $0).isEmpty }.prefix(2)).to(equal([false, true]))
                pages.forEach { Self.expectNoOverlap(on: $0) }
            }
        }
    }
#endif
