import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션이 있는 문서의 편집 — 셀은 고치고 캡션에는 캐럿이 서지 않으며, 번호는 편집을 따라간다.
    final class HwpCaptionEditTests: XCTestCase {
        private typealias Support = TableCaptionSupport
        private typealias Change = HwpRelayoutRequest.Change

        private func captioned(
            _ direction: Support.Direction = .bottom
        ) throws -> CoreHwp.HwpParagraph {
            Support.host(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(direction)), treatAsChar: false
            ))
        }

        /// 문단 `count`개마다 캡션 있는 표가 하나씩 있는 문서.
        private func document(tables: Int, spacing count: Int) throws -> EditedDocument {
            EditedDocument(sections: [Support.section(try (0 ..< tables).flatMap { table in
                try [captioned(table.isMultiple(of: 2) ? .bottom : .top)]
                    + (0 ..< count).map { try HwpSynthetic.textParagraph("문단 \(table)-\($0)") }
            })])
        }

        func testCaretEntersTheCellButNotTheCaption() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                let laid = try await EditorFixture.lay(
                    sections: [Support.section([try captioned(direction)])],
                    index: HwpIndex(from: CoreHwp.HwpFile())
                )
                let placed = Support.placed(on: laid.document.pages[0])
                let table = try XCTUnwrap(placed.first { $0.kind == .table }).frame
                let caption = try XCTUnwrap(placed.first { $0.kind == .textbox }).frame

                let inCell = try XCTUnwrap(laid.locator.caret(
                    at: CGPoint(x: table.midX, y: table.midY), pageIndex: 0
                ))
                let position = try XCTUnwrap(laid.locator.editPosition(for: inCell.position))
                expect(position.path) == HwpEditPath(
                    section: 0, paragraph: 1, steps: [.init(control: 0, cell: 0, paragraph: 0)]
                )
                expect(laid.locator.caret(
                    at: CGPoint(x: caption.midX, y: caption.midY), pageIndex: 0
                )).to(beNil(), description: "\(direction)")

                let units = laid.geometry.units(forPage: 0)
                let unit = try XCTUnwrap(units.first {
                    $0.attributedString.string.hasPrefix("표")
                })
                expect(laid.locator.editPosition(for: HwpTextPosition(
                    pageIndex: 0, blockIndex: unit.blockIndex, unitIndex: unit.unitIndex,
                    characterOffset: 0
                ))).to(beNil(), description: "\(direction)")
            }
        }

        /// 캡션이 있는 표를 품은 제목 행이 옆 단에 되풀이되면, 되풀이된 칸에는 캐럿이 서지 않는다.
        func testCaretDoesNotEnterARepeatedHeaderHoldingACaptionedTable() async throws {
            let table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 15000, rowHeights: Array(repeating: 6000, count: 16),
                property: 2 | 1 << 2, headerRowCount: 1,
                cellParagraphs: try (0 ..< 16).map { row in
                    [row == 0 ? [try HwpSynthetic.textParagraph("제목"), try captioned()]
                        : [try HwpSynthetic.textParagraph("칸 \(row)")]]
                }
            ), treatAsChar: false)
            var band = try HwpSynthetic.textParagraph("새 단")
            band.ctrlHeaderArray = [.column(HwpSynthetic.column(count: 2, spacing: 1000))]
            let laid = try await EditorFixture.lay(
                sections: [Support.section([band, Support.host(table, suffix: "")])],
                index: HwpIndex(from: CoreHwp.HwpFile())
            )
            let tables = laid.document.pages[0].blocks.filter { $0.kind == .table }
            expect(tables.count) == 2
            for (offset, block) in tables.enumerated() {
                guard case let .table(frame) = block.payload else { continue }
                let cell = try XCTUnwrap(frame.rows.first?.cells.first)
                expect(cell.nestedTables.first?.caption).toNot(beNil(), description: "\(offset)")
                let nested = try XCTUnwrap(cell.nestedTables.first)
                let caption = try XCTUnwrap(nested.caption).rect
                // 제목 글, 안쪽 표의 칸, 표와 캡션 사이.
                for y in [
                    cell.cellFrame.minY + 4, nested.rect.midY, (nested.rect.maxY + caption.minY) / 2,
                ] {
                    let caret = laid.locator.caret(at: CGPoint(
                        x: block.frame.minX + 12, y: block.frame.minY + y
                    ), pageIndex: 0)
                    expect(caret == nil).to(equal(offset == 1), description: "\(offset) \(y)")
                }
                // 되풀이되지 않는 행에는 선다.
                let row = try XCTUnwrap(frame.rows.last?.rowFrame)
                expect(laid.locator.caret(at: CGPoint(
                    x: block.frame.minX + 12, y: block.frame.minY + row.midY
                ), pageIndex: 0)).toNot(beNil(), description: "\(offset)")
            }
        }

        /// 칸 안에서 겹치는 표는 위에 그려진 표의 칸을 누른다. 위에 그려진 캡션은 글이 있는 자리만 아래 표를
        /// 가린다.
        func testCaretEntersTheTableDrawnOnTop() async throws {
            let captioned = HwpSynthetic.placed(
                try Support.table(text: "캡션", caption: Support.caption(.top)), treatAsChar: false
            )
            for (wrap, order) in [
                (CoreHwp.HwpCommonCtrlTextWrap.behindText, Int32(9)), (.inFrontOfText, -1),
                (.inFrontOfText, 1),
            ] {
                for overlayFirst in [true, false] {
                    var overlay = HwpSynthetic.placed(
                        try Support.table(rows: 3, text: "겹침", caption: nil),
                        treatAsChar: false, textWrap: wrap
                    )
                    overlay.commonCtrlProperty.zOrder = order
                    let outer = HwpSynthetic.placed(try Support.table(caption: nil, cell: [
                        Support.host(
                            overlayFirst ? overlay : captioned, overlayFirst ? captioned : overlay,
                            suffix: ""
                        ),
                    ]), treatAsChar: false)
                    let laid = try await EditorFixture.lay(
                        sections: [Support.section([Support.host(outer)])],
                        index: HwpIndex(from: CoreHwp.HwpFile())
                    )
                    let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .table })
                    guard case let .table(frame)? = block.payload else { return fail() }
                    let nested = try XCTUnwrap(frame.rows.first?.cells.first).nestedTables
                    let front = try XCTUnwrap(nested.first { $0.caption != nil })
                    let name = "\(wrap) \(order) \(overlayFirst)"
                    let caption = try XCTUnwrap(front.caption).rect
                    func control(at rect: CGRect, x: CGFloat = 150) -> Int? {
                        laid.locator.caret(at: CGPoint(
                            x: block.frame.minX + rect.minX + x, y: block.frame.minY + rect.midY
                        ), pageIndex: 0).flatMap { laid.locator.editPosition(for: $0.position) }?
                            .path.steps.last?.control
                    }
                    // 뒤에 두거나 차례가 앞인 표는 가려지고, 차례가 뒤인 표는 덮는다.
                    let overlayIndex = overlayFirst ? 0 : 1
                    let covers = order == 1
                    expect(control(at: front.rect))
                        .to(equal(covers ? overlayIndex : 1 - overlayIndex), description: name)
                    expect(control(at: caption)).to(equal(overlayIndex), description: name)
                    let inCaption = control(at: caption, x: 4)
                    if covers {
                        expect(inCaption).to(equal(overlayIndex), description: name)
                    } else {
                        expect(inCaption).to(beNil(), description: name)
                    }
                }
            }
        }

        /// 어떤 편집이든 처음부터 매긴 번호와 같다.
        func testUpdatedCaptionNumbersMatchGeneration() throws {
            var base = try document(tables: 4, spacing: 2)
            var header = CoreHwp.HwpCtrlHeader(
                ctrlId: CoreHwp.HwpCommonCtrlId.rectangle.rawValue, rawPayload: Data()
            )
            header.numberingSteps = [.object(.table)]
            var shape = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            shape.ctrlHeaderArray = [.notImplemented(header)]
            base.sections[0].paragraph.insert(shape, at: 5)
            // 번호 종류가 없는 `.hwp`의 묶음. 묶인 글상자에 표가 있다.
            var group = HwpSynthetic.inlineShapeObject(width: 1000, height: 1000)
            group.shapeComponentArray[0].unknownChildren = [CoreHwp.HwpUnknownRecord(
                tagId: CoreHwp.HwpSectionTag.shapeComponent.rawValue, level: 0, payload: Data(), children: [.init(
                    tagId: CoreHwp.HwpSectionTag.paraHeader.rawValue, level: 0, payload: Data(), children: [.init(
                        tagId: CoreHwp.HwpSectionTag.ctrlHeader.rawValue, level: 0,
                        payload: Data([UInt32(CoreHwp.HwpCommonCtrlId.table.rawValue), 2 << 26].flatMap { word in
                            withUnsafeBytes(of: word.littleEndian, Array.init)
                        })
                    )]
                )]
            )]
            shape.ctrlHeaderArray = [.genShapeObject(group)]
            base.sections[0].paragraph.insert(shape, at: 3)
            let numbering = HwpParagraphNumbering.generate(
                sections: base.sections, index: base.index
            )
            func check(
                _ label: String, _ body: (inout EditedDocument) throws -> Change
            ) throws -> HwpParagraphNumbering {
                var edited = base
                let edits = HwpLayoutEdit.sectionEdits(
                    [try body(&edited)], from: base.sections, to: edited.sections
                )
                let updated = numbering.updated(
                    by: edits, from: .init(sections: base.sections, index: base.index),
                    to: .init(sections: edited.sections, index: edited.index)
                )
                let expected = HwpParagraphNumbering.generate(
                    sections: edited.sections, index: edited.index
                )
                expect(updated).to(equal(expected), description: label)
                return updated
            }
            for paragraph in base.sections[0].paragraph.indices {
                let typed = try check("type \(paragraph)") {
                    $0.append("가", section: 0, paragraph: paragraph)
                }
                expect(typed.sharesStorage(with: numbering)) == true
                _ = try check("insert \(paragraph)") {
                    try $0.insert(["나"], section: 0, after: paragraph)
                }
                _ = try check("remove \(paragraph)") {
                    $0.remove(section: 0, paragraphs: paragraph ..< paragraph + 1)
                }
            }
        }

        /// 고친 문단에 컨트롤이 아주 많으면 끝까지 훑지 않고 번호를 다시 만든다.
        func testLookingForNumbersInAnEditIsBounded() throws {
            func bookmarks(_ count: Int) -> [CoreHwp.HwpCtrlId] {
                Array(repeating: HwpSynthetic.bookmarkControl("표시"), count: count)
            }
            for (count, isKept) in [(10, true), (3000, false)] {
                var plain = try HwpSynthetic.textParagraph("글")
                plain.ctrlHeaderArray = bookmarks(count)
                var hidden = try HwpSynthetic.textParagraph("글")
                hidden.ctrlHeaderArray = bookmarks(count)
                let holder = Support.host(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.bottom, paragraphs: [hidden])), treatAsChar: false
                ))
                var shape = HwpSynthetic.inlineShapeObject(width: 1000, height: 1000)
                shape.shapeComponentArray = Array(repeating: shape.shapeComponentArray[0], count: count * 2)
                var drawn = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "글")
                drawn.ctrlHeaderArray = [.genShapeObject(shape)]
                for (name, paragraph) in [("body", plain), ("caption", holder), ("components", drawn)] {
                    let base = EditedDocument(sections: [Support.section([try captioned(), paragraph])])
                    let numbering = HwpParagraphNumbering.generate(sections: base.sections, index: base.index)
                    var edited = base
                    let edits = HwpLayoutEdit.sectionEdits(
                        [edited.append("가", section: 0, paragraph: 2)], from: base.sections, to: edited.sections
                    )
                    let updated = numbering.updated(
                        by: edits, from: .init(sections: base.sections, index: base.index),
                        to: .init(sections: edited.sections, index: edited.index)
                    )
                    expect(updated).to(equal(numbering), description: "\(name) \(count)")
                    expect(updated.sharesStorage(with: numbering)).to(equal(isKept), description: "\(name) \(count)")
                }
            }
        }

        /// 표를 지우면 뒤 표들의 번호가 당겨지고, 화면은 처음부터 조판한 것과 같다.
        func testRelayoutRenumbersTheLaterCaptions() async throws {
            let harness = EditLayoutSessionHarness(try document(tables: 6, spacing: 25))
            let log = LayoutUpdateLog()
            await harness.session.layoutAll { log.append($0) }
            try await harness.verify(log.updates, "initial")

            func texts(_ updates: [HwpLayoutUpdate]) throws -> [String] {
                try XCTUnwrap(updates.last).pages.flatMap(Support.placed)
                    .filter { $0.kind == .textbox }.map(\.text)
            }
            expect(try texts(log.updates)) == (1 ... 6).map { "표 \($0)" }

            let removed = try await harness.edit("remove the second table") {
                $0.remove(section: 0, paragraphs: 27 ..< 28)
            }
            expect(try texts(removed)) == (1 ... 5).map { "표 \($0)" }

            let table = try captioned()
            let inserted = try await harness.edit("insert a table first") {
                $0.sections[0].paragraph.insert(table, at: 1)
                $0.clearLineCaches(section: 0, from: 1)
                return Change(section: 0, firstParagraph: 1, oldCount: 0, newCount: 1)
            }
            expect(try texts(inserted)) == (1 ... 6).map { "표 \($0)" }

            try await harness.edit("type in the middle") {
                $0.append("글자", section: 0, paragraph: 60)
            }
        }
    }
#endif
