import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션보다 넓은 그림이 캡션 밖으로 나간 자리를 눌렀을 때.
    final class HwpCaptionHitTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 폭 260pt 그림 하나가 든 캡션이 위에 있는 표. 캡션의 폭은 표의 폭이다.
        private func table(cellWidth: UInt32) throws -> CoreHwp.HwpTable {
            var caption = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            caption.ctrlHeaderArray = [.genShapeObject(
                HwpSynthetic.inlinePictureObject(width: 26000, height: 2000, binItemId: 1)
            )]
            var table = HwpSynthetic.table(
                cellWidth: cellWidth, rowHeights: [2000],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("안쪽")]]]
            )
            table.caption = Support.caption(.top, paragraphs: [caption])
            return table
        }

        /// 캡션 있는 표를 `column`번째 칸에 담은 두 칸짜리 표 (칸의 폭은 200pt).
        private func host(column: Int) throws -> CoreHwp.HwpParagraph {
            var cells = [[try HwpSynthetic.textParagraph("옆")], [try HwpSynthetic.textParagraph("옆")]]
            cells[column] = [Support.host(
                HwpSynthetic.placed(try table(cellWidth: 5000), treatAsChar: false), suffix: ""
            )]
            return Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [2000], cellParagraphs: [cells]
            ), treatAsChar: false))
        }

        /// 표 블록과, 그 안쪽 표의 캡션에 든 그림의 자리 (쪽 좌표).
        private func placed(
            on page: HwpPage, column: Int
        ) throws -> (block: AnyHwpBlock, cells: [CGRect], image: CGRect) {
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
            guard case let .table(frame) = block.payload else {
                throw XCTSkip("no table")
            }
            let origin = block.frame.origin
            let cells = frame.rows[0].cells
            let caption = try XCTUnwrap(cells[column].nestedTables.first?.caption)
            let image = try XCTUnwrap(caption.textbox.images.first).rect
                .offsetBy(dx: caption.rect.minX, dy: caption.rect.minY)
            return (
                block, cells.map { $0.cellFrame.offsetBy(dx: origin.x, dy: origin.y) },
                image.offsetBy(dx: origin.x, dy: origin.y)
            )
        }

        /// 옆 칸 위나 바깥 표 밖으로 나간 그림을 누르면 그 캡션이 든 칸이 답이다.
        func testObjectOutsideItsCellBelongsToThatCell() async throws {
            for column in 0 ... 1 {
                let pages = try await Support.pages([host(column: column)])
                let page = try XCTUnwrap(pages.first)
                let placed = try placed(on: page, column: column)
                let point = CGPoint(x: placed.image.maxX - 5, y: placed.image.midY)
                expect(placed.block.frame.contains(point)) == (column == 0)
                guard case let .table(_, row, col) = HwpHitTester().hit(page: page, point: point) else {
                    fail("column \(column)")
                    continue
                }
                expect([row, col]) == [0, column]
            }
        }

        /// 옆 칸을 덮은 그림을 누르면 가려진 칸에 캐럿이 서지 않는다.
        func testCaretDoesNotEnterTheCellUnderACaptionObject() async throws {
            let laid = try await EditorFixture.lay(
                sections: [Support.section([try host(column: 0)])],
                index: HwpIndex(from: CoreHwp.HwpFile())
            )
            let placed = try placed(on: laid.document.pages[0], column: 0)
            expect(placed.image.maxX) > placed.cells[1].minX + 40
            func cell(atX x: CGFloat) -> Int? {
                laid.locator.caret(at: CGPoint(x: x, y: placed.image.midY), pageIndex: 0)
                    .flatMap { laid.locator.editPosition(for: $0.position) }?.path.steps.last?.cell
            }
            expect(cell(atX: placed.image.maxX - 5)).to(beNil())
            expect(cell(atX: placed.image.maxX + 5)) == 1
        }

        /// 떠 있는 개체만 감싼 링크는 그 개체에서만 열린다. 캡션의 글로 번지지 않는다.
        func testLinkAroundAFloatingObjectDoesNotSpreadToTheCaption() async throws {
            var linked = try Support.linked("설명 글", link: "")
            linked.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 11), at: 5)
            linked.ctrlHeaderArray?.append(.genShapeObject(
                HwpSynthetic.floatingShapeObject(width: 800, height: 800, verticalOffset: 0)
            ))
            let pages = try await Support.pages([Support.host(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top, paragraphs: [linked])),
                treatAsChar: false
            ))])
            let page = try XCTUnwrap(pages.first)
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .textbox })
            guard case let .textbox(caption) = block.payload else { return fail("no caption") }
            let origin = block.frame.origin
            let shape = try XCTUnwrap(caption.shapes.first).rect.offsetBy(dx: origin.x, dy: origin.y)
            expect(Support.linkRects(on: page)) == [shape]
            func opensLink(_ point: CGPoint) -> Bool {
                guard case .hyperlink = HwpHitTester().hit(page: page, point: point) else { return false }
                return true
            }
            expect(opensLink(CGPoint(x: shape.midX, y: shape.midY))) == true
            expect(opensLink(CGPoint(x: shape.maxX + 10, y: shape.midY))) == false
        }

        /// 본문의 표를 감싼 링크는 캡션의 글자 위에서도, 글자 사이에서도 열린다. 캡션의 글에 링크가 따로 있으면
        /// 그 글은 그 링크다.
        func testLinkAroundATableOpensFromItsCaption() async throws {
            let url = "https://example.com/table"
            for (name, text) in [
                ("plain", try HwpSynthetic.textParagraph("가 나")), ("linked", try Support.linked("가 나 ", link: "다라")),
            ] {
                for (treatAsChar, wrap) in [
                    (true, CoreHwp.HwpCommonCtrlTextWrap.topAndBottom), (false, .topAndBottom), (false, .inFrontOfText),
                ] {
                    let table = HwpSynthetic.placed(try Support.table(
                        rows: 2, caption: Support.caption(.left, paragraphs: [text])
                    ), treatAsChar: treatAsChar, textWrap: wrap)
                    var host = try Support.linked("앞", link: "", url: url)
                    host.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 11), at: 2)
                    host.ctrlHeaderArray?.append(.table(table))
                    let pages = try await Support.pages([host])
                    let page = try XCTUnwrap(pages.first { $0.blocks.contains { $0.kind == .textbox } })
                    let rect = try captionRect(on: page)
                    let name = "\(name) \(treatAsChar) \(wrap)"
                    expect(Support.linkRects(on: page, url: url)).to(contain(rect), description: name)
                    for x in [CGFloat(5), 12, 18, rect.width - 1] {
                        let point = CGPoint(x: rect.minX + x, y: rect.minY + 5)
                        guard case .hyperlink(url, _)? = HwpHitTester().hit(page: page, point: point) else {
                            fail("\(name) \(x)")
                            continue
                        }
                    }
                    let inner = Support.linkRects(on: page)
                    expect(inner.isEmpty) == (text.ctrlHeaderArray == nil)
                    for link in inner {
                        let hit = HwpHitTester().hit(page: page, point: CGPoint(x: link.midX, y: link.midY))
                        guard case .hyperlink("https://example.com/link", _)? = hit else {
                            fail("\(name) \(link)")
                            continue
                        }
                    }
                }
            }
        }

        /// 글상자와 캡션 안에서 링크가 감싼 표는 본문 블록으로 놓인다. 그 캡션도 링크다.
        func testLinkAroundATableInATextboxOpensFromItsCaption() async throws {
            var host = try Support.linked("앞", link: "")
            host.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 11), at: 2)
            host.ctrlHeaderArray?.append(.table(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top, paragraphs: [HwpSynthetic.textParagraph("안")])),
                treatAsChar: false
            )))
            var box = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            var object = try HwpSynthetic.inlineTextboxObject(width: 30000, height: 10000, text: "")
            object.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [host]
            box.ctrlHeaderArray = [.genShapeObject(object)]
            let outer = HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top, paragraphs: [host])), treatAsChar: false
            )
            for (name, paragraph) in [("textbox", box), ("caption", Support.host(outer))] {
                let pages = try await Support.pages([paragraph])
                let page = try XCTUnwrap(pages.first)
                let caption = try XCTUnwrap(
                    Support.placed(on: page).first { $0.kind == .textbox && $0.text == "안" }, name
                ).frame
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: caption.minX + 5, y: caption.minY + 5))
                guard case .hyperlink("https://example.com/link", _)? = hit else {
                    fail("\(name) \(String(describing: hit))")
                    continue
                }
            }
        }

        /// 문단의 글이 없는 자리에 보이는 캡션을 누르면 캐럿이 서지 않는다. 글자는 그 위에 그려져 눌린다.
        func testCaretDoesNotEnterTheBlankOfAParagraphOverACaption() async throws {
            // 앞 칸에서 넘친 그림이 뒤 칸의 짧은 문단 뒤로 지난다.
            var host = try host(column: 0)
            guard case var .table(outer)? = host.ctrlHeaderArray?.first else { return fail("no table") }
            outer.cellArray[1].paragraphArray = try (0 ..< 4).map { _ in
                try HwpSynthetic.textParagraph("옆")
            }
            host.ctrlHeaderArray = [.table(outer)]
            // 같은 칸의 문단 뒤로 보낸 캡션.
            let behind = HwpSynthetic.placed(
                try table(cellWidth: 5000), treatAsChar: false, textWrap: .behindText
            )
            let texts = try (0 ..< 4).map { _ in try HwpSynthetic.textParagraph("글") }
            let cell = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 40000, rowHeights: [2000],
                cellParagraphs: [[[Support.host(behind, suffix: "글")] + texts]]
            ), treatAsChar: false))
            for (name, paragraphs) in [
                ("neighbor", [host]), ("behind", [cell]), ("body", [Support.host(behind, suffix: "글")] + texts),
            ] {
                let laid = try await EditorFixture.lay(
                    sections: [Support.section(paragraphs)], index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let page = laid.document.pages[0]
                let image = try captionImageRect(on: page)
                let line = try XCTUnwrap(textRects(on: page).first {
                    $0.minX >= image.minX - 1 && image.minY < $0.midY && $0.midY < image.maxY
                        && $0.maxX > image.minX + 60
                }, name)
                func caret(atX x: CGFloat) -> HwpEditorCaret? {
                    laid.locator.caret(at: CGPoint(x: x, y: line.midY), pageIndex: 0)
                }
                expect(caret(atX: line.minX + 4)).toNot(beNil(), description: name)
                expect(caret(atX: image.maxX - 20)).to(beNil(), description: name)
                expect(caret(atX: image.maxX + 5)).toNot(beNil(), description: name)
            }
        }

        /// 글 뒤로 보낸 캡션의 빈 자리와 문단의 빈 자리가 겹치면 아무 글자도 안 보이므로 캐럿이 서지 않는다.
        func testCaretDoesNotEnterTheBlankOfAParagraphOverABlankCaption() async throws {
            var table = try Support.table(caption: Support.caption(
                .top, paragraphs: [HwpSynthetic.textParagraph("위")]
            ))
            table = HwpSynthetic.placed(table, treatAsChar: false, textWrap: .behindText)
            let texts = try (0 ..< 4).map { _ in try HwpSynthetic.textParagraph("글") }
            let body = [Support.host(table, suffix: "글")] + texts
            let cell = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[body]]
            ), treatAsChar: false))
            for (name, paragraphs) in [("body", body), ("cell", [cell])] {
                let laid = try await EditorFixture.lay(
                    sections: [Support.section(paragraphs)], index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let page = laid.document.pages[0]
                let caption = try captionRect(on: page)
                let line = try XCTUnwrap(textRects(on: page).first {
                    caption.minY <= $0.minY + 0.01 && $0.minY + 3 < caption.maxY
                        && $0.maxX > caption.maxX + 20
                }, name)
                func caret(atX x: CGFloat) -> HwpEditorCaret? {
                    laid.locator.caret(at: CGPoint(x: x, y: line.minY + 3), pageIndex: 0)
                }
                expect(caret(atX: line.minX + 4)).toNot(beNil(), description: name)
                expect(caret(atX: caption.midX)).to(beNil(), description: name)
                expect(caret(atX: caption.maxX + 10)).toNot(beNil(), description: name)
            }
        }

        /// 캡션은 표를 담은 쪽이 그린다. 조판한 표 하나를 그대로 블록에 담으면 캡션이 그려지지 않으므로, 캡션의
        /// 링크가 블록의 링크를 막지 않는다.
        func testUndrawnCaptionDoesNotHideTheLinkOfTheBlock() throws {
            let table = try Support.table(caption: Support.caption(
                .top, paragraphs: [Support.linked(link: "링크")]
            ))
            let frame = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: HwpIndex(from: CoreHwp.HwpFile())
            ).get()
            let block = AnyHwpBlock(
                frame: frame.outerFrame.offsetBy(dx: 10, dy: 10), kind: .table,
                hyperlinkURL: "https://example.com/block", payload: .table(frame)
            )
            let page = HwpPage(
                size: CGSize(width: 500, height: 500),
                margins: HwpPageMargins(top: 0, left: 0, bottom: 0, right: 0),
                blocks: [block], pageNumber: 1
            )
            expect(Support.linkRects(on: page, url: "https://example.com/block")) == [block.frame]
            guard case let .hyperlink(url, _) = HwpHitTester().hit(
                page: page, point: CGPoint(x: block.frame.midX, y: block.frame.midY)
            ) else { return fail("no link") }
            expect(url) == "https://example.com/block"
        }

        /// 각주 밖으로 나간 옆 캡션을 누르면 본문에 캐럿이 서지 않는다.
        func testCaretDoesNotEnterTheBodyUnderACaptionOutsideItsNote() async throws {
            func table(_ paragraph: CoreHwp.HwpParagraph) throws -> CoreHwp.HwpTable {
                HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 42500, rowHeights: [4000], cellParagraphs: [[[paragraph]]]
                ), treatAsChar: false)
            }
            let caption = Support.caption(.right, paragraphs: [try HwpSynthetic.textParagraph("옆글")])
            var captioned = try table(HwpSynthetic.textParagraph("칸"))
            captioned.caption = caption
            for (name, note) in [
                ("note", captioned), ("cell", try table(Support.host(captioned, suffix: ""))),
            ] {
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([
                        try Support.noted("본문", note: [Support.host(note, suffix: "")]),
                    ])],
                    index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let block = try XCTUnwrap(
                    laid.document.pages[0].blocks.first { $0.kind == .footnote }, name
                )
                guard case let .footnote(footnote) = block.payload else { return fail(name) }
                let outer = try XCTUnwrap(footnote.nestedTables.first, name)
                let inner = outer.table.rows[0].cells[0].nestedTables.first?.caption
                    .map { $0.rect.offsetBy(dx: outer.rect.minX, dy: outer.rect.minY) }
                let rect = try XCTUnwrap(outer.caption?.rect ?? inner, name)
                    .offsetBy(dx: block.frame.minX, dy: block.frame.minY)
                expect(rect.minX).to(beGreaterThan(block.frame.maxX), description: name)
                for x in [rect.minX + 4, rect.maxX - 4] {
                    let point = CGPoint(x: x, y: rect.minY + 5)
                    expect(laid.locator.caret(at: point, pageIndex: 0))
                        .to(beNil(), description: "\(name) \(x - rect.minX)")
                }
            }
        }

        /// 첫 캡션의 첫 그림 (쪽 좌표).
        private func captionImageRect(on page: HwpPage) throws -> CGRect {
            let caption = try captionRect(on: page)
            let image = page.blocks.lazy.compactMap { block -> CGRect? in
                switch block.payload {
                case let .textbox(textbox): textbox.images.first?.rect
                case let .table(table):
                    table.rows.flatMap(\.cells).flatMap(\.nestedTables)
                        .compactMap(\.caption).first?.textbox.images.first?.rect
                default: nil
                }
            }.first
            return try XCTUnwrap(image).offsetBy(dx: caption.minX, dy: caption.minY)
        }

        /// 본문과, 본문에 놓인 표의 칸에 든 문단의 자리 (쪽 좌표).
        private func textRects(on page: HwpPage) -> [CGRect] {
            page.blocks.flatMap { block -> [CGRect] in
                switch block.payload {
                case let .table(table):
                    table.rows.flatMap(\.cells).flatMap(\.paragraphs).map {
                        $0.rect.offsetBy(dx: block.frame.minX, dy: block.frame.minY)
                    }
                case nil: [block.frame]
                default: []
                }
            }
        }

        /// 캡션의 빈 자리로 비치는 글은 그대로 누른다. 글자처럼 놓인 표의 캡션에는 비치는 글이 없다.
        func testCaretEntersTheTextSeenThroughACaption() async throws {
            var table = try Support.table(caption: Support.caption(
                .top, paragraphs: [HwpSynthetic.textParagraph("위")]
            ))
            table = HwpSynthetic.placed(table, treatAsChar: false, textWrap: .inFrontOfText)
            var inline = table
            inline.commonCtrlProperty.propertyInfo.treatAsChar = true
            let text = String(repeating: "본문 ", count: 200)
            var body = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: text)
            body.ctrlHeaderArray = [.table(table)]
            // 칸 안에서는 표가 뒤 문단 위에 놓인다.
            let cell = [Support.host(table, suffix: ""), try HwpSynthetic.textParagraph(text)]
            let nested = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[cell]]
            ), treatAsChar: false))
            for (name, paragraph, path) in [
                ("body", body, [Int]()), ("cell", nested, [1]), ("inline", Support.host(inline), nil),
            ] {
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([paragraph])], index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let caption = try captionRect(on: laid.document.pages[0])
                func caret(atX x: CGFloat) -> HwpEditPath? {
                    laid.locator.caret(at: CGPoint(x: x, y: caption.minY + 8), pageIndex: 0)
                        .flatMap { laid.locator.editPosition(for: $0.position) }?.path
                }
                expect(caret(atX: caption.minX + 4)).to(beNil(), description: name)
                let steps = caret(atX: caption.midX).map { $0.steps.map(\.paragraph) }
                expect(steps == path).to(beTrue(), description: "\(name) \(String(describing: steps))")
            }
        }

        /// 첫 캡션의 자리 (쪽 좌표).
        private func captionRect(on page: HwpPage) throws -> CGRect {
            for block in page.blocks {
                if case .textbox = block.payload {
                    return block.frame
                }
                if case let .table(table) = block.payload,
                   let caption = table.rows.flatMap(\.cells).flatMap(\.nestedTables)
                       .compactMap(\.caption).first
                {
                    return caption.rect.offsetBy(dx: block.frame.minX, dy: block.frame.minY)
                }
            }
            return try XCTUnwrap(nil)
        }

        /// 본문에 놓인 표의 캡션도 같다. 글 뒤로 보낸 표 위의 글은 그대로 눌린다.
        func testCaretDoesNotEnterTheBodyUnderACaptionObject() async throws {
            for (wrap, isCovered) in [
                (CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText, true), (.behindText, false),
            ] {
                var body = HwpSynthetic.paragraphWithInlineControl(
                    prefix: "", suffix: String(repeating: "본문 ", count: 200)
                )
                body.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try table(cellWidth: 5000), treatAsChar: false, textWrap: wrap
                ))]
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([body])], index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .textbox })
                guard case let .textbox(textbox) = block.payload else { return fail("no caption") }
                let image = try XCTUnwrap(textbox.images.first).rect
                    .offsetBy(dx: block.frame.minX, dy: block.frame.minY)
                expect(image.maxX) > block.frame.maxX + 100
                func caret(atX x: CGFloat) -> HwpEditorCaret? {
                    laid.locator.caret(at: CGPoint(x: x, y: image.midY), pageIndex: 0)
                }
                let covered = caret(atX: image.maxX - 20)
                expect(covered == nil).to(equal(isCovered), description: "\(wrap)")
                expect(caret(atX: image.maxX + 20)).toNot(beNil(), description: "\(wrap)")
            }
        }
    }
#endif
