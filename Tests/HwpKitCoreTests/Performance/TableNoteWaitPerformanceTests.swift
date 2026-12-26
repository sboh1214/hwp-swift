import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 이어진 각주가 물러나기를 기다리는 표의 비용 (PR 리뷰). 첫 줄이 각주 위의 자리에는 안 들어가고 빈 쪽에는 들어가면 각주가
    /// 이어지는 쪽마다 다시 묻는데, 그때마다 칸의 내용을 모두 훑지 않는다.
    final class TableNoteWaitPerformanceTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        private static let isFull = ProcessInfo.processInfo.environment["HWP_PERF"] != nil

        func testWaitingPagesDoNotRescanTheCell() async throws {
            try await Self.expectOneScan(
                of: Support.lines("줄", Self.isFull ? 20000 : 8000), pages: Self.isFull ? 500 : 200,
                label: "문단 여럿"
            )
        }

        /// 갈릴 문단이 아주 길어도 그 줄 자리와 조각의 링크는 한 번만 잰다.
        func testWaitingPagesDoNotRemeasureALongParagraph() async throws {
            let text = String(repeating: "가나다라마 ", count: Self.isFull ? 60000 : 20000)
            try await Self.expectOneScan(
                of: [HwpSynthetic.textParagraph(text)], pages: Self.isFull ? 500 : 300,
                label: "긴 문단"
            )
        }

        private static func expectOneScan(
            of cell: [CoreHwp.HwpParagraph], pages pageCount: Int, label: String
        ) async throws {
            // 글 앞으로 표의 각주는 가벼워 쪽을 두 배로 둔다.
            // 쪽 바닥에 앵커를 두면 첫 자리에는 높이가 없고 뒤 쪽의 자리가 더 높다 (PR 리뷰).
            for (textWrap, anchor, pages) in [
                (CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, 0, pageCount),
                (.inFrontOfText, 3200, pageCount * 2), (.inFrontOfText, 20100, pageCount * 2),
            ] as [(CoreHwp.HwpCommonCtrlTextWrap, Int32, Int)] {
                let label = "\(label), \(textWrap) \(anchor)"
                let elapsed = { cell, pages in
                    try await Self.elapsed(
                        cell: cell, pages: pages, textWrap: textWrap, anchor: anchor
                    )
                }
                let waiting = try await elapsed(cell, pages)
                let layout = try await elapsed(cell, 5)
                let notes = try await elapsed(Support.lines("줄", 1), pages)
                print(
                    "HWP_PERF note wait (\(label)): waiting=\(waiting) layout=\(layout) notes=\(notes)"
                )
                // 칸을 놓는 비용과 각주를 놓는 비용의 합 언저리다 — 쪽마다 칸을 다시 훑으면 세 배가 넘는다.
                expect(waiting).to(beLessThan((layout + notes) * 2), description: label)
            }
        }

        /// 긴 각주 뒤에 첫 줄이 큰 칸을 두고 `pages`쪽까지 조판한 시간 — 표는 그 안에 놓이지 못한다. `anchor`는 글 앞으로 표를
        /// 품은 줄의 자리다.
        private static func elapsed(
            cell: [CoreHwp.HwpParagraph], pages: Int, textWrap: CoreHwp.HwpCommonCtrlTextWrap,
            anchor: Int32
        ) async throws -> Duration {
            var cell = cell
            var link = CoreHwp.HwpHyperlink()
            link.url = "https://example.com"
            cell[0].paraText?.charArray.insert(.init(type: .extended, value: 11), at: 0)
            cell[0].ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlinePictureObject(
                    width: 3000, height: 14000, binItemId: 1
                )),
                .hyperLink(link),
            ]
            let host = try Support.host(rowHeights: [15000], cells: [cell], textWrap: textWrap)
            var body = try [
                Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 12 * pages),
                HwpSynthetic.pageBreakParagraph("새 쪽"), host,
            ]
            if textWrap == .inFrontOfText {
                // 흐름 배치의 각주는 쪽의 절반에서 멈춰 글 앞으로 표가 기다리지 않는다 — 줄 캐시로 쪽을 채운 각주라야 기다린다.
                let note = try FootnoteContinuationSupport.note(
                    lines: Array(repeating: "줄", count: 9 * pages),
                    locations: (0 ..< 9 * pages).map { Int32($0 % 9 * 1172) }
                )
                body = try [
                    FootnoteContinuationSupport.host(at: 1600, notes: [[note]]),
                    HwpSynthetic.lineSegParagraph("줄", segments: [(location: anchor, height: 1000)]),
                ]
                body[1].paraText = host.paraText
                body[1].ctrlHeaderArray = host.ctrlHeaderArray
            }
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: body
            )
            // 문서의 마지막 쪽에서는 기다리지 않고 거기서 자른다 — 그 앞쪽까지 기다린다.
            await paginator.overrideMaximumPages(pages + 1)
            let clock = ContinuousClock()
            let start = clock.now
            let count = await paginator.totalPages()
            let elapsed = clock.now - start
            expect(count) == pages + 1
            let last = try await paginator.page(at: pages - 1)
            expect(try Support.tables(on: XCTUnwrap(last)).count) == 0
            return elapsed
        }
    }
#endif
