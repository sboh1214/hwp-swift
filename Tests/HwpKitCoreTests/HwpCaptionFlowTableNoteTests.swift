import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 있는 표의 칸 안에서 표가 직접 그리지 않는 표의 노트 — 글상자 안의 표는 흐름이 따로 놓고, 머리말 안의 표는
    /// 아무도 그리지 않는다.
    final class HwpCaptionFlowTableNoteTests: XCTestCase, HwpCaptionNoteFragments {
        private typealias Support = TableCaptionSupport

        /// 번호로 시작하고 `lines`줄인 노트.
        private func note(_ text: String, lines: Int) throws -> [CoreHwp.HwpParagraph] {
            try note(text) + (1 ..< lines).map { _ in try HwpSynthetic.textParagraph("이어짐") }
        }

        /// `ctrl` 하나를 품은 문단.
        private func holder(_ ctrl: CoreHwp.HwpCtrlId, _ text: String = "칸") -> CoreHwp.HwpParagraph {
            var holder = HwpSynthetic.paragraphWithInlineControl(prefix: text, suffix: "")
            holder.ctrlHeaderArray = [ctrl]
            return holder
        }

        /// `paragraph`를 품은 글상자.
        private func box(_ paragraph: CoreHwp.HwpParagraph) throws -> CoreHwp.HwpCtrlId {
            var box = try HwpSynthetic.inlineTextboxObject(width: 6000, height: 2000, text: "상자")
            box.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [paragraph]
            return .genShapeObject(box)
        }

        /// 칸에 `kind` 노트가 있는 캡션 없는 표. nil이면 노트가 없다.
        private func inner(_ kind: CoreHwp.HwpOtherCtrlId?, lines: Int = 1) throws -> CoreHwp.HwpCtrlId {
            .table(HwpSynthetic.placed(try Support.table(caption: nil, cell: [
                kind.map { try Support.noted("속", $0, note: note("속 노트", lines: lines)) }
                    ?? HwpSynthetic.textParagraph("속"),
            ])))
        }

        /// 칸의 글상자에 든 표는 흐름이 따로 놓고 제 각주도 그때 싣는다. 바깥 표는 그 각주의 자리를 비우지 않는다.
        func testFootnotesOfATableInATextboxDoNotMoveTheOuterTable() async throws {
            for treatAsChar in [true, false] {
                func pages(_ kind: CoreHwp.HwpOtherCtrlId?) async throws -> [HwpPage] {
                    let table = try Support.table(
                        caption: Support.caption(.bottom), cell: [holder(box(holder(inner(kind, lines: 6))))]
                    )
                    // 본문은 200.8pt다. 앞 문단 아래에 표와 캡션은 들어가지만 각주까지는 안 들어간다.
                    return try await Support.pages(
                        (0 ..< 3).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                            + [Support.host(HwpSynthetic.placed(table, treatAsChar: treatAsChar), suffix: "")],
                        sectionDef: HwpSynthetic.sectionDef(pageHeight: 30000)
                    )
                }
                func outer(_ pages: [HwpPage]) -> [[CGRect]] {
                    pages.map { page in
                        Support.placed(on: page).filter { $0.text != "속" }.map(\.frame)
                    }.filter { !$0.isEmpty }
                }
                let (plain, noted) = try await (pages(nil), pages(.footnote))
                expect(outer(plain).map(\.count)).to(equal([2]), description: "\(treatAsChar)")
                expect(outer(noted)).to(equal(outer(plain)), description: "\(treatAsChar)")
                expect(Support.placed(on: noted[0]).map(\.kind)).to(contain(.textbox))
                let texts = noted.flatMap(notes).filter { $0.contains("속 노트") }
                expect(texts).to(equal(["1) 속 노트"]), description: "\(treatAsChar)")
            }
        }

        /// 칸의 머리말에 든 표는 그리지 않으므로, 거기 든 노트가 줄에 놓인 바깥 표를 문단의 끝까지 미루지 않는다.
        func testNotesOfATableInAHeaderDoNotMoveTheOuterTable() async throws {
            func layout(_ kind: CoreHwp.HwpOtherCtrlId?) async throws -> [[CGRect]] {
                let header = try CoreHwp.HwpCtrlId.header(HwpSynthetic.listControl(
                    ctrlId: .header, paragraphs: [holder(inner(kind))]
                ))
                let table = try Support.table(caption: Support.caption(.bottom), cell: [holder(header)])
                var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                    lines: [(5, [11])] + Array(repeating: (5, []), count: 7), segments: []
                )
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(table))]
                let pages = try await Support.pages(
                    (0 ..< 6).map { try HwpSynthetic.textParagraph("앞 \($0)") } + [host],
                    sectionDef: HwpSynthetic.sectionDef(pageHeight: 30000)
                )
                expect(pages.flatMap(self.notes)).to(beEmpty())
                return pages.map { Support.placed(on: $0).map(\.frame) }
            }
            let plain = try await layout(nil)
            expect(plain.map(\.count)) == [2, 0]
            for kind in [CoreHwp.HwpOtherCtrlId.footnote, .endnote] {
                let noted = try await layout(kind)
                expect(noted).to(equal(plain), description: "\(kind)")
            }
        }

        /// 캡션 있는 표나 그 옆 표의 그리지 않는 칸은 안의 글상자에 든 표도 흐름에 놓지 않는다 — 그 노트를 싣지 않는다.
        func testTablesInUndrawnCellsAreNotDrawn() async throws {
            for (isCaptioned, treatAsChar) in [(true, true), (true, false), (false, true)] {
                for kind in [CoreHwp.HwpOtherCtrlId.footnote, .endnote] {
                    var table = try HwpSynthetic.placed(
                        Support.table(caption: isCaptioned ? Support.caption(.bottom) : nil), treatAsChar: treatAsChar
                    )
                    var cell = table.cellArray[0]
                    cell.paragraphArray = [holder(try box(holder(inner(kind))))]
                    // 격자 밖이고 빈자리도 없다.
                    cell.header.cellProperty?.rowAddress = 1
                    table.cellArray.append(cell)
                    var hosts = [Support.host(table)]
                    if !isCaptioned {
                        hosts.append(Support.host(HwpSynthetic.placed(
                            try Support.table(caption: Support.caption(.bottom))
                        )))
                    }
                    let pages = try await Support.pages([Support.joined(hosts)])
                    let texts = Support.texts(on: pages)
                    let name = "\(isCaptioned) \(treatAsChar) \(kind)"
                    expect(texts.filter { $0.contains("속") }).to(beEmpty(), description: name)
                    expect(texts.filter { $0 == "칸 0" }.count).to(equal(isCaptioned ? 1 : 2), description: name)
                }
            }
        }

        /// 조판하지 못한 표의 캡션에 든 표는 흐름에 놓지도, 그 책갈피를 목록에 올리지도 않는다. 캡션 표의 칸에 들었어도 그렇다.
        func testContentsOfARejectedTablesCaptionAreNeitherDrawnNorListed() async throws {
            for isRejected in [true, false] {
                for depth in 0 ... 1 {
                    let content = try CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(Support.table(
                        caption: nil, cell: [Support.bookmarked("속")]
                    )))
                    var table = HwpSynthetic.placed(try Support.table(
                        caption: Support.caption(.bottom, paragraphs: [holder(box(holder(content)), "캡션")])
                    ))
                    if isRejected { table.tableProperty.columnCount = 0 }
                    let host = depth == 0 ? Support.host(table) : Support.host(HwpSynthetic.placed(
                        try Support.table(caption: Support.caption(.bottom), cell: [holder(.table(table))])
                    ))
                    let name = "\(isRejected) \(depth)"
                    let texts = try await Support.texts(on: Support.pages([host])).filter { $0 == "속" }
                    expect(texts.count).to(equal(isRejected ? 0 : 1), description: name)
                    let listed = try await Support.bookmarks([host])
                    expect(listed).to(equal(isRejected ? [] : ["속"]), description: name)
                }
            }
        }

        /// 캡션 없는 표의 그리지 않는 칸에 든 표는 캡션까지 그려지지 않는다. 그 칸의 글상자에 든 표는 흐름이 놓으므로
        /// 캡션 속 표도 놓는다.
        func testCaptionInAnUndrawnCellOfAPlainTableIsNotTraversed() async throws {
            for (isDrawn, isInBox) in [(false, false), (true, false), (false, true)] {
                let content = try CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(Support.table(
                    caption: nil, cell: [HwpSynthetic.textParagraph("캡션 속")]
                )))
                // 두 겹의 글상자에 든 표는 흐름이 너무 깊어서 놓지 않는다.
                for caption in try [holder(content, "캡션")]
                    + (isInBox ? [] : [holder(box(holder(content)), "캡션")])
                {
                    let captioned = try holder(.table(HwpSynthetic.placed(Support.table(
                        caption: Support.caption(.bottom, paragraphs: [caption])
                    ))))
                    var table = HwpSynthetic.placed(try Support.table(caption: nil))
                    var cell = table.cellArray[0]
                    cell.paragraphArray = [isInBox ? holder(try box(captioned)) : captioned]
                    if isDrawn {
                        table.cellArray[0] = cell
                    } else {
                        // 격자 밖이고 빈자리도 없다.
                        cell.header.cellProperty?.rowAddress = 1
                        table.cellArray.append(cell)
                    }
                    let texts = try await Support.texts(on: Support.pages([Support.host(table)]))
                    expect(texts.filter { $0 == "캡션 속" }.count)
                        .to(equal(isDrawn || isInBox ? 1 : 0), description: "\(isDrawn) \(isInBox)")
                }
            }
        }

        /// 쪽마다 번호를 새로 매겨도, 이월된 각주 때문에 빈 쪽을 넘긴 문단의 새 각주 번호는 남는다. 새 쪽 번호는
        /// 한 번만 적용한다.
        func testNewFootnoteNumberSurvivesAnEmptyPage() async throws {
            for mode in [UInt32(0), 2] {
                let sectionDef = HwpSynthetic.sectionDef(pageHeight: 30000, footnoteNumberingMode: mode)
                // 본문은 200.8pt다. 네 줄짜리 각주 둘은 쪽의 절반을 넘어 둘째가 다음 쪽으로 간다.
                let above = try (0 ..< 2).map { try Support.noted("앞 \($0)", note: note("앞 각주", lines: 4)) }
                var table = HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [14000],
                    cellParagraphs: [[[try Support.noted("칸", note: note("칸 각주"))]]]
                )
                table.caption = Support.caption(.bottom)
                var host = Support.host(HwpSynthetic.placed(table), suffix: "")
                host.paraText?.charArray.insert(.init(type: .extended, value: 21), at: 0)
                host.ctrlHeaderArray?.insert(HwpSynthetic.newNumberControl(kind: 1, number: 7), at: 0)
                let pages = try await Support.pages(above + [host], sectionDef: sectionDef)
                let numbered = pages.flatMap(notes).filter { $0.contains("칸 각주") }
                expect(numbered).to(equal(["7) 칸 각주"]), description: "\(mode)")
                expect(pages.map { Support.placed(on: $0).count }).to(equal([0, 0, 2]), description: "\(mode)")
            }
        }
    }

    extension HwpCaptionFlowTableNoteTests {
        /// 문단을 통째로 다음 쪽에 넘기면 새 번호를 다시 적용하므로, 쪽마다 새로 매기는 번호의 자릿수가 달라도 놓이는 자리는
        /// 같다. 각주는 `7)`이면 한 줄이고 `60000)`이면 두 줄이다.
        func testNewFootnoteNumberDecidesTheRoomOnTheNextPage() async throws {
            var layouts = Set<[[CGRect]]>()
            // 더 높은 표는 통째로 안 들어가 문단을 조각으로 나눈다. 뒤 조각의 번호는 쪽의 첫 번호다.
            for (columns, tail, leading, highest) in [
                (1, 0, 1, UInt32(16000)), (1, 0, 5, 16000), (1, 60, 1, 14000), (1, 60, 2, 14000),
                (2, 0, 1, 16000), (2, 0, 14, 16000), (2, 60, 1, 11500), (2, 60, 14, 11000),
            ] {
                for height in stride(from: UInt32(6000), through: highest, by: 500) {
                    var table = HwpSynthetic.table(
                        cellWidth: 15000, rowHeights: [height],
                        cellParagraphs: [[[try Support.noted("칸", note: note(String(repeating: "각", count: 49)))]]]
                    )
                    table.caption = Support.caption(.bottom)
                    var host = Support.host(HwpSynthetic.placed(table), suffix: String(repeating: "뒤", count: tail))
                    host.paraText?.charArray.insert(.init(type: .extended, value: 21), at: 0)
                    host.ctrlHeaderArray?.insert(HwpSynthetic.newNumberControl(kind: 1, number: 7), at: 0)
                    let above = try (0 ..< leading).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                    let name = "\(columns) \(tail) \(leading) \(height)"
                    var seen: [[[CGRect]]] = []
                    for start in [UInt16(60000), 7] {
                        let pages = try await Support.pages(in: [HwpSynthetic.section(
                            firstParagraphControls: [
                                .section(HwpSynthetic.sectionDef(
                                    pageHeight: 30000, footnoteNumberingMode: 2, footnoteStartingNumber: start
                                )),
                                .column(HwpSynthetic.column(count: columns, spacing: 1000)),
                            ],
                            bodyParagraphs: above + [host]
                        )])
                        seen.append(pages.map { $0.blocks.map(\.frame) })
                        let texts = pages.flatMap(notes)
                        expect(texts.map { $0.prefix(3) }).to(equal(["7) "]), description: name)
                    }
                    layouts.insert(seen[1])
                    expect(seen[0]).to(equal(seen[1]), description: name)
                }
            }
            expect(layouts.count) > 20
        }
    }
#endif
