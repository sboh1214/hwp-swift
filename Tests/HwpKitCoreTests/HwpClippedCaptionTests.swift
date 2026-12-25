import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 표보다 긴 옆 캡션 — 표 아래로 넘친 줄은 보이지 않는다. 문단 하나는 16pt, 표의 행은 20pt다.
    final class HwpClippedCaptionTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private func lines(_ count: Int) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
        }

        private func host(
            rows: Int = 1, _ caption: [CoreHwp.HwpParagraph], cell: [CoreHwp.HwpParagraph]? = nil,
            direction: Support.Direction = .left
        ) throws -> CoreHwp.HwpParagraph {
            Support.host(HwpSynthetic.placed(
                try Support.table(
                    rows: rows, caption: Support.caption(direction, paragraphs: caption), cell: cell
                ),
                treatAsChar: false
            ))
        }

        private func captionBox(on page: HwpPage?) throws -> HwpTextboxFrame {
            try XCTUnwrap(page?.blocks.lazy.compactMap { block -> HwpTextboxFrame? in
                guard case let .textbox(textbox) = block.payload else { return nil }
                return textbox
            }.first)
        }

        private func bookmarks(_ paragraphs: [CoreHwp.HwpParagraph]) async throws -> [String] {
            let paginator = HwpPaginator(
                sections: [Support.section(paragraphs)],
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            _ = try await paginator.totalPages()
            return await paginator.outline().map(\.title)
        }

        private func bookmarked(
            _ text: String, _ others: CoreHwp.HwpCtrlId...
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.textParagraph(text)
            paragraph.ctrlHeaderArray = [HwpSynthetic.bookmarkControl(text)] + others
            return paragraph
        }

        // MARK: 쪽 나눔

        /// 쪽을 넘겨 나뉜 표의 캡션은 첫 조각 높이까지만 보인다.
        func testCaptionIsCutToTheFirstFragment() async throws {
            for direction in [Support.Direction.left, .right] {
                let pages = try await Support.pages([
                    try host(rows: 60, lines(70), direction: direction),
                ])
                expect(pages.count) == 2
                let placed = pages.map(Support.placed)
                let table = try XCTUnwrap(placed[0].first { $0.kind == .table }).frame
                let caption = try XCTUnwrap(placed[0].first { $0.kind == .textbox })
                expect(caption.frame.maxY) <= table.maxY + 0.01
                expect(caption.frame.maxY) > table.maxY - 32
                expect(caption.text).to(beginWith("캡션 0/캡션 1/"))
                expect(placed[1].map(\.kind)) == [.table]
            }
        }

        /// 셀 간격이 있는 표는 그려지는 높이가 조판한 높이보다 낮다. 캡션은 그려지는 높이를 따른다.
        func testCaptionIsCutToTheDrawnTable() async throws {
            for (treatAsChar, wrap) in [
                (true, CoreHwp.HwpCommonCtrlTextWrap.topAndBottom), (false, .topAndBottom),
                (false, .inFrontOfText),
            ] {
                let table = HwpSynthetic.placed(try Support.table(
                    cellSpacing: 400,
                    caption: Support.caption(
                        .left, paragraphs: [bookmarked("보임"), bookmarked("숨음")]
                    )
                ), treatAsChar: treatAsChar, textWrap: wrap)
                let name = "\(treatAsChar) \(wrap)"
                let placed = try await Support.single([Support.host(table)])
                expect(placed.caption.frame.maxY)
                    .to(beLessThanOrEqualTo(placed.table.frame.maxY + 0.01), description: name)
                expect(placed.caption.text).to(equal("보임"), description: name)
                let listed = try await bookmarks([Support.host(table)])
                expect(listed).to(equal(["보임"]), description: name)
            }
        }

        /// 셀 간격 때문에 두 번 잘라도, 그려지는 표에 들어가는 줄은 남는다.
        func testLineThatFitsTheDrawnTableIsKept() async throws {
            var table = try Support.table(cellSpacing: 400, caption: Support.caption(
                .left, paragraphs: [
                    HwpSynthetic.textParagraph("첫째"),
                    HwpSynthetic.textParagraph(String(repeating: "둘째 ", count: 20)),
                ]
            ))
            // 줄 안의 표는 첫 행 앞의 간격까지 블록에 담는다.
            for (treatAsChar, height) in [(true, UInt32(2300)), (false, 2700)] {
                table.cellArray[0].header.cellProperty?.height = height
                let placed = try await Support.single([
                    Support.host(HwpSynthetic.placed(table, treatAsChar: treatAsChar)),
                ])
                expect(placed.table.frame.height).to(beCloseTo(27, within: 0.01))
                expect(placed.caption.text).to(beginWith("첫째/둘째"), description: "\(treatAsChar)")
                expect(placed.caption.frame.maxY) <= placed.table.frame.maxY + 0.01
            }
        }

        /// 저장된 줄이 있으면 그 줄로 자른다 — 우리 글꼴의 줄바꿈이 달라도 한글이 보인 글이 남는다.
        func testCaptionIsCutAtTheSavedLines() async throws {
            let digits = String(repeating: "0123456789", count: 3)
            // 제어 문자는 8 WCHAR다.
            var paragraph = try HwpSynthetic.columnCacheParagraph(digits, segments: [
                .init(textIndex: 0, location: 0, height: 900, width: 3000),
                .init(textIndex: 18, location: 900, height: 900, width: 3000),
                .init(textIndex: 28, location: 1800, height: 900, width: 3000),
            ])
            let mark = CoreHwp.HwpChar(type: .extended, value: 22)
            paragraph.paraText?.charArray.insert(mark, at: 20)
            paragraph.paraText?.charArray.insert(mark, at: 5)
            paragraph.ctrlHeaderArray = [
                HwpSynthetic.bookmarkControl("보임"), HwpSynthetic.bookmarkControl("숨음"),
            ]
            // 좁으면 우리 줄이 더 많고, 넓으면 한 줄이다.
            for width in [UInt32(2000), 5000, 40000] {
                let caption = Support.caption(.left, paragraphs: [paragraph], width: width)
                let host = Support.host(HwpSynthetic.placed(
                    try Support.table(caption: caption), treatAsChar: false
                ))
                let placed = try await Support.single([host])
                expect(placed.caption.text)
                    .to(equal(String(digits.prefix(20))), description: "\(width)")
                let listed = try await bookmarks([host])
                expect(listed).to(equal(["보임"]), description: "\(width)")
            }
        }

        /// 표보다 높은 첫 줄은 남고, 캡션 블록은 그 줄을 다 담는다 — 밖에 그리면 누를 수 없다.
        func testFirstLineTallerThanTheTableStaysInItsBlock() async throws {
            var tall = HwpSynthetic.paragraphWithInlineControl(prefix: "높음", suffix: "")
            tall.ctrlHeaderArray = [.genShapeObject(
                HwpSynthetic.inlineShapeObject(width: 800, height: 4000)
            )]
            let placed = try await Support.single([
                try host([tall, HwpSynthetic.textParagraph("숨음")]),
            ])
            expect(placed.caption.text) == "높음"
            expect(placed.caption.frame.height) >= 40
        }

        /// 셀 각주까지 한 쪽에 안 들어가는 표는 나눈다 — 통째로 놓으면 각주와 겹친다.
        func testCellFootnotesCountTowardTheWholeTable() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            var noted = HwpSynthetic.paragraphWithInlineControl(prefix: "칸", suffix: "")
            noted.ctrlHeaderArray = [try XCTUnwrap(HwpSynthetic.noteControl(
                .footnote, paragraphs: (0 ..< 4).map { try HwpSynthetic.textParagraph("각주 \($0)") }
            ))]
            var table = HwpSynthetic.placed(
                try Support.table(rows: Int(content.height / 20), caption: Support.caption(.left)),
                treatAsChar: false
            )
            table.cellArray[0].paragraphArray = [noted]
            let pages = try await Support.pages([Support.host(table)])
            expect(pages.flatMap(Support.placed).map(\.rowCount).reduce(0, +))
                == table.cellArray.count
            var noteCount = 0
            for page in pages {
                let tableBottom = page.blocks.filter { $0.kind == .table }.map(\.frame.maxY).max()
                expect(tableBottom ?? 0) <= content.maxY + 0.01
                for note in page.blocks where note.kind == .footnote {
                    noteCount += 1
                    expect(note.frame.minY) >= (tableBottom ?? 0) - 0.01
                }
            }
            expect(noteCount) > 0
        }

        // MARK: 글과 개체

        /// 보이는 줄의 개체는 남고 가려진 줄의 개체는 사라진다.
        func testObjectsOnVisibleLinesAreKept() async throws {
            func shaped(_ text: String) -> CoreHwp.HwpParagraph {
                var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: text, suffix: "")
                paragraph.ctrlHeaderArray = [.genShapeObject(
                    HwpSynthetic.inlineShapeObject(width: 800, height: 800)
                )]
                return paragraph
            }
            let caption = try [shaped("보임")] + lines(5) + [shaped("숨음")]
            let pages = try await Support.pages([host(rows: 2, caption)])
            let box = try captionBox(on: pages.first)
            expect(box.shapes.count) == 1
            expect(box.paragraphs.map(Support.text)) == ["보임", "캡션 0"]

            // 뒷줄만 가려진 문단의 첫 줄에 놓인 개체.
            var wrapped = shaped("")
            wrapped.paraText?.charArray.insert(contentsOf: String(repeating: "가 ", count: 40).utf16
                .map { CoreHwp.HwpChar(type: .char, value: $0) }, at: 1)
            let wrappedPages = try await Support.pages([host([wrapped])])
            let wrappedBox = try captionBox(on: wrappedPages.first)
            expect(wrappedBox.paragraphs.map(\.frame.lines.count)) == [1]
            expect(wrappedBox.shapes.count) == 1
        }

        /// 글이 없는 캡션은 자리를 쓰지 않는다 — 한 줄에 나란한 표가 그대로 붙어 있다.
        func testEmptyCaptionTakesNoRoom() async throws {
            func tableFrames(_ caption: CoreHwp.HwpCaption?) async throws -> [CGRect] {
                let table = HwpSynthetic.placed(try Support.table(caption: caption))
                return try await Support.pages([Support.host(table, table)])
                    .flatMap(Support.placed).map(\.frame)
            }
            let plain = try await tableFrames(nil)
            expect(plain.count) == 2
            for direction in [Support.Direction.left, .right] {
                let frames = try await tableFrames(Support.caption(direction, paragraphs: []))
                expect(frames) == plain
            }
        }

        /// 문단이 줄 가운데에서 가려져도 복사한 글은 다음 문단과 붙지 않는다.
        func testCopyKeepsTheLineBreakAfterAClippedParagraph() async throws {
            let long = try HwpSynthetic.textParagraph(String(repeating: "긴 캡션 ", count: 20))
            let page = try await Support.pages([host([long])]).first
            let box = try captionBox(on: page)
            expect(box.paragraphs.first?.frame.lines.count) == 1

            let document = HwpDocument(
                pages: [try XCTUnwrap(page)], metadata: HwpDocumentMetadata(pageCount: 1),
                unsupportedElements: []
            )
            let geometry = HwpSelectionGeometry(document: document)
            let units = geometry.units(forPage: 0)
            let first = try XCTUnwrap(units.first {
                $0.attributedString.string.hasPrefix("긴 캡션")
            })
            let last = try XCTUnwrap(units.first { $0.attributedString.string == "칸 0" })
            let copied = geometry.plainText(for: HwpTextSelection(
                anchor: HwpTextPosition(
                    pageIndex: 0, blockIndex: first.blockIndex, unitIndex: first.unitIndex,
                    characterOffset: 0
                ),
                focus: HwpTextPosition(
                    pageIndex: 0, blockIndex: last.blockIndex, unitIndex: last.unitIndex,
                    characterOffset: last.attributedString.length
                )
            ))
            expect(copied).to(endWith("\n칸 0"))
        }

        /// 가려진 줄의 링크가 보이는 글 전체로 번지지 않는다.
        func testHiddenLinkDoesNotSpreadToTheVisibleText() async throws {
            let caption = try Support.linked(String(repeating: "가 ", count: 40), link: "링크")
            let pages = try await Support.pages([host([caption])])
            let page = try XCTUnwrap(pages.first)
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .textbox })
            expect(Support.linkRects(on: page)).to(beEmpty())
            let hit = HwpHitTester().hit(
                page: page, point: CGPoint(x: block.frame.minX + 5, y: block.frame.minY + 5)
            )
            if case .hyperlink = hit {
                fail("\(String(describing: hit))")
            }
            // 보이는 줄의 링크는 그대로 눌린다.
            let visible = try await Support.pages([
                host([Support.linked(link: "링크"), HwpSynthetic.textParagraph("숨음")]),
            ])
            expect(Support.linkRects(on: try XCTUnwrap(visible.first)).count) == 1
        }

        // MARK: 탐색 목록

        /// 가려진 문단의 책갈피는 갈 자리가 없다.
        func testBookmarksOnHiddenLinesAreNotListed() async throws {
            func caption(hiddenAt hidden: Int) throws -> [CoreHwp.HwpParagraph] {
                var caption = try lines(70)
                caption[0] = try bookmarked("보임")
                caption[hidden] = try bookmarked("숨음")
                return caption
            }
            for direction in [Support.Direction.left, .right] {
                let short = try await bookmarks([
                    host(rows: 2, caption(hiddenAt: 3), direction: direction),
                ])
                expect(short) == ["보임"]
                // 표 전체(1,200pt)보다는 짧지만 첫 조각보다 긴 자리.
                let split = try await bookmarks([
                    host(rows: 60, caption(hiddenAt: 60), direction: direction),
                ])
                expect(split) == ["보임"]
            }
            let above = try await bookmarks([
                host(rows: 1, caption(hiddenAt: 3), direction: .top),
            ])
            expect(above) == ["보임", "숨음"]
        }

        /// 한 문단 안에서도 가려진 줄의 책갈피만 뺀다.
        func testBookmarkOnAHiddenLineOfAVisibleParagraphIsNotListed() async throws {
            let mark = CoreHwp.HwpChar(type: .extended, value: 22)
            var paragraph = try HwpSynthetic.textParagraph(String(repeating: "긴 캡션 ", count: 20))
            paragraph.paraText?.charArray.insert(mark, at: 0)
            paragraph.paraText?.charArray.append(mark)
            paragraph.ctrlHeaderArray = [
                HwpSynthetic.bookmarkControl("앞"), HwpSynthetic.bookmarkControl("끝"),
            ]
            for (direction, expected) in [
                (Support.Direction.left, ["앞"]), (.right, ["앞"]), (.top, ["앞", "끝"]),
            ] {
                let listed = try await bookmarks([host([paragraph], direction: direction)])
                expect(listed).to(equal(expected), description: "\(direction)")
            }
        }

        /// 칸 안의 표는 그 칸의 폭으로 조판된 높이가 보이는 문단을 정한다.
        func testNestedCaptionFollowsTheHeightDrawnInItsCell() async throws {
            var inner = try Support.table(
                caption: Support.caption(.left, paragraphs: [
                    bookmarked("첫째"), bookmarked("둘째"), bookmarked("숨음"),
                ], width: 3000),
                // 칸의 폭에서는 두 줄, 단의 폭에서는 한 줄이다.
                cell: [HwpSynthetic.textParagraph(String(repeating: "가", count: 30))]
            )
            inner.commonCtrlProperty.width = 10000
            inner.commonCtrlProperty.propertyInfo.widthRelativeToRawValue =
                CoreHwp.HwpCommonCtrlObjectWidthRelativeTo.paragraph.rawValue
            inner.commonCtrlProperty.propertyInfo.widthRelativeTo = .paragraph
            let outer = try Support.table(
                caption: nil,
                cell: [Support.host(HwpSynthetic.placed(inner, treatAsChar: false))]
            )
            let listed = try await bookmarks([
                Support.host(HwpSynthetic.placed(outer, treatAsChar: false)),
            ])
            expect(listed) == ["첫째", "둘째"]
        }

        /// 각주와 미주 안의 표도 같다. 미주는 탐색 목록을 모은 뒤에 놓인다.
        func testBookmarksOnHiddenLinesInANoteAreNotListed() async throws {
            for kind in [CoreHwp.HwpOtherCtrlId.footnote, .endnote] {
                for treatAsChar in [true, false] {
                    let table = HwpSynthetic.placed(try Support.table(
                        caption: Support.caption(
                            .left, paragraphs: [bookmarked("보임"), bookmarked("숨음")]
                        )
                    ), treatAsChar: treatAsChar)
                    var host = HwpSynthetic.paragraphWithInlineControl(prefix: "본문", suffix: "")
                    host.ctrlHeaderArray = [try XCTUnwrap(
                        HwpSynthetic.noteControl(kind, paragraphs: [Support.host(table)])
                    )]
                    let listed = try await bookmarks([host])
                    expect(listed).to(equal(["보임"]), description: "\(kind) \(treatAsChar)")
                }
            }
        }

        /// 캡션이 똑같은 두 표도 저마다의 높이를 따른다.
        func testEqualCaptionsFollowTheirOwnTables() async throws {
            let caption = try Support.caption(
                .left, paragraphs: [bookmarked("첫째"), bookmarked("둘째")]
            )
            let tables = try [1, 2].map {
                HwpSynthetic.placed(try Support.table(rows: $0, caption: caption), treatAsChar: false)
            }
            let listed = try await bookmarks([Support.host(tables[0], tables[1])])
            expect(listed) == ["첫째", "첫째", "둘째"]
        }

        /// 조판하지 못한 표의 캡션은 그려지지 않는다.
        func testCaptionOfARejectedTableIsNotListed() async throws {
            var table = try Support.table(
                caption: Support.caption(.top, paragraphs: [bookmarked("캡션")])
            )
            table.tableProperty.columnCount = 0
            let listed = try await bookmarks([
                Support.host(HwpSynthetic.placed(table, treatAsChar: false)),
            ])
            expect(listed).to(beEmpty())
        }

        /// 캡션 속 표는 흐름이 그리므로 목록에 들고, 캡션 속 각주는 어디에도 안 그려져 들지 않는다.
        func testOnlyDrawnContentOfACaptionIsListed() async throws {
            let note = try XCTUnwrap(HwpSynthetic.noteControl(
                .footnote, paragraphs: [bookmarked("각주 속")]
            ))
            let inner = HwpSynthetic.placed(
                try Support.table(caption: nil, cell: [bookmarked("표 속")]), treatAsChar: false
            )
            let listed = try await bookmarks([
                host([bookmarked("캡션", note, .table(inner))], direction: .bottom),
            ])
            expect(listed) == ["캡션", "표 속"]
        }

        /// 각주 안 표의 캡션에 든 글상자는 그려지지 않는다.
        func testTextboxInACaptionInsideAFootnoteIsNotListed() async throws {
            var textbox = try HwpSynthetic.inlineTextboxObject(
                width: 2000, height: 1000, text: "글상자"
            )
            textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [
                try bookmarked("글상자 속"),
            ]
            let table = Support.host(HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.bottom, paragraphs: [
                    bookmarked("캡션", .genShapeObject(textbox)),
                ])
            )))
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "본문", suffix: "")
            host.ctrlHeaderArray = [
                try XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: [table])),
            ]
            let listed = try await bookmarks([host])
            expect(listed) == ["캡션"]
        }
    }
#endif
