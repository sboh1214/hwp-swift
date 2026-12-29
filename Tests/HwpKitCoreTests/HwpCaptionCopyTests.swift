import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    import CoreText

    /// 반복 제목 행의 사본만 골라 복사하거나 찾아도 문단 번호가 같은 칸과 캡션이 서로를 지우지 않는지.
    final class HwpCaptionCopyTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        func testCopyOfARepeatedHeaderKeepsCaptionsWithTheSameParagraphNumber() async throws {
            for direction in [Support.Direction.top, .bottom] {
                let hosts = try ["가", "나"].map { name in
                    var host = Support.host(HwpSynthetic.placed(try Support.table(
                        caption: Support.caption(
                            direction, paragraphs: [HwpSynthetic.textParagraph("제목 \(name)")]
                        ),
                        cell: name == "가" ? nil : []
                    )))
                    // 표를 품은 문단은 다른 번호다. 칸과 두 캡션의 번호는 모두 같다.
                    host.paraHeader.paraId = 7
                    return host
                }
                var table = HwpSynthetic.table(
                    cellWidth: 30000, rowHeights: [2000] + Array(repeating: 8000, count: 12),
                    property: 1 << 2 | 2, headerRowCount: 1,
                    cellParagraphs: try [[hosts]] + (0 ..< 12).map { [[try HwpSynthetic.textParagraph("행 \($0)")]] }
                )
                table.caption = nil
                let pages = try await Support.pages([Support.host(HwpSynthetic.placed(table, treatAsChar: false))])
                expect(pages.count) > 1
                let geometry = HwpSelectionGeometry(document: HwpDocument(
                    pages: pages, metadata: HwpDocumentMetadata(pageCount: pages.count), unsupportedElements: []
                ))
                func copied(from first: Int, to last: Int) throws -> [String] {
                    let end = try XCTUnwrap(geometry.units(forPage: last).last)
                    return geometry.plainText(for: HwpTextSelection(
                        anchor: HwpTextPosition(pageIndex: first, blockIndex: 0, unitIndex: 0, characterOffset: 0),
                        focus: HwpTextPosition(
                            pageIndex: last, blockIndex: end.blockIndex, unitIndex: end.unitIndex,
                            characterOffset: end.attributedString.length
                        )
                    )).components(separatedBy: "\n").filter { $0.contains("제목") || $0.contains("칸") }
                }
                let expected = direction == .top ? ["제목 가", "칸 0", "제목 나"] : ["칸 0", "제목 가", "제목 나"]
                let clones = try copied(from: 1, to: 1)
                expect(clones).to(equal(expected), description: "\(direction)")
                let whole = try copied(from: 0, to: pages.count - 1)
                expect(whole).to(equal(expected), description: "\(direction)")
                let found = pages[0 ... 1].enumerated().map { index, page in
                    HwpTextSearcher.matches(in: page, pageIndex: index, query: HwpSearchQuery(text: "제목"))
                }
                for matches in [found[1], found[0] + found[1]] {
                    let listed = HwpTextSearcher.deduplicatingRepeatedTableHeaders(matches)
                    expect(listed).to(equal(Array(matches.prefix(2))), description: "\(direction)")
                    // 발췌를 붙여 다시 만든 매치도 같은 문단으로 다룬다.
                    let copies = matches.map { match in
                        HwpSearchMatch(
                            selection: match.selection, paragraphId: match.paragraphId,
                            isRepeatedTableHeaderClone: match.isRepeatedTableHeaderClone,
                            snippet: HwpSearchSnippet(text: "제목", matchRange: 0 ..< 2), paragraphKey: match.paragraphKey
                        )
                    }
                    expect(HwpTextSearcher.deduplicatingRepeatedTableHeaders(copies).map(\.selection))
                        .to(equal(listed.map(\.selection)), description: "\(direction)")
                }
            }
        }

        /// 문단의 열쇠가 생기기 전의 네 인자 initializer도 함수로 그대로 넘길 수 있다.
        func testSearchMatchKeepsTheInitializerWithoutAKey() {
            let make: (HwpTextSelection, UInt32?, Bool, HwpSearchSnippet?) -> HwpSearchMatch =
                HwpSearchMatch.init(selection:paragraphId:isRepeatedTableHeaderClone:snippet:)
            let position = HwpTextPosition(pageIndex: 0, blockIndex: 0, unitIndex: 0, characterOffset: 0)
            let match = make(HwpTextSelection(anchor: position, focus: position), 7, false, nil)
            expect(match.paragraphKey) == HwpTextParagraphKey(paragraphId: 7)
            expect(match) == HwpSearchMatch(
                selection: match.selection, paragraphId: 7, isRepeatedTableHeaderClone: false, snippet: nil,
                paragraphKey: match.paragraphKey
            )
        }

        /// 겹침 순서가 문서 순서와 다른 두 표가 든 칸.
        private static func page(isFloating: Bool) async throws -> HwpPage {
            func host(_ texts: [String], order: Int32, caption: CoreHwp.HwpCaption?) throws -> CoreHwp.HwpParagraph {
                var table = HwpSynthetic.placed(
                    try Support.table(caption: caption, cell: texts.map { try HwpSynthetic.textParagraph($0) }),
                    treatAsChar: !isFloating, textWrap: .inFrontOfText
                )
                table.commonCtrlProperty.zOrder = order
                return Support.host(table, suffix: "")
            }
            let cell = try [
                host(["첫째", "아랫줄"], order: 5, caption: Support.caption(.bottom)),
                host(["둘째"], order: 3, caption: nil),
            ]
            let outer = HwpSynthetic.table(cellWidth: 30000, rowHeights: [9000], cellParagraphs: [[cell]])
            let pages = try await Support.pages([Support.host(HwpSynthetic.placed(outer, treatAsChar: false))])
            return try XCTUnwrap(pages.first)
        }

        /// 칸 안의 표는 겹침 순서로 그려도 문서 순서로 읽는다 — 복사와 검색, 낭독이 이 순서를 쓴다.
        func testTablesInACellAreReadInDocumentOrder() async throws {
            for isFloating in [false, true] {
                let page = try await Self.page(isFloating: isFloating)
                let texts = HwpSelectableText.units(in: page).map(\.attributedString.string)
                    .filter { ["첫째", "아랫줄", "둘째", "표 1"].contains($0) }
                expect(texts).to(equal(["첫째", "아랫줄", "표 1", "둘째"]), description: "\(isFloating)")
            }
        }

        /// 겹친 자리를 누르면 읽는 순서와 무관하게 위에 그린 글이다. 첫째 표의 캡션이 둘째 표를 덮는다.
        func testClickOnOverlappingTablesInACellPicksTheTopOne() async throws {
            let page = try await Self.page(isFloating: true)
            let units = HwpSelectableText.units(in: page)
            let caption = try XCTUnwrap(units.first { $0.attributedString.string == "표 1" })
            let covered = try XCTUnwrap(units.first { $0.attributedString.string == "둘째" })
            let overlap = caption.rect.intersection(covered.rect)
            expect(overlap.height) > 0
            let geometry = HwpSelectionGeometry(document: HwpDocument(
                pages: [page], metadata: HwpDocumentMetadata(pageCount: 1), unsupportedElements: []
            ))
            let position = geometry.position(
                nearest: CGPoint(x: overlap.minX + 2, y: overlap.minY + 1), pageIndex: 0
            )
            expect(position?.unitIndex) == caption.unitIndex
            // 화면에서 멀어진 쪽은 글자의 자리도 함께 버린다.
            expect(Array(geometry.textBoundsCache.keys)) == [0]
            geometry.evictUnits(keeping: 1 ..< 3)
            expect(geometry.textBoundsCache.isEmpty) == true
        }

        /// 캡션 위에 그린 글이 있는 자리를 누르면 문서에서 앞의 것이라도 그 글이고, 캡션의 빈 자리를 누르면 비치는 글이다.
        func testClickOnACaptionPicksTheTextSeenThere() {
            func text(_ string: String) -> NSAttributedString {
                NSAttributedString(string: string, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String):
                        CTFontCreateWithName("Menlo" as CFString, 16, nil),
                ])
            }
            func body(_ string: String, zOrder: Int32 = 0) -> AnyHwpBlock {
                AnyHwpBlock(
                    frame: CGRect(x: 0, y: 0, width: 300, height: 20), kind: .text, attributedString: text(string),
                    zOrder: zOrder
                )
            }
            func caption(_ string: String, plane: HwpBlockPaintPlane, zOrder: Int32 = 0) -> AnyHwpBlock {
                let frame = CGRect(x: 0, y: 0, width: 300, height: 20)
                var textbox = HwpTextboxFrame(
                    outerFrame: frame, paragraphs: [HwpLaidOutParagraph(
                        attributedString: text(string), frame: HwpParagraphFrame(totalHeight: 20, lines: []),
                        rect: frame, paragraphId: 0
                    )], borderColor: HwpRGBColor(red: 0, green: 0, blue: 0), borderWidth: 0, fillColor: nil
                )
                textbox.hasBackground = false
                return AnyHwpBlock(
                    frame: frame, kind: .textbox, payload: .textbox(textbox), paintPlane: plane, zOrder: zOrder
                )
            }
            func pressed(_ blocks: [AnyHwpBlock], x: CGFloat) -> Int? {
                let size = CGSize(width: 400, height: 400)
                let margins = HwpPageMargins(top: 0, left: 0, bottom: 0, right: 0)
                let page = HwpPage(size: size, margins: margins, blocks: blocks, pageNumber: 1)
                let geometry = HwpSelectionGeometry(document: HwpDocument(
                    pages: [HwpPage(
                        size: size, margins: margins, blocks: blocks, pageNumber: 1,
                        paintList: HwpPaintListBuilder().build(for: page)
                    )],
                    metadata: HwpDocumentMetadata(pageCount: 1), unsupportedElements: []
                ))
                return geometry.position(nearest: CGPoint(x: x, y: 10), pageIndex: 0)?.blockIndex
            }
            let long = "본문의 긴 글이 캡션 아래로 지나간다"
            // 글 뒤에 놓은 표의 캡션. 문서에서는 나중이다.
            expect(pressed([body(long), caption("표 1", plane: .behind)], x: 10)) == 0
            // 글 앞에 놓은 표의 캡션은 글자가 있는 자리만 가린다.
            expect(pressed([body(long), caption("표 1", plane: .front)], x: 10)) == 1
            expect(pressed([body(long), caption("표 1", plane: .front)], x: 150)) == 0
            // 캡션 둘은 겹침 순서로 고른다.
            expect(pressed([
                caption("표 1", plane: .front, zOrder: 2), caption("표 2", plane: .front, zOrder: 1),
            ], x: 10)) == 0
            // 아무 글자도 없으면 캡션이 아닌 것이다.
            expect(pressed([body("글"), caption("표 1", plane: .front)], x: 280)) == 0
            expect(pressed([caption("표 1", plane: .front)], x: 280)) == 0
        }

        private func geometry(_ page: HwpPage) -> HwpSelectionGeometry {
            HwpSelectionGeometry(document: HwpDocument(
                pages: [page], metadata: HwpDocumentMetadata(pageCount: 1), unsupportedElements: []
            ))
        }

        /// 줄에 놓인 표의 캡션을 글 끝 너머로 끌어도, 그 표를 품은 문단으로 넘어가지 않고 캡션의 끝까지 고른다.
        func testDragPastTheEndOfAnInlineTablesCaptionStaysInTheCaption() async throws {
            for direction in [Support.Direction.bottom, .top] {
                for suffix in ["", "뒤"] {
                    let table = HwpSynthetic.placed(try Support.table(
                        caption: Support.caption(direction, paragraphs: [HwpSynthetic.textParagraph("매출")])
                    ))
                    let pages = try await Support.pages([Support.host(table, suffix: suffix)])
                    let geometry = geometry(try XCTUnwrap(pages.first))
                    let caption = try XCTUnwrap(
                        geometry.units(forPage: 0).first { $0.attributedString.string == "매출" }
                    )
                    func position(_ x: CGFloat) throws -> HwpTextPosition {
                        try XCTUnwrap(geometry.position(
                            nearest: CGPoint(x: x, y: caption.rect.minY + 4), pageIndex: 0
                        ))
                    }
                    let selection = try HwpTextSelection(
                        anchor: position(caption.rect.minX + 1), focus: position(caption.rect.maxX - 4)
                    )
                    expect(geometry.plainText(for: selection))
                        .to(equal("매출"), description: "\(direction) \(suffix)")
                }
            }
        }

        /// 칸에서 문단 아래에 쌓은 표의 캡션은 그 문단의 줄 간격과 겹친다. 거기에는 비칠 글이 없으므로, 캡션을 글 끝 너머로
        /// 끌어도 캡션의 끝까지 고른다.
        func testDragPastTheEndOfAStackedTablesCaptionStaysInTheCaption() async throws {
            for direction in [Support.Direction.top, .left, .right] {
                for treatAsChar in [true, false] {
                    let inner = HwpSynthetic.placed(try Support.table(
                        caption: Support.caption(direction, paragraphs: [HwpSynthetic.textParagraph("매출")])
                    ), treatAsChar: false)
                    let outer = HwpSynthetic.table(
                        cellWidth: 30000, rowHeights: [9000], cellParagraphs: [[[Support.host(inner, suffix: "뒤")]]]
                    )
                    let pages = try await Support.pages([
                        Support.host(HwpSynthetic.placed(outer, treatAsChar: treatAsChar), suffix: ""),
                    ])
                    let geometry = geometry(try XCTUnwrap(pages.first))
                    let caption = try XCTUnwrap(
                        geometry.units(forPage: 0).first { $0.attributedString.string == "매출" }
                    )
                    for height in [CGFloat(1), 4, 8] {
                        func position(_ x: CGFloat) throws -> HwpTextPosition {
                            try XCTUnwrap(geometry.position(
                                nearest: CGPoint(x: x, y: caption.rect.minY + height), pageIndex: 0
                            ))
                        }
                        let selection = try HwpTextSelection(
                            anchor: position(caption.rect.minX + 1), focus: position(caption.rect.maxX - 4)
                        )
                        expect(geometry.plainText(for: selection))
                            .to(equal("매출"), description: "\(direction) \(treatAsChar) \(height)")
                    }
                }
            }
        }

        /// 제 문단 밖에 그려진 글자가 캡션의 빈 자리에 있거나 캡션의 글자가 칸 위에 있으면, 누른 것은 보이는 그 글자다.
        func testClickOnAGlyphDrawnAcrossACaptionPicksItsText() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            let index = Shapes.index(shapes: try [Shapes.shape(), Shapes.shape(position: -100)])
            func string(at point: CGPoint, on page: HwpPage) -> String? {
                let geometry = geometry(page)
                return geometry.position(nearest: point, pageIndex: 0).flatMap { position in
                    geometry.units(forPage: 0).first {
                        $0.blockIndex == position.blockIndex && $0.unitIndex == position.unitIndex
                    }?.attributedString.string
                }
            }
            // 위로 올린 칸의 글이 위 캡션의 빈 자리에 그려진다.
            var raised = try HwpSynthetic.textParagraph("올린 칸의 글")
            var shapes = CoreHwp.HwpParaCharShape()
            (shapes.startingIndex, shapes.shapeId) = ([0], [1])
            raised.paraCharShape = shapes
            let above = Support.host(HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.top, paragraphs: [HwpSynthetic.textParagraph("")], gap: 0), cell: [raised]
            ), treatAsChar: false), suffix: "")
            var pages = try await Support.pages(in: [Support.section([above])], index: index)
            var page = try XCTUnwrap(pages.first)
            var table = try XCTUnwrap(page.blocks.first { $0.kind == .table }).frame
            expect(string(at: CGPoint(x: table.minX + 12, y: table.minY - 4), on: page)) == "올린 칸의 글"

            // 폭이 1pt인 왼쪽 캡션의 글자가 칸 위로 나간다.
            let beside = Support.host(HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.left, paragraphs: [HwpSynthetic.textParagraph("가")], width: 0, gap: 0),
                cell: [HwpSynthetic.textParagraph("")]
            ), treatAsChar: false), suffix: "")
            pages = try await Support.pages([beside])
            page = try XCTUnwrap(pages.first)
            table = try XCTUnwrap(page.blocks.first { $0.kind == .table }).frame
            expect(string(at: CGPoint(x: table.minX + 3, y: table.minY + 8), on: page)) == "가"
        }

        /// 위치를 `shape`로 옮긴 글. `start`번째 글자부터 옮긴다.
        private func moved(
            _ text: String, from start: UInt32 = 0, shape: UInt32
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.textParagraph(text)
            var shapes = CoreHwp.HwpParaCharShape()
            (shapes.startingIndex, shapes.shapeId) = start == 0 ? ([0], [shape]) : ([0, start], [0, shape])
            paragraph.paraCharShape = shapes
            return paragraph
        }

        /// 캡션과 칸의 글자가 둘 다 제 자리 밖에서 만나면 위에 그린 칸의 글자다.
        func testClickWhereCaptionAndCellGlyphsMeetPicksTheTopOne() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            let index = Shapes.index(shapes: try [0, 100, -100].map { try Shapes.shape(position: $0) })
            let table = HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.top, paragraphs: [moved("내린 캡션", shape: 1)], gap: 800),
                cell: [moved("올린 칸", shape: 2)]
            ), treatAsChar: false)
            let pages = try await Support.pages(in: [Support.section([Support.host(table, suffix: "")])], index: index)
            let geometry = geometry(try XCTUnwrap(pages.first))
            let units = geometry.units(forPage: 0)
            let caption = try XCTUnwrap(units.first { $0.attributedString.string == "내린 캡션" })
            let cell = try XCTUnwrap(units.first { $0.attributedString.string == "올린 칸" })
            let point = CGPoint(x: cell.rect.minX + 4, y: caption.rect.maxY + 1)
            expect(cell.rect.minY) > point.y
            let position = try XCTUnwrap(geometry.position(nearest: point, pageIndex: 0))
            expect([position.blockIndex, position.unitIndex]) == [cell.blockIndex, cell.unitIndex]
        }

        /// 둘째 줄에서 첫 줄 오른쪽의 빈 자리로 올린 글자를 누르면 첫 줄의 끝이 아니라 그 글자다.
        func testClickOnAGlyphRaisedIntoTheLineAbovePicksIt() async throws {
            typealias Shapes = HwpCaptionGlyphHitTests
            let index = Shapes.index(shapes: try [0, -100].map { try Shapes.shape(position: $0) })
            let table = HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.top, paragraphs: [moved("가\n나다라마바", from: 2, shape: 1)])
            ), treatAsChar: false)
            let pages = try await Support.pages(in: [Support.section([Support.host(table, suffix: "")])], index: index)
            let geometry = geometry(try XCTUnwrap(pages.first))
            let caption = try XCTUnwrap(geometry.units(forPage: 0).first { $0.isInCaption })
            // 첫 줄의 글자는 10pt에서 끝나고, 올린 글자는 6pt에서 16pt까지다.
            for (x, isAtStart) in [(CGFloat(1), true), (31, false)] {
                let position = try XCTUnwrap(geometry.position(
                    nearest: CGPoint(x: caption.rect.minX + x, y: caption.rect.minY + 13), pageIndex: 0
                ))
                expect(position.characterOffset)
                    .to(isAtStart ? equal(2) : beGreaterThan(3), description: "\(x)")
            }
        }
    }
#endif
