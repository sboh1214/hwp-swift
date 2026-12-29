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

        /// 마지막 칸이 행을 막아도 앞 칸들을 쪽마다 가르지 않는다 (PR 리뷰).
        func testWaitingPagesDoNotCutTheOtherCells() async throws {
            try await Self.expectOneScan(
                pages: Self.isFull ? 500 : 200, label: "칸 여럿", holding: { holdsCells, textWrap in
                    try Self.wideRow(
                        cells: holdsCells ? (Self.isFull ? 12000 : 4000) : 1, blocks: true,
                        textWrap: textWrap
                    )
                }
            )
        }

        /// 마지막 칸이 바깥 여백 때문에만 안 들어가도 같다 (PR 리뷰).
        func testWaitingPagesRememberTheCellBlockedByTheMargins() async throws {
            try await Self.expectOneScan(
                pages: Self.isFull ? 500 : 200, wraps: [.inFrontOfText],
                label: "여백에 막힌 칸", holding: { holdsCells, textWrap in
                    // 각주 위에는 84pt가 남는다.
                    var host = try Self.wideRow(
                        cells: holdsCells ? (Self.isFull ? 12000 : 4000) : 1, blocks: true,
                        textWrap: textWrap, pictureHeight: 6500
                    )
                    guard case var .table(table)? = host.ctrlHeaderArray?.first else { return host }
                    table.commonCtrlProperty.marginArray = [0, 0, 1500, 1500]
                    host.ctrlHeaderArray?[0] = .table(table)
                    return host
                }
            )
        }

        /// 각주를 더 실을 자리가 없는 쪽에서는 제 각주를 재지 않는다 (PR 리뷰) — 재려면 표의 행을 모두 다시 담아 본다.
        func testWaitingWholeRowsDoNotMeasureTheirNotes() async throws {
            for (mode, notes) in [(UInt32(0), 0), (0, 1)] {
                try await Self.expectOneScan(
                    pages: Self.isFull ? 500 : 300, wraps: [.topAndBottom],
                    label: "나눔 \(mode), 각주 \(notes)개", holding: { holdsCells, textWrap in
                        try Self.wideRow(
                            cells: holdsCells ? (Self.isFull ? 12000 : 5000) : 1, blocks: false,
                            textWrap: textWrap, pageBreakProperty: mode, noteCount: notes
                        )
                    }
                )
            }
        }

        /// 기다리다가 취소되면 그 자리에 맞춰 행을 자르지 않고 바로 그친다 (PR 리뷰) — 그 쪽은 버려진다.
        func testCancellingTheWaitDoesNotCutTheRow() async throws {
            let host = try Self.wideRow(
                cells: Self.isFull ? 60000 : 16000, blocks: true, textWrap: .topAndBottom
            )
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                pageHeight: 30000, bodyParagraphs: [
                    try Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 2000),
                    try HwpSynthetic.pageBreakParagraph("새 쪽"), host,
                ]
            )
            _ = try await paginator.page(at: 0)
            let probe = CancellationProbe()
            await paginator.observeCancellationChecks { probe.check() }
            _ = try? await Task { try await paginator.page(at: 100_000) }.value
            let end = ContinuousClock().now
            let isCut = await paginator.isCutShort
            expect(isCut) == true
            let elapsed = try end - XCTUnwrap(probe.cancelled)
            print("HWP_PERF note wait (취소): \(elapsed)")
            // 자르면 칸 16,000개에 0.7초가 든다.
            expect(elapsed) < .milliseconds(Self.isFull ? 400 : 200)
        }

        /// 다섯째 확인(표가 자리를 기다리는 동안)에서 취소하고 그때를 적는다.
        private final class CancellationProbe: @unchecked Sendable {
            private let lock = NSLock()
            private var checks = 0
            private(set) var cancelled: ContinuousClock.Instant?

            func check() {
                let cancels = lock.withLock {
                    checks += 1
                    guard checks == 5 else { return false }
                    cancelled = ContinuousClock().now
                    return true
                }
                guard cancels else { return }
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }

        /// 한 글자짜리 칸 `count`개가 나란한 행. `blocks`면 마지막 칸의 첫 줄에 큰 그림이 있다.
        private static func wideRow(
            cells count: Int, blocks: Bool, textWrap: CoreHwp.HwpCommonCtrlTextWrap,
            pageBreakProperty: UInt32 = 2, noteCount: Int = 0,
            pictureHeight: CoreHwp.HWPUNIT = 14000
        ) throws -> CoreHwp.HwpParagraph {
            let line = try Support.lines("줄", 1)
            var last = blocks ? blocking(line, pictureHeight: pictureHeight) : line
            if noteCount > 0 {
                last[0] = try Support.noted(last[0], "칸", lineCount: noteCount)
            }
            return try Support.host(
                rowHeights: [15000], cells: [line], pageBreakProperty: pageBreakProperty,
                textWrap: textWrap
            ) { table in
                table.tableProperty.columnCount = UInt16(count + 1)
                table.cellArray = (0 ... count).map {
                    HwpSynthetic.tableCell(
                        row: 0, column: $0, width: 10000 / UInt32(count + 1), height: 15000,
                        paragraphs: $0 == count ? last : line
                    )
                }
            }
        }

        /// 첫 줄에 이어진 각주 옆의 자리보다 큰 그림을 둔 문단들
        private static func blocking(
            _ cell: [CoreHwp.HwpParagraph], pictureHeight: CoreHwp.HWPUNIT = 14000
        ) -> [CoreHwp.HwpParagraph] {
            var cell = cell
            var link = CoreHwp.HwpHyperlink()
            link.url = "https://example.com"
            cell[0].paraText?.charArray.insert(.init(type: .extended, value: 11), at: 0)
            cell[0].ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlinePictureObject(
                    width: 3000, height: pictureHeight, binItemId: 1
                )),
                .hyperLink(link),
            ]
            return cell
        }

        private static func expectOneScan(
            of cell: [CoreHwp.HwpParagraph], pages pageCount: Int, label: String
        ) async throws {
            try await expectOneScan(pages: pageCount, label: label) { holdsCell, textWrap in
                try Support.host(
                    rowHeights: [15000],
                    cells: [blocking(holdsCell ? cell : Support.lines("줄", 1))], textWrap: textWrap
                )
            }
        }

        /// `host`는 재려는 표(참)나 견줄 작은 표(거짓)를 품은 문단을 만든다.
        private static func expectOneScan(
            pages pageCount: Int,
            wraps: [CoreHwp.HwpCommonCtrlTextWrap] = [.topAndBottom, .inFrontOfText], label: String,
            holding host: (Bool, CoreHwp.HwpCommonCtrlTextWrap) throws -> CoreHwp.HwpParagraph
        ) async throws {
            // 글 앞으로 표의 각주는 가벼워 쪽을 두 배로 둔다.
            // 쪽 바닥에 앵커를 두면 첫 자리에는 높이가 없고 뒤 쪽의 자리가 더 높다 (PR 리뷰).
            for (textWrap, anchor, pages) in [
                (CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, 0, pageCount),
                (.inFrontOfText, 3200, pageCount * 2), (.inFrontOfText, 20100, pageCount * 2),
            ] as [(CoreHwp.HwpCommonCtrlTextWrap, Int32, Int)] where wraps.contains(textWrap) {
                let label = "\(label), \(textWrap) \(anchor)"
                let (large, small) = try (host(true, textWrap), host(false, textWrap))
                let elapsed = { host, pages in
                    try await Self.elapsed(
                        host: host, pages: pages, textWrap: textWrap, anchor: anchor
                    )
                }
                let waiting = try await elapsed(large, pages)
                let layout = try await elapsed(large, 5)
                let notes = try await elapsed(small, pages)
                print(
                    "HWP_PERF note wait (\(label)): waiting=\(waiting) layout=\(layout) notes=\(notes)"
                )
                // 칸을 놓는 비용과 각주를 놓는 비용의 합 언저리다 — 쪽마다 칸을 다시 훑으면 세 배가 넘는다.
                expect(waiting).to(beLessThan((layout + notes) * 2), description: label)
            }
        }

        /// 긴 각주 뒤에 표를 품은 `host`를 두고 `pages`쪽까지 조판한 시간 — 표는 그 안에 놓이지 못한다. `anchor`는 글 앞으로
        /// 표를 품은 줄의 자리다.
        private static func elapsed(
            host: CoreHwp.HwpParagraph, pages: Int, textWrap: CoreHwp.HwpCommonCtrlTextWrap,
            anchor: Int32
        ) async throws -> Duration {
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
            // 표가 놓이기 전에 그친다.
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
