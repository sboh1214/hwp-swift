import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 조판이 편집을 뒤따라오는 동안에도 화면의 자리와 문서의 자리가 맞는지 본다.
@MainActor
final class HwpEditorLayoutModelTests: XCTestCase {
    /// 편집과 조판을 편집기처럼 잇고, 갱신이 올 때마다 자리를 확인한다.
    @MainActor
    private final class Bench {
        var engine: HwpEditableDocument
        let model: HwpEditorLayoutModel
        /// 고친 문단의 글.
        private var edited: Set<String> = [""]
        /// 갱신마다 지금 내용이 아닌 쪽이 몇이나 있었는가.
        private(set) var outdatedPages: [Int] = []
        private(set) var checkedPositions = 0

        init(paragraphs: Int, format: HwpDocumentFormat = .hwp) async throws {
            engine = try HwpEditableDocument(blank: format)
            let start = engine.startPosition
            let text = (0 ..< paragraphs).map { "문단\($0)." }.joined(separator: "\n")
            _ = try engine.replace(HwpEditRange(caret: start), with: text)
            model = HwpEditorLayoutModel(file: engine.file, fontResolver: .testDeterministic)
            model.start()
            await model.waitUntilComplete()
            model.onUpdate = { [weak self] _ in self?.check() }
        }

        func position(_ paragraph: Int, _ offset: Int) -> HwpEditPosition {
            let path = HwpEditPath(section: 0, paragraph: paragraph)
            return HwpEditPosition(path: path, offset: engine.startOffset(of: path) + offset)
        }

        func replace(_ start: HwpEditPosition, _ end: HwpEditPosition, _ text: String) throws {
            noteTexts(start.path.paragraph ... end.path.paragraph)
            let outcome = try XCTUnwrap(
                engine.replace(HwpEditRange(start: start, end: end), with: text)
            )
            model.update(
                file: engine.file, changes: outcome.changes, changesShapes: outcome.changesShapes
            )
            noteTexts(start.path.paragraph ... outcome.selection.end.path.paragraph)
        }

        private func noteTexts(_ paragraphs: ClosedRange<Int>) {
            for paragraph in paragraphs {
                edited.insert(text(position(paragraph, 0)))
            }
        }

        private func text(_ start: HwpEditPosition) -> String {
            engine.plainText(in: HwpEditRange(
                start: start,
                end: HwpEditPosition(path: start.path, offset: engine.length(of: start.path))
            ))
        }

        func undo() throws {
            let outcome = try XCTUnwrap(engine.undo())
            model.update(
                file: engine.file, changes: outcome.changes, changesShapes: outcome.changesShapes
            )
        }

        /// 문단마다 화면의 자리를 찾아, 거기 그려진 글이 그 문단의 글인지 본다. 아직 옛 모습인
        /// 쪽에 있거나 새로 생겨 화면에 없는 문단은 못 찾아도 되지만, 찾았으면 맞아야 한다.
        func check(isFinal: Bool = false) {
            let pages = model.document.pages.indices
            outdatedPages.append(pages.count { !model.isCurrent(page: $0) })
            for paragraph in engine.file.sectionArray[0].paragraph.indices {
                let position = position(paragraph, 0)
                guard let caret = model.caret(for: position) else {
                    expect(isFinal).to(beFalse(), description: "문단 \(paragraph)이 화면에 없다")
                    continue
                }
                checkedPositions += 1
                expect(self.model.rect(of: caret)).toNot(beNil())
                let place = caret.position
                let unit = model.geometry?.units(forPage: place.pageIndex)
                    .first { $0.blockIndex == place.blockIndex && $0.unitIndex == place.unitIndex }
                // 구역 정의 자리와 빈 문단의 자리 표시는 글이 아니다.
                let shown = (unit?.attributedString.string ?? "")
                    .filter { $0 != "\u{FFFC}" && $0 != " " }
                let text = text(position)
                if model.isCurrent(page: place.pageIndex) {
                    expect(shown) == text
                    expect(self.model.position(of: caret)) == position
                } else if !edited.contains(text) {
                    // 고친 문단은 옛 쪽에서 가까운 자리로 어림한다. 나머지는 번호가 밀려 있어도
                    // 같은 글을 가리켜야 한다.
                    expect(shown) == text
                    expect(self.model.position(of: caret)?.path) == position.path
                }
            }
        }

