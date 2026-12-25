@testable import CoreHwp
import Foundation
import Nimble
import XCTest

final class Hwp5ParagraphEditTests: XCTestCase {
    // MARK: 넣기

    func testInsertingTextDropsOnlyThisLineCache() throws {
        var bench = try Hwp5SectionBench("noori")
        let index = try textParagraph(in: bench, minimumLength: 20)
        let before = bench.source
        let original = try bench.content(index)
        let offset = original.firstTextOffset + 3

        try bench.edit(index) { try $0.insert("새 글", at: offset) }

        let section = try bench.verify()
        var expected = original.plainText
        expected.insert(contentsOf: "새 글", at: expected.index(expected.startIndex, offsetBy: 3))
        let paragraph = section.paragraph[index]
        expect(paragraph.plainText) == expected
        expect(Int(paragraph.paraHeader.charCount)) == original.length + 3 + 1
        expect(paragraph.paraHeader.alignInfoCount) == 0
        expect(paragraph.paraLineSeg.paraLineSegInternalArray).to(beEmpty())
        // 넣은 자리의 구간이 늘어날 뿐 새 모양 항목은 생기지 않는다.
        expect(paragraph.paraCharShape.shapeId.map(Int.init))
            == original.runs.map(\.charShapeId)
        for other in before.paragraphs.indices where other != index {
            expect(bench.source.paragraphs[other] == before.paragraphs[other]).to(beTrue())
        }
    }

    /// 새 특수 문자의 저장 형태. 맨 U+0009를 쓰면 뒤 7글자가 탭의 payload로 먹힌다.
    func testInsertedTabBreakSpaceAndEmojiUseTheStoredForms() throws {
        var bench = try Hwp5SectionBench("plain-text-minimal")
        let start = try bench.content(0).firstTextOffset
        try bench.edit(0) { try $0.insert("\t\u{2028}\u{A0}😀가", at: start) }

        let section = try bench.verify()
        let characters = try XCTUnwrap(section.paragraph[0].paraText).charArray
        let inserted = Array(characters.dropFirst(2).prefix(6))
        expect(inserted.map(\.value)) == [9, 10, 30, 0xD83D, 0xDE00, 0xAC00]
        expect(inserted.map(\.type)) == [.inline, .char, .char, .char, .char, .char]
        expect(inserted[0].payload)
            == Data([0xA0, 0x0F, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 9, 0])
        let mask = section.paragraph[0].paraHeader.controlMask
        let codes: [UInt32] = [2, 9, 10, 30]
        expect(mask) == codes.reduce(0) { $0 | (1 << $1) }
    }

    /// PARA_TEXT가 0xFFF 바이트를 넘으면 레코드 크기를 따로 적는다. 양쪽으로 넘나든다.
    func testCrossingTheExtendedRecordSizeBothWays() throws {
        var bench = try Hwp5SectionBench("plain-text-minimal")
        let start = try bench.content(0).firstTextOffset
        try bench.edit(0) { $0.lineCache = nil }
        let short = bench.source
        let length = try bench.content(0).length

        // 문단 끝 문자까지 더해 2,047자가 4,094바이트로 확장 크기 직전이다.
        for target in [2047, 2048, 3000] {
            bench.source = short
            let text = String(repeating: "가", count: target - length - 1)
            try bench.edit(0) { try $0.insert(text, at: start) }
            let section = try bench.verify()
            expect(section.paragraph[0].paraHeader.charCount) == UInt32(target)
            let record = try XCTUnwrap(
                HwpRecordScanner.scan(bench.source.data).first { $0.tag == 67 }
            )
            expect(record.isExtended) == (target >= 2048)

            try bench.edit(0) {
                try $0.remove(start ..< start + text.utf16.count, protection: .sectionStart)
            }
            expect(bench.source == short).to(beTrue())
        }
    }

    // MARK: 지우기

    func testEmptyingAParagraphRemovesTheTextRecord() throws {
        var bench = try Hwp5SectionBench("noori")
        let index = try textParagraph(in: bench, minimumLength: 10)
        let lastShape = try XCTUnwrap(bench.content(index).runs.last).charShapeId
        try bench.edit(index) { try $0.remove(0 ..< $0.length, protection: .none) }

        let paragraph = try bench.verify().paragraph[index]
        expect(paragraph.paraText).to(beNil())
        expect(paragraph.paraHeader.charCount) == 1
        expect(paragraph.paraHeader.controlMask) == 0
        expect(paragraph.paraCharShape.shapeId) == [UInt32(lastShape)]

        try bench.edit(index) { try $0.insert("다시", at: 0) }
        expect(try bench.verify().paragraph[index].plainText) == "다시"
    }

