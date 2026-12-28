import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 표 캡션의 자리. 기대하는 규칙은 한글 12.30으로 합성 문서를 그려 잰 것이다
    /// (`HwpTableCaptionFrame`).
    final class HwpTableCaptionLayoutTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 표 200 × 20pt, 간격 8pt, 옆 캡션 폭 50pt
        private func host(
            _ caption: CoreHwp.HwpCaption?,
            rows: Int = 1,
            treatAsChar: Bool = false,
            textWrap: CoreHwp.HwpCommonCtrlTextWrap = .topAndBottom,
            margins: [CoreHwp.HWPUNIT16] = [0, 0, 0, 0],
            alignment: CoreHwp.HwpCommonCtrlRelativeAlignment = .topOrLeft
        ) throws -> CoreHwp.HwpParagraph {
            Support.host(HwpSynthetic.placed(
                try Support.table(rows: rows, caption: caption),
                treatAsChar: treatAsChar, textWrap: textWrap, margins: margins,
                horizontalAlignment: alignment
            ))
        }

        private func lines(_ count: Int) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try HwpSynthetic.textParagraph("줄 \($0)") }
        }

        // MARK: 위와 아래

        func testTopCaptionSitsAboveTheTable() async throws {
            let plain = try await Support.pages([host(nil)])
            let reference = try XCTUnwrap(Support.placed(on: plain[0]).first).frame
            let (table, caption) = try await Support.single([host(Support.caption(.top))])

            expect(caption.text) == "표 1"
            expect(caption.frame).to(beCloseTo(CGRect(
                x: reference.minX, y: reference.minY, width: 200, height: caption.frame.height
            ), within: 0.01))
            // 캡션 자리는 글 높이 + 간격이고, 표 자신의 크기는 그대로다.
            expect(table.frame).to(beCloseTo(
                reference.offsetBy(dx: 0, dy: caption.frame.height + 8), within: 0.01
            ))
        }

        func testBottomCaptionSitsBelowTheTableAndPushesTheText() async throws {
            func following(_ caption: CoreHwp.HwpCaption?) async throws -> CGFloat {
                let pages = try await Support.pages([
                    host(caption), try HwpSynthetic.textParagraph("다음 문단"),
                ])
                let block = pages[0].blocks.first { $0.attributedString?.string == "다음 문단" }
                return try XCTUnwrap(block).frame.minY
            }
            let (table, caption) = try await Support.single([host(Support.caption(.bottom))])
            expect(caption.frame.minY).to(beCloseTo(table.frame.maxY + 8, within: 0.01))
            expect(caption.frame.minX).to(beCloseTo(table.frame.minX, within: 0.01))

            let moved = try await following(Support.caption(.bottom)) - following(nil)
            expect(moved).to(beCloseTo(caption.frame.height + 8, within: 0.01))
        }

        func testCaptionIncludingMarginSpansTheOuterBox() async throws {
            for direction in [Support.Direction.top, .bottom] {
                let (table, caption) = try await Support.single([host(
                    Support.caption(direction, includesMargin: true), margins: [1000, 2000, 0, 0]
                )])
                expect(caption.frame.minX).to(beCloseTo(table.frame.minX - 10, within: 0.01))
                expect(caption.frame.width).to(beCloseTo(230, within: 0.01))
            }
        }

        // MARK: 옆

        func testSideCaptionTakesItsWidthAndGap() async throws {
            let plain = try await Support.pages([host(nil)])
            let reference = try XCTUnwrap(Support.placed(on: plain[0]).first).frame

            let left = try await Support.single([host(Support.caption(.left))])
            expect(left.caption.frame).to(beCloseTo(CGRect(
                x: reference.minX, y: reference.minY, width: 50, height: left.caption.frame.height
            ), within: 0.01))
            expect(left.table.frame).to(beCloseTo(reference.offsetBy(dx: 58, dy: 0), within: 0.01))

            let right = try await Support.single([host(Support.caption(.right))])
            expect(right.table.frame).to(beCloseTo(reference, within: 0.01))
            expect(right.caption.frame.minX).to(beCloseTo(reference.maxX + 8, within: 0.01))
        }

        /// 정렬하는 상자에는 옆 캡션의 자리도 든다.
        func testAlignmentCountsTheSideCaption() async throws {
            for (direction, shift) in [(Support.Direction.left, 58.0), (.right, 0)] {
                let (table, _) = try await Support.single([
                    host(Support.caption(direction), alignment: .bottomOrRight),
                ])
                let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
                expect(table.frame.minX)
                    .to(beCloseTo(content.maxX - 258 + shift, within: 0.01))
            }
        }

        func testSideCaptionFollowsItsVerticalAlignment() async throws {
            for (alignment, share) in [
                (CoreHwp.HwpListHeaderVerticalAlignment.top, 0.0), (.center, 0.5), (.bottom, 1),
            ] {
                let (table, caption) = try await Support.single([
                    host(Support.caption(.left, verticalAlignment: alignment), rows: 4),
                ])
                let slack = table.frame.height - caption.frame.height
                expect(slack) > 0
                expect(caption.frame.minY)
                    .to(beCloseTo(table.frame.minY + slack * share, within: 0.01))
            }
        }

        /// 표보다 긴 옆 캡션은 위에 맞추고 넘친 줄을 그리지 않는다. 표의 자리도 높아지지 않는다.
        func testSideCaptionTallerThanTheTableIsCut() async throws {
            let (table, caption) = try await Support.single([host(
                Support.caption(.left, paragraphs: lines(6), verticalAlignment: .bottom), rows: 2
            )])
            expect(caption.frame.minY).to(beCloseTo(table.frame.minY, within: 0.01))
            expect(caption.frame.maxY) <= table.frame.maxY + 0.5
            expect(caption.text).to(beginWith("줄 0/줄 1"))
            expect(caption.text).toNot(contain("줄 5"))
        }

        /// 표가 한 줄보다 낮아도 캡션의 첫 줄은 남는다.
        func testSideCaptionKeepsItsFirstLine() async throws {
            var table = try Support.table(
                caption: Support.caption(.right, paragraphs: lines(2)), cell: []
            )
            table.cellArray[0].header.cellProperty?.height = 100
            let (_, caption) = try await Support.single([
                Support.host(HwpSynthetic.placed(table, treatAsChar: false)),
            ])
            expect(caption.text) == "줄 0"
        }

        // MARK: 놓는 방식

        /// 글자처럼 취급한 표의 줄은 캡션까지 담는다.
        func testInlineTableLineHoldsTheCaption() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                let (table, caption) = try await Support.single([
                    host(Support.caption(direction), treatAsChar: true),
                ])
                let pages = try await Support.pages([
                    host(Support.caption(direction), treatAsChar: true),
                    try HwpSynthetic.textParagraph("다음 문단"),
                ])
                let next = try XCTUnwrap(
                    pages[0].blocks.first { $0.attributedString?.string == "다음 문단" }
                )
                let box = table.frame.union(caption.frame)
                expect(next.frame.minY).to(
                    beGreaterThanOrEqualTo(box.maxY - 0.01), description: "\(direction)"
                )
                let line = try XCTUnwrap(pages[0].blocks.first {
                    $0.attributedString?.string.contains("뒤") == true
                })
                expect(line.frame.minY).to(
                    beLessThanOrEqualTo(box.minY + 0.01), description: "\(direction)"
                )
            }
        }

        func testInlineTableWithSideCaptionPushesTheTextAfterIt() async throws {
            func trailing(_ caption: CoreHwp.HwpCaption?) async throws -> CGFloat {
                let pages = try await Support.pages([host(caption, treatAsChar: true)])
                let geometry = HwpSelectionGeometry(document: HwpDocument(
                    pages: pages, metadata: HwpDocumentMetadata(pageCount: pages.count),
                    unsupportedElements: []
                ))
                let units = geometry.units(forPage: 0)
                let ordinal = try XCTUnwrap(units.firstIndex {
                    $0.attributedString.string.hasSuffix("뒤")
                })
                let unit = units[ordinal]
                let end = HwpTextPosition(
                    pageIndex: 0, blockIndex: unit.blockIndex, unitIndex: unit.unitIndex,
                    characterOffset: unit.attributedString.length
                )
                return try XCTUnwrap(geometry.caretRect(at: end, affinity: .upstream)).minX
            }
            let plain = try await trailing(nil)
            for direction in [Support.Direction.left, .right] {
                let moved = try await trailing(Support.caption(direction)) - plain
                expect(moved).to(beCloseTo(58, within: 0.01))
            }
        }

        /// 글상자의 줄도 옆 캡션의 폭까지 비운다 — 한글 12.30처럼 캡션 옆에 자리가 없으면 뒤 글이 다음 줄로 간다.
        func testTextboxLineHoldsTheSideCaption() async throws {
            for (width, direction, lines) in [
                (UInt32(26000), Support.Direction?.none, 1), (26000, .left, 2), (26000, .right, 2),
                (30000, .left, 1), (30000, .right, 1),
            ] {
                // 글상자의 줄은 표의 저장된 크기를 비운다.
                var table = HwpSynthetic.placed(
                    try Support.table(caption: direction.map { Support.caption($0) })
                )
                table.commonCtrlProperty.width = 20000
                table.commonCtrlProperty.height = 2000
                let blocks = try await Support.pages([boxed(Support.host(table), width: width)]).flatMap(\.blocks)
                let counts = blocks.compactMap { block -> Int? in
                    guard case let .textbox(textbox) = block.payload else { return nil }
                    return textbox.paragraphs.first { Support.text(of: $0) == "뒤" }?.frame.lines.count
                }
                expect(counts).to(equal([lines]), description: "\(width) \(String(describing: direction))")
            }
        }

        /// 글상자에서는 표를 조판해 크기를 재지 않는다 — 글상자와 표가 거듭 중첩되면 겹마다 몇 배씩 느려진다.
        func testNestedTextboxesWithUnsizedTablesStayFast() async throws {
            var paragraph = try HwpSynthetic.textParagraph("속")
            for _ in 0 ..< 12 {
                let table = HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.right), cell: [paragraph])
                )
                expect(table.commonCtrlProperty.height) == 0
                paragraph = try boxed(Support.host(table), width: 30000)
            }
            let start = Date()
            _ = try await Support.pages([paragraph])
            expect(Date().timeIntervalSince(start)) < 5
        }

        private func boxed(_ content: CoreHwp.HwpParagraph, width: UInt32) throws -> CoreHwp.HwpParagraph {
            var box = try HwpSynthetic.inlineTextboxObject(width: width, height: 8000, text: "")
            box.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [content]
            var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            paragraph.ctrlHeaderArray = [.genShapeObject(box)]
            return paragraph
        }

        /// 떠 있는 표는 캡션과 함께 한 겹으로 그려진다.
        func testFloatingTableKeepsItsCaptionOnTheSamePlane() async throws {
            for (wrap, plane) in [
                (CoreHwp.HwpCommonCtrlTextWrap.behindText, HwpBlockPaintPlane.behind),
                (.inFrontOfText, .front),
            ] {
                let pages = try await Support.pages([
                    host(Support.caption(.top), textWrap: wrap),
                ])
                let blocks = pages[0].blocks.filter { [.table, .textbox].contains($0.kind) }
                expect(blocks.map(\.kind)) == [.textbox, .table]
                expect(blocks.map(\.paintPlane)) == [plane, plane]
                expect(blocks[1].frame.minY).to(beCloseTo(blocks[0].frame.maxY + 8, within: 0.01))
            }
        }

        /// 블록 순서가 곧 복사와 낭독의 순서다.
        func testCaptionBlockFollowsTheReadingOrder() async throws {
            for (direction, kinds) in [
                (Support.Direction.top, [HwpBlockKind.textbox, .table]),
                (.left, [.textbox, .table]), (.bottom, [.table, .textbox]),
                (.right, [.table, .textbox]),
            ] {
                let pages = try await Support.pages([host(Support.caption(direction))])
                expect(Support.placed(on: pages[0]).map(\.kind)) == kinds
            }
        }

        // MARK: 컨테이너 안

        func testNestedTableCaptionStaysInsideTheCell() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                let inner = HwpSynthetic.placed(
                    try Support.table(text: "안", caption: Support.caption(direction))
                )
                let outer = HwpSynthetic.placed(
                    try Support.table(caption: nil, cell: [Support.host(inner)]), treatAsChar: false
                )
                let pages = try await Support.pages([Support.host(outer)])
                let block = pages[0].blocks.first { $0.kind == .table }
                guard case let .table(frame) = block?.payload else { return fail("no table") }
                let cell = try XCTUnwrap(frame.rows.first?.cells.first)
                let nested = try XCTUnwrap(cell.nestedTables.first)
                let caption = try XCTUnwrap(nested.caption)
                expect(caption.textbox.paragraphs.map(Support.text)) == ["표 2"]
                expect(cell.textboxes).to(beEmpty())
                expect(cell.cellFrame.maxY) >= max(nested.rect.maxY, caption.rect.maxY) - 0.01
                switch direction {
                case .top: expect(caption.rect.maxY + 8)
                    .to(beCloseTo(nested.rect.minY, within: 0.01))
                case .bottom: expect(caption.rect.minY - 8)
                    .to(beCloseTo(nested.rect.maxY, within: 0.01))
                case .left: expect(caption.rect.maxX + 8)
                    .to(beCloseTo(nested.rect.minX, within: 0.01))
                case .right: expect(caption.rect.minX - 8)
                    .to(beCloseTo(nested.rect.maxX, within: 0.01))
                }
            }
        }

        func testTableInAFootnoteCarriesItsCaption() async throws {
            let note = try XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: [
                Support.host(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.bottom))
                ), suffix: "각주"),
            ]))
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "본문", suffix: "")
            host.ctrlHeaderArray = [note]
            let pages = try await Support.pages([host])
            let footnote = pages[0].blocks.first { $0.kind == .footnote }
            guard case let .footnote(block) = footnote?.payload else { return fail("no footnote") }
            let table = try XCTUnwrap(block.nestedTables.first)
            let caption = try XCTUnwrap(table.caption)
            expect(caption.textbox.paragraphs.map(Support.text)) == ["표 1"]
            expect(caption.rect.minY).to(beCloseTo(table.rect.maxY + 8, within: 0.01))
        }

        /// 캡션 안의 표는 캡션이 아니라 흐름이 그린다 — 내용을 잃지 않는다.
        func testTableInsideACaptionIsStillDrawn() async throws {
            let inner = HwpSynthetic.placed(
                try Support.table(text: "캡션 속", caption: nil), treatAsChar: false
            )
            let pages = try await Support.pages([
                host(Support.caption(.bottom, paragraphs: [Support.host(inner)])),
            ])
            expect(Support.placed(on: pages[0]).filter { $0.kind == .table }.map(\.text))
                == ["칸 0", "캡션 속 0"]
        }

        // MARK: 각주

        /// 한글은 캡션 속 각주를 쪽에 싣지 않고 번호도 매기지 않는다.
        func testFootnotesInACaptionAreNeitherShownNorCounted() async throws {
            func noted(_ text: String) throws -> CoreHwp.HwpParagraph {
                var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: text, suffix: "")
                paragraph.ctrlHeaderArray = [try XCTUnwrap(HwpSynthetic.noteControl(
                    .footnote, paragraphs: [HwpSynthetic.noteParagraph(
                        " \(text) 각주", autoNumber: HwpSynthetic.autoNumberControl(kind: 1)
                    )]
                ))]
                return paragraph
            }
            let table = try Support.table(
                caption: Support.caption(.top, paragraphs: [noted("캡션")]), cell: [noted("칸")]
            )
            let pages = try await Support.pages([
                Support.host(HwpSynthetic.placed(table, treatAsChar: false)), noted("본문"),
            ])
            let notes = pages[0].blocks.compactMap { block -> String? in
                guard case let .footnote(note) = block.payload else { return nil }
                return note.paragraphs.map(Support.text).joined()
            }
            expect(notes) == ["1) 칸 각주", "2) 본문 각주"]
        }

        // MARK: 탐색 목록

        func testBookmarkInACaptionIsListed() async throws {
            var bookmarked = try HwpSynthetic.textParagraph("캡션")
            bookmarked.ctrlHeaderArray = [HwpSynthetic.bookmarkControl("표 자리")]
            let paginator = HwpPaginator(
                sections: [Support.section([
                    try host(Support.caption(.bottom, paragraphs: [bookmarked])),
                ])],
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            _ = try await paginator.totalPages()
            let outline = await paginator.outline()
            expect(outline.map(\.title)) == ["표 자리"]
        }

        /// 위·아래 캡션은 칸처럼 자리를 쓰는 떠 있는 개체의 아래까지 자리를 비운다. 글 앞뒤의 개체와 옆 캡션은 그러지 않는다.
        func testTopAndBottomCaptionsHoldAFloatingObject() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .square, .inFrontOfText] {
                for direction in [Support.Direction.top, .bottom, .right] {
                    var paragraph = try HwpSynthetic.textParagraph("설명")
                    paragraph.ctrlHeaderArray = [.genShapeObject(HwpSynthetic.floatingShapeObject(
                        width: 4000, height: 6000, textWrap: wrap
                    ))]
                    let table = try Support.table(caption: Support.caption(direction, paragraphs: [paragraph]))
                    let pages = try await Support.pages([
                        Support.host(HwpSynthetic.placed(table, treatAsChar: false)), HwpSynthetic.textParagraph("다음"),
                    ])
                    let page = try XCTUnwrap(pages.first)
                    let drawn = try XCTUnwrap(page.blocks.first { $0.kind == .table }).frame
                    let next = try XCTUnwrap(page.blocks.first { $0.attributedString?.string == "다음" }).frame
                    let caption = try XCTUnwrap(page.blocks.first { $0.kind == .textbox })
                    guard case let .textbox(textbox) = caption.payload else { return fail("no caption") }
                    let object = try XCTUnwrap(textbox.shapes.first).rect.offsetBy(dx: 0, dy: caption.frame.minY)
                    let below = direction == .top ? drawn.minY : next.minY
                    let isHeld = wrap != .inFrontOfText && direction != .right
                    expect(below >= object.maxY - 0.01)
                        .to(equal(isHeld), description: "\(wrap) \(direction) \(below) \(object)")
                }
            }
        }
    }
#endif
