@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 포맷과 무관한 문단 편집 규칙. 바이트 되쓰기는 포맷별 코덱 테스트가 본다.
final class HwpParagraphContentTests: XCTestCase {
    private typealias Content = HwpParagraphContent
    private typealias Atom = HwpParagraphContent.Atom

    /// 구간마다 (모양, 글자)를 주어 문단을 만든다.
    private func content(_ runs: [(Int, String)], endShape: Int? = nil) -> Content {
        var result = Content(header: Data(), paraShapeId: 0, runs: [], atoms: [], endRun: 0)
        for (shape, text) in runs {
            result.runs.append(Content.Run(charShapeId: shape, openTag: nil))
            for scalar in text.unicodeScalars {
                result.atoms.append(Atom(
                    kind: .text, value: scalar.value, width: scalar.value > 0xFFFF ? 2 : 1,
                    source: .none, run: result.runs.count - 1, textGroup: result.runs.count - 1
                ))
            }
        }
        if let endShape {
            result.runs.append(Content.Run(charShapeId: endShape, openTag: nil))
        }
        result.endRun = result.runs.count - 1
        return result
    }

    private func control(_ kind: Atom.Kind, run: Int = 0, width: Int = 8) -> Atom {
        Atom(kind: kind, value: 0, width: width, source: .none, run: run, textGroup: nil)
    }

    private func text(_ content: Content) -> String {
        var scalars = String.UnicodeScalarView()
        for atom in content.atoms where atom.kind == .text {
            Unicode.Scalar(atom.value).map { scalars.append($0) }
        }
        return String(scalars)
    }

    private func shapes(_ content: Content) -> [Int] {
        content.atoms.filter { $0.width > 0 }.map { content.runs[$0.run].charShapeId }
    }

    // MARK: 넣기

    func testInsertedTextTakesTheShapeOnItsLeft() throws {
        var paragraph = content([(1, "가나"), (2, "다라")])
        expect(try paragraph.insert("X", at: 2)) == 1
        expect(self.text(paragraph)) == "가나X다라"
        expect(self.shapes(paragraph)) == [1, 1, 1, 2, 2]
        expect(try paragraph.insert("Y", at: 0)) == 1
        expect(self.shapes(paragraph)) == [1, 1, 1, 1, 2, 2]
    }

    func testExplicitShapeOpensARunAndJoinsAnEqualNeighbour() throws {
        var paragraph = content([(1, "가나"), (2, "다라")])
        try paragraph.insert("X", at: 1, charShapeId: 7)
        expect(self.shapes(paragraph)) == [1, 7, 1, 2, 2]
        try paragraph.insert("Y", at: 2, charShapeId: 7)
        expect(self.shapes(paragraph)) == [1, 7, 7, 1, 2, 2]
        expect(paragraph.atoms[1].run) == paragraph.atoms[2].run
    }

    func testSpecialCharactersBecomeControlsAndInvalidOnesAreDropped() throws {
        var paragraph = content([(1, "")])
        let width = try paragraph.insert("a\t\u{0B}\u{A0}😀\u{01}\u{FFFF}", at: 0)
        expect(paragraph.atoms.map(\.kind)) == [.text, .tab, .lineBreak, .symbol, .text]
        expect(paragraph.atoms.map(\.width)) == [1, 8, 1, 1, 2]
        expect(width) == 13
    }

    func testOffsetInsideASurrogatePairIsRejected() {
        var paragraph = content([(1, "😀")])
        expect { try paragraph.insert("X", at: 1) }.to(throwError())
        expect { try paragraph.remove(0 ..< 1, protection: .none) }.to(throwError())
    }

    /// 구역 정의 앞에 글자가 들어가거나 정의가 둘째 문단으로 밀리면 다시 열 때 구역이 깨진다.
    func testNothingGoesBeforeTheSectionDefinition() throws {
        var paragraph = content([(1, "본문")])
        paragraph.atoms.insert(
            contentsOf: [control(.sectionDefinition), control(.columnDefinition)], at: 0
        )
        expect(paragraph.leadingDefinitionWidth) == 16
        for offset in [0, 8] {
            expect { try paragraph.insert("X", at: offset) }.to(throwError())
            expect { try paragraph.split(at: offset, tailHeader: Data()) }.to(throwError())
        }
        let parts = try paragraph.split(at: 16, tailHeader: Data())
        expect(parts.head.atoms.map(\.kind)) == [.sectionDefinition, .columnDefinition]
        expect(self.text(parts.tail)) == "본문"
    }

    // MARK: 지우기

    func testRemoveKeepsSectionAndHalfSelectedFields() throws {
        var paragraph = content([(1, "링크")])
        paragraph.atoms.insert(control(.fieldBegin), at: 0)
        paragraph.atoms.append(control(.fieldEnd))
        paragraph.atoms.insert(control(.sectionDefinition), at: 0)

        var half = paragraph
        try half.remove(0 ..< 17, protection: .none)
        expect(half.atoms.map(\.kind)) == [.sectionDefinition, .fieldBegin, .text, .fieldEnd]

        try paragraph.remove(0 ..< paragraph.length, protection: .none)
        expect(paragraph.atoms.map(\.kind)) == [.sectionDefinition]
    }

