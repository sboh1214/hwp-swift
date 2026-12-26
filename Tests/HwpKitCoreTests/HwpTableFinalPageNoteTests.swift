import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 문서가 낼 수 있는 마지막 쪽에서 이어진 각주 옆에 놓이는 '나눔' 표.
    final class HwpTableFinalPageNoteTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 앞 쪽들에 그린 행의 각주는 마지막 쪽에 싣는다 (PR 리뷰) — 다음 행이 이어진 각주 때문에 못 시작한다고 없는 다음
        /// 쪽을 기다리면, 미뤄 둔 각주까지 버려지는 쪽으로 간다.
        func testNotesOfDrawnRowsSurviveAnUncuttableRowOnTheFinalPage() async throws {
            for columns in 1 ... 2 {
                // 한 쪽에는 각주가 다섯 줄까지 실린다 — 열 줄이면 이어진 각주가 마지막 쪽의 각주 자리를 다 채운다.
                for noteLines in 1 ... 9 {
                    let label = "\(columns)단, 앞 각주 \(noteLines)줄"
                    let pages = try await Self.pages(columns: columns, noteLines: noteLines, cap: 2)
                    let notes = pages.flatMap { Support.notes(on: $0) }
                        .compactMap(\.attributedString?.string)
                    expect(notes.filter { $0.contains("앞") }.count)
                        .to(equal(noteLines), description: label)
                    expect(notes.filter { $0.contains("칸") }.count)
                        .to(equal(1), description: label)
                    expect(pages.flatMap { Support.cellTexts(on: $0) }.prefix(2))
                        .to(equal(["행 0", "행 1"]), description: label)
                    for page in pages {
                        let top = Support.notes(on: page).map(\.frame.minY).min() ?? .infinity
                        expect(Support.tables(on: page).map(\.frame.maxY).max() ?? 0)
                            .to(beLessThanOrEqualTo(top + 0.5), description: label)
                    }
                }
            }
        }

        /// 빈 단의 제목이 제 각주까지는 안 들어가도 마지막 쪽이면 그 단에서 가른다 (PR 리뷰) — 뒤 단만 쓰면 다 그릴 수 있던
        /// 행이 문서에서 사라진다.
        func testEmptyColumnsOfTheFinalPageAreNotSkippedForTheNotes() async throws {
            for noteLines in 3 ... 5 {
                var header = try Support.lines("제목", 10)
                header[9] = try Support.noted(header[9], "칸", lineCount: noteLines)
                let host = try Support.host(
                    rowHeights: [16000, 1600, 1600], cells: [header] + Support.lines("행", 2).map { [$0] },
                    headerRowCount: 1
                )
                var start = try HwpSynthetic.pageBreakParagraph("앵커")
                start.paraText = host.paraText
                start.ctrlHeaderArray = host.ctrlHeaderArray
                let pages = try await Self.pages(
                    columns: 2, bodyParagraphs: [HwpSynthetic.textParagraph("앞"), start], cap: 2
                )
                let label = "각주 \(noteLines)줄"
                expect(pages.count).to(equal(2), description: label)
                guard pages.count == 2 else { continue }
                expect(Support.tables(on: pages[1]).count).to(equal(2), description: label)
                expect(Support.cellTexts(on: pages[1])).to(equal(
                    (0 ..< 10).map { "제목 \($0)" } + ["행 0", "행 1"]
                ), description: label)
                let top = Support.notes(on: pages[1]).map(\.frame.minY).min() ?? 0
                expect(Support.tables(on: pages[1]).map(\.frame.maxY).max() ?? .infinity)
                    .to(beLessThanOrEqualTo(top + 0.5), description: label)
            }
        }

        private static func pages(
            columns: Int, noteLines: Int, cap: Int
        ) async throws -> [HwpPage] {
            var tall = try HwpSynthetic.textParagraph("행 1")
            tall.ctrlHeaderArray = [.genShapeObject(HwpSynthetic.inlinePictureObject(
                width: 3000, height: 18000, binItemId: 1
            ))]
            let host = try Support.host(rowHeights: [3000, 19000, 3000], cells: [
                [Support.noted(HwpSynthetic.textParagraph("행 0"), "칸")], [tall],
                Support.lines("끝", 1),
            ])
            return try await pages(columns: columns, bodyParagraphs: [
                Support.noted(HwpSynthetic.textParagraph("본문"), "앞", lineCount: noteLines), host,
            ], cap: cap)
        }

        private static func pages(
            columns: Int, bodyParagraphs: [CoreHwp.HwpParagraph], cap: Int
        ) async throws -> [HwpPage] {
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: columns, pageHeight: 30000, bodyParagraphs: bodyParagraphs
            )
            await paginator.overrideMaximumPages(cap)
            var pages: [HwpPage] = []
            while pages.count < 50, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }
    }
#endif
