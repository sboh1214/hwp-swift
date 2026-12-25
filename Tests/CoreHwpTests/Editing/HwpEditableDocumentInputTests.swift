@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 입력기가 묻는 글·거리·자리가 서로 맞는가. 하나라도 어긋나면 입력기는 엉뚱한 글자를 바꾼다.
final class HwpEditableDocumentInputTests: XCTestCase {
    private typealias Support = EditableDocumentSupport

    private static let ids: Set<String> = [
        "noori", "plain-text-minimal", "multi-section", "footnote-endnote", "table-cell-spacing",
    ]

    private func documents() throws -> [(name: String, document: HwpEditableDocument)] {
        let documents = try Support.samples().filter { Self.ids.contains($0.id) }.map {
            try ($0.name, HwpEditableDocument(data: $0.data))
        }
        expect(documents.count) >= 6
        return documents
    }

    private func stops(in document: HwpEditableDocument, _ path: HwpEditPath) -> [HwpEditPosition] {
        document.paragraph(at: path).map { paragraph in
            HwpCaretStops(paragraph).offsets.map { HwpEditPosition(path: path, offset: $0) }
        } ?? []
    }

    /// 같은 목록의 두 자리는 거리만큼 가면 서로에게 닿고, 그 사이 글의 길이가 거리와 같다.
    func testDistanceTextAndPositionAgree() throws {
        var generator = SeededGenerator(state: 7)
        for (name, document) in try documents() {
            let lists = Dictionary(grouping: Support.paths(in: document)) {
                $0.steps.isEmpty ? HwpEditPath(section: 0, paragraph: 0) : $0.sibling(at: 0)
            }.values.map { $0.flatMap { stops(in: document, $0) } }
            var checked = 0
            for list in lists {
                for _ in 0 ..< 40 {
                    guard let first = list.randomElement(using: &generator),
                          let second = list.randomElement(using: &generator)
                    else { continue }
                    let distance = document.inputDistance(from: first, to: second)
                    let text = document.inputText(in: document.range(from: first, to: second))
                    let isRoundTrip = text.utf16.count == abs(distance)
                        && document.position(from: first, inputDistance: distance) == second
                        && document.inputDistance(from: second, to: first) == -distance
                        && document.order(of: first, relativeTo: second).signum()
                        == -distance.signum()
                    expect(isRoundTrip).to(beTrue(), description: "\(name) \(first) → \(second)")
                    checked += 1
                }
            }
            expect(checked).to(beGreaterThanOrEqualTo(40), description: name)
        }
    }

    /// 표를 넘나드는 구간도 글과 거리의 길이가 같다.
    func testDistanceAcrossATableCountsItAsAnObject() throws {
        for (name, document) in try documents() {
            let paths = Support.paths(in: document)
            guard let cell = paths.first(where: { !$0.steps.isEmpty }) else { continue }
            let inside = HwpEditPosition(path: cell, offset: document.startOffset(of: cell))
            for outside in [document.startPosition, document.endPosition] {
                let range = document.range(from: outside, to: inside)
                let distance = document.inputDistance(from: outside, to: inside)
                expect(document.inputText(in: range).utf16.count)
                    .to(equal(abs(distance)), description: name)
                expect(distance < 0)
                    .to(equal(document.order(of: inside, relativeTo: outside) < 0), description: name)
            }
        }
    }

    /// 셀 안에서는 그 셀이 문서 전체다. 밖으로 나가는 자리는 없다.
    func testInputStaysInTheCell() throws {
        var checked = 0
        for (name, document) in try documents() {
            let body = document.inputBounds(around: document.startPosition.path)
            expect(body).to(
                equal(HwpEditRange(start: document.startPosition, end: document.endPosition)),
                description: name
            )
            for path in Support.paths(in: document) where !path.steps.isEmpty {
                let bounds = document.inputBounds(around: path)
                expect(bounds.start.path).to(equal(path.sibling(at: 0)), description: name)
                expect(bounds.end.path.isInSameList(as: path)).to(beTrue(), description: name)
                let length = document.inputDistance(from: bounds.start, to: bounds.end)
                expect(document.position(from: bounds.start, inputDistance: length)) == bounds.end
                expect(document.position(from: bounds.end, inputDistance: 1)).to(beNil(), description: name)
                expect(document.position(from: bounds.start, inputDistance: -length - 1000))
                    .to(beNil(), description: name)
                checked += 1
            }
        }
        expect(checked) > 100
    }