    /// 구역 첫 문단은 비워도 구역 정의와 단 정의가 남는다.
    func testEmptyingTheFirstParagraphKeepsTheSectionDefinition() throws {
        var bench = try Hwp5SectionBench("plain-text-minimal")
        try bench.edit(0) { try $0.remove(0 ..< $0.length, protection: .sectionStart) }
        let paragraph = try bench.verify().paragraph[0]
        expect(paragraph.paraHeader.charCount) == 17
        expect(paragraph.paraHeader.controlMask) == 4
        expect(paragraph.ctrlHeaderArray?.count) == 2
    }

    /// 지운 제어 문자의 CTRL_HEADER 서브트리만 함께 사라져야 나머지 컨트롤의 순번이 맞는다.
    func testDeletingAControlRemovesItsRecords() throws {
        var bench = try Hwp5SectionBench("footnote-endnote")
        let original = try bench.content(0)
        let controls = original.atoms.filter(\.occupiesControlSlot).count
        var offset = 0
        let object = try XCTUnwrap(original.atoms.firstIndex { atom in
            if atom.kind == .object {
                return true
            }
            offset += atom.width
            return false
        })
        try bench.edit(0) { try $0.remove(offset ..< offset + 8, protection: .sectionStart) }

        let paragraph = try bench.verify().paragraph[0]
        expect(paragraph.plainText) == original.plainText
        expect(paragraph.ctrlHeaderArray?.count) == controls - 1
        guard case let .extended(_, record) = original.atoms[object].source else {
            return fail("object has no record")
        }
        expect(bench.source.data.range(of: record)).to(beNil())
    }

    func testDeletingAcrossAFieldRemovesBothEnds() throws {
        var bench = try Hwp5SectionBench("hyperlink-click-band")
        let index = try XCTUnwrap(bench.source.paragraphs.indices.first { index in
            try bench.content(index).atoms.contains { $0.kind == .fieldBegin }
        })
        let original = try bench.content(index)
        try bench.edit(index) { try $0.remove(0 ..< $0.length, protection: .sectionStart) }
        let paragraph = try bench.verify().paragraph[index]
        expect(paragraph.plainText).to(beEmpty())
        expect((paragraph.paraText?.charArray ?? []).contains { [3, 4].contains($0.value) })
            == false

        // 짝의 한쪽만 고른 범위는 필드를 남기고 글자만 지운다.
        try bench.replace(index, with: [original])
        let begin = original.atoms.prefix { $0.kind != .fieldBegin }.reduce(0) { $0 + $1.width }
        try bench.edit(index) { try $0.remove(begin ..< begin + 9, protection: .sectionStart) }
        let trimmed = try bench.verify().paragraph[index]
        expect(trimmed.plainText.unicodeScalars.count) == original.plainText.unicodeScalars.count - 1
        let marks = trimmed.paraText?.charArray.filter { $0.value == 3 || $0.value == 4 }
        let fields = original.atoms.filter { $0.kind == .fieldBegin || $0.kind == .fieldEnd }
        expect(marks?.count) == fields.count
    }

    /// 메모 필드가 사라지면 문단 끝에 붙은 메모 본문도 사라져야 한다.
    func testDeletingAMemoFieldRemovesTheMemoList() throws {
        var bench = try Hwp5SectionBench("memo")
        expect(try bench.content(0).trailingGroups.count) == 1
        expect(try bench.verify().paragraph[0].memoParagraphArray?.count) == 1
        try bench.edit(0) { try $0.remove(16 ..< $0.length, protection: .sectionStart) }
        let paragraph = try bench.verify().paragraph[0]
        expect(paragraph.memoParagraphArray).to(beNil())
        expect(try Hwp5TestRecord.records(of: bench.source.data).map(\.tag))
            .notTo(contain(.memoList))
    }

    // MARK: 나누기·합치기

    /// 나눌 수 있는 모든 자리에서 나눠 보고 도로 합친다. 합친 결과는 줄 캐시를 지운 원본과
    /// 같아야 한다. 구역·단 정의 앞과 필드 한가운데는 편집 연산이 거부하는 자리라 건너뛴다.
    func testSplittingAnywhereAndMergingRestoresTheParagraph() throws {
        var splitCount = 0
        for id in ["memo", "footnote-endnote", "plain-text-minimal", "header-footer"] {
            let bench = try Hwp5SectionBench(id)
            let content = try bench.content(0)
            let expected = try bench.codec.removingLineCache(from: bench.source.paragraphs[0])
            for offset in splittableOffsets(of: content) {
                var split = bench
                let (head, tail) = try content.split(
                    at: offset, tailHeader: bench.codec.headerForSplit(from: content.header)
                )
                try split.replace(0, with: [head, tail])
                let section = try split.verify()
                let texts = section.paragraph.map(\.plainText)
                expect(texts[0] + texts[1]) == content.plainText
                expect(section.paragraph[1].paraHeader.columnType) == 0
                expect(section.paragraph[1].paraHeader.paraId) == 0
                expect(section.paragraph.map(\.paraHeader.isLastInList))
                    == texts.indices.map { $0 == texts.count - 1 }

                var merged = try split.content(0)
                try merged.append(split.content(1))
                let bytes = try split.codec.markingLast(
                    bench.source.paragraphs.count == 1, in: split.codec.source(of: merged)
                )
                expect(bytes == expected).to(beTrue(), description: "\(id) at \(offset)")
                splitCount += 1
            }
        }
        expect(splitCount) >= 40
    }

