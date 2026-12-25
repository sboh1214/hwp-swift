import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 흔치 않은 배치에서 누르기·이동·자리 찾기 — 겹친 개체, 중첩 표, 짧은 단, 구역 경계, 뒤바뀐 쪽 순서.
final class HwpEditorEdgeCaseTests: XCTestCase {
    private static func lay(
        _ body: [HwpParagraph], sectionDef: HwpSectionDef = HwpSynthetic.sectionDef(),
        index: HwpIndex = HwpIndex(from: HwpFile())
    ) async throws -> EditorFixture.Laid {
        try await EditorFixture.lay(
            sections: [HwpSynthetic.section(
                firstParagraphControls: [.section(sectionDef), .column(HwpColumn())],
                bodyParagraphs: body
            )],
            index: index
        )
    }

    private static func host(of control: HwpCtrlId) -> HwpParagraph {
        var paragraph = HwpParagraph()
        paragraph.paraText = HwpParaText(rawPayload: Data(), charArray: [
            HwpChar(type: .extended, value: 11), HwpChar(type: .char, value: 13),
        ])
        paragraph.paraLineSeg.paraLineSegInternalArray = []
        paragraph.ctrlHeaderArray = [control]
        return paragraph
    }

    private static func textbox(_ wrap: HwpCommonCtrlTextWrap) throws -> HwpCtrlId {
        var object = HwpSynthetic.floatingShapeObject(
            width: 40000, height: 30000, textWrap: wrap
        )
        object.shapeComponentArray[0].textBoxListArray = try [HwpListControlList(
            header: HwpListHeader(), headerRawPayload: Data(), headerUnknownChildren: [],
            paragraphArray: [HwpSynthetic.textParagraph("상자")]
        )]
        return .genShapeObject(object)
    }

    private static func path(
        _ paragraph: Int, _ steps: [HwpEditPath.Step] = []
    ) -> HwpEditPath {
        HwpEditPath(section: 0, paragraph: paragraph, steps: steps)
    }

    /// 그려진 캐럿의 자리를 눌러 얻은 모델 자리.
    private func click(
        _ position: HwpEditPosition, in laid: EditorFixture.Laid
    ) throws -> HwpEditPosition? {
        let drawn = try XCTUnwrap(laid.locator.textPosition(for: position))
        let rect = try XCTUnwrap(laid.geometry.editorCaretRect(at: drawn, affinity: .downstream))
        return laid.locator.caret(
            at: CGPoint(x: rect.minX, y: rect.midY), pageIndex: drawn.pageIndex
        ).flatMap { laid.locator.editPosition(for: $0.position) }
    }

    // MARK: 누르기

