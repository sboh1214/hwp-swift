import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝을 넘는 글 앞으로·글 뒤로 표 — 한글 12.30 실측(2026-12-25)대로 이 쪽부터 나눠 놓고, 본문
    /// 흐름은 표를 못 본 듯 앵커 줄에서 이어진다. 종전에는 표가 흐름째 다음 쪽으로 넘어가 1쪽이
    /// 백지로 남았다 (공개 문서 `grow-tail-only-continuation.hwpx`).
    ///
    /// 쪽 300pt의 본문은 200.8pt이고 구역 정의를 실은 첫 빈 줄과 앵커 줄이 16pt씩이라, 앵커
    /// 상단에서 표(위 여백 2.83pt)가 쓸 수 있는 높이는 179.14pt — 30pt 행 다섯과 여섯째 행의 일부다.
    final class HwpFloatingTableCarryTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        private static func after(_ count: Int = 1) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try HwpSynthetic.textParagraph("뒤 \($0)") }
        }

        /// 첫 조각은 앵커 자리에서 본문 하단까지, 나머지는 다음 쪽 상단에서 같은 가로 자리로 잇는다.
        /// 본문은 앵커 쪽에 남고, 글이 끝나도 남은 조각만으로 쪽이 이어진다.
        func testTableIsSplitFromItsAnchorWhileTextStaysOnThePage() async throws {
            for wrap: CoreHwp.HwpCommonCtrlTextWrap in [.inFrontOfText, .behindText] {
                let pages = try await Support.pages(bodyParagraphs: [
                    try Support.host(rowCount: 9, textWrap: wrap),
                ] + Self.after())
                expect(pages.count) == 2
                guard pages.count == 2 else { return }
                expect(Support.texts(on: pages[0])).to(equal(["앵커", "뒤 0"]))
                expect(Support.texts(on: pages[1])).to(beEmpty())
                let first = try XCTUnwrap(Support.tables(on: pages[0]).first)
                let second = try XCTUnwrap(Support.tables(on: pages[1]).first)
                expect(first.frame.minY)
                    .to(beCloseTo(Support.bodyTop(of: pages[0]) + 16 + 2.83, within: 0.01))
                expect(first.frame.maxY)
                    .to(beCloseTo(Support.bodyBottom(of: pages[0]) - 2.83, within: 0.01))
                expect(second.frame.minY)
                    .to(beCloseTo(Support.bodyTop(of: pages[1]) + 2.83, within: 0.01))
                expect(second.frame.minX).to(beCloseTo(first.frame.minX, within: 0.01))
                // 여섯째 행은 0.86pt만 모자라 이 쪽에서 끝난다 (`droppedRowRemainder`).
                expect(Support.cellTexts(on: pages[0])).to(equal((0 ..< 6).map { "행 \($0)" }))
                expect(Support.cellTexts(on: pages[1])).to(equal((6 ..< 9).map { "행 \($0)" }))
                let planes = pages.flatMap(\.blocks).filter { $0.kind == .table }.map(\.paintPlane)
                expect(planes).to(equal(Array(
                    repeating: wrap == .behindText ? .behind : .front, count: 2
                )))
            }
        }

        /// 본문이 여러 쪽이면 이어지는 조각이 각 쪽에 얹히고 본문 자리는 표가 없을 때와 같다.
        func testBodyTextFlowsAsIfTheTableWereAbsent() async throws {
            let host = try Support.host(rowCount: 14)
            var bare = host
            bare.ctrlHeaderArray = []
            let withTable = try await Support.pages(bodyParagraphs: [host] + Self.after(30))
            let without = try await Support.pages(bodyParagraphs: [bare] + Self.after(30))
            expect(withTable.count) == without.count
            for (page, plain) in zip(withTable, without) {
                expect(page.blocks.filter { $0.kind == .text }.map(\.frame))
                    .to(equal(plain.blocks.filter { $0.kind == .text }.map(\.frame)))
            }
            expect(withTable.prefix(3).map { Support.tables(on: $0).count }).to(equal([1, 1, 1]))
        }

        /// 쪽 나누기 앞에서는 남은 조각을 다 낸 뒤 새 쪽에서 시작한다.
        func testPageBreakWaitsForTheRemainingFragments() async throws {
            let pages = try await Support.pages(bodyParagraphs: [
                try Support.host(rowCount: 14),
                try HwpSynthetic.pageBreakParagraph("새 쪽"),
            ])
            expect(pages.map { Support.tables(on: $0).count }).to(equal([1, 1, 1, 0]))
            expect(pages.map { Support.texts(on: $0) }).to(equal([["앵커"], [], [], ["새 쪽"]]))
        }

        /// 다단이면 나머지는 다음 단 상단의 같은 상대 자리로 간다 — 글이 그 단에 없어도 같은 쪽이다.
        func testRemainderContinuesInTheNextColumn() async throws {
            let pages = try await Support.pages(columns: 2, bodyParagraphs: [
                try Support.host(rowCount: 9),
            ] + Self.after())
            expect(pages.count) == 1
            let tables = Support.tables(on: try XCTUnwrap(pages.first))
            expect(tables.count) == 2
            guard tables.count == 2 else { return }
            let columnPitch = (595.28 - 85.04 * 2 - 11.34) / 2 + 11.34
            expect(tables[1].frame.minX - tables[0].frame.minX)
                .to(beCloseTo(columnPitch, within: 0.05))
            expect(tables[1].frame.minY)
                .to(beCloseTo(Support.bodyTop(of: pages[0]) + 2.83, within: 0.01))
        }

        /// 제목 줄 반복은 이어지는 조각마다 든다.
        func testHeaderRowRepeatsOnEveryContinuation() async throws {
            let pages = try await Support.pages(bodyParagraphs: [
                try Support.host(rowCount: 14, headerRowCount: 1),
            ])
            expect(pages.count) == 3
            expect(pages.map { Support.cellTexts(on: $0).first }).to(equal(["행 0", "행 0", "행 0"]))
            let bodyRows = pages.flatMap { Support.cellTexts(on: $0) }.filter { $0 != "행 0" }
            // 한 행이 두 쪽에 나오거나 순서가 바뀌면 안 된다 (집합으로 견주면 그것을 놓친다).
            expect(bodyRows).to(equal((1 ..< 14).map { "행 \($0)" }))
        }

        /// 첫 조각은 그 쪽 각주 영역 위에서 끝난다.
        func testFirstFragmentEndsAboveTheFootnotes() async throws {
            var noteHost = try HwpSynthetic.textParagraph("각주 문단")
            noteHost.ctrlHeaderArray = [.footnote(HwpSynthetic.listControl(
                ctrlId: .footnote, paragraphs: [try HwpSynthetic.textParagraph("각주 본문")]
            ))]
            let pages = try await Support.pages(bodyParagraphs: [
                noteHost, try Support.host(rowCount: 9),
            ])
            let page = try XCTUnwrap(pages.first)
            let note = try XCTUnwrap(page.blocks.first { $0.kind == .footnote })
            let table = try XCTUnwrap(Support.tables(on: page).first)
            expect(table.frame.maxY) <= note.frame.minY
            expect(table.frame.height) > 100
        }

        // MARK: 나누지 않는 표

        /// 나눔이 없고 쪽 영역 안으로 제한된 표는 표만 통째로 다음 쪽 상단으로 간다. 빈 쪽보다 큰
        /// 표도 거기 놓여 넘치고 끝난다 (진행 보장).
        func testUnsplittableRestrictedTableMovesAloneToTheNextPage() async throws {
            for rowCount in [6, 9] {
                let pages = try await Support.pages(bodyParagraphs: [
                    try Support.host(rowCount: rowCount, pageBreakProperty: 0, verticalOffset: 500),
                ] + Self.after())
                expect(pages.count) == 2
                guard pages.count == 2 else { return }
                expect(Support.texts(on: pages[0])).to(equal(["앵커", "뒤 0"]))
                expect(Support.tables(on: pages[0])).to(beEmpty())
                let moved = try XCTUnwrap(Support.tables(on: pages[1]).first)
                expect(moved.frame.minY)
                    .to(beCloseTo(Support.bodyTop(of: pages[1]) + 2.83, within: 0.01))
                expect(moved.table.rows.count) == rowCount
            }
        }

        /// 한글이 넘친 채 두는 표 — 나눔·제한이 모두 없는 표와 종이 기준 표는 앵커 쪽에 통째로 남는다.
        func testUnrestrictedAndPaperAnchoredTablesOverflowInPlace() async throws {
            let hosts = [
                try Support.host(rowCount: 9, pageBreakProperty: 0, restrictsToPage: false),
                try Support.host(rowCount: 9, verticalRelativeTo: .paper, verticalOffset: 9000),
            ]
            for host in hosts {
                let pages = try await Support.pages(bodyParagraphs: [host] + Self.after())
                expect(pages.count) == 1
                expect(Support.tables(on: try XCTUnwrap(pages.first)).map(\.table.rows.count))
                    .to(equal([9]))
            }
        }

        /// 쪽에 들어가는 표는 종전 자리 그대로 한 블록이다.
        func testTableThatFitsStaysWhole() async throws {
            let pages = try await Support.pages(bodyParagraphs: [
                try Support.host(rowCount: 5),
            ] + Self.after())
            expect(pages.count) == 1
            expect(Support.tables(on: try XCTUnwrap(pages.first)).map(\.table.rows.count))
                .to(equal([5]))
        }

        /// 본문 바닥에 꼭 닿는 표도 들어가는 표다 — 소수 자리 반올림으로 넘친다고 보면 나눔 없는 표가 다음 쪽으로 간다.
        func testTableEndingExactlyAtThePageBottomStaysOnThePage() async throws {
            for (offset, pageBreakProperty) in (2900 ... 2914).flatMap({ offset in
                [UInt32(0), 1, 2].map { (Int32(offset), $0) }
            }) {
                let pages = try await Support.pages(bodyParagraphs: [
                    try Support.host(
                        rowCount: 5, pageBreakProperty: pageBreakProperty, verticalOffset: offset
                    ),
                ] + Self.after())
                expect(pages.map { Support.tables(on: $0).map(\.table.rows.count) })
                    .to(equal([[5]]), description: "\(offset) \(pageBreakProperty)")
            }
        }

        /// 쪽 상한에 걸리면 남은 조각을 버리고 끝난다 — 조각을 내려고 도는 두 곳(문단 앞 확정, 문서
        /// 끝)이 모두 멈춘다.
        func testPageCapStopsTheRemainingFragments() async throws {
            for tail in [try Self.after(), [try HwpSynthetic.pageBreakParagraph("새 쪽")]] {
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    pageHeight: 30000, bodyParagraphs: [try Support.host(rowCount: 40)] + tail
                )
                await paginator.overrideMaximumPages(2)
                let total = await paginator.totalPages()
                expect(total) == 2
            }
        }

        /// 빈 쪽에도 한 줄이 안 들어가는 행은 잘라서라도 싣는다 — 조각이 끝없이 늘지 않는다.
        func testRowTallerThanThePageStillProgresses() async throws {
            var host = try Support.host(rowCount: 1)
            guard case var .table(table)? = host.ctrlHeaderArray?.first else {
                fail("표 컨트롤이 없다")
                return
            }
            var tall = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            tall.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 5000, height: 45000)),
            ]
            table.cellArray[0].paragraphArray = [tall]
            table.cellArray[0].header.cellProperty?.height = 45000
            host.ctrlHeaderArray = [.table(table)]
            let pages = try await Support.pages(bodyParagraphs: [host])
            expect(pages.count) <= 5
            expect(pages.contains { !Support.tables(on: $0).isEmpty }) == true
        }
    }
#endif
