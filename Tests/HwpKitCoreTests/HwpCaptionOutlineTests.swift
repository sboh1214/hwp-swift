import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 속 책갈피 — 탐색 목록에는 그려진 글의 것만 오른다.
    final class HwpCaptionOutlineTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private func lines(_ count: Int) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try HwpSynthetic.textParagraph("캡션 \($0)") }
        }

        private func host(
            rows: Int = 1, _ caption: [CoreHwp.HwpParagraph],
            direction: Support.Direction = .left
        ) throws -> CoreHwp.HwpParagraph {
            Support.host(HwpSynthetic.placed(
                try Support.table(
                    rows: rows, caption: Support.caption(direction, paragraphs: caption)
                ),
                treatAsChar: false
            ))
        }

        /// 가려진 문단의 책갈피는 갈 자리가 없다.
        func testBookmarksOnHiddenLinesAreNotListed() async throws {
            func caption(hiddenAt hidden: Int) throws -> [CoreHwp.HwpParagraph] {
                var caption = try lines(70)
                caption[0] = try Support.bookmarked("보임")
                caption[hidden] = try Support.bookmarked("숨음")
                return caption
            }
            for direction in [Support.Direction.left, .right] {
                let short = try await Support.bookmarks([
                    host(rows: 2, caption(hiddenAt: 3), direction: direction),
                ])
                expect(short) == ["보임"]
                // 표 전체(1,200pt)보다는 짧지만 첫 조각보다 긴 자리.
                let split = try await Support.bookmarks([
                    host(rows: 60, caption(hiddenAt: 60), direction: direction),
                ])
                expect(split) == ["보임"]
            }
            let above = try await Support.bookmarks([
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
                let listed = try await Support.bookmarks([host([paragraph], direction: direction)])
                expect(listed).to(equal(expected), description: "\(direction)")
            }
        }

        /// 칸 안의 표는 그 칸의 폭으로 조판된 높이가 보이는 문단을 정한다.
        func testNestedCaptionFollowsTheHeightDrawnInItsCell() async throws {
            var inner = try Support.table(
                caption: Support.caption(.left, paragraphs: [
                    Support.bookmarked("첫째"), Support.bookmarked("둘째"), Support.bookmarked("숨음"),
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
            let listed = try await Support.bookmarks([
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
                            .left, paragraphs: [Support.bookmarked("보임"), Support.bookmarked("숨음")]
                        )
                    ), treatAsChar: treatAsChar)
                    var host = HwpSynthetic.paragraphWithInlineControl(prefix: "본문", suffix: "")
                    host.ctrlHeaderArray = [try XCTUnwrap(
                        HwpSynthetic.noteControl(kind, paragraphs: [Support.host(table)])
                    )]
                    let listed = try await Support.bookmarks([host])
                    expect(listed).to(equal(["보임"]), description: "\(kind) \(treatAsChar)")
                }
            }
        }

        /// 캡션이 똑같은 두 표도 저마다의 높이를 따른다.
        func testEqualCaptionsFollowTheirOwnTables() async throws {
            let caption = try Support.caption(
                .left, paragraphs: [Support.bookmarked("첫째"), Support.bookmarked("둘째")]
            )
            let tables = try [1, 2].map {
                HwpSynthetic.placed(try Support.table(rows: $0, caption: caption), treatAsChar: false)
            }
            let listed = try await Support.bookmarks([Support.host(tables[0], tables[1])])
            expect(listed) == ["첫째", "첫째", "둘째"]
        }

        /// 조판하지 못한 표의 캡션은 그려지지 않는다.
        func testCaptionOfARejectedTableIsNotListed() async throws {
            var table = try Support.table(
                caption: Support.caption(.top, paragraphs: [Support.bookmarked("캡션")])
            )
            table.tableProperty.columnCount = 0
            let listed = try await Support.bookmarks([
                Support.host(HwpSynthetic.placed(table, treatAsChar: false)),
            ])
            expect(listed).to(beEmpty())
        }

        /// 캡션 속 표는 흐름이 그리므로 목록에 들고, 캡션 속 각주는 어디에도 안 그려져 들지 않는다.
        func testOnlyDrawnContentOfACaptionIsListed() async throws {
            let note = try XCTUnwrap(HwpSynthetic.noteControl(
                .footnote, paragraphs: [Support.bookmarked("각주 속")]
            ))
            let inner = HwpSynthetic.placed(
                try Support.table(caption: nil, cell: [Support.bookmarked("표 속")]), treatAsChar: false
            )
            let listed = try await Support.bookmarks([
                host([Support.bookmarked("캡션", note, .table(inner))], direction: .bottom),
            ])
            expect(listed) == ["캡션", "표 속"]
        }

        /// 각주 안 표의 캡션에 든 글상자는 그려지지 않는다.
        func testTextboxInACaptionInsideAFootnoteIsNotListed() async throws {
            var textbox = try HwpSynthetic.inlineTextboxObject(
                width: 2000, height: 1000, text: "글상자"
            )
            textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [
                try Support.bookmarked("글상자 속"),
            ]
            let table = Support.host(HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.bottom, paragraphs: [
                    Support.bookmarked("캡션", .genShapeObject(textbox)),
                ])
            )))
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "본문", suffix: "")
            host.ctrlHeaderArray = [
                try XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: [table])),
            ]
            let listed = try await Support.bookmarks([host])
            expect(listed) == ["캡션"]
        }

        /// 앞 각주가 다음 쪽으로 이어지면 뒤 각주는 재지 않고 미룬다. 그 안의 캡션도 가려진 줄은 뺀다.
        func testBookmarksOnHiddenLinesInADeferredNoteAreNotListed() async throws {
            let split = try HwpSynthetic.columnCacheParagraph("이어지는 각주", segments: [
                .init(textIndex: 0, location: 1000, height: 900, width: 40000),
                .init(textIndex: 4, location: 0, height: 900, width: 40000),
            ])
            let table = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .left, paragraphs: [Support.bookmarked("보임"), Support.bookmarked("숨음")]
            )))
            let listed = try await Support.bookmarks([
                Support.noted("앞", note: [split]), Support.noted("뒤", note: [Support.host(table)]),
            ], absoluteCacheMode: true)
            expect(listed) == ["보임"]
        }

        /// 글보다 먼저 놓인 표가 쪽을 채워 글이 다음 쪽으로 간 문단에서 이어 조판해도 목록이 같다.
        func testVisiblePartSurvivesACheckpoint() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            let rows = Int(content.height / 20)
            var caption = try lines(70)
            caption[0] = try Support.bookmarked("보임")
            caption[60] = try Support.bookmarked("숨음")
            let sections = [Support.section([try host(rows: rows, caption)])]
            func paginator() -> HwpPaginator {
                HwpPaginator(
                    sections: sections, index: HwpIndex(from: CoreHwp.HwpFile()),
                    fontResolver: .testDeterministic, imageStore: HwpImageStore(),
                    shared: HwpPaginatorSharedInput(absoluteCacheMode: false)
                )
            }
            let first = try await paginator().advancePage(stop: HwpLayoutStopToken())
            let checkpoint = try XCTUnwrap(first.checkpoints.last)
            expect(checkpoint.state.tablesPlacedBeforeText).toNot(beEmpty())
            let resumed = paginator()
            await resumed.resume(from: checkpoint, pages: first.pages)
            var listed = first.outline.map(\.title)
            var isFinished = false
            while !isFinished {
                let advance = try await resumed.advancePage(stop: HwpLayoutStopToken())
                listed += advance.outline.map(\.title)
                isFinished = advance.end == .finished
            }
            expect(listed) == ["보임"]
        }
    }
#endif
