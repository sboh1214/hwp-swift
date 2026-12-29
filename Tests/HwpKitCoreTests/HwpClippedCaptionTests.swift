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

        /// 남은 자리를 꼭 채우는 합친 칸이 있는 표를 나눌 때도 옆 캡션은 그 칸의 끝까지 보인다.
        func testCaptionShowsUpToTheMergedCellsOfTheFirstFragment() async throws {
            // 첫 줄 16pt 아래에 300pt가 남는 쪽
            let sectionDef = HwpSynthetic.sectionDef(pageHeight: 41520)
            for direction in [Support.Direction.left, .right] {
                for merges in [false, true] {
                    var table = HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 10000, rowHeights: [15000, 15000, 2000],
                        cellParagraphs: try (0 ..< 3).map { row in
                            try ["왼", "오"].map { [try HwpSynthetic.textParagraph("\($0)\(row)")] }
                        }
                    ), treatAsChar: false)
                    if merges {
                        table.cellArray[0].header.cellProperty?.rowSpan = 2
                        table.cellArray[0].header.cellProperty?.height = 30000
                        table.cellArray.remove(at: 2)
                    }
                    table.caption = Support.caption(direction, paragraphs: try lines(18))
                    let placed = try await Support.pages(
                        [Support.host(table)], sectionDef: sectionDef
                    ).map(Support.placed)
                    let name = "\(direction) \(merges)"
                    expect(placed.map { $0.filter { $0.kind == .table }.map(\.rowCount) })
                        .to(equal([[2], [1]]), description: name)
                    let caption = try XCTUnwrap(placed.first?.first { $0.kind == .textbox })
                    expect(caption.text.components(separatedBy: "/").count)
                        .to(equal(18), description: name)
                }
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
                        .left, paragraphs: [Support.bookmarked("보임"), Support.bookmarked("숨음")]
                    )
                ), treatAsChar: treatAsChar, textWrap: wrap)
                let name = "\(treatAsChar) \(wrap)"
                let placed = try await Support.single([Support.host(table)])
                expect(placed.caption.frame.maxY)
                    .to(beLessThanOrEqualTo(placed.table.frame.maxY + 0.01), description: name)
                expect(placed.caption.text).to(equal("보임"), description: name)
                let listed = try await Support.bookmarks([Support.host(table)])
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
                let listed = try await Support.bookmarks([host])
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

        /// 가려진 문단에 달렸어도 가려진 첫 줄보다 위에 떠 있는 개체는 남는다.
        func testFloatingObjectAboveTheCutIsKept() async throws {
            // 문단은 16pt씩이고 표는 20pt다.
            for (offset, isKept) in [(Int32(-3000), true), (-1200, false), (0, false)] {
                var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: "숨음", suffix: "")
                paragraph.ctrlHeaderArray = [.genShapeObject(
                    HwpSynthetic.floatingShapeObject(width: 800, height: 800, verticalOffset: offset)
                )]
                let pages = try await Support.pages([host(lines(2) + [paragraph])])
                let box = try captionBox(on: pages.first)
                expect(box.shapes.count).to(equal(isKept ? 1 : 0), description: "\(offset)")
                expect(box.paragraphs.map(Support.text)) == ["캡션 0"]
            }
        }

        /// 가려진 문단에서 개체만 남아도 개체를 감싼 링크는 살아 있다.
        func testFloatingObjectKeepsTheLinkOfItsHiddenParagraph() async throws {
            var paragraph = try Support.linked("숨음", link: "")
            paragraph.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 11), at: 3)
            paragraph.ctrlHeaderArray?.append(.genShapeObject(
                HwpSynthetic.floatingShapeObject(width: 800, height: 800, verticalOffset: -3000)
            ))
            let pages = try await Support.pages([host(lines(2) + [paragraph])])
            let page = try XCTUnwrap(pages.first)
            let box = try captionBox(on: page)
            expect(box.paragraphs.map(Support.text)) == ["캡션 0"]
            let shape = try XCTUnwrap(box.shapes.first).rect
            expect(Support.linkRects(on: page).count) == 1
            let origin = try XCTUnwrap(page.blocks.first { $0.kind == .textbox }).frame.origin
            let hit = HwpHitTester().hit(
                page: page, point: CGPoint(x: origin.x + shape.midX, y: origin.y + shape.midY)
            )
            guard case .hyperlink = hit else { return fail("\(String(describing: hit))") }
        }

        /// 가려진 문단의 링크는 다른 문단의 개체에 옮겨 붙지 않는다 — 저장된 문단 번호는 흔히 겹친다.
        func testHiddenLinkDoesNotMoveToAnotherObject() async throws {
            let shape = CoreHwp.HwpCtrlId.genShapeObject(
                HwpSynthetic.floatingShapeObject(width: 800, height: 800, verticalOffset: 0)
            )
            let plain = try Support.bookmarked("보임", shape)
            var linked = try Support.linked("숨음", link: "")
            linked.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 11), at: 3)
            linked.ctrlHeaderArray?.append(shape)
            let pages = try await Support.pages([host([plain] + lines(2) + [linked])])
            let page = try XCTUnwrap(pages.first)
            let box = try captionBox(on: page)
            expect(box.paragraphs.map(Support.text)) == ["보임"]
            expect(box.shapes.map(\.wrapperURL)) == [nil]
            expect(Support.linkRects(on: page)).to(beEmpty())
        }

        /// 보이는 문단끼리 문단 번호가 겹쳐도 링크가 없는 개체는 다른 문단의 링크를 열지 않는다.
        func testObjectWithoutALinkDoesNotOpenAnotherParagraphsLink() async throws {
            let shape = CoreHwp.HwpCtrlId.genShapeObject(
                HwpSynthetic.floatingShapeObject(width: 800, height: 800, verticalOffset: 0)
            )
            let plain = try Support.bookmarked("없음", shape)
            var linked = try Support.linked("있음", link: "")
            linked.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 11), at: 3)
            linked.ctrlHeaderArray?.append(shape)
            for paragraphs in [[plain, linked], [linked, plain]] {
                let caption = Support.caption(.top, paragraphs: paragraphs)
                let pages = try await Support.pages([Support.host(HwpSynthetic.placed(
                    try Support.table(caption: caption), treatAsChar: false
                ))])
                let page = try XCTUnwrap(pages.first)
                let box = try captionBox(on: page)
                let origin = try XCTUnwrap(page.blocks.first { $0.kind == .textbox }).frame.origin
                let rects = box.shapes.map { $0.rect.offsetBy(dx: origin.x, dy: origin.y) }
                let isLinked = paragraphs.map { $0.paraText == linked.paraText }
                expect(rects.count) == 2
                expect(Support.linkRects(on: page).filter { rects.contains($0) })
                    == zip(rects, isLinked).filter(\.1).map(\.0)
                let opens = rects.map { rect in
                    let hit = HwpHitTester().hit(
                        page: page, point: CGPoint(x: rect.midX, y: rect.midY)
                    )
                    guard case .hyperlink = hit else { return false }
                    return true
                }
                expect(opens) == isLinked
                // 링크를 찾아 두어도 제 컨트롤의 서수는 남는다.
                expect(box.shapes.map(\.controlIndex)) == [1, 1]
            }
        }

        /// 글자처럼 놓인 개체는 그 글자가 남을 때 남는다 — 우리 글꼴이 줄을 다르게 나눠도 그렇다.
        func testInlineObjectFollowsItsSavedLine() async throws {
            let digits = String(repeating: "0123456789", count: 3)
            var paragraph = try HwpSynthetic.columnCacheParagraph(digits, segments: [
                .init(textIndex: 0, location: 0, height: 900, width: 3000),
                .init(textIndex: 18, location: 900, height: 900, width: 3000),
                .init(textIndex: 28, location: 1800, height: 900, width: 3000),
            ])
            let mark = CoreHwp.HwpChar(type: .extended, value: 11)
            paragraph.paraText?.charArray.insert(mark, at: 20)
            paragraph.paraText?.charArray.insert(mark, at: 15)
            // 둘째 줄과 셋째 줄에 하나씩.
            for isLegacy in [false, true] {
                paragraph.ctrlHeaderArray = [500, 600].map {
                    isLegacy ? legacyShape(width: $0, height: 500)
                        : .genShapeObject(HwpSynthetic.inlineShapeObject(width: $0, height: 500))
                }
                for width in [UInt32(2000), 5000, 40000] {
                    let caption = Support.caption(.left, paragraphs: [paragraph], width: width)
                    let pages = try await Support.pages([Support.host(HwpSynthetic.placed(
                        try Support.table(caption: caption), treatAsChar: false
                    ))])
                    let widths = try captionBox(on: pages.first).shapes.map(\.rect.width)
                    expect(widths).to(equal([5]), description: "\(isLegacy) \(width)")
                }
            }
        }

        /// 공통 속성이 없는 옛 도형 — 제 글자 자리에 그리지만 줄에는 자리를 비우지 못한다. 크기는 요소에만 있다.
        private func legacyShape(width: UInt32, height: UInt32) -> CoreHwp.HwpCtrlId {
            var component = HwpSynthetic.inlineShapeObject(width: width, height: height)
                .shapeComponentArray[0]
            component.rawPayload = Data(count: 28)
                + [width, height].flatMap { value in withUnsafeBytes(of: value.littleEndian, Array.init) }
                + Data(count: 14)
            return .rectangle(CoreHwp.HwpShapeControl(
                ctrlId: .rectangle, commonCtrlProperty: nil, rawPayload: Data(), rawTrailing: Data(),
                shapeComponentArray: [component], eqEditArray: [], eqEditRecords: [],
                ctrlDataRecords: [], unknownChildren: []
            ))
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

        /// 쪽을 넘겨 나뉜 칸의 글과 그 사이에 놓인 옆 캡션은 문단 번호가 같아도 한 줄로 붙지 않는다.
        func testCopyKeepsTheCaptionApartFromASplitCell() async throws {
            let long = try HwpSynthetic.textParagraph(String(repeating: "긴 글 ", count: 900))
            for direction in [Support.Direction.left, .right] {
                let table = HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(direction), cell: [long]), treatAsChar: false
                )
                let pages = try await Support.pages([Support.host(table)])
                expect(pages.count) > 1
                let geometry = HwpSelectionGeometry(document: HwpDocument(
                    pages: pages, metadata: HwpDocumentMetadata(pageCount: pages.count), unsupportedElements: []
                ))
                let end = try XCTUnwrap(geometry.units(forPage: pages.count - 1).last)
                let copied = geometry.plainText(for: HwpTextSelection(
                    anchor: HwpTextPosition(pageIndex: 0, blockIndex: 0, unitIndex: 0, characterOffset: 0),
                    focus: HwpTextPosition(
                        pageIndex: pages.count - 1, blockIndex: end.blockIndex, unitIndex: end.unitIndex,
                        characterOffset: end.attributedString.length
                    )
                ))
                let captions = copied.components(separatedBy: "\n").filter { $0.contains("표") }
                expect(captions).to(equal(["표 1"]), description: "\(direction)")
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
    }
#endif
