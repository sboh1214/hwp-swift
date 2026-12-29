import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 있는 표의 안쪽 표에서 그리지 않는 칸의 노트, 각주가 한 행에만 있는 긴 표, 이월된 각주 옆의 구역 첫 문단.
    final class HwpCaptionUndrawnNoteTests: XCTestCase, HwpCaptionNoteFragments {
        private typealias Support = TableCaptionSupport

        /// 번호로 시작하고 `lines`줄인 노트.
        private func note(_ text: String, lines: Int) throws -> [CoreHwp.HwpParagraph] {
            try note(text) + (1 ..< lines).map { _ in try HwpSynthetic.textParagraph("이어짐") }
        }

        /// 그리지 않는 칸에 노트가 든 안쪽 표를 품은 칸 문단. 표 전체를 안 그리거나, 격자 밖의 둘째 칸만 안 그린다.
        /// `kind`가 nil이면 노트 없이 같은 꼴이다.
        private func holder(
            _ kind: CoreHwp.HwpOtherCtrlId?, isTooLarge: Bool, lines: Int = 1
        ) throws -> CoreHwp.HwpParagraph {
            let undrawn = try kind.map { try Support.noted("속", $0, note: note("안 그린 노트", lines: lines)) }
                ?? HwpSynthetic.textParagraph("속")
            var table = try HwpSynthetic.placed(Support.table(
                caption: nil, cell: isTooLarge ? [undrawn] : [HwpSynthetic.textParagraph("칸")]
            ))
            if isTooLarge {
                (table.tableProperty.rowCount, table.tableProperty.columnCount) = (2000, 2000)
            } else {
                var cell = table.cellArray[0]
                cell.paragraphArray = [undrawn]
                cell.header.cellProperty?.rowAddress = 1
                table.cellArray.append(cell)
            }
            var holder = HwpSynthetic.paragraphWithInlineControl(prefix: "칸", suffix: "")
            holder.ctrlHeaderArray = [.table(table)]
            return holder
        }

        /// 그리지 않는 칸의 각주는 싣지 않고, 자리도 비우지 않는다. 뒤 각주가 번호를 잇는다.
        func testFootnotesOfUndrawnCellsAreIgnored() async throws {
            for isTooLarge in [true, false] {
                for treatAsChar in [true, false] {
                    var table = HwpSynthetic.table(
                        cellWidth: 20000, rowHeights: [14000],
                        cellParagraphs: [[[
                            try holder(.footnote, isTooLarge: isTooLarge, lines: 6),
                            try Support.noted("칸", note: note("칸 각주")),
                        ]]]
                    )
                    table.caption = Support.caption(.bottom)
                    let pages = try await Support.pages(
                        [Support.host(HwpSynthetic.placed(table, treatAsChar: treatAsChar), suffix: "")],
                        sectionDef: HwpSynthetic.sectionDef(pageHeight: 30000)
                    )
                    let name = "\(isTooLarge) \(treatAsChar)"
                    // 글자처럼 놓지 않은 표는 문단의 빈 줄이 다음 쪽으로 간다.
                    expect(pages.filter { !Support.placed(on: $0).isEmpty }.map(self.notes))
                        .to(equal([["1) 칸 각주"]]), description: name)
                }
            }
        }

        /// 칸이나 각주 안의 표에서 그리지 않는 칸의 미주는 싣지도 번호를 매기지도 않는다.
        func testEndnotesOfUndrawnCellsAreIgnored() async throws {
            let direct = try XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note("직접 미주")))
            for isTooLarge in [true, false] {
                let holder = try holder(.endnote, isTooLarge: isTooLarge)
                for isInCell in [true, false] {
                    let table = try HwpSynthetic.placed(Support.table(
                        caption: Support.caption(.bottom), cell: isInCell ? [holder] : [HwpSynthetic.textParagraph("칸")]
                    ))
                    let noted = try XCTUnwrap(HwpSynthetic.noteControl(
                        .footnote, paragraphs: isInCell ? note("각주") : [holder]
                    ))
                    var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                        lines: [(5, [11]), (5, [17]), (5, [17])], segments: []
                    )
                    host.ctrlHeaderArray = [.table(table), noted, direct]
                    let texts = try await Support.texts(on: Support.pages([host]))
                    expect(texts.filter { $0.contains("노트") || $0.contains("미주") })
                        .to(equal(["1) 직접 미주"]), description: "\(isTooLarge) \(isInCell)")
                }
            }
        }

        /// 그리지 않는 칸에만 노트가 있는 표는 노트가 없는 표와 같은 쪽에 놓인다 — 문단의 나머지를 기다리지 않는다.
        func testUndrawnNotesDoNotMoveTheTable() async throws {
            func layout(
                _ kind: CoreHwp.HwpOtherCtrlId?, isTooLarge: Bool, isCaptioned: Bool
            ) async throws -> [[CGRect]] {
                let holding = HwpSynthetic.placed(try Support.table(
                    caption: isCaptioned ? Support.caption(.bottom) : nil,
                    cell: [holder(kind, isTooLarge: isTooLarge)]
                ))
                let captioned = HwpSynthetic.placed(try Support.table(caption: Support.caption(.bottom)))
                var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                    lines: [(5, isCaptioned ? [11] : [11, 11])] + Array(repeating: (5, []), count: 7), segments: []
                )
                host.ctrlHeaderArray = [.table(holding)] + (isCaptioned ? [] : [.table(captioned)])
                let above = try (0 ..< 6).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                let pages = try await Support.pages(
                    above + [host], sectionDef: HwpSynthetic.sectionDef(pageHeight: 30000)
                )
                expect(pages.flatMap(self.notes)).to(beEmpty())
                return pages.map { Support.placed(on: $0).map(\.frame) }
            }
            for isTooLarge in [true, false] {
                for isCaptioned in [true, false] {
                    let plain = try await layout(nil, isTooLarge: isTooLarge, isCaptioned: isCaptioned)
                    expect(plain.count) == 2
                    expect(plain[0].count) == (isCaptioned ? 2 : 3)
                    for kind in [CoreHwp.HwpOtherCtrlId.footnote, .endnote] {
                        let noted = try await layout(kind, isTooLarge: isTooLarge, isCaptioned: isCaptioned)
                        expect(noted).to(equal(plain), description: "\(isTooLarge) \(isCaptioned) \(kind)")
                    }
                }
            }
        }

        /// 줄에 캡션 표가 있는 문단에서는 캡션이 없는 옆 표도 그려지는 각주만 싣는다.
        func testUndrawnFootnotesOfATableBesideACaptionedTableAreIgnored() async throws {
            var tooLarge = HwpSynthetic.placed(try Support.table(
                caption: nil, cell: [Support.noted("큰", note: note("큰 표 각주"))]
            ))
            (tooLarge.tableProperty.rowCount, tooLarge.tableProperty.columnCount) = (2000, 2000)
            let plain = try [true, false].map {
                HwpSynthetic.placed(try Support.table(caption: nil, cell: [holder(.footnote, isTooLarge: $0)]))
            }
            let captioned = HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.bottom), cell: [Support.noted("칸", note: note("칸 각주"))]
            ))
            for (index, undrawn) in ([tooLarge] + plain).enumerated() {
                for tables in [[undrawn, captioned], [captioned, undrawn]] {
                    let host = Support.joined(tables.map { Support.host($0) })
                    let pages = try await Support.pages([host])
                    expect(pages.map(self.notes)).to(equal([["1) 칸 각주"]]), description: "\(index)")
                }
            }
        }

        /// 구역의 첫 문단이 앞 구역에서 이월된 각주 때문에 다음 쪽으로 가도, 구역의 시작 번호와 첫 쪽 감추기는 한 번만
        /// 적용한다. 그 쪽 뒤에서 이어 조판해도 그렇다.
        func testSectionStartIsAppliedOnceBesideCarriedNotes() async throws {
            let numbered = HwpSynthetic.pageNumberPositionControl()
            for isExplicit in [true, false] {
                // 본문은 200.8pt다. 네 줄짜리 각주 둘은 쪽의 절반을 넘어 둘째가 다음 쪽으로 간다.
                let first = HwpSynthetic.section(
                    firstParagraphControls: [.section(HwpSynthetic.sectionDef(pageHeight: 30000)), numbered],
                    bodyParagraphs: try (0 ..< 2).map {
                        try Support.noted("앞 \($0)", note: note("앞 각주", lines: 4))
                    }
                )
                var table = HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [14000],
                    cellParagraphs: [[[try Support.noted("칸", note: note("칸 각주"))]]]
                )
                table.caption = Support.caption(.bottom)
                var host = Support.host(HwpSynthetic.placed(table), suffix: "")
                host.paraText?.charArray.insert(.init(type: .extended, value: 2), at: 0)
                let start = CoreHwp.HwpCtrlId.section(HwpSynthetic.sectionDef(
                    pageHeight: 30000, pageStartsOn: isExplicit ? .both : .odd, pageStartNumber: isExplicit ? 7 : 0
                ))
                host.ctrlHeaderArray?.insert(start, at: 0)
                var second = HwpSynthetic.section(
                    firstParagraphControls: [start], bodyParagraphs: [try HwpSynthetic.textParagraph("뒤")]
                )
                second.paragraph[0] = host

                func number(of page: HwpPage) -> String {
                    page.blocks.filter { $0.role != .body }.compactMap { $0.attributedString?.string }.joined()
                }
                let expected = isExplicit ? ["- 1 -", "- 7 -", "- 8 -"] : ["- 1 -", "- 3 -", "- 4 -"]
                var pages: [HwpPage] = []
                var checkpoint: HwpPaginatorCheckpoint?
                for _ in expected {
                    let paginator = HwpPaginator(
                        sections: [first, second], index: HwpIndex(from: CoreHwp.HwpFile()),
                        fontResolver: .testDeterministic
                    )
                    if let checkpoint {
                        await paginator.resume(from: checkpoint, pages: pages)
                    }
                    let advance = try await paginator.advancePage(stop: HwpLayoutStopToken())
                    checkpoint = advance.checkpoints.last
                    pages += advance.pages
                }
                expect(pages.map(number)).to(equal(expected), description: "\(isExplicit)")
                expect(Support.placed(on: pages[2]).map(\.kind)) == [.table, .textbox]
                let whole = try await Support.pages(in: [first, second])
                expect(whole.map(number)).to(equal(expected), description: "\(isExplicit)")
            }
        }

        /// 어긋나게 이어진 합친 칸의 끝 행에만 각주가 있어 앞의 묶음이 차례로 떨어져도, 각주가 없는 행은 다시 보지 않는다.
        /// 그 각주의 문단이 많아도 행마다 다시 걷지 않는다. 시간은 `HWP_PERF=1`일 때만 견준다.
        func testRowsWithoutNotesAreSkippedInLongChains() async throws {
            let measuresTime = HwpCaptionGlyphHitTests.measuresTime
            func duration(isNoted: Bool, count: Int, paragraphs: Int = 1) async throws -> TimeInterval {
                var table = HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: Array(repeating: 5, count: count),
                    cellParagraphs: try (0 ..< count).map { row in
                        guard row == count - 1, isNoted else { return [[], []] }
                        return [[try Support.noted("끝", note: Array(
                            repeating: note("각주" + String(repeating: "\n끝", count: 30))[0], count: paragraphs
                        ))], []]
                    }
                )
                // 칸을 번갈아 두 행씩 합쳐 끝까지 잇는다.
                table.cellArray = table.cellArray.enumerated().compactMap { index, cell in
                    let (row, column) = (index / 2, index % 2)
                    guard row % 2 == column || row == 0 || row == count - 1 else { return nil }
                    var cell = cell
                    cell.header.cellProperty?.rowSpan = row % 2 == column && row < count - 1 ? 2 : 1
                    return cell
                }
                table.caption = Support.caption(.bottom)
                let start = Date()
                let pages = try await Support.pages(
                    [Support.host(HwpSynthetic.placed(table, treatAsChar: false))],
                    sectionDef: HwpSynthetic.sectionDef(pageHeight: 79920)
                )
                expect(pages.flatMap(self.notes).count) == (isNoted ? paragraphs : 0)
                return Date().timeIntervalSince(start)
            }
            let count = measuresTime ? 12000 : 600
            let plain = try await duration(isNoted: false, count: count)
            let noted = try await duration(isNoted: true, count: count)
            let paragraphs = measuresTime ? 400 : 4
            let short = try await duration(isNoted: true, count: 30, paragraphs: paragraphs)
            let long = try await duration(isNoted: true, count: count / 4, paragraphs: paragraphs)
            if measuresTime {
                expect(noted) < plain * 1.6
                expect(long - short) < plain
            }
        }
    }
#endif