    /// 같은 표의 두 셀은 셀 순서대로 앞뒤가 정해진다.
    func testCellsAreOrdered() throws {
        for (name, document) in try documents() {
            let cells = Support.paths(in: document).filter { $0.steps.count == 1 }
            for (cell, next) in zip(cells, cells.dropFirst())
                where cell.sibling(at: 0) != next.sibling(at: 0)
            {
                let first = HwpEditPosition(path: cell, offset: 0)
                let second = HwpEditPosition(path: next, offset: 0)
                expect(document.order(of: first, relativeTo: second))
                    .to(beLessThan(0), description: "\(name) \(cell)")
                expect(document.order(of: second, relativeTo: first))
                    .to(beGreaterThan(0), description: "\(name) \(cell)")
                expect(document.order(of: first, relativeTo: first)) == 0
            }
        }
    }

    /// 단어로 옮기면 문서 끝까지 갔다가 처음으로 돌아온다. 한 번에 문단을 둘 넘지 않는다.
    func testWordMovementReachesBothEnds() throws {
        for (name, document) in try documents() {
            for forward in [true, false] {
                var position = forward ? document.startPosition : document.endPosition
                let goal = forward ? document.endPosition : document.startPosition
                var steps = 0
                while let next = document.position(byWordFrom: position, forward: forward) {
                    let order = document.order(of: next, relativeTo: position)
                    guard forward ? order > 0 : order < 0 else {
                        fail("\(name): \(position)에서 \(next)로 거꾸로 갔다")
                        break
                    }
                    position = next
                    steps += 1
                }
                expect(position).to(equal(goal), description: name)
                expect(steps).to(beGreaterThan(1), description: name)
            }
        }
    }

    func testWordAndParagraphRanges() throws {
        for format in [HwpDocumentFormat.hwp, .hwpx] {
            var document = try HwpEditableDocument(blank: format)
            let caret = HwpEditRange(caret: document.startPosition)
            // 빈 문단에서는 고를 단어가 없다.
            expect(document.wordRange(at: caret.start)) == caret
            try document.replace(caret, with: "한글 문서,  test_1", kind: .typing)
            let start = caret.start.offset
            func word(at offset: Int) -> String {
                document.plainText(in: document.wordRange(
                    at: HwpEditPosition(path: caret.start.path, offset: start + offset)
                ))
            }
            expect(word(at: 1)) == "한글"
            expect(word(at: 2)) == "한글"
            expect(word(at: 5)) == "문서"
            expect(word(at: 7)) == ",  "
            expect(word(at: 12)) == "test_1"
            expect(document.plainText(in: document.paragraphRange(at: caret.start.path)))
                == "한글 문서,  test_1"
        }
    }

    /// 읽을 수는 있지만 컨테이너를 되쓸 수 없는 파일은 이유를 달고 보여 주기만 한다.
    func testUnwritableContainerOpensReadOnly() throws {
        for sample in try Support.samples()
            where sample.id == "plain-text-minimal" && sample.format == .hwp
        {
            // 섹터 크기로 떨어지지 않는 파일.
            var document = try HwpEditableDocument(data: sample.data + Data([0]))
            guard case .unsupportedStructure = document.readOnlyReason else {
                fail("이유: \(String(describing: document.readOnlyReason))")
                continue
            }
            expect(document.plainText(in: HwpEditRange(
                start: document.startPosition, end: document.endPosition
            ))).toNot(beEmpty())
            let caret = HwpEditRange(caret: document.startPosition)
            expect { try document.replace(caret, with: "가", kind: .typing) }.to(throwError())
            expect { try document.verifiedFileData() }.to(throwError())
        }
    }

    /// 없는 문단을 물으면 답이 없다.
    func testMissingParagraphs() throws {
        let document = try HwpEditableDocument(blank: .hwp)
        let missing = HwpEditPosition(path: HwpEditPath(section: 0, paragraph: 99), offset: 0)
        expect(document.position(before: missing)).to(beNil())
        expect(document.position(after: missing)).to(beNil())
        expect(document.position(byWordFrom: missing, forward: true)).to(beNil())
        expect(document.validated(missing)).to(beNil())
        expect(document.wordRange(at: missing)) == HwpEditRange(caret: missing)
        expect(document.path(adjacentTo: missing.path, forward: true)).to(beNil())
        let table = HwpEditPath(
            section: 0, paragraph: 0, steps: [.init(control: 9, cell: 0, paragraph: 0)]
        )
        expect(document.path(adjacentTo: table, forward: true)).to(beNil())
        expect(document.path(adjacentTo: table, forward: false)).to(beNil())
    }
}