    func testColumnDefinitionIsKeptOnlyAtTheSectionStart() throws {
        var paragraph = content([(1, "가")])
        paragraph.atoms.insert(control(.columnDefinition), at: 0)
        var protected = paragraph
        try protected.remove(0 ..< 9, protection: .sectionStart)
        expect(protected.atoms.map(\.kind)) == [.columnDefinition]
        try paragraph.remove(0 ..< 9, protection: .none)
        expect(paragraph.atoms).to(beEmpty())
    }

    func testTrailingGroupsFollowTheirOwners() throws {
        var paragraph = content([(1, "가나다")])
        for index in [0, 2] {
            var field = control(.fieldBegin)
            field.ownsTrailingGroup = true
            paragraph.atoms.insert(field, at: index)
            paragraph.atoms.insert(control(.fieldEnd), at: index + 1)
        }
        paragraph.trailingGroups = [Data([1]), Data([2])]
        let parts = try paragraph.split(at: 16, tailHeader: Data())
        expect(parts.head.trailingGroups) == [Data([1])]
        expect(parts.tail.trailingGroups) == [Data([2])]
        try paragraph.remove(0 ..< 16, protection: .none)
        expect(paragraph.trailingGroups) == [Data([2])]
    }

    /// 짝의 근거가 순서뿐이면 일부만 지우거나 나누지 않는다. 모두 남거나 모두 사라지는 것은 된다.
    func testUnreliableGroupsAreNotSeparated() throws {
        var paragraph = content([(1, "ab")])
        for index in paragraph.atoms.indices {
            paragraph.atoms[index].ownsTrailingGroup = true
        }
        paragraph.trailingGroups = [Data([1]), Data([2])]
        paragraph.hasReliableGroupOrder = false
        let original = paragraph
        expect { try paragraph.remove(0 ..< 1, protection: .none) }.to(throwError())
        expect(paragraph.trailingGroups) == original.trailingGroups
        expect { try paragraph.split(at: 1, tailHeader: Data()) }.to(throwError())
        let parts = try paragraph.split(at: 2, tailHeader: Data())
        expect(parts.head.trailingGroups) == original.trailingGroups
        expect(parts.tail.trailingGroups).to(beEmpty())
        try paragraph.insert("c", at: 1)
        try paragraph.remove(0 ..< 3, protection: .none)
        expect(paragraph.trailingGroups).to(beEmpty())
    }

    func testEmptyRangeTagsMoveWhole() throws {
        var paragraph = content([(1, "0123")])
        paragraph.rangeTags = [.init(start: 2, end: 2, tag: 1), .init(start: 0, end: 2, tag: 2)]
        try paragraph.insert("XX", at: 2)
        expect(paragraph.rangeTags) == [
            .init(start: 4, end: 4, tag: 1), .init(start: 0, end: 2, tag: 2),
        ]
    }

    func testRangeTagsShrinkAndShift() throws {
        var paragraph = content([(1, "0123456789")])
        paragraph.rangeTags = [
            .init(start: 1, end: 3, tag: 1), .init(start: 4, end: 8, tag: 2),
        ]
        try paragraph.insert("XX", at: 0)
        expect(paragraph.rangeTags.map(\.start)) == [3, 6]
        try paragraph.remove(3 ..< 7, protection: .none)
        expect(paragraph.rangeTags) == [.init(start: 3, end: 6, tag: 2)]
    }

    // MARK: 나누기·합치기

    func testSplitThenAppendRestoresTextAndShapes() throws {
        let paragraph = content([(1, "가나"), (2, "다라")], endShape: 3)
        for offset in 0 ... 4 {
            var parts = try paragraph.split(at: offset, tailHeader: Data([9]))
            expect(parts.head.length) == offset
            expect(parts.tail.header) == Data([9])
            parts.head.append(parts.tail)
            expect(self.text(parts.head)) == "가나다라"
            expect(self.shapes(parts.head)) == [1, 1, 2, 2]
        }
    }

    /// 나눈 자리에 걸친 구간 표시는 양쪽에 남고, 합치면 제자리로 돌아온다.
    func testSplitCutsRangeTags() throws {
        var paragraph = content([(1, "0123456789")])
        paragraph.rangeTags = [
            .init(start: 1, end: 3, tag: 1), .init(start: 2, end: 8, tag: 2),
            .init(start: 6, end: 9, tag: 3),
        ]
        var parts = try paragraph.split(at: 4, tailHeader: Data())
        expect(parts.head.rangeTags) == [
            .init(start: 1, end: 3, tag: 1), .init(start: 2, end: 4, tag: 2),
        ]
        expect(parts.tail.rangeTags) == [
            .init(start: 0, end: 4, tag: 2), .init(start: 2, end: 5, tag: 3),
        ]
        parts.head.append(parts.tail)
        expect(parts.head.rangeTags) == [
            .init(start: 1, end: 3, tag: 1), .init(start: 2, end: 4, tag: 2),
            .init(start: 4, end: 8, tag: 2), .init(start: 6, end: 9, tag: 3),
        ]
    }

