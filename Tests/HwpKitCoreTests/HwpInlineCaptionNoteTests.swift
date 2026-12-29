import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 글자처럼 취급하는 캡션 표의 셀 각주. 표를 줄에 놓은 뒤에 걷으므로 문단을 놓기 전에 자리를 잰다.
    final class HwpInlineCaptionNoteTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame

        /// 각주 영역의 위 끝. 구분선부터다.
        private func noteTop(on page: HwpPage) -> CGFloat? {
            page.blocks.compactMap { block in
                guard case let .footnote(note) = block.payload else { return nil }
                return min(block.frame.minY, note.separatorLine.minY)
            }.min()
        }

        /// 앞 글 `leading`줄 뒤에, 칸에 각주가 `noteCount`줄 달린 표를 줄에 놓은 문단.
        private func pages(
            caption: CoreHwp.HwpCaption?, leading: Int, noteCount: Int, columns: Int, prefix: String = ""
        ) async throws -> [HwpPage] {
            let table = HwpSynthetic.placed(try Support.table(caption: caption, cell: [
                Support.noted("칸", note: (0 ..< noteCount).map { try HwpSynthetic.textParagraph("각주 \($0)") }),
            ]))
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: prefix, suffix: "")
            host.ctrlHeaderArray = [.table(table)]
            return try await Support.pages(in: [HwpSynthetic.section(
                firstParagraphControls: [
                    .section(HwpSynthetic.sectionDef()), .column(HwpSynthetic.column(count: columns, spacing: 1000)),
                ],
                bodyParagraphs: (0 ..< leading).map { try HwpSynthetic.textParagraph("앞 \($0)") } + [host]
            )])
        }

        /// 셀 각주까지 놓으면 안 들어가는 문단은 다음 쪽이나 다음 단으로 간다.
        func testNoteDoesNotCoverTheCaptionOfAnInlineTable() async throws {
            let lines = Int(content.height / 16)
            for columns in [1, 2] {
                for direction in [Support.Direction.top, .bottom] {
                    for noteCount in [1, 4] {
                        var moved = 0
                        for leading in (lines - 10) ... (lines - 1) {
                            let pages = try await pages(
                                caption: Support.caption(direction), leading: leading, noteCount: noteCount,
                                columns: columns
                            )
                            let name = "\(columns) \(direction) \(noteCount) \(leading)"
                            let page = try XCTUnwrap(pages.last { !Support.placed(on: $0).isEmpty })
                            let placed = Support.placed(on: page)
                            let top = try XCTUnwrap(noteTop(on: page), name)
                            expect(placed.map(\.kind)).to(equal(
                                direction == .top ? [.textbox, .table] : [.table, .textbox]
                            ), description: name)
                            for block in placed {
                                expect(block.frame.maxY).to(beLessThanOrEqualTo(top + 0.01), description: name)
                            }
                            moved += pages.count > 1 || placed[0].frame.minX > content.midX ? 1 : 0
                        }
                        expect(moved).to(beGreaterThanOrEqualTo(noteCount == 1 ? 4 : 7), description: "\(columns)")
                        expect(moved) < 10
                    }
                }
            }
        }

        /// 여러 줄인 문단은 표의 줄 앞까지만 남는다. 캡션이 없는 표와, 새 쪽에도 각주와 함께 안
        /// 들어가는 표는 종전대로 그 쪽에 놓는다.
        func testOnlyCaptionedTablesThatFitAFreshPageMove() async throws {
            let lines = Int(content.height / 16)
            let long = String(repeating: "가", count: 60)
            for (name, caption, prefix, noteCount, firstPageHasTable) in [
                ("captioned", Support.caption(.bottom), "", 4, false),
                ("two lines", Support.caption(.bottom), long, 4, false),
                ("plain", nil, "", 4, true),
                ("plain two lines", nil, long, 4, true),
                ("too long", Support.caption(.bottom), "", lines, true),
            ] {
                let pages = try await pages(
                    caption: caption, leading: lines - 7, noteCount: noteCount, columns: 1, prefix: prefix
                )
                let first = Support.placed(on: pages[0])
                expect(!first.isEmpty).to(equal(firstPageHasTable), description: name)
                let texts = pages.map { page in page.blocks.filter { $0.kind == .text }.count }
                let keepsText = firstPageHasTable || !prefix.isEmpty
                expect(texts[0]).to(equal(lines - 6 + (keepsText ? 1 : 0)), description: name)
            }
        }

        /// 표들을 줄에 놓은 문단. `column`이 있으면 그 단으로 새 밴드를 연다.
        private func host(
            _ tables: [CoreHwp.HwpTable], prefix: String = "", suffix: String = "", column: Int? = nil
        ) -> CoreHwp.HwpParagraph {
            var host = Support.host(HwpSynthetic.placed(tables[0]), suffix: suffix)
            let marks = Array(repeating: CoreHwp.HwpChar(type: .extended, value: 11), count: tables.count - 1)
            host.paraText?.charArray.insert(
                contentsOf: prefix.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) } + marks, at: 0
            )
            host.ctrlHeaderArray = tables.map { .table(HwpSynthetic.placed($0)) }
            if let column {
                host.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 2), at: 0)
                host.ctrlHeaderArray?.insert(.column(HwpSynthetic.column(count: column, spacing: 1000)), at: 0)
            }
            return host
        }

        private func note(_ count: Int) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try HwpSynthetic.textParagraph("각주 \($0)") }
        }

        private func table(_ caption: CoreHwp.HwpCaption?, noteCount: Int) throws -> CoreHwp.HwpTable {
            try Support.table(caption: caption, cell: [
                noteCount == 0 ? HwpSynthetic.textParagraph("칸") : Support.noted("칸", note: note(noteCount)),
            ])
        }

        private func lines(_ count: Int) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try HwpSynthetic.textParagraph("앞 \($0)") }
        }

        /// 표와 캡션이 각주에 덮이지 않고 제 줄에 놓였는지 본다. 표가 놓인 쪽을 돌려준다.
        private func expectClear(_ pages: [HwpPage], _ name: String) throws -> Int {
            let index = try XCTUnwrap(pages.lastIndex { !Support.placed(on: $0).isEmpty }, name)
            let top = try XCTUnwrap(noteTop(on: pages[index]), name)
            for block in Support.placed(on: pages[index]) {
                expect(block.frame.maxY).to(beLessThanOrEqualTo(top + 0.01), description: name)
            }
            expectInLines(pages[index], name)
            return index
        }

        /// 표와 캡션이 글줄 안에 놓였는지 본다.
        private func expectInLines(_ page: HwpPage, _ name: String) {
            let texts = page.blocks.filter { $0.kind == .text }.map(\.frame)
            for block in Support.placed(on: page) {
                expect(texts.contains {
                    $0.minY - 0.01 <= block.frame.minY && block.frame.maxY <= $0.maxY + 0.01
                }).to(beTrue(), description: "\(name) \(block.frame)")
            }
        }

        /// 단이 쪽 가운데에서 시작하거나 앞 각주가 이어져 처음부터 짧은 단에서도 각주를 잰다.
        func testNoteIsMeasuredInAShortEmptyColumn() async throws {
            let count = Int(content.height / 16)
            let captioned = try table(Support.caption(.bottom), noteCount: 4)
            for columns in [1, 2] {
                for leadsBand in [false, true] {
                    var moved = 0
                    for leading in (count - 11) ... (count - 2) {
                        // 밴드의 첫 문단이 표이거나, 그 앞에 한 줄이 있다.
                        var opener = HwpSynthetic.paragraphWithInlineControl(prefix: "밴드", suffix: "")
                        opener.paraText?.charArray[2] = .init(type: .extended, value: 2)
                        opener.ctrlHeaderArray = [.column(HwpSynthetic.column(count: columns, spacing: 1000))]
                        let band = leadsBand
                            ? [host([captioned], column: columns)] : [opener, host([captioned])]
                        let pages = try await Support.pages(lines(leading) + band)
                        moved += try expectClear(pages, "\(columns) \(leadsBand) \(leading)")
                    }
                    expect(moved).to(beGreaterThanOrEqualTo(6), description: "\(columns) \(leadsBand)")
                    expect(moved) < 10
                }
            }
            // 앞 쪽에서 이어진 각주가 새 쪽을 조금 줄였다.
            var tall = try Support.table(rows: 25, caption: Support.caption(.bottom))
            tall.cellArray[0].paragraphArray = [try Support.noted("칸", note: note(4))]
            var landings: [Int] = []
            for noteCount in 44 ... 56 {
                var host = host([tall])
                host.paraHeader = try HwpSynthetic.pageBreakParagraph("").paraHeader
                let pages = try await Support.pages([Support.noted("앞", note: note(noteCount)), host])
                landings.append(try expectClear(pages, "\(noteCount)"))
            }
            expect(Set(landings)) == [2, 3, 4]
        }

        /// 같은 문단에 캡션을 그리는 표가 있으면 캡션이 없는 표의 각주도 잰다.
        func testNotesOfAPlainTableBesideACaptionAreMeasured() async throws {
            let count = Int(content.height / 16)
            for captionedNotes in [0, 1] {
                var moved = 0
                for leading in (count - 10) ... (count - 2) {
                    let tables = [
                        try table(Support.caption(.bottom), noteCount: captionedNotes), try table(nil, noteCount: 4),
                    ]
                    for order in [tables, tables.reversed()] {
                        let pages = try await Support.pages(lines(leading) + [host(order)])
                        moved += try expectClear(pages, "\(captionedNotes) \(leading)")
                    }
                }
                expect(moved) >= 10
                expect(moved) < 18
            }
        }

        /// 캡션이 칸에 든 표의 것이어도 그 표를 담은 표의 각주를 잰다. 그려지지 않는 캡션은 없는 캡션과 같다.
        func testNotesOfATableHoldingACaptionedTableAreMeasured() async throws {
            let count = Int(content.height / 16)
            for isDrawn in [true, false] {
                var moved = 0
                for leading in (count - 14) ... (count - 6) {
                    var nested = try table(Support.caption(.bottom), noteCount: 0)
                    if !isDrawn { nested.tableProperty.columnCount = 0 }
                    var outer = try table(nil, noteCount: 4)
                    outer.cellArray[0].paragraphArray.append(Support.host(HwpSynthetic.placed(nested), suffix: ""))
                    let pages = try await Support.pages(lines(leading) + [host([outer])])
                    moved += isDrawn ? try expectClear(pages, "\(leading)")
                        : pages.lastIndex { !Support.placed(on: $0).isEmpty } ?? 0
                }
                expect(moved > 0).to(equal(isDrawn), description: "\(isDrawn) \(moved)")
            }
        }

        /// 문단이 없는 캡션은 없는 캡션과 같다.
        func testEmptyCaptionDoesNotMoveTheTable() async throws {
            let count = Int(content.height / 16)
            for columns in [1, 2] {
                for leading in (count - 9) ... (count - 3) {
                    func frames(_ caption: CoreHwp.HwpCaption?) async throws -> [[CGRect]] {
                        try await pages(caption: caption, leading: leading, noteCount: 4, columns: columns)
                            .map { $0.blocks.map(\.frame) }
                    }
                    let (plain, empty) = try await (frames(nil), frames(Support.caption(.bottom, paragraphs: [])))
                    expect(empty).to(equal(plain), description: "\(columns) \(leading)")
                }
            }
        }

        /// 여러 줄인 문단은 표의 줄 앞에서만 나뉘고, 표의 줄부터는 각주와 함께 한 쪽에 놓인다.
        func testParagraphSplitsOnlyBeforeTheLineOfTheTable() async throws {
            let count = Int(content.height / 16)
            let long = String(repeating: "가", count: 60)
            let captioned = try table(Support.caption(.bottom), noteCount: 2)
            for columns in [1, 2] {
                for (prefix, suffix) in [("", long), (long, ""), (long + long, long)] {
                    var (moved, split) = (0, 0)
                    for leading in (count - 14) ... (count - 1) {
                        let host = host([captioned], prefix: prefix, suffix: suffix)
                        let pages = try await Support.pages(in: [HwpSynthetic.section(
                            firstParagraphControls: [
                                .section(HwpSynthetic.sectionDef()),
                                .column(HwpSynthetic.column(count: columns, spacing: 1000)),
                            ], bodyParagraphs: lines(columns == 1 ? leading : count + leading) + [host]
                        )])
                        let name = "\(columns) \(prefix.count) \(suffix.count) \(leading)"
                        let page = try expectClear(pages, name)
                        moved += page
                        // 첫 쪽에 표의 문단의 앞 줄이 남았다.
                        split += page == 1 && Support.texts(on: [pages[0]]).contains { $0.hasPrefix("가가") } ? 1 : 0
                    }
                    let name = "\(columns) \(prefix.count) \(suffix.count)"
                    expect(moved).to(beGreaterThanOrEqualTo(4), description: name)
                    expect(moved).to(beLessThan(14), description: name)
                    expect(split > 0).to(equal(!prefix.isEmpty), description: name)
                }
            }
        }

        /// 쪽 나눔 보호가 있어도 쪽을 끝없이 넘기지 않고, 표는 각주와 함께 놓인다. 표가 쪽보다 길면 종전대로다.
        func testProtectedParagraphsAreKeptWithTheNotes() async throws {
            let count = Int(content.height / 16)
            for property in [UInt32(0), 1 << 16, 1 << 18] {
                let index = HwpIndex(
                    charShapes: [:], paraShapes: [
                        0: CoreHwp.HwpParaShape(property1: 0, marginLeft: 0, tabDefId: 0, lineSpacing2: 160),
                        1: CoreHwp.HwpParaShape(property1: property, marginLeft: 0, tabDefId: 0, lineSpacing2: 160),
                    ], borderFills: [:], tabDefs: [:], styles: [:], bullets: [:], numberings: [:], binData: [:],
                    faceNamesKorean: [:], faceNamesEnglish: [:], faceNamesChinese: [:], faceNamesJapanese: [:],
                    faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
                )
                for (columns, rows) in [(1, 1), (1, 26), (1, 40), (2, 1), (2, 26)] {
                    for leading in [0, count - 9, count - 6, count - 3] {
                        var table = try Support.table(rows: rows, caption: Support.caption(.bottom))
                        table.cellArray[0].paragraphArray = [try Support.noted("칸", note: note(2))]
                        // 첫 줄에 문단의 각주가, 둘째 줄에 표가 있다.
                        var host = host([table], prefix: String(repeating: "가", count: columns == 1 ? 50 : 25))
                        host.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 17), at: 0)
                        host.ctrlHeaderArray?.insert(
                            try XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: note(5))), at: 0
                        )
                        host.paraHeader = try HwpSynthetic.styledParagraph("", paraShapeId: 1).paraHeader
                        let pages = try await Support.pages(in: [HwpSynthetic.section(
                            firstParagraphControls: [
                                .section(HwpSynthetic.sectionDef()),
                                .column(HwpSynthetic.column(count: columns, spacing: 1000)),
                            ], bodyParagraphs: lines(leading) + [host]
                        )], index: index)
                        let name = "\(property) \(columns) \(rows) \(leading)"
                        expect(pages.count).to(beLessThanOrEqualTo(4), description: name)
                        if rows < 40 {
                            _ = try expectClear(pages, name)
                        }
                    }
                }
            }
        }

        /// 저장된 단 배분이 표를 앞 단에 두거나 각주의 자리를 비우지 않으면 배분을 버린다.
        func testSavedColumnsKeepTheTableWithItsNotes() async throws {
            let count = Int(content.height / 16)
            func pages(
                before: Int, after: Int, breaksAt boundary: Int, noteCount: Int = 4
            ) async throws -> [HwpPage] {
                let captioned = try table(Support.caption(.bottom), noteCount: noteCount)
                let line = String(repeating: "a", count: 34)
                let (prefix, suffix) = (String(repeating: line, count: before), String(repeating: line, count: after))
                var segments: [HwpSynthetic.ColumnCacheSegment] = []
                for index in 0 ..< before + 1 + after {
                    let isTable = index == before
                    let start = index == 0 ? 0 : 8 + index * 34 - (index > before ? 34 - 8 : 0)
                    let isFirst = index == 0 || index == boundary
                    let previous = segments.last.map { $0.location + $0.height + 600 } ?? 0
                    segments.append(.init(
                        textIndex: UInt32(start), location: isFirst ? 0 : previous,
                        height: isTable ? 4400 : 1000, width: 20000
                    ))
                }
                var host = host([captioned], prefix: prefix, suffix: suffix, column: 2)
                let cached = try HwpSynthetic.columnCacheParagraph(
                    prefix + suffix, segments: segments, charCount: UInt32(16 + (before + after) * 34)
                )
                (host.paraHeader, host.paraLineSeg) = (cached.paraHeader, cached.paraLineSeg)
                return try await Support.pages([host])
            }
            // 둘째 단이 표의 뒤에서 시작한다.
            for after in 3 ... 5 {
                let pages = try await pages(before: 1, after: after, breaksAt: 3)
                let page = try expectClear(pages, "\(after)")
                expect(page) == 0
            }
            // 다시 나눠도 표를 각주와 함께 놓을 수 없으면 저장된 배분을 쓴다.
            func texts(noteCount: Int) async throws -> [CGRect] {
                try await pages(before: 1, after: count + 10, breaksAt: 30, noteCount: noteCount)[0].blocks
                    .filter { $0.kind == .text }.map(\.frame)
            }
            let (plain, noted) = try await (texts(noteCount: 0), texts(noteCount: 4))
            expect(plain.count) == 3
            expect(noted) == plain
            // 표가 둘째 단의 끝에 있다.
            var moved = 0
            for before in (count * 2 - 16) ... (count * 2 - 5) {
                let pages = try await pages(before: before, after: 0, breaksAt: count - 1)
                moved += try expectClear(pages, "\(before)")
            }
            expect(moved) >= 3
            expect(moved) < 12
        }

        /// 문단을 표의 줄 앞에서 가를 때, 마지막 조각에서야 그리는 다른 개체도 앞 조각에 남기지 않는다.
        func testObjectsWithNotesStayInTheLastFragment() async throws {
            let count = Int(content.height / 16)
            let gap = String(repeating: "가", count: 60)
            var endnoted = try table(nil, noteCount: 0)
            endnoted.cellArray[0].paragraphArray = [try Support.noted("미주", note: note(1))]
            let endnote = try XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note(1)))
            endnoted.cellArray[0].paragraphArray[0].ctrlHeaderArray = [endnote]
            var captionedEndnote = endnoted
            captionedEndnote.caption = Support.caption(.bottom)
            for columns in [1, 2] {
                var moved = 0
                for leading in (count * columns - 14) ... (count * columns - 1) {
                    var host = host([endnoted, try table(Support.caption(.bottom), noteCount: 2)], prefix: gap)
                    // 첫 표는 첫 줄에, 둘째 표는 마지막 줄에 있다.
                    let mark = try XCTUnwrap(host.paraText?.charArray.remove(at: 60))
                    host.paraText?.charArray.insert(mark, at: 0)
                    let pages = try await pages(host, after: leading, columns: columns)
                    expect(Set(pages.indices.filter { !Support.placed(on: pages[$0]).isEmpty }).count) == 1
                    moved += try expectClear(pages, "\(columns) \(leading)")
                    // 각주 없이 미주만 있는 캡션 표도 제 줄에 놓인다.
                    let pagesWithEndnote = try await self.pages(
                        self.host([captionedEndnote], prefix: "앞", suffix: gap + gap), after: leading, columns: columns
                    )
                    for page in pagesWithEndnote {
                        expectInLines(page, "미주 \(columns) \(leading)")
                    }
                }
                expect(moved) >= 4
                expect(moved) < 14
            }
        }

        /// 각주나 미주가 글상자에만 있어도 캡션 표와 한 문단이면 글상자를 제 줄에 둔다.
        func testTextboxWithNotesStaysInItsLineBesideACaptionedTable() async throws {
            let count = Int(content.height / 16)
            for kind in [CoreHwp.HwpOtherCtrlId.footnote, .endnote] {
                var textbox = try HwpSynthetic.inlineTextboxObject(width: 5000, height: 2000, text: "상자")
                textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray[0].ctrlHeaderArray = [
                    try XCTUnwrap(HwpSynthetic.noteControl(kind, paragraphs: note(1))),
                ]
                var moved = 0
                for leading in (count - 14) ... (count - 1) {
                    var host = try host(
                        [table(nil, noteCount: 0), table(Support.caption(.bottom), noteCount: 0)],
                        prefix: "앞", suffix: String(repeating: "가", count: 60)
                    )
                    // 글상자는 첫 줄에, 표는 마지막 줄에 있다.
                    let mark = try XCTUnwrap(host.paraText?.charArray.remove(at: 2))
                    host.paraText?.charArray.append(mark)
                    host.ctrlHeaderArray?[0] = .genShapeObject(textbox)
                    let pages = try await pages(host, after: leading, columns: 1)
                    let name = "\(kind) \(leading)"
                    for page in pages {
                        expectInLines(page, name)
                    }
                    let first = try XCTUnwrap(pages.firstIndex { !Support.placed(on: $0).isEmpty }, name)
                    moved += first
                }
                expect(moved) >= 3
                expect(moved) < 14
            }
        }

        /// 쪽마다 번호를 새로 매기는 구역에서도 셀에만 있는 각주는 표의 줄 앞에서 문단을 갈라 자리를 비운다.
        func testNotesNumberedPerPageAreKeptWithTheTable() async throws {
            let count = Int(content.height / 16)
            var moved = 0
            for lines in [3] + Array(count ... (count + 7)) {
                for leading in [0, 1, count - 6] {
                    let host = try host(
                        [table(Support.caption(.bottom), noteCount: 4)],
                        prefix: String(repeating: "가", count: lines * 40)
                    )
                    let pages = try await pages(host, after: leading, columns: 1, numberingMode: 2)
                    let page = try expectClear(pages, "\(lines) \(leading)")
                    // 표의 줄만 다음 쪽으로 갔다.
                    moved += pages[page].blocks.first { $0.kind == .text }.map { $0.frame.height < 50 ? 1 : 0 } ?? 0
                }
            }
            expect(moved) >= 3
            expect(moved) < 20
        }

        /// 표를 이미 놓은 뒤의 줄은 각주 때문에 단을 넘기지 않는다.
        func testTextAfterTheTableDoesNotMoveForItsNotes() async throws {
            let count = Int(content.height / 16)
            for lines in stride(from: 24, to: count + 8, by: 3) {
                func texts(noteCount: Int) async throws -> [[CGRect]] {
                    let host = try host(
                        [table(Support.caption(.bottom), noteCount: noteCount)],
                        suffix: String(repeating: "a", count: lines * 34), column: 2
                    )
                    return try await pages(host, after: count / 2, columns: 1)
                        .map { $0.blocks.filter { $0.kind == .text }.map(\.frame) }.filter { !$0.isEmpty }
                }
                let (plain, noted) = try await (texts(noteCount: 0), texts(noteCount: 5))
                // 표부터 문단 끝까지가 각주와 함께 한 단에 들어가면 표와 함께 넘어간다.
                expect(noted == plain).to(equal(lines > count - 9), description: "\(lines)")
            }
        }

        private func pages(
            _ host: CoreHwp.HwpParagraph, after leading: Int, columns: Int, numberingMode: UInt32 = 0
        ) async throws -> [HwpPage] {
            try await Support.pages(in: [HwpSynthetic.section(
                firstParagraphControls: [
                    .section(HwpSynthetic.sectionDef(footnoteNumberingMode: numberingMode)),
                    .column(HwpSynthetic.column(count: columns, spacing: 1000)),
                ], bodyParagraphs: lines(leading) + [host]
            )])
        }
    }
#endif