    private func splittableOffsets(of content: HwpParagraphContent) -> [Int] {
        var offsets: [Int] = []
        var offset = 0
        var openFields = 0
        for atom in content.atoms {
            if offset >= 16, openFields == 0 {
                offsets.append(offset)
            }
            openFields += atom.kind == .fieldBegin ? 1 : atom.kind == .fieldEnd ? -1 : 0
            offset += atom.width
        }
        return offsets + [offset]
    }

    func testMergingParagraphsKeepsTheFirstHeaderAndBothShapes() throws {
        var bench = try Hwp5SectionBench("CharShape")
        let first = try bench.content(1)
        let second = try bench.content(2)
        var merged = first
        merged.append(second)
        try bench.replace(1, with: [merged])
        bench.source.paragraphs.remove(at: 2)
        let paragraph = try bench.verify().paragraph[1]
        expect(paragraph.plainText) == first.plainText + second.plainText
        expect(Int(paragraph.paraHeader.paraShapeId)) == first.paraShapeId
        // 이음매 양쪽의 모양이 같으면 항목 하나로 잇는다.
        let shapes = paragraph.paraCharShape.shapeId
        expect(zip(shapes, shapes.dropFirst()).contains { $0 == $1 }) == false
    }

    // MARK: 글자 모양

    func testSettingAShapeSplitsAndRejoinsEntries() throws {
        var bench = try Hwp5SectionBench("plain-text-minimal")
        try bench.edit(0) { $0.lineCache = nil }
        let before = bench.source
        let content = try bench.content(0)
        let start = UInt32(content.firstTextOffset)
        let range = Int(start) + 1 ..< Int(start) + 3
        let base = try XCTUnwrap(content.runs.last).charShapeId
        let other = base == 0 ? 1 : 0

        try bench.edit(0) {
            try $0.setCharShapes(in: range, includesEnd: false) { _ in other }
        }
        let shape = try bench.verify().paragraph[0].paraCharShape
        expect(Array(shape.startingIndex.suffix(2))) == [start + 1, start + 3]
        expect(Array(shape.shapeId.suffix(2))) == [UInt32(other), UInt32(base)]

        try bench.edit(0) { try $0.setCharShapes(in: range, includesEnd: false) { _ in base } }
        expect(bench.source == before).to(beTrue())

        try bench.edit(0) {
            try $0.setCharShapes(in: 0 ..< $0.length, includesEnd: true) { _ in other }
        }
        expect(try bench.verify().paragraph[0].paraCharShape.shapeId) == [UInt32(other)]
    }

    /// 구간 표식은 본문 픽스처에 없어 표시용 본문(변경 추적)으로 옮김과 잘림을 확인한다.
    func testRangeTagsFollowTheText() throws {
        let streams = try Hwp5FixtureStreams.load("track-changes")
        var bench = try Hwp5SectionBench(streams, stream: streams.viewSections[0])
        let index = try XCTUnwrap(bench.source.paragraphs.indices.first {
            try !bench.content($0).rangeTags.isEmpty
        })
        let tag = try XCTUnwrap(bench.content(index).rangeTags.first)

        try bench.edit(index) { try $0.insert("앞", at: tag.start) }
        let shifted = try XCTUnwrap(bench.verify().paragraph[index].paraRangeTagArray?.first)
        expect([Int(shifted.start), Int(shifted.end)]) == [tag.start + 1, tag.end + 1]
        expect(shifted.tag) == tag.tag

        try bench.edit(index) {
            try $0.remove(tag.start ..< tag.end + 1, protection: .sectionStart)
        }
        let remaining = try bench.verify().paragraph[index]
        expect(remaining.paraRangeTagArray?.count) == Int(remaining.paraHeader.rangeTagInfoCount)
        expect(remaining.paraRangeTagArray ?? []).notTo(containElementSatisfying {
            $0.tag == tag.tag && Int($0.start) == tag.start && Int($0.end) == tag.end
        })
    }

    private func textParagraph(
        in bench: Hwp5SectionBench, minimumLength: Int
    ) throws -> Int {
        try XCTUnwrap(bench.source.paragraphs.indices.dropFirst().first { index in
            let content = try bench.content(index)
            return content.length >= minimumLength && content.atoms.allSatisfy { $0.kind == .text }
        })
    }
}
