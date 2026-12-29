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

        /// 다른 단의 폭으로 재 본 표를 첫 단에 놓아도 목록은 놓인 표를 따른다.
        func testNestedCaptionFollowsTheColumnItIsPlacedIn() async throws {
            func relative(_ table: CoreHwp.HwpTable) -> CoreHwp.HwpTable {
                var table = table
                table.commonCtrlProperty.propertyInfo.widthRelativeToRawValue =
                    CoreHwp.HwpCommonCtrlObjectWidthRelativeTo.paragraph.rawValue
                table.commonCtrlProperty.propertyInfo.widthRelativeTo = .paragraph
                return table
            }
            for widths in [[10339, 20682], [20682, 10339]] as [[UInt16]] {
                let inner = relative(try Support.table(
                    caption: Support.caption(.left, paragraphs: [
                        Support.bookmarked("첫째"), Support.bookmarked("둘째"),
                        Support.bookmarked("셋째"), Support.bookmarked("넷째"),
                    ], width: 3000, gap: 0),
                    cell: [HwpSynthetic.textParagraph(String(repeating: "가", count: 20))]
                ))
                let outer = relative(try Support.table(
                    caption: nil, cell: [Support.host(HwpSynthetic.placed(inner, treatAsChar: false))]
                ))
                // 단 정의(8 WCHAR) 뒤에 '앞글 '이 첫 단, 표가 둘째 단에 저장돼 있다. 줄이 표보다 낮아
                // 저장된 단 나눔은 버려진다.
                var paragraph = try HwpSynthetic.columnCacheParagraph("앞글 뒤글", segments: [
                    .init(textIndex: 0, location: 0, height: 1500, width: 10000),
                    .init(textIndex: 11, location: 0, height: 1500, width: 10000),
                ], charCount: 21)
                paragraph.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 11), at: 3)
                paragraph.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 2), at: 0)
                paragraph.ctrlHeaderArray = [
                    .column(HwpSynthetic.column(count: 2, widths: widths, gaps: [1747, 0])),
                    .table(HwpSynthetic.placed(outer)),
                ]
                let pages = try await Support.pages([paragraph])
                let table = try XCTUnwrap(pages.first?.blocks.first { $0.kind == .table })
                expect(table.frame.minX) == HwpFlowTableHorizontalPlacementTests.geometry
                    .contentFrame.minX
                let drawn = Support.texts(on: pages).filter { $0.hasSuffix("째") }
                let listed = try await Support.bookmarks([paragraph])
                expect(listed).to(equal(drawn), description: "\(widths)")
            }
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

        /// 칸에 달린 각주 안의 표는 그 칸의 깊이와 무관하게 조판된다.
        func testCaptionOfADeepTableInANoteOfACellIsListed() async throws {
            func nested(_ paragraph: CoreHwp.HwpParagraph, levels: Int) throws -> CoreHwp.HwpParagraph {
                try (0 ..< levels).reduce(paragraph) { paragraph, _ in
                    Support.host(HwpSynthetic.placed(
                        try Support.table(caption: nil, cell: [paragraph]), treatAsChar: false
                    ))
                }
            }
            for levels in 0 ... 3 {
                let captioned = Support.host(HwpSynthetic.placed(try Support.table(
                    caption: Support.caption(.top, paragraphs: [Support.bookmarked("캡션")])
                ), treatAsChar: false))
                let noted = try Support.noted("칸", note: [nested(captioned, levels: levels)])
                let paragraph = try nested(noted, levels: 1)
                let isDrawn = try await Support.texts(on: Support.pages([paragraph])).contains("캡션")
                let listed = try await Support.bookmarks([paragraph])
                expect(listed).to(equal(isDrawn ? ["캡션"] : []), description: "\(levels)")
                expect(isDrawn).to(beTrue(), description: "\(levels)")
                let reported = try await Support.unsupported([paragraph])
                expect(reported).to(equal(isDrawn ? 0 : 1), description: "\(levels)")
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

        /// 미주는 놓일 구역의 폭으로 잰다 — 폭이 좁으면 칸의 글이 늘어 표가 높아지고 캡션이 더 보인다.
        func testEndnoteCaptionFollowsTheSectionItIsPlacedIn() async throws {
            var table = try Support.table(
                caption: Support.caption(.left, paragraphs: [
                    Support.bookmarked("첫째"), Support.bookmarked("둘째"), Support.bookmarked("숨음"),
                ], width: 3000),
                // 좁은 구역에서는 두 줄, 넓은 구역에서는 한 줄이다.
                cell: [HwpSynthetic.textParagraph(String(repeating: "가", count: 30))]
            )
            table.commonCtrlProperty.width = 10000
            table.commonCtrlProperty.propertyInfo.widthRelativeToRawValue =
                CoreHwp.HwpCommonCtrlObjectWidthRelativeTo.paragraph.rawValue
            table.commonCtrlProperty.propertyInfo.widthRelativeTo = .paragraph
            let noted = try Support.noted(
                "본문", .endnote, note: [Support.host(HwpSynthetic.placed(table))]
            )
            let wide = HwpSynthetic.sectionDef()
            let narrow = HwpSynthetic.sectionDef(pageWidth: 40000)
            var wideWithNotes = wide
            wideWithNotes.endNoteShape.property |= 1 << 8
            let last = try HwpSynthetic.textParagraph("끝")
            for (sectionDefs, expected) in [
                ([wide, narrow], ["첫째", "둘째"]), ([narrow, wide], ["첫째"]),
                ([wideWithNotes, narrow], ["첫째"]), ([narrow, wideWithNotes, narrow], ["첫째"]),
            ] {
                let sections = sectionDefs.enumerated().map { index, sectionDef in
                    Support.section([index == 0 ? noted : last], sectionDef: sectionDef)
                }
                let name = "\(sectionDefs.map(\.pageDef.width))"
                let listed = try await Support.bookmarks(in: sections)
                expect(listed).to(equal(expected), description: name)
                let drawn = try await Support.texts(on: Support.pages(in: sections))
                    .filter(["첫째", "둘째", "숨음"].contains)
                expect(drawn).to(equal(expected), description: name)
            }
        }

        /// 폭과 간격이 없는 옆 캡션도 표보다 길면 잘린다.
        func testCaptionWithoutRoomInADeferredNoteIsMeasured() async throws {
            let caption = try Support.caption(
                .left, paragraphs: [Support.bookmarked("보임"), Support.bookmarked("숨음")],
                width: 0, gap: 0
            )
            let table = HwpSynthetic.placed(try Support.table(caption: caption))
            let listed = try await Support.bookmarks([
                Support.noted("본문", .endnote, note: [Support.host(table)]),
            ])
            expect(listed) == ["보임"]
        }

        /// 흐름이 더 내려가지 않는 깊이의 캡션에서는 글상자가 그려지지 않는다.
        func testTextboxInACaptionBelowTheFlowDepthIsNotListed() async throws {
            func nested(_ depth: Int) throws -> CoreHwp.HwpParagraph {
                var textbox = try HwpSynthetic.inlineTextboxObject(
                    width: 2000, height: 1000, text: "글상자"
                )
                textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [
                    try Support.bookmarked("글상자 속"),
                ]
                var host = Support.host(HwpSynthetic.placed(try Support.table(
                    caption: Support.caption(.bottom, paragraphs: [
                        Support.bookmarked("캡션", .genShapeObject(textbox)),
                    ])
                ), treatAsChar: false))
                for _ in 0 ..< depth {
                    host = Support.host(HwpSynthetic.placed(
                        try Support.table(caption: nil, cell: [host]), treatAsChar: false
                    ))
                }
                return host
            }
            for depth in 0 ... 3 {
                let host = try nested(depth)
                let drawn = try await Support.texts(on: Support.pages([host])).contains("글상자 속")
                expect(drawn).to(equal(depth < 3), description: "\(depth)")
                let listed = try await Support.bookmarks([host])
                expect(listed.contains("글상자 속")).to(equal(drawn), description: "\(depth)")
                expect(listed).to(contain("캡션"), description: "\(depth)")
            }
        }

        /// 캡션이나 글상자 속 표는 흐름에 새로 놓이므로 바깥 표의 깊이를 물려받지 않는다.
        func testTableInACaptionStartsAtItsOwnDepth() async throws {
            func nested(_ paragraph: CoreHwp.HwpParagraph, _ depth: Int) throws
                -> CoreHwp.HwpParagraph
            {
                try (0 ..< depth).reduce(paragraph) { inner, _ in
                    Support.host(HwpSynthetic.placed(
                        try Support.table(caption: nil, cell: [inner]), treatAsChar: false
                    ))
                }
            }
            for inTextbox in [false, true] {
                for outer in 0 ... 2 {
                    for inner in 1 ... 5 {
                        let deep = try nested(Support.bookmarked("깊은 글"), inner)
                        var host = Support.host(HwpSynthetic.placed(try Support.table(
                            caption: Support.caption(.bottom, paragraphs: [deep])
                        ), treatAsChar: false))
                        if inTextbox {
                            var textbox = try HwpSynthetic.inlineTextboxObject(
                                width: 2000, height: 1000, text: "글상자"
                            )
                            textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [deep]
                            host = try HwpSynthetic.textParagraph("글")
                            host.ctrlHeaderArray = [.genShapeObject(textbox)]
                        }
                        host = try nested(host, outer)
                        let drawn = try await Support.texts(on: Support.pages([host]))
                            .contains("깊은 글")
                        let listed = try await Support.bookmarks([host]).contains("깊은 글")
                        expect(listed)
                            .to(equal(drawn), description: "\(inTextbox) \(outer) \(inner)")
                        guard !inTextbox else { continue }
                        // 그려진 표를 너무 깊다고 알리지도 않는다.
                        let paginator = HwpPaginator(
                            sections: [Support.section([host])],
                            index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
                        )
                        _ = try await paginator.totalPages()
                        let reported = await paginator.unsupportedElements()
                            .contains { $0.hint.hasPrefix("중첩 표") }
                        expect(reported)
                            .to(equal(!drawn), description: "\(outer) \(inner)")
                    }
                }
            }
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

        /// 중간 상태는 여러 조판기가 나눠 쓰므로 조판기가 고쳐 쓰는 기록을 담지 않는다.
        func testCheckpointHoldsNoCaptionLog() async throws {
            func holdsLog(_ value: Any) -> Bool {
                value is HwpSideCaptionLog
                    || Mirror(reflecting: value).children.contains { holdsLog($0.value) }
            }
            let table = Support.host(HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.left, paragraphs: lines(3))
            )))
            let split = try HwpSynthetic.columnCacheParagraph("이어지는 각주", segments: [
                .init(textIndex: 0, location: 1000, height: 900, width: 40000),
                .init(textIndex: 4, location: 0, height: 900, width: 40000),
            ])
            let paginator = HwpPaginator(
                sections: [Support.section(try [
                    Support.noted("미주", .endnote, note: [table]),
                    Support.noted("앞", note: [split]), Support.noted("뒤", note: [table]),
                    host(rows: 60, lines(70)), HwpSynthetic.textParagraph("끝"),
                ])],
                index: HwpIndex(from: CoreHwp.HwpFile()),
                fontResolver: .testDeterministic, imageStore: HwpImageStore(),
                shared: HwpPaginatorSharedInput(absoluteCacheMode: true)
            )
            var states: [HwpPaginatorState] = []
            var isFinished = false
            while !isFinished {
                let advance = try await paginator.advancePage(stop: HwpLayoutStopToken())
                states += advance.checkpoints.map(\.state)
                isFinished = advance.end == .finished
            }
            expect(states.contains { !$0.notes.pendingEndnotes.isEmpty }) == true
            expect(states.contains { !$0.notes.pendingFootnotes.isEmpty }) == true
            for state in states {
                expect(holdsLog(state)) == false
            }
        }
    }

    extension HwpCaptionOutlineTests {
        /// 각주의 높이를 앞서 재 두었어도 그때 적지 않은 옆 캡션의 보일 몫은 다시 잰다. 앞 각주가 이어져 밀린
        /// 각주를, 그것을 단 문단이 쪽을 넘기는 동안 먼저 잰다.
        func testBookmarksInADeferredNoteMeasuredBeforehandAreNotListed() async throws {
            let split = try HwpSynthetic.columnCacheParagraph("이어지는 각주", segments: [
                .init(textIndex: 0, location: 1000, height: 900, width: 40000),
                .init(textIndex: 4, location: 0, height: 900, width: 40000),
            ])
            let table = HwpSynthetic.placed(try Support.table(caption: Support.caption(
                .left, paragraphs: [Support.bookmarked("보임"), Support.bookmarked("숨음")]
            )))
            let note = try [Support.host(table), HwpSynthetic.textParagraph("각주의 둘째 문단")]
            var host = try HwpSynthetic.columnCacheParagraph("가나다라마바사아자차카타파하", segments: [
                .init(textIndex: 0, location: 70000, height: 1000, width: 40000),
                // 컨트롤은 여덟 글자를 차지한다.
                .init(textIndex: 20, location: 0, height: 1000, width: 40000),
            ], charCount: 28)
            // 각주 번호는 재는 값의 열쇠다.
            host.paraText?.charArray.replaceSubrange(0 ..< 2, with: [
                .init(type: .extended, value: 21), .init(type: .extended, value: 17),
            ])
            host.ctrlHeaderArray = [
                HwpSynthetic.newNumberControl(kind: 1, number: 1),
                try XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: note)),
            ]
            let listed = try await Support.bookmarks(
                [Support.noted("앞", note: [split]), host], absoluteCacheMode: true
            )
            expect(listed) == ["보임"]
        }
    }
#endif
