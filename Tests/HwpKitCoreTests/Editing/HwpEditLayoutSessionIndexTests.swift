@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 고치지 않은 문단의 모습까지 바꾸는 입력 — 모양 표와, 기록에 빠진 구역.
    final class HwpEditLayoutSessionIndexTests: XCTestCase {
        /// 탭 정의는 글자·문단 모양과 따로 캐시된다. 표가 통째로 바뀌면 그것도 새로 읽어야 한다.
        func testChangedTabDefinitionReachesEveryPage() async throws {
            var tabbed = try HwpSynthetic.textParagraph("가")
            tabbed.setCharacters([
                HwpChar(type: .char, value: 0xAC00), HwpChar(type: .inline, value: 9),
                HwpChar(type: .char, value: 0xB098),
            ])
            var document = document(Array(repeating: tabbed, count: 60))
            document.setTabStops(at: 10000)
            let harness = try await opened(document)
            harness.document.setTabStops(at: 30000)
            try await relayout(harness, [change(paragraph: 1)])
        }

        /// 표에 없는 번호를 쓰던 문단은 그 번호로 새 모양이 더해지면 모습이 달라진다.
        /// 고친 문단에서 먼 쪽도, 실행 취소로 그 모양을 거둔 뒤에도 마찬가지다.
        func testAddedShapeReachesParagraphsThatAlreadyReferToIt() async throws {
            var body = try (0 ..< 120).map { try HwpSynthetic.textParagraph("문단 \($0)") }
            let added = UInt32(HwpIndex(from: HwpFile()).charShapes.count)
            body[0].paraCharShape.shapeId = [added]
            body[1].paraCharShape.shapeId = [added + 1]
            let big = try XCTUnwrap(
                EditedDocument.fixture("CharShape").index.charShapes.values
                    .max { $0.baseSize < $1.baseSize }
            )
            let harness = try await opened(document(body))
            let last = harness.document.sections[0].paragraph.count - 1
            for (label, shape, id) in [
                ("first", big, added), ("second", big, added + 1),
                ("undo second", nil, added + 1), ("undo first", nil, added),
            ] {
                harness.document.setCharShape(shape, id: id)
                try await relayout(harness, [change(paragraph: last)], label)
            }
        }

        /// 그 문단을 처음 조판한 때가 모양을 더한 뒤여도, 거두면 기본 모양으로 돌아간다.
        func testShapeAddedBeforeTheFirstLayoutIsTakenBack() async throws {
            var body = try (0 ..< 120).map { try HwpSynthetic.textParagraph("문단 \($0)") }
            let added = UInt32(HwpIndex(from: HwpFile()).charShapes.count)
            body[0].paraCharShape.shapeId = [added]
            let big = try XCTUnwrap(
                EditedDocument.fixture("CharShape").index.charShapes.values
                    .max { $0.baseSize < $1.baseSize }
            )
            let harness = EditLayoutSessionHarness(document(body))
            for shape in [big, nil] {
                harness.document.setCharShape(shape, id: added)
                try await relayout(harness, [change(paragraph: 120)], "\(shape == nil)")
            }
        }

        func testAddedParagraphShapeReachesParagraphsThatAlreadyReferToIt() async throws {
            let base = HwpIndex(from: HwpFile())
            let added = base.paraShapes.count
            var body = try (0 ..< 120).map { try HwpSynthetic.textParagraph("문단 \($0)") }
            body[0].setParaShape(UInt16(added))
            let harness = try await opened(document(body))
            harness.document.replaceIndex(paraShapes: base.paraShapes.merging(
                [UInt32(added): HwpParaShape(
                    property1: 0, marginLeft: 8000, tabDefId: 0, numberingOrBulletId: 0
                )]
            ) { $1 })
            try await relayout(harness, [change(paragraph: 120)])
        }

        /// 없는 번호는 본문 문단만이 아니라 각주 안 문단, 번호 정의, 쪽 번호 스타일에도 있을 수 있다.
        func testUndefinedShapesAreFoundWhereverTheyAreUsed() throws {
            var edited = document([])
            let known = edited.index
            let added = UInt32(known.charShapes.count)
            edited.setCharShape(known.charShapes[0], id: added)
            let extended = edited.index
            func isFound(
                _ index: HwpIndex, _ paragraph: CoreHwp.HwpParagraph? = nil
            ) -> Bool {
                HwpUndefinedShapes(
                    in: paragraph.map { document([$0]).sections } ?? [], index: index
                ).areRedefined(from: known, to: extended)
            }
            func paragraph(_ shape: UInt32) throws -> CoreHwp.HwpParagraph {
                var paragraph = try HwpSynthetic.textParagraph("가")
                paragraph.paraCharShape.shapeId = [shape]
                return paragraph
            }
            expect(isFound(known, try paragraph(0))) == false
            expect(isFound(known, try paragraph(added))) == true
            // 표가 자라도 닿지 않는 번호는 상관없다.
            expect(isFound(known, try paragraph(added + 1))) == false
            var host = try paragraph(0)
            host.ctrlHeaderArray = [try XCTUnwrap(
                HwpSynthetic.noteControl(.footnote, paragraphs: [paragraph(added)])
            )]
            expect(isFound(known, host)) == true
            var commented = try paragraph(0)
            commented.memoParagraphGroups = [[try paragraph(added)]]
            expect(isFound(known, commented)) == true

            func index(pageNumberShape id: UInt16) -> HwpIndex {
                HwpSynthetic.outlineIndex(styles: [0: CoreHwp.HwpStyle(
                    "", HwpPageChromeBuilder.pageNumberStyleEnglishName,
                    nextId: 0, paraShapeId: 0, charShapeId: id
                )])
            }
            expect(isFound(index(pageNumberShape: UInt16(added)))) == true
            expect(isFound(index(pageNumberShape: UInt16(added + 1)))) == false

            func index(numberingShape id: Int32) -> HwpIndex {
                var numbering = HwpSynthetic.numberingDefinition()
                numbering.formatArray[2] = CoreHwp.HwpNumberingFormat(
                    property: CoreHwp.HwpParaHeadInfo(
                        alignment: .left, useInstWidth: true, autoIndent: true,
                        textOffsetType: .percent, numberFormat: 0, textOffset: 50, charShapeId: id
                    ).bytes, formatLength: 3, format: "^3."
                )
                return HwpSynthetic.outlineIndex(numberings: [0: numbering])
            }
            expect(isFound(index(numberingShape: Int32(added)))) == true
            // 음수는 문단의 글자 모양을 따른다는 뜻이다.
            expect(isFound(index(numberingShape: -1))) == false
        }

        /// 문단 수가 달라진 구역은 기록에 없어도, 기록한 구역이 없는 번호여도 옛 쪽을 남기지 않는다.
        func testUnlistedParagraphCountChangeIsNoticed() async throws {
            let harness = try await EditLayoutSessionHarness.opened("multi-section")
            let last = harness.document.sections.count - 1
            harness.document.sections[last].paragraph.append(
                try HwpSynthetic.textParagraph("새 문단")
            )
            try await relayout(harness, [change(paragraph: 0)], "unlisted section")
            _ = harness.document.append("가", section: last, paragraph: 0)
            try await relayout(
                harness,
                [.init(section: 99, firstParagraph: 0, oldCount: 1, newCount: 1)], "no such section"
            )
        }

        // MARK: 도우미

        private func change(paragraph: Int) -> HwpRelayoutRequest.Change {
            .init(section: 0, firstParagraph: paragraph, oldCount: 1, newCount: 1)
        }

        private func document(_ body: [CoreHwp.HwpParagraph]) -> EditedDocument {
            EditedDocument(sections: [HwpSynthetic.section(
                firstParagraphControls: [.section(HwpSynthetic.sectionDef())], bodyParagraphs: body
            )])
        }

        private func opened(_ document: EditedDocument) async throws -> EditLayoutSessionHarness {
            let harness = EditLayoutSessionHarness(document)
            let log = LayoutUpdateLog()
            await harness.session.layoutAll { log.append($0) }
            try await harness.verify(log.updates, "initial")
            expect(log.updates.last?.pages.count) > 1
            return harness
        }

        private func relayout(
            _ harness: EditLayoutSessionHarness, _ changes: [HwpRelayoutRequest.Change],
            _ label: String = ""
        ) async throws {
            var request = harness.request(changes)
            request.index = harness.document.index
            let log = LayoutUpdateLog()
            await harness.session.relayout(request) { log.append($0) }
            try await harness.verify(log.updates, label)
        }
    }
#endif
