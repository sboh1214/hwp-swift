import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 표 셀과 각주 안에 놓인 표의 캡션.
    final class HwpNestedCaptionTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private func captioned(
            _ direction: Support.Direction, text: String = "안", treatAsChar: Bool = true
        ) throws -> CoreHwp.HwpParagraph {
            Support.host(HwpSynthetic.placed(
                try Support.table(
                    text: text,
                    caption: Support.caption(direction, paragraphs: [
                        Support.numbered("\(text) 캡션 "),
                    ])
                ),
                treatAsChar: treatAsChar
            ), suffix: "")
        }

        /// `cell`을 담은 한 칸짜리 표.
        private func outer(_ cell: [CoreHwp.HwpParagraph]) throws -> CoreHwp.HwpParagraph {
            Support.host(HwpSynthetic.placed(
                try Support.table(caption: nil, cell: cell), treatAsChar: false
            ))
        }

        private func note(_ paragraphs: [CoreHwp.HwpParagraph]) throws -> CoreHwp.HwpParagraph {
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "본문", suffix: "")
            host.ctrlHeaderArray = [try XCTUnwrap(
                HwpSynthetic.noteControl(.footnote, paragraphs: paragraphs)
            )]
            return host
        }

        private func firstPage(_ host: CoreHwp.HwpParagraph) async throws -> HwpPage {
            let pages = try await Support.pages([host])
            return try XCTUnwrap(pages.first)
        }

        /// 블록 안의 글을 순회 순서대로 모은다.
        private func texts(in block: AnyHwpBlock) -> [String] {
            var texts: [String] = []
            HwpBlockContentWalker.walkText(block: block) { attributed, _, _ in
                let text = attributed.string.replacingOccurrences(of: "\u{FFFC}", with: "")
                if !text.isEmpty {
                    texts.append(text)
                }
            }
            return texts
        }

        /// 한글의 캡션에는 바탕이 없다 — 칸의 색과 아래 글자가 비친다.
        func testCaptionPaintsNoBackground() async throws {
            let hosts = try [
                Support.host(Support.table(caption: Support.caption(.top))),
                outer([captioned(.top)]), note([captioned(.bottom)]),
            ]
            for host in hosts {
                let page = try await firstPage(host)
                let commands = HwpPaintListBuilder(fontResolver: .testDeterministic)
                    .build(for: page).commands
                for case let .fillRect(_, color) in commands {
                    expect(color) != .hwpWhite
                }
            }
        }

        /// 복사·검색·낭독은 캡션이 놓인 쪽을 따라 표마다 읽는다.
        func testEachCaptionIsReadNextToItsTable() async throws {
            for (direction, expected) in [
                (Support.Direction.top, ["가 캡션 ", "가 0", "나 캡션 ", "나 0"]),
                (.left, ["가 캡션 ", "가 0", "나 캡션 ", "나 0"]),
                (.bottom, ["가 0", "가 캡션 ", "나 0", "나 캡션 "]),
                (.right, ["가 0", "가 캡션 ", "나 0", "나 캡션 "]),
            ] {
                let tables = try [captioned(direction, text: "가"), captioned(direction, text: "나")]
                for host in try [outer(tables), note([Support.joined(tables)])] {
                    let page = try await firstPage(host)
                    let block = try XCTUnwrap(page.blocks.first {
                        [.table, .footnote].contains($0.kind)
                    })
                    let read = texts(in: block).map { $0.filter { !$0.isNumber || $0 == "0" } }
                    expect(read).to(equal(expected), description: "\(direction) \(block.kind)")
                }
            }
        }

        /// 바탕이 없는 캡션은 글이 없는 곳에서 밑에 놓인 것을 가리지 않는다. 보통 글상자는 가린다.
        func testCaptionDoesNotCoverWhatIsBehindIt() async throws {
            let page = try await firstPage(outer([captioned(.top)]))
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
            guard case let .table(frame) = block.payload else { return fail("no table") }
            let nested = try XCTUnwrap(frame.rows[0].cells[0].nestedTables.first)
            let caption = try XCTUnwrap(nested.caption)
            let center = CGPoint(x: caption.rect.midX, y: caption.rect.midY)
            func occludes(_ textbox: HwpTextboxFrame) -> Bool {
                HwpBlockContentWalker.ContentLayer.textbox(HwpCellTextbox(
                    rect: caption.rect, textbox: textbox, paintsBehindText: false, zOrder: 0,
                    sourceOrder: 0, controlInstanceId: 0, controlIndex: 0, paragraphId: 0
                )).occludes(center)
            }
            expect(occludes(caption.textbox)) == false
            expect(occludes(caption.textbox.withParagraphs([]))) == false
            var filled = caption.textbox
            filled.hasBackground = true
            expect(occludes(filled)) == true
        }

        /// 캡션의 링크는 그 자리에서 눌린다.
        func testCaptionLinksAreEmittedAndHit() async throws {
            func linked(_ url: String, _ paragraph: CoreHwp.HwpParagraph) -> CoreHwp.HwpParagraph {
                var link = CoreHwp.HwpHyperlink()
                link.url = url
                var paragraph = paragraph
                paragraph.ctrlHeaderArray = (paragraph.ctrlHeaderArray ?? []) + [.hyperLink(link)]
                return paragraph
            }
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                let inner = Support.host(HwpSynthetic.placed(try Support.table(
                    caption: Support.caption(direction, paragraphs: [
                        linked("https://example.com/caption", HwpSynthetic.textParagraph("캡션")),
                    ])
                )), suffix: "")
                for host in try [outer([inner]), note([inner])] {
                    let page = try await firstPage(host)
                    let rects = HwpPaintListBuilder(fontResolver: .testDeterministic)
                        .build(for: page).commands.compactMap { command -> CGRect? in
                            guard case let .hyperlink(rect, "https://example.com/caption") = command
                            else { return nil }
                            return rect
                        }
                    expect(rects.count).to(equal(1), description: "\(direction)")
                    let rect = try XCTUnwrap(rects.first)
                    let hit = HwpHitTester().hit(page: page, point: CGPoint(x: rect.midX, y: rect.midY))
                    guard case let .hyperlink(url, _) = hit else {
                        fail("\(direction): \(String(describing: hit))")
                        continue
                    }
                    expect(url) == "https://example.com/caption"
                }
            }
        }

        /// 캡션 있는 표와 한 칸에 든 글 뒤로 놓인 표는 뒤 글보다 먼저 그리고, 겹친 자리의 링크는 글의 것이
        /// 눌린다.
        func testTableBehindTextStaysBehindTheFollowingText() async throws {
            let captioned = HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top)), treatAsChar: false
            )
            let behind = HwpSynthetic.placed(
                try Support.table(caption: nil, cell: (0 ..< 8).map { _ in
                    try Support.linked(link: "뒤로 놓인 표", url: "https://example.com/behind")
                }), treatAsChar: false, textWrap: .behindText
            )
            for tables in [[captioned, behind], [behind, captioned]] {
                let page = try await firstPage(Support.host(HwpSynthetic.placed(
                    try Support.table(caption: nil, cell: [
                        Support.host(tables[0], tables[1]), Support.linked(link: "따라오는 글"),
                    ]), treatAsChar: false
                )))
                let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
                guard case let .table(frame) = block.payload else { return fail("no table") }
                var texts: [String] = []
                HwpBlockContentWalker.walkListedTable(
                    frame, origin: .zero,
                    onParagraphText: { text, _, _, _ in texts.append(text.string) }
                )
                let last = try XCTUnwrap(texts.lastIndex { $0.contains("뒤로") })
                expect(texts.firstIndex { $0.contains("따라오는") }).to(beGreaterThan(last))
                let rect = try XCTUnwrap(Support.linkRects(on: page).first)
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: rect.midX, y: rect.midY))
                guard case .hyperlink("https://example.com/link", _) = hit else {
                    fail(String(describing: hit))
                    continue
                }
            }
        }

        /// 글 앞에 놓인 표의 캡션도 글이 없는 곳에서는 밑의 본문 링크를 가리지 않는다.
        func testBodyLinkUnderAPageCaptionIsHit() async throws {
            var host = try Support.linked(link: String(repeating: "링크 ", count: 8))
            host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
            host.ctrlHeaderArray?.append(.table(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(
                    .top, paragraphs: [HwpSynthetic.textParagraph("위")]
                )),
                treatAsChar: false, textWrap: .inFrontOfText
            )))
            let page = try await firstPage(host)
            let link = try XCTUnwrap(Support.linkRects(on: page).first)
            let caption = try XCTUnwrap(page.blocks.first { $0.kind == .textbox }).frame
            let shared = link.intersection(caption)
            expect(shared.width) > 100
            func url(atX x: CGFloat) -> String? {
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: x, y: shared.midY))
                guard case let .hyperlink(url, _) = hit else { return nil }
                return url
            }
            expect(url(atX: shared.minX + 60)) == "https://example.com/link"
            expect(url(atX: shared.minX + 5)).to(beNil())
        }

        /// 캡션 밖으로 넘친 개체도 칠한 자리에서는 밑의 본문 링크를 가린다. 칠하지 않은 자리는 비친다.
        func testObjectOutsideTheCaptionCoversTheBodyLink() async throws {
            let picture = HwpSynthetic.inlinePictureObject(width: 26000, height: 1000, binItemId: 1)
            var caption = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            caption.ctrlHeaderArray = [.genShapeObject(picture)]
            var host = try Support.linked(link: String(repeating: "링크 ", count: 20))
            host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
            host.ctrlHeaderArray?.append(.table(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top, paragraphs: [caption])),
                treatAsChar: false, textWrap: .inFrontOfText
            )))
            let page = try await firstPage(host)
            let link = try XCTUnwrap(Support.linkRects(on: page).first)
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .textbox })
            guard case let .textbox(textbox) = block.payload else { return fail("no caption") }
            let image = try XCTUnwrap(textbox.images.first).rect
                .offsetBy(dx: block.frame.minX, dy: block.frame.minY)
            expect(image.maxX) > block.frame.maxX + 40
            expect(link.maxX) > image.maxX + 20
            func url(atX x: CGFloat) -> String? {
                let point = CGPoint(x: x, y: link.intersection(image).midY)
                guard case let .hyperlink(url, _) = HwpHitTester().hit(page: page, point: point)
                else { return nil }
                return url
            }
            expect(url(atX: block.frame.maxX - 5)).to(beNil())
            expect(url(atX: block.frame.maxX + 20)).to(beNil())
            expect(url(atX: image.maxX + 10)) == "https://example.com/link"
        }

        /// 안쪽 표의 캡션에 든 그림이 바깥 표 밖으로 나가도 그 뒤 링크를 가린다.
        func testObjectInANestedCaptionCoversTheBodyLink() async throws {
            let picture = HwpSynthetic.inlinePictureObject(width: 26000, height: 1000, binItemId: 1)
            var caption = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            caption.ctrlHeaderArray = [.genShapeObject(picture)]
            var host = try Support.linked(link: String(repeating: "링크 ", count: 200))
            host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
            let nested = HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top, paragraphs: [caption])),
                treatAsChar: false
            )
            host.ctrlHeaderArray?.append(.table(HwpSynthetic.placed(
                try Support.table(caption: nil, cell: [Support.host(nested)]),
                treatAsChar: false, textWrap: .inFrontOfText
            )))
            let page = try await firstPage(host)
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
            guard case let .table(frame) = block.payload else { return fail("no table") }
            let box = try XCTUnwrap(frame.rows[0].cells[0].nestedTables.first?.caption)
            let image = try XCTUnwrap(box.textbox.images.first).rect
                .offsetBy(dx: block.frame.minX + box.rect.minX, dy: block.frame.minY + box.rect.minY)
            expect(image.maxX) > block.frame.maxX + 40
            func url(atX x: CGFloat) -> String? {
                let point = CGPoint(x: x, y: image.midY)
                guard case let .hyperlink(url, _) = HwpHitTester().hit(page: page, point: point)
                else { return nil }
                return url
            }
            expect(url(atX: block.frame.maxX + 20)).to(beNil())
            expect(url(atX: image.maxX + 10)) == "https://example.com/link"
        }

        /// 캡션 자리를 눌러도 바깥 셀에 캐럿이 서지 않는다.
        func testCaretDoesNotEnterANestedCaption() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([try outer([captioned(direction)])])],
                    index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .table })
                guard case let .table(frame) = block.payload else { return fail("no table") }
                let nested = try XCTUnwrap(frame.rows[0].cells[0].nestedTables.first)
                let caption = try XCTUnwrap(nested.caption).rect
                    .offsetBy(dx: block.frame.minX, dy: block.frame.minY)
                expect(laid.locator.caret(
                    at: CGPoint(x: caption.midX, y: caption.midY), pageIndex: 0
                )).to(beNil(), description: "\(direction)")
            }
        }

        /// 반복 제목 행의 캡션은 첫 조각의 것과 같은 글이라 검색·복사에서 한 번만 센다.
        func testCaptionInARepeatedHeaderRowIsMarkedAsAClone() async throws {
            let table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: Array(repeating: 2000, count: 60),
                property: 2 | 1 << 2, headerRowCount: 1,
                cellParagraphs: try [[[captioned(.top)]]]
                    + (1 ..< 60).map { [[try HwpSynthetic.textParagraph("칸 \($0)")]] }
            ), treatAsChar: false)
            let pages = try await Support.pages([Support.host(table)])
            expect(pages.count) >= 2
            for (index, page) in pages.enumerated() {
                let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
                guard case let .table(frame) = block.payload else { return fail("no table") }
                let nested = try XCTUnwrap(frame.rows[0].cells[0].nestedTables.first)
                let caption = try XCTUnwrap(nested.caption?.textbox.paragraphs.first)
                expect(HwpSelectionGeometry.isRepeatedHeaderClone(caption.attributedString))
                    .to(equal(index > 0), description: "\(index)")
            }
        }

        /// 셀이 쪽에서 나뉘어도 캡션은 표와 같은 쪽에 있고, 둘 다 쪽 안에 있다.
        func testCaptionStaysWithItsTableWhenTheCellIsSplit() async throws {
            let content = HwpFlowTableHorizontalPlacementTests.geometry.contentFrame
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                var splitPages: Set<Int> = []
                for leading in 30 ... 60 {
                    let lines = try (0 ..< leading).map { try HwpSynthetic.textParagraph("줄 \($0)") }
                    let trailing = try (0 ..< 60).map { try HwpSynthetic.textParagraph("뒤 \($0)") }
                    let pages = try await Support.pages(
                        [outer(lines + [captioned(direction)] + trailing)]
                    )
                    for (index, page) in pages.enumerated() {
                        for block in page.blocks where block.kind == .table {
                            guard case let .table(frame) = block.payload else { continue }
                            for nested in frame.rows.flatMap(\.cells).flatMap(\.nestedTables) {
                                expect(nested.boxRect.maxY + block.frame.minY).to(
                                    beLessThanOrEqualTo(content.maxY + 0.01),
                                    description: "\(direction) \(leading) \(index)"
                                )
                            }
                            let read = texts(in: block)
                            let hasTable = read.contains("안 0")
                            expect(read.contains { $0.hasPrefix("안 캡션") })
                                .to(equal(hasTable), description: "\(direction) \(leading) \(index)")
                            if hasTable {
                                splitPages.insert(index)
                            }
                            HwpBlockContentWalker.walkText(block: block) { text, rect, _ in
                                guard text.string.hasPrefix("안 캡션") else { return }
                                expect(rect.minY).to(
                                    beGreaterThanOrEqualTo(content.minY - 0.01),
                                    description: "\(direction) \(leading)"
                                )
                            }
                        }
                    }
                }
                expect(splitPages.count) == 2
            }
        }
    }
#endif