    /// 구역 정의를 글자 뒤에 둔 저장본에서, 정의가 둘째 문단으로 밀리게 나눌 수는 없다.
    func testSplitKeepsTheSectionDefinitionInTheFirstParagraph() throws {
        var paragraph = content([(1, "가나")])
        paragraph.atoms.insert(control(.sectionDefinition), at: 1)
        for offset in 0 ... 1 {
            expect { try paragraph.split(at: offset, tailHeader: Data()) }.to(throwError())
        }
        let parts = try paragraph.split(at: 9, tailHeader: Data())
        expect(parts.head.atoms.map(\.kind)) == [.text, .sectionDefinition]
        expect(self.text(parts.tail)) == "나"
    }

    func testEnterAtTheEndContinuesTheSameShape() throws {
        let parts = try content([(1, "가"), (2, "나")], endShape: 5)
            .split(at: 2, tailHeader: Data())
        expect(parts.tail.atoms).to(beEmpty())
        expect(parts.tail.runs[parts.tail.endRun].charShapeId) == 2
        expect(try parts.tail.charShapeIdForInsertion(at: 0)) == 2
    }

    /// 형광펜은 폭 0 시작·끝 표식의 짝이다. 어디서 나눠도 양쪽 문단에서 짝이 맞아야 한다.
    func testSplitBalancesHighlightRangesEverywhere() throws {
        var paragraph = content([(1, "가나다")])
        let closing = Data("<hp:markpenEnd/>".utf8)
        paragraph.atoms.insert(control(.rangeBegin(closing: closing), width: 0), at: 0)
        paragraph.atoms.append(control(.rangeEnd, width: 0))
        paragraph.atoms.append(control(.point, width: 0))
        for offset in 0 ... 3 {
            let parts = try paragraph.split(at: offset, tailHeader: Data())
            for part in [parts.head, parts.tail] {
                var depth = 0
                for atom in part.atoms {
                    if case .rangeBegin = atom.kind {
                        depth += 1
                    } else if atom.kind == .rangeEnd {
                        depth -= 1
                    }
                    expect(depth) >= 0
                }
                expect(depth) == 0
            }
            let points = (parts.head.atoms + parts.tail.atoms).filter { $0.kind == .point }
            expect(points).to(haveCount(1))
        }
    }

    func testSplitInsideAFieldIsRefused() throws {
        var paragraph = content([(1, "링크")])
        paragraph.atoms.insert(control(.fieldBegin), at: 0)
        paragraph.atoms.append(control(.fieldEnd))
        expect { try paragraph.split(at: 9, tailHeader: Data()) }.to(throwError())
        expect(try paragraph.split(at: 0, tailHeader: Data()).tail.atoms).to(haveCount(4))
        expect(try paragraph.split(at: 18, tailHeader: Data()).head.atoms).to(haveCount(4))
        // 바깥 필드가 뒤에서 닫히면, 뒤쪽에 온전한 필드가 끼어 있어도 필드 안이다.
        paragraph.atoms.insert(contentsOf: [control(.fieldBegin), control(.fieldEnd)], at: 2)
        expect { try paragraph.split(at: 9, tailHeader: Data()) }.to(throwError())
        expect { try paragraph.split(at: 25, tailHeader: Data()) }.to(throwError())
        expect(try paragraph.split(at: 34, tailHeader: Data()).tail.atoms).to(beEmpty())
    }

    // MARK: 글자 모양

    func testShapeChangeTouchesOnlyTheRange() throws {
        var paragraph = content([(1, "가나다"), (2, "라")])
        try paragraph.setCharShapes(in: 1 ..< 4, includesEnd: false) { $0 + 10 }
        expect(self.shapes(paragraph)) == [1, 11, 11, 12]
        expect(paragraph.runs[paragraph.endRun].charShapeId) == 2
        try paragraph.setCharShapes(in: 0 ..< 0, includesEnd: true) { _ in 9 }
        expect(paragraph.runs[paragraph.endRun].charShapeId) == 9
    }

    func testEveryEditDropsTheLineCache() throws {
        var paragraph = content([(1, "가나")])
        paragraph.lineCache = Data([1])
        var copy = paragraph
        try copy.insert("X", at: 0)
        expect(copy.lineCache).to(beNil())
        copy = paragraph
        try copy.remove(0 ..< 1, protection: .none)
        expect(copy.lineCache).to(beNil())
        copy = paragraph
        try copy.setCharShapes(in: 0 ..< 1, includesEnd: false) { $0 }
        expect(copy.lineCache).to(beNil())
        let parts = try paragraph.split(at: 1, tailHeader: Data())
        expect(parts.head.lineCache).to(beNil())
        expect(parts.tail.lineCache).to(beNil())
    }
}
