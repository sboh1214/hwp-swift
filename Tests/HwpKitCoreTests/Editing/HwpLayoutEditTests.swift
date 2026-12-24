@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 편집 구간의 계산과 번호 표의 재사용.
    final class HwpLayoutEditTests: XCTestCase {
        private typealias Change = HwpRelayoutRequest.Change

        private func sections(_ counts: [Int]) throws -> [CoreHwp.HwpSection] {
            try counts.map { count in
                HwpSynthetic.section(
                    firstParagraphControls: [],
                    bodyParagraphs: try (1 ..< count).map {
                        try HwpSynthetic.lineSegParagraph(
                            "\($0)", segments: [(location: 0, height: 1000)]
                        )
                    }
                )
            }
        }

        // MARK: 구간

        func testSequentialChangesMergeIntoOneRange() throws {
            // 3번을 둘로 나누고(→ 21개), 새 번호로 10·11번을 합친다(→ 20개).
            let edits = HwpLayoutEdit.sectionEdits([
                Change(section: 0, firstParagraph: 3, oldCount: 1, newCount: 2),
                Change(section: 0, firstParagraph: 10, oldCount: 2, newCount: 1),
            ], from: try sections([20]), to: try sections([20]))
            expect(edits) == [HwpSectionEdit(section: 0, first: 3, oldCount: 8, newCount: 8)]
        }

        func testChangesInDifferentSectionsStaySeparate() throws {
            let edits = HwpLayoutEdit.sectionEdits([
                Change(section: 1, firstParagraph: 2, oldCount: 1, newCount: 1),
                Change(section: 0, firstParagraph: 4, oldCount: 0, newCount: 1),
            ], from: try sections([5, 5]), to: try sections([6, 5]))
            expect(edits) == [
                HwpSectionEdit(section: 0, first: 4, oldCount: 0, newCount: 1),
                HwpSectionEdit(section: 1, first: 2, oldCount: 1, newCount: 1),
            ]
        }

        func testImpossibleChangeCoversTheWholeSection() throws {
            let whole = [HwpSectionEdit(section: 0, first: 0, oldCount: 5, newCount: 6)]
            for change in [
                Change(section: 0, firstParagraph: 1, oldCount: 1, newCount: 1),
                Change(section: 0, firstParagraph: 5, oldCount: 1, newCount: 2),
                Change(section: 0, firstParagraph: Int.min, oldCount: Int.max, newCount: 0),
            ] {
                expect(HwpLayoutEdit.sectionEdits(
                    [change], from: try self.sections([5]), to: try self.sections([6])
                )) == whole
            }
            expect(HwpLayoutEdit.sectionEdits(
                [Change(section: 9, firstParagraph: 0, oldCount: 1, newCount: 1)],
                from: try self.sections([5]), to: try self.sections([5])
            )) == [HwpSectionEdit(section: 0, first: 0, oldCount: 5, newCount: 5)]
            expect(HwpLayoutEdit.sectionEdits(
                [], from: try self.sections([5, 4]), to: try self.sections([5, 6])
            )) == [HwpSectionEdit(section: 1, first: 0, oldCount: 4, newCount: 6)]
        }

        func testInvalidationReachesTheLastChangedLineCache() throws {
            let old = try sections([10, 3])
            let edit = HwpSectionEdit(section: 0, first: 2, oldCount: 1, newCount: 1)
            func end(clearing range: Range<Int>) -> HwpLayoutCursor {
                var new = old
                for index in range {
                    new[0].paragraph[index].paraLineSeg.paraLineSegInternalArray = []
                }
                return HwpLayoutEdit.invalidation(of: edit, from: old, to: new).end
            }
            expect(end(clearing: 2 ..< 3)) == HwpLayoutCursor(section: 0, paragraph: 3)
            expect(end(clearing: 2 ..< 7)) == HwpLayoutCursor(section: 0, paragraph: 7)
            expect(end(clearing: 2 ..< 10)) == HwpLayoutCursor(section: 1, paragraph: 0)
        }

        func testParagraphCountChangeInvalidatesTheRestOfTheSection() throws {
            let edit = HwpSectionEdit(section: 0, first: 2, oldCount: 0, newCount: 1)
            let range = HwpLayoutEdit.invalidation(
                of: edit, from: try sections([10, 3]), to: try sections([11, 3])
            )
            expect(range.start) == HwpLayoutCursor(section: 0, paragraph: 2)
            expect(range.end) == HwpLayoutCursor(section: 1, paragraph: 0)
        }

        // MARK: 번호

        /// 어떤 편집이든 새로 만든 표와 같고, 번호 문단을 건드리지 않으면 표를 다시 쓴다.
        func testUpdatedNumberingMatchesGeneration() throws {
            for id in ["numbering-sequence", "outline-numbering", "noori"] {
                let base = try EditedDocument.fixture(id)
                let numbering = HwpParagraphNumbering.generate(
                    sections: base.sections, index: base.index
                )
                var reused = 0
                var shifted = 0
                for section in base.sections.indices {
                    for paragraph in base.sections[section].paragraph.indices {
                        let typed = try check(base, numbering, "\(id) type") {
                            $0.append("가", section: section, paragraph: paragraph)
                        }
                        expect(typed.sharesStorage(with: numbering)) == true
                        reused += 1
                        _ = try check(base, numbering, "\(id) insert") {
                            try $0.insert(["나", "다"], section: section, after: paragraph)
                        }
                        let removed = try check(base, numbering, "\(id) remove") {
                            $0.remove(section: section, paragraphs: paragraph ..< paragraph + 1)
                        }
                        shifted += removed.paths.count == numbering.paths.count ? 1 : 0
                        for shape in try headingShapes(in: base.index) {
                            _ = try check(base, numbering, "\(id) shape \(shape)") {
                                $0.sections[section].paragraph[paragraph].setParaShape(shape)
                                return Change(
                                    section: section, firstParagraph: paragraph,
                                    oldCount: 1, newCount: 1
                                )
                            }
                        }
                    }
                }
                expect(reused) > 0
                expect(shifted) > 0
            }
        }

        /// 번호가 붙는 문단 모양과 안 붙는 문단 모양 하나씩.
        private func headingShapes(in index: HwpIndex) throws -> [UInt16] {
            try [[1, 2], [0]].map { types in
                let shapes = index.paraShapes.filter {
                    types.contains(Int($0.value.property1Info.headingTypeRawValue))
                }
                return UInt16(try XCTUnwrap(shapes.keys.min()))
            }
        }

        private func check(
            _ base: EditedDocument, _ numbering: HwpParagraphNumbering, _ label: String,
            _ body: (inout EditedDocument) throws -> Change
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
            expect(updated).to(equal(expected), description: "\(label) \(edits)")
            return updated
        }

        func testDifferingRangeCoversEveryChangedNumber() throws {
            let base = try EditedDocument.fixture("numbering-sequence")
            let numbering = HwpParagraphNumbering.generate(
                sections: base.sections, index: base.index
            )
            expect(numbering.differingRange(from: numbering)).to(beNil())
            let middle = try XCTUnwrap(numbering.paths.dropFirst(numbering.paths.count / 2).first)
            var edited = base
            _ = edited.remove(
                section: middle.paragraph.sectionIndex,
                paragraphs: middle.paragraph.paragraphIndex ..< middle.paragraph.paragraphIndex + 1
            )
            let changed = HwpParagraphNumbering.generate(
                sections: edited.sections, index: edited.index
            )
            let range = try XCTUnwrap(changed.differingRange(from: numbering))
            for path in Set(numbering.paths).union(changed.paths)
                where numbering.numbers[path] != changed.numbers[path]
            {
                let cursor = HwpLayoutCursor(
                    section: path.paragraph.sectionIndex, paragraph: path.paragraph.paragraphIndex
                )
                expect(range.start <= cursor && cursor < range.end) == true
            }
        }

        // MARK: 모양 표

        /// 표를 잘못 견주어 늘 "다르다"고 하면 글자 모양을 바꿀 때마다 문서 전체를 조판한다.
        func testAppendedShapeKeepsEarlierPagesAndRemovedShapeDropsTheCache() throws {
            var document = try EditedDocument.fixture("CharShape")
            let base = document.index
            let added = UInt32(base.charShapes.count)
            document.setCharShape(base.charShapes[0], id: added)
            let extended = document.index
            expect(base.sharesBase(with: extended, counts: base.baseCounts)) == true
            expect(base.isExtended(by: extended)) == true
            expect(extended.isExtended(by: base)) == false
            expect(extended.sharesBase(with: base, counts: base.baseCounts)) == true
            document.setCharShape(nil, id: 0)
            expect(base.sharesBase(with: document.index, counts: base.baseCounts)) == false
        }

        // MARK: 내보내는 간격

        func testPublishIntervalGrowsAndNeverOverflows() {
            var schedule = HwpPublishSchedule(batchSize: 24, startsSmall: true)
            expect(schedule.isDue(pageCount: 1)) == true
            schedule.didPublish(pageCount: 1)
            expect(schedule.isDue(pageCount: 2)) == false
            expect(schedule.isDue(pageCount: 3)) == true
            var huge = HwpPublishSchedule(batchSize: Int.max, startsSmall: false)
            huge.didPublish(pageCount: 5)
            expect(huge.isDue(pageCount: 1_000_000)) == false
        }

        // MARK: 비교기

        /// 비교기가 눈을 감고 있으면 이 폴더의 다른 테스트는 모두 헛것이다.
        func testDeepComparisonSeesAttributesAndPaintCommands() async throws {
            var document = try EditedDocument.fixture("CharShape")
            let pages = try await document.pagesFromScratch(absoluteCacheMode: true).pages
            expect(LayoutDeepComparison.difference(pages, pages)).to(beNil())
            let plain = NSAttributedString(string: "가나", attributes: [.init("k"): 1])
            let other = NSAttributedString(string: "가나", attributes: [.init("k"): 2])
            expect(LayoutDeepComparison.difference(plain, other, path: "text")) == "text@0: k"
            _ = document.append("가", section: 0, paragraph: 1)
            let retyped = try await document.pagesFromScratch(absoluteCacheMode: true).pages
            expect(LayoutDeepComparison.difference(pages, retyped)).toNot(beNil())
            // 글자는 같고 색만 다른 paint list — `HwpPage`의 `==`가 놓치는 차이다.
            let page = try XCTUnwrap(pages.first)
            let bare = HwpPage(
                size: page.size, margins: page.margins, blocks: page.blocks,
                pageNumber: page.pageNumber, paintList: HwpPaintList(commands: [])
            )
            expect(LayoutDeepComparison.difference([page], [bare])).toNot(beNil())
        }
    }
#endif
