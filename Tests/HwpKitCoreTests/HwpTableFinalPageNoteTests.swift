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
            let paginator = try FloatingTablePrecedesTextSupport.paginator(
                columns: columns, pageHeight: 30000, bodyParagraphs: [
                    Support.noted(HwpSynthetic.textParagraph("본문"), "앞", lineCount: noteLines), host,
                ]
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