    /// 글 뒤 글상자 위의 본문은 누를 수 있고, 글 앞 글상자에 가린 본문은 누를 수 없다.
    func testTextboxCoversTextOnlyWhenItIsInFront() async throws {
        for wrap in [HwpCommonCtrlTextWrap.behindText, .inFrontOfText] {
            let laid = try await Self.lay([
                Self.host(of: Self.textbox(wrap)), HwpSynthetic.textParagraph("다음 문단"),
            ])
            let target = HwpEditPosition(path: Self.path(2), offset: 2)
            let box = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .textbox })
            // 전제: 누르는 글자는 글상자 안에 놓여 있다.
            let drawn = try XCTUnwrap(laid.locator.textPosition(for: target))
            let rect = try XCTUnwrap(laid.geometry.editorCaretRect(at: drawn, affinity: .downstream))
            expect(box.frame.contains(CGPoint(x: rect.minX, y: rect.midY))) == true
            let clicked = try click(target, in: laid)
            expect(clicked == target) == (wrap == .behindText)
            expect(clicked == nil) == (wrap == .inFrontOfText)
            // 글자가 없는 자리는 어느 쪽이든 글상자다.
            let blank = CGPoint(x: box.frame.midX, y: box.frame.maxY - 5)
            expect(laid.locator.caret(at: blank, pageIndex: 0)).to(beNil())
        }
    }

    /// 글 뒤로 배치한 표는 글자가 없는 자리에서만 눌린다.
    func testTableBehindTextYieldsToTheText() async throws {
        let table = try HwpSynthetic.placed(
            HwpSynthetic.table(
                cellWidth: 40000, rowHeights: [20000],
                cellParagraphs: [[[HwpSynthetic.textParagraph("칸")]]]
            ),
            treatAsChar: false, textWrap: .behindText
        )
        let laid = try await Self.lay([
            Self.host(of: .table(table)), HwpSynthetic.textParagraph("다음 문단"),
        ])
        let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .table })
        expect(block.paintPlane) == .behind
        let target = HwpEditPosition(path: Self.path(2), offset: 2)
        expect(try self.click(target, in: laid)) == target
        let blank = CGPoint(x: block.frame.midX, y: block.frame.maxY - 5)
        let caret = try XCTUnwrap(laid.locator.caret(at: blank, pageIndex: 0))
        expect(laid.locator.editPosition(for: caret.position)?.path)
            == Self.path(1, [.init(control: 0, cell: 0, paragraph: 0)])
    }

    /// 겹친 개체는 문서에 나온 순서가 아니라 그려진 순서로 눌린다.
    func testFrontTextboxCoversALaterTable() async throws {
        let table = try HwpSynthetic.table(
            cellWidth: 20000, rowHeights: [4000],
            cellParagraphs: [[[HwpSynthetic.textParagraph("칸")]]]
        )
        let laid = try await Self.lay([
            Self.host(of: Self.textbox(.inFrontOfText)), Self.host(of: .table(table)),
        ])
        let cell = HwpEditPosition(
            path: Self.path(2, [.init(control: 0, cell: 0, paragraph: 0)]), offset: 0
        )
        expect(try self.click(cell, in: laid)).to(beNil())
    }

    /// 셀 안에서도 글 뒤 글상자는 글자에 자리를 내준다.
    func testTextboxBehindCellText() async throws {
        for wrap in [HwpCommonCtrlTextWrap.behindText, .inFrontOfText] {
            let table = try HwpSynthetic.table(
                cellWidth: 40000, rowHeights: [30000],
                cellParagraphs: [[[
                    Self.host(of: Self.textbox(wrap)), HwpSynthetic.textParagraph("칸 글"),
                ]]]
            )
            let laid = try await Self.lay([Self.host(of: .table(table))])
            let target = HwpEditPosition(
                path: Self.path(1, [.init(control: 0, cell: 0, paragraph: 1)]), offset: 1
            )
            let clicked = try click(target, in: laid)
            expect(clicked == target) == (wrap == .behindText)
            expect(clicked == nil) == (wrap == .inFrontOfText)
        }
    }

    /// 중첩 표의 칸을 누르면 바깥 칸이 아니라 안쪽 칸이다.
    func testClickInANestedTable() async throws {
        let inner = try HwpSynthetic.table(
            cellWidth: 6000, rowHeights: [3000],
            cellParagraphs: [[
                [HwpSynthetic.textParagraph("안")], [HwpSynthetic.textParagraph("쪽")],
            ]]
        )
        let outer = try HwpSynthetic.table(
            cellWidth: 20000, rowHeights: [6000],
            cellParagraphs: [[[
                HwpSynthetic.textParagraph("바깥"), Self.host(of: .table(inner)),
            ]]]
        )
        let laid = try await Self.lay([Self.host(of: .table(outer))])
        let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .table })
        guard case let .table(frame) = block.payload,
              let nested = frame.rows.first?.cells.first?.nestedTables.first
        else { return fail("중첩 표가 없다") }
        for (index, cell) in nested.table.rows.flatMap(\.cells).enumerated() {
            let area = cell.cellFrame.offsetBy(
                dx: block.frame.minX + nested.rect.minX, dy: block.frame.minY + nested.rect.minY
            )
            let caret = try XCTUnwrap(laid.locator.caret(
                at: CGPoint(x: area.maxX - 1, y: area.maxY - 1), pageIndex: 0
            ))
            expect(laid.locator.editPosition(for: caret.position)) == HwpEditPosition(
                path: Self.path(1, [
                    .init(control: 0, cell: 0, paragraph: 1),
                    .init(control: 0, cell: index, paragraph: 0),
                ]),
                offset: 1
            )
        }
    }

    /// 짧은 단의 아래 빈 자리는 옆 단의 같은 높이가 아니라 그 단의 마지막 줄이다.
    func testClickBelowAShortColumn() async throws {
        let laid = try await EditorFixture.lay(
            sections: [HwpSynthetic.section(
                firstParagraphControls: [
                    .section(HwpSynthetic.sectionDef(pageHeight: 24000)),
                    .column(HwpSynthetic.column(count: 2, spacing: 1000)),
                ],
                bodyParagraphs: [
                    HwpSynthetic.textParagraph(String(repeating: "가나다라마바사아자차", count: 24)),
                ]
            )],
            index: HwpIndex(from: HwpFile())
        )
        let paragraph = try XCTUnwrap(laid.locator.laidOutParagraph(
            at: HwpParagraphPath(sectionIndex: 0, paragraphIndex: 1), near: nil
        ))
        expect(paragraph.fragments.count) == 2
        let (long, short) = (paragraph.fragments[0], paragraph.fragments[1])
        let rects = [long, short].map { laid.locator.unit(of: $0).rect }
        expect(rects[0].maxY) > rects[1].maxY + 40
        let caret = try XCTUnwrap(laid.locator.caret(
            at: CGPoint(x: rects[1].minX + 1, y: rects[0].maxY - 4), pageIndex: 0
        ))
        let lines = laid.geometry.drawnLines(pageIndex: 0, unitOrdinal: short.unitOrdinal)
        expect(laid.locator.lineLocation(of: caret)) == .init(
            pageIndex: 0, unitOrdinal: short.unitOrdinal, lineIndex: lines.count - 1
        )
    }

    /// 큰 개체가 있는 줄에서도 캐럿은 글자 높이이고, 조판이 넣은 빈칸 뒤로는 가지 않는다.
    func testCaretBoxFollowsTheText() async throws {
        var host = HwpSynthetic.paragraphWithInlineControl(prefix: "앞", suffix: "뒤")
        host.ctrlHeaderArray = [
            .genShapeObject(HwpSynthetic.inlineShapeObject(width: 5000, height: 10000)),
        ]
        let laid = try await Self.lay([host, HwpSynthetic.textParagraph("")])
        let text = try XCTUnwrap(laid.locator.textPosition(
            for: HwpEditPosition(path: Self.path(1), offset: 1)
        ))
        let ordinal = try XCTUnwrap(laid.geometry.unitOrdinal(of: text))
        // 전제: 줄은 개체만큼 높다.
        let line = try XCTUnwrap(laid.geometry.drawnLines(pageIndex: 0, unitOrdinal: ordinal).first)
        expect(line.ascent) > 50
        let rect = try XCTUnwrap(laid.geometry.editorCaretRect(at: text, affinity: .downstream))
        expect(rect.height) < 20

        let empty = try XCTUnwrap(laid.locator.textPosition(
            for: HwpEditPosition(path: Self.path(2), offset: 0)
        ))
        let past = HwpTextPosition(
            pageIndex: empty.pageIndex, blockIndex: empty.blockIndex, unitIndex: empty.unitIndex,
            characterOffset: 1
        )
        expect(laid.geometry.editorCaretRect(at: past, affinity: .downstream))
            == laid.geometry.editorCaretRect(at: empty, affinity: .downstream)
    }

    // MARK: 이동

    /// 표를 나오면 표를 품은 문단에서 표의 앞·뒤에 놓인 글줄로 간다.
    func testLeavingATableEntersTheHostText() async throws {
        var host = HwpSynthetic.paragraphWithInlineControl(prefix: "가나\n", suffix: "\n다라")
        host.ctrlHeaderArray = try [.table(HwpSynthetic.placed(HwpSynthetic.table(
            cellWidth: 20000, rowHeights: [2000, 2000],
            cellParagraphs: [
                [[HwpSynthetic.textParagraph("위")]], [[HwpSynthetic.textParagraph("아래")]],
            ]
        )))]
        let laid = try await Self.lay([
            HwpSynthetic.textParagraph("앞"), host, HwpSynthetic.textParagraph("뒤"),
        ])
        func leave(
            _ cell: Int, _ direction: HwpEditorTextLocator.VerticalDirection
        ) throws -> HwpEditPosition? {
            let start = HwpEditPosition(
                path: Self.path(2, [.init(control: 0, cell: cell, paragraph: 0)]), offset: 0
            )
            return try laid.locator.caret(
                from: HwpEditorCaret(position: XCTUnwrap(laid.locator.textPosition(for: start))),
                moving: direction, preferredX: 0
            ).flatMap { laid.locator.editPosition(for: $0.position) }
        }
        expect(try leave(0, .up)) == HwpEditPosition(path: Self.path(2), offset: 0)
        // "가나", 한 줄 끝, 표(8), 한 줄 끝 뒤.
        expect(try leave(1, .down)) == HwpEditPosition(path: Self.path(2), offset: 12)
    }

    func testMovementCrossesSections() async throws {
        let section = try HwpSynthetic.section(
            firstParagraphControls: [.section(HwpSynthetic.sectionDef()), .column(HwpColumn())],
            bodyParagraphs: [HwpSynthetic.textParagraph("글")]
        )
        let laid = try await EditorFixture.lay(
            sections: [section, section], index: HwpIndex(from: HwpFile())
        )
        let last = HwpEditPosition(path: HwpEditPath(section: 0, paragraph: 1), offset: 0)
        let below = try XCTUnwrap(laid.locator.caret(
            from: HwpEditorCaret(position: XCTUnwrap(laid.locator.textPosition(for: last))),
            moving: .down, preferredX: 0
        ))
        expect(laid.locator.editPosition(for: below.position)?.path)
            == HwpEditPath(section: 1, paragraph: 0)
        let above = try XCTUnwrap(laid.locator.caret(from: below, moving: .up, preferredX: 0))
        expect(laid.locator.editPosition(for: above.position)) == last
    }

    /// 번호 라벨만 들어간 줄에는 캐럿이 설 자리가 없다 — 위로 가다 그 줄에 걸려 멈추지 않는다.
    func testMovingPastALineThatHoldsOnlyTheNumber() async throws {
        let index = HwpSynthetic.outlineIndex(
            paraShapes: [
                0: HwpSynthetic.plainParaShape(),
                1: HwpSynthetic.numberingParaShape(levelRawValue: 0, numberingOrBulletId: 1),
            ],
            numberings: [0: HwpSynthetic.numberingDefinition(
                formats: ["제목이아주긴번호^1.", "^2.", "^3.", "^4.", "^5.", "^6.", "^7."]
            )]
        )
        let table = try HwpSynthetic.table(
            cellWidth: 12000, rowHeights: [2000],
            cellParagraphs: [[[
                HwpSynthetic.textParagraph("abcdef"),
                HwpSynthetic.styledParagraph("abcdefghijklmn", paraShapeId: 1),
                HwpSynthetic.textParagraph("abcdef"),
            ]]]
        )
        let laid = try await Self.lay([Self.host(of: .table(table))], index: index)
        func cell(_ paragraph: Int, _ offset: Int) -> HwpEditPosition {
            HwpEditPosition(
                path: Self.path(1, [.init(control: 0, cell: 0, paragraph: paragraph)]),
                offset: offset
            )
        }
        func move(
            _ position: HwpEditPosition, _ direction: HwpEditorTextLocator.VerticalDirection
        ) throws -> HwpEditPosition? {
            let caret = try HwpEditorCaret(
                position: XCTUnwrap(laid.locator.textPosition(for: position))
            )
            let preferredX = try XCTUnwrap(laid.geometry.editorCaretRect(
                at: caret.position, affinity: .downstream
            )).minX
            return laid.locator.caret(from: caret, moving: direction, preferredX: preferredX)
                .flatMap { laid.locator.editPosition(for: $0.position) }
        }
        // 전제: 첫 줄은 라벨뿐이고 글은 둘째 줄에서 시작한다.
        let map = try XCTUnwrap(laid.locator.sourceMap(of: cell(1, 0).path))
        let start = try XCTUnwrap(laid.locator.textPosition(for: cell(1, 0)))
        let lines = try laid.geometry.drawnLines(
            pageIndex: 0, unitOrdinal: XCTUnwrap(laid.geometry.unitOrdinal(of: start))
        )
        expect(lines.count) >= 2
        expect(lines[1].stringRange.location) == map.outputOffset(forWchar: 0)

        // 둘째 줄은 라벨 폭만큼 들여 있어 위 문단의 끝보다 오른쪽이다.
        expect(try move(cell(1, 0), .up)) == cell(0, 6)
        expect(try move(cell(1, 3), .up)) == cell(0, 6)
        expect(try move(cell(0, 3), .down)) == cell(1, 0)
    }

    // MARK: 조각

    /// 한 줄 끝(10)에서 쪽이 갈리면 그 뒤 자리는 affinity와 무관하게 다음 쪽이다.
    func testForcedBreakAtAPageEnd() async throws {
        let laid = try await Self.lay(
            (0 ..< 9).map { try HwpSynthetic.textParagraph("문단\n\($0)") },
            sectionDef: HwpSynthetic.sectionDef(pageHeight: 13000)
        )
        let split = try XCTUnwrap((1 ... 9).first {
            laid.locator.pageRange(of: Self.path($0))?.count == 2
        })
        let after = HwpEditPosition(path: Self.path(split), offset: 3)
        let pages = try XCTUnwrap(laid.locator.pageRange(of: after.path))
        for affinity in [HwpCaretAffinity.upstream, .downstream] {
            let drawn = try XCTUnwrap(laid.locator.textPosition(for: after, affinity: affinity))
            expect(drawn.pageIndex) == pages.upperBound
            expect(drawn.characterOffset) == 0
        }
    }

    /// 떠 있는 표가 뒤 쪽으로 밀리면 문단과 쪽의 차례가 어긋난다 — 그래도 찾는다.
    func testParagraphsOnPagesOutOfOrderAreFound() async throws {
        let laid = try await Self.lay(
            (0 ..< 60).map { try HwpSynthetic.textParagraph("문단 \($0)") },
            sectionDef: HwpSynthetic.sectionDef(pageHeight: 14000)
        )
        var shuffled = laid.document.pages
        expect(shuffled.count) >= 12
        shuffled.swapAt(5, 8)
        let moved = HwpEditorTextLocator(
            geometry: HwpSelectionGeometry(document: HwpDocument(
                pages: shuffled, metadata: HwpDocumentMetadata(pageCount: shuffled.count),
                unsupportedElements: []
            )),
            sections: laid.sections, index: laid.index, fontResolver: .testDeterministic
        )
        for paragraph in 1 ... 60 {
            let position = HwpEditPosition(path: Self.path(paragraph), offset: 1)
            let drawn = moved.textPosition(for: position)
            expect(drawn.flatMap { moved.editPosition(for: $0) }).to(
                equal(position), description: "\(paragraph)"
            )
        }
    }

    /// 번호가 짧아져 표식이 어긋난 조각의 글이 되풀이되면 어긋난 자리도 글자가 같다 — 앞 조각에
    /// 이어진 자리를 골라야 엉뚱한 글자를 고치지 않는다.
    func testRepeatedTextAfterARenumberedMarkerStaysAligned() async throws {
        let rows = [Int32(2720), 4820, 6920]
        var host = try HwpSynthetic.splitParagraphWithNoteMarkers(
            lines: [
                (characters: 5, marker: true), (characters: 5, marker: true),
                (characters: 320, marker: false),
            ],
            segments: [
                (location: 6920, height: 1500, textStart: 0),
                (location: 4820, height: 1500, textStart: 14),
            ] + (rows + rows + rows).enumerated().map {
                (location: $1, height: 1500, textStart: UInt32(28 + $0 * 35))
            }
        )
        host.ctrlHeaderArray = (1 ... 2).map { index in
            .footnote(HwpSynthetic.listControl(
                ctrlId: .footnote,
                paragraphs: [HwpSynthetic.noteParagraph(
                    " 각주 \(index)",
                    autoNumber: HwpSynthetic.autoNumberControl(kind: 1, decorationTail: ")")
                )]
            ))
        }
        let tail = try (0 ..< 2).map {
            try HwpSynthetic.lineSegParagraph(
                "뒤 문단 \($0)", segments: [(location: Int32(9020 + $0 * 2100), height: 1500)]
            )
        }
        let laid = try await EditorFixture.lay(
            sections: [HwpSynthetic.section(
                firstParagraphControls: [.section(HwpSynthetic.sectionDef(
                    footnoteNumberingMode: 2, footnoteStartingNumber: 9
                ))],
                bodyParagraphs: [host] + tail
            )],
            index: HwpIndex(from: HwpFile())
        )
        let paragraph = try XCTUnwrap(laid.locator.laidOutParagraph(
            at: HwpParagraphPath(sectionIndex: 0, paragraphIndex: 1), near: nil
        ))
        expect(paragraph.fragments.count) >= 5
        // 전제: 뒤 조각의 표식은 어긋나 있다.
        let last = try XCTUnwrap(paragraph.fragments.last)
        expect(HwpParagraphLayout.sourceFragmentStart(
            of: laid.locator.unit(of: last).attributedString
        )).toNot(equal(last.output.lowerBound))
        expect(paragraph.fragments.first?.output.lowerBound) == 0
        for (previous, next) in zip(paragraph.fragments, paragraph.fragments.dropFirst()) {
            expect(next.output.lowerBound) == previous.output.upperBound
        }
        expect(last.output.upperBound) == paragraph.map.outputLength
    }
}
