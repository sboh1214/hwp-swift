import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 구역·단 정의만 앞선 문단의 글자처럼 취급 표가 단보다 넓을 때 — 폭 0 컨트롤 표식만으로 빈 줄을
    /// 만들지 않는다 (`HwpLineBreaker.joiningControlOnlyLines`). 한글 12.30 실측(2026-12-25): 표는
    /// 본문 첫 줄에 놓이고, 보이는 글자가 앞에 있으면 그다음 줄에 놓인다. 종전에는 표식 줄이 1쪽에
    /// 남고 쪽 높이에 가까운 표가 2쪽으로 밀렸다 (공개 문서 `licbyl-18269889.hwpx`).
    final class HwpOverwideInlineTableTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 구역 첫 문단이 구역·단 정의, `text`, 글자처럼 취급 표를 차례로 싣는 문서. 본문은 폭 425.2pt,
        /// 높이 200.8pt다.
        private static func pages(
            text: String = "", trailing: String = "", tableWidth: UInt32, tableHeight: UInt32
        ) async throws -> [HwpPage] {
            var section = HwpSynthetic.section(
                firstParagraphControls: [
                    .section(HwpSynthetic.sectionDef(pageHeight: 30000)),
                    .column(HwpSynthetic.column(count: 1, spacing: 0)),
                    .table(HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: tableWidth, rowHeights: [tableHeight],
                        cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
                    ))),
                ],
                bodyParagraphs: []
            )
            var paraText = CoreHwp.HwpParaText()
            paraText.charArray = [
                CoreHwp.HwpChar(type: .extended, value: 2),
                CoreHwp.HwpChar(type: .extended, value: 2),
            ] + text.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) } + [
                CoreHwp.HwpChar(type: .extended, value: 11),
            ] + trailing.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) } + [
                CoreHwp.HwpChar(type: .char, value: 13),
            ]
            section.paragraph[0].paraText = paraText
            section.paragraph[0].paraLineSeg.paraLineSegInternalArray = []
            let paginator = HwpPaginator(
                sections: [section], index: HwpIndex(from: CoreHwp.HwpFile()),
                fontResolver: .testDeterministic
            )
            var pages: [HwpPage] = []
            while pages.count < 10, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        /// 단보다 넓은 표도 본문 첫 줄에 놓인다 — 단에 드는 표와 같은 자리다.
        func testOverwideTableSharesTheFirstLineWithControlMarkers() async throws {
            for width: UInt32 in [40000, 43000] {
                let pages = try await Self.pages(tableWidth: width, tableHeight: 10000)
                expect(pages.count) == 1
                let table = try XCTUnwrap(Support.tables(on: try XCTUnwrap(pages.first)).first)
                expect(table.frame.minY)
                    .to(
                        beCloseTo(Support.bodyTop(of: pages[0]), within: 0.5),
                        description: "\(width)"
                    )
            }
        }

        /// 표식 줄 하나만큼 모자란 표도 (빈 쪽보다 높은 표도) 1쪽에 놓인다.
        func testTallOverwideTableStaysOnTheFirstPage() async throws {
            for height: UInt32 in [19500, 20500] {
                let pages = try await Self.pages(tableWidth: 43000, tableHeight: height)
                expect(pages.count).to(equal(1), description: "\(height)")
                expect(Support.tables(on: try XCTUnwrap(pages.first)).count) == 1
            }
        }

        /// 표 뒤의 공백이 여러 줄로 나뉘어도(빈칸 뒤 탭) 표식 줄을 합친다.
        func testTrailingWhitespaceLinesDoNotKeepTheMarkerLine() async throws {
            for trailing in [" ", "\t", " \t", "\t \t"] {
                let pages = try await Self.pages(
                    trailing: trailing, tableWidth: 43000, tableHeight: 19500
                )
                let label = trailing.debugDescription
                let table = try XCTUnwrap(
                    pages.first.flatMap { Support.tables(on: $0).first }, label
                )
                expect(table.frame.minY)
                    .to(beCloseTo(Support.bodyTop(of: pages[0]), within: 0.5), description: label)
            }
        }

        /// 보이는 글자가 앞에 있으면 종전대로 글자 줄과 표 줄이 갈린다.
        func testVisibleTextKeepsItsOwnLine() async throws {
            let pages = try await Self.pages(text: "가", tableWidth: 43000, tableHeight: 10000)
            let table = try XCTUnwrap(Support.tables(on: try XCTUnwrap(pages.first)).first)
            expect(table.frame.minY) > Support.bodyTop(of: pages[0]) + 10
        }
    }
#endif