        func finish() async {
            await model.waitUntilComplete()
            expect(self.model.isComplete) == true
            check(isFinal: true)
            expect(self.outdatedPages.last) == 0
        }
    }

    func testPositionsHoldWhileLaterPagesAreStillOld() async throws {
        for format in [HwpDocumentFormat.hwp, .hwpx] {
            let bench = try await Bench(paragraphs: 400, format: format)
            expect(bench.model.document.pages.count) > 5
            // 기다리지 않고 잇달아 고친다: 나누기, 여러 문단 지우기, 되돌리기, 넣기.
            try bench.replace(bench.position(3, 1), bench.position(3, 1), "\n\n")
            bench.check()
            try bench.replace(bench.position(40, 0), bench.position(47, 2), "")
            bench.check()
            try bench.undo()
            bench.check()
            try bench.replace(bench.position(200, 0), bench.position(200, 0), "가\n나\n다\n")
            bench.check()
            await bench.finish()
            expect(bench.outdatedPages.max()) > 0
            expect(bench.checkedPositions) > 1000
        }
    }

    func testFinishedLayoutEqualsAFreshOne() async throws {
        let bench = try await Bench(paragraphs: 200)
        try bench.replace(bench.position(5, 0), bench.position(9, 1), "바꾼\n글")
        try bench.replace(bench.position(100, 0), bench.position(100, 2), "")
        await bench.finish()
        let fresh = HwpEditorLayoutModel(file: bench.engine.file, fontResolver: .testDeterministic)
        fresh.start()
        await fresh.waitUntilComplete()
        expect(bench.model.document.pages) == fresh.document.pages
    }

    func testUpdatesNameThePagesThatChanged() async throws {
        let bench = try await Bench(paragraphs: 400)
        let before = bench.model.document.pages
        var changed = IndexSet()
        bench.model.onUpdate = { changed.formUnion($0) }
        try bench.replace(bench.position(300, 0), bench.position(300, 0), "글자 ")
        await bench.model.waitUntilComplete()
        let after = bench.model.document.pages
        for page in after.indices where !before.indices.contains(page) || before[page] != after[page] {
            expect(changed.contains(page)).to(beTrue(), description: "\(page)쪽")
        }
        expect(changed.contains(0)) == false
        expect(changed).toNot(beEmpty())
    }

    func testMovingPositionsByChanges() {
        func position(_ paragraph: Int) -> HwpEditPosition {
            HwpEditPosition(path: HwpEditPath(section: 1, paragraph: paragraph), offset: 7)
        }
        func moved(_ paragraph: Int, _ change: HwpParagraphChange) -> Int {
            position(paragraph).moved(by: change).path.paragraph
        }
        let split = HwpParagraphChange(section: 1, firstParagraph: 4, oldCount: 1, newCount: 3)
        expect([3, 4, 5, 9].map { moved($0, split) }) == [3, 4, 7, 11]
        expect([3, 4, 5, 6, 7, 11].map { moved($0, split.inverse) }) == [3, 4, 4, 4, 5, 9]
        let removal = HwpParagraphChange(section: 1, firstParagraph: 2, oldCount: 3, newCount: 0)
        expect([1, 2, 4, 5].map { moved($0, removal) }) == [1, 2, 2, 2]
        let other = HwpParagraphChange(section: 0, firstParagraph: 0, oldCount: 1, newCount: 5)
        expect(moved(3, other)) == 3
        expect(position(3).moved(by: split).offset) == 7
    }
}
