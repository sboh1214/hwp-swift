@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 읽을 수 없거나 되쓸 수 없는 입력은 손상된 채 저장하지 말고 typed error로 거부해야 한다.
final class Hwp5RecordRefusalTests: XCTestCase {
    private let codec = Hwp5ParagraphCodec(version: HwpVersion(5, 1, 1, 0))

    // MARK: 레코드 틀

    func testScannerReportsFramesAndExtendedSizes() throws {
        for size in [0, 1, 0xFFE, 0xFFF, 0x1000, 70000] {
            let payload = Data(repeating: 7, count: size)
            let bytes = try HwpRecordScanner.encode(tag: 67, level: 0, payload: payload)
            expect(bytes == SectionRecordBuilder.record(tagId: 67, level: 0, payload: payload))
                .to(beTrue(), description: "\(size)")
            let frame = try XCTUnwrap(HwpRecordScanner.scan(bytes).first)
            expect(frame.isExtended) == (size >= 0xFFF)
            expect(frame.headerRange.count) == (size >= 0xFFF ? 8 : 4)
            expect(frame.payloadRange.count) == size
            expect(frame.range.upperBound) == bytes.count
        }
        // 앞이 잘린 Data 슬라이스도 위치는 0부터 센다.
        let padded = try Data([1, 2, 3]) + HwpRecordScanner.encode(
            tag: 66, level: 0, payload: Data(count: 24)
        )
        expect(try HwpRecordScanner.scan(padded.dropFirst(3)).first?.headerRange) == 0 ..< 4
        expect(try HwpRecordScanner.section(of: padded.dropFirst(3)).paragraphs.count) == 1
    }

    func testScannerRejectsMalformedStreams() throws {
        func record(_ level: UInt32) -> Data {
            SectionRecordBuilder.record(tagId: 66, level: level, payload: Data())
        }
        let huge = SectionRecordBuilder.littleEndian(UInt32(66 | 0xFFF << 20))
        for stream in [
            Data([1]), Data([66, 0, 0]), huge, huge + Data([0xFF, 0xFF, 0xFF, 0xFF]),
            SectionRecordBuilder.header(tagId: 66, level: 0, size: 5) + Data([1, 2]),
            record(1), record(0) + record(2),
        ] {
            expect { try HwpRecordScanner.scan(stream) }.to(throwError(errorType: HwpError.self))
        }
        let nested = (0 ..< UInt32(65)).reduce(into: Data()) { $0.append(record($1)) }
        expect { try HwpRecordScanner.scan(nested) }.to(throwError(errorType: HwpError.self))
        expect(try HwpRecordScanner.scan(Data())).to(beEmpty())
        // 조각은 중간 level에서 시작할 수 있지만 그보다 얕아질 수는 없다.
        expect(try HwpRecordScanner.scan(record(2) + record(3), isFragment: true).count) == 2
        expect { try HwpRecordScanner.scan(record(2) + record(1), isFragment: true) }
            .to(throwError(errorType: HwpError.self))
        expect { try HwpRecordScanner.encode(tag: 0x400, level: 0, payload: Data()) }
            .to(throwError(errorType: HwpEditError.self))
    }

    /// 문단이 아닌 최상위 레코드는 앞 문단에 붙어 저장까지 살아남고, 그 문단은 편집을 거부한다.
    func testForeignTopLevelRecordsStayWithTheirParagraph() throws {
        let bench = try Hwp5SectionBench("CharShape")
        let foreign = SectionRecordBuilder.record(tagId: 200, level: 0, payload: Data([1, 2]))
        let paragraphs = bench.source.paragraphs
        let stream = foreign + paragraphs[0] + foreign + paragraphs[1]
        let source = try HwpRecordScanner.section(of: stream)
        expect(source.prefix) == foreign
        expect(source.paragraphs) == [paragraphs[0] + foreign, paragraphs[1]]
        expect(source.data == stream).to(beTrue())
        expect { try bench.codec.content(of: source.paragraphs[0]) }
            .to(throwError(HwpEditError.unsupportedContent("records outside the paragraph")))
        // 표시와 줄 캐시는 내용을 몰라도 바꿀 수 있고, 낯선 레코드는 그대로 남는다.
        for bytes in try [
            bench.codec.markingLast(true, in: source.paragraphs[0]),
            bench.codec.removingLineCache(from: source.paragraphs[0]),
        ] {
            expect(bytes.suffix(foreign.count)) == foreign
        }
    }

    // MARK: 문단

    private func refusal(
        _ fixture: String = "plain-text-minimal", viewText: Bool = false, line: UInt = #line,
        damage: (inout [Hwp5TestRecord]) throws -> Void
    ) throws {
        let streams = try Hwp5FixtureStreams.load(fixture)
        let stream = viewText ? streams.viewSections[0] : streams.sections[0]
        let codec = Hwp5ParagraphCodec(version: streams.version)
        let paragraph = try HwpRecordScanner.section(of: stream).paragraphs[0]
        var records = try Hwp5TestRecord.records(of: paragraph)
        expect(line: line, try codec.content(of: Hwp5TestRecord.stream(records)).atoms)
            .notTo(beEmpty())
        try damage(&records)
        expect(line: line) { try codec.content(of: Hwp5TestRecord.stream(records)) }
            .to(throwError { error in
                guard let error = error as? HwpEditError, case .unsupportedContent = error else {
                    return fail("\(error)", line: line)
                }
            })
    }

    private func index(of tag: HwpSectionTag, in records: [Hwp5TestRecord]) throws -> Int {
        try XCTUnwrap(records.firstIndex { $0.tag == tag })
    }

    func testDamagedParagraphsAreRefused() throws {
        // 코드 0·1은 한 WCHAR인지 여덟 WCHAR인지 저장본마다 달라 폭을 확정할 수 없다.
        for code in [UInt16(0), 1, 13, 9, 2] {
            try refusal { records in
                let text = try self.index(of: .paraText, in: records)
                records[text].set(code, at: 32)
            }
        }
        // 파생 값이 틀린 머리는 되쓴 결과가 원본과 달라 걸린다.
        for offset in [0, 12, 14, 16] {
            try refusal { $0[0].payload[offset] ^= 4 }
        }
        try refusal { $0[0].payload.append(0) }
        try refusal { $0.removeSubrange(1...) }
        for tag in [HwpSectionTag.paraText, .paraCharShape, .paraLineSeg, .ctrlHeader] {
            try refusal { $0.remove(at: try self.index(of: tag, in: $0)) }
        }
        try refusal { records in
            let shape = try self.index(of: .paraCharShape, in: records)
            records.swapAt(shape, shape + 1)
        }
        for position in [UInt32(3), 5000, 0] {
            try refusal { records in
                let shape = try self.index(of: .paraCharShape, in: records)
                records[shape].payload.append(SectionRecordBuilder.littleEndian(position))
                records[shape].payload.append(SectionRecordBuilder.littleEndian(UInt32(0)))
                records[0].set(records[0].uint16(at: 12) + 1, at: 12)
            }
        }
        // 낯선 자식, 순번의 id가 다른 컨트롤
        try refusal { $0.append(Hwp5TestRecord(tag: .shapeComponent, level: 1, payload: Data())) }
        try refusal { records in
            let control = try self.index(of: .ctrlHeader, in: records)
            records[control].payload[0] ^= 1
        }
    }

    /// 글자와 맞지 않는 컨트롤 마스크는 거절하지 않고 바로잡는다. 다른 바이트는 그대로다.
    func testWrongControlMaskIsRepaired() throws {
        let streams = try Hwp5FixtureStreams.load("plain-text-minimal")
        let codec = Hwp5ParagraphCodec(version: streams.version)
        let source = try XCTUnwrap(
            HwpRecordScanner.section(of: streams.sections[0]).paragraphs.first
        )
        for (offset, bit) in [(8, UInt8(4)), (9, 1), (10, 0x80), (11, 0xFF)] {
            var damaged = source
            damaged[damaged.startIndex + offset] ^= bit
            expect(try codec.source(of: codec.content(of: damaged))) == source
        }
    }

    /// 짝 없는 대리 코드는 실제 저장본에 있을 수 있다. 폭 1의 원자로 두어 짝을 이룬 문자와
    /// 오프셋이 섞이지 않게 하고, 나머지 글자의 편집을 막지 않는다.
    func testLoneSurrogatesStayEditable() throws {
        let streams = try Hwp5FixtureStreams.load("plain-text-minimal")
        let codec = Hwp5ParagraphCodec(version: streams.version)
        var records = try Hwp5TestRecord.records(of: streams.sections[0])
        let text = try index(of: .paraText, in: records)
        for (offset, unit) in [(32, 0xDE00), (34, 0xD83D), (36, 0xD83D), (38, 0xDE00)] {
            records[text].set(UInt16(unit), at: offset)
        }
        let source = Hwp5TestRecord.stream(records)
        var content = try codec.content(of: source)
        let atoms = content.atoms.dropFirst(2).prefix(3)
        expect(atoms.map(\.value)) == [0xDE00, 0xD83D, 0x1F600]
        expect(atoms.map(\.width)) == [1, 1, 2]
        expect(atoms.map(\.kind)) == [.text, .text, .text]

        try content.insert("가", at: 17)
        let edited = try codec.model(of: codec.source(of: content), isLast: true)
        expect(edited.paraText?.charArray.dropFirst(2).prefix(5).map(\.value))
            == [0xDE00, 0xAC00, 0xD83D, 0xD83D, 0xDE00]
    }

    /// 제어 문자를 잘못 분류하면 편집 연산이 지키거나 짝지어야 할 것을 놓친다.
    func testControlCharactersGetTheirKinds() throws {
        let bench = try Hwp5SectionBench("plain-text-minimal")
        var records = try Hwp5TestRecord.records(of: bench.source.data)
        let text = try index(of: .paraText, in: records)
        var characters = Data(records[text].payload.prefix(32))
        for code in [UInt16(4), 5, 8, 9, 19, 20] {
            characters.append(SectionRecordBuilder.littleEndian(code))
            characters.append(Data(count: 12))
            characters.append(SectionRecordBuilder.littleEndian(code))
        }
        for unit in [UInt16(10), 24, 25, 30, 31, 32, 13] {
            characters.append(SectionRecordBuilder.littleEndian(unit))
        }
        records[text].payload = characters
        records[0].set(UInt32(characters.count / 2) | 0x8000_0000, at: 0)
        let mask = [2, 4, 5, 8, 9, 19, 20, 10, 24, 25, 30, 31].reduce(UInt32(0)) { $0 | 1 << $1 }
        records[0].set(mask, at: 4)

        let content = try bench.codec.content(of: Hwp5TestRecord.stream(records))
        expect(content.atoms.map(\.kind)) == [
            .sectionDefinition, .columnDefinition,
            .fieldEnd, .inlineControl, .inlineControl, .tab, .inlineControl, .inlineControl,
            .lineBreak, .symbol, .symbol, .symbol, .symbol, .text,
        ]
    }

    func testDamagedMemosAndRangeTagsAreRefused() throws {
        try refusal("memo") { records in
            records.removeSubrange(try self.index(of: .memoList, in: records)...)
        }
        try refusal("memo") { records in
            let list = try self.index(of: .listHeader, in: records)
            records[list].set(records[list].uint16(at: 0) + 1, at: 0)
        }
        try refusal("track-changes", viewText: true) { records in
            let tag = try self.index(of: .paraRangeTag, in: records)
            records[tag].set(UInt32(5000), at: 4)
        }
    }

    /// 편집 표현에 HWP로 쓸 수 없는 것이 섞이면 저장 전에 거부한다.
    func testUnwritableContentIsRefused() throws {
        let bench = try Hwp5SectionBench("footnote-endnote")
        let content = try bench.content(0)
        let text = try XCTUnwrap(content.atoms.firstIndex { $0.kind == .text })
        let object = try XCTUnwrap(content.atoms.firstIndex { $0.kind == .object })
        let changes: [(inout HwpParagraphContent) -> Void] = [
            { $0.atoms[text].value = 5 },
            { $0.atoms[text].value = 0xD80000 },
            { $0.atoms[text].width = 2 },
            { $0.atoms[text].run = 99 },
            { $0.atoms[object].source = .none },
            { $0.atoms[object].value = 9 },
            { $0.atoms[object].kind = .rangeEnd },
            { $0.atoms[object].ownsTrailingGroup = true },
            { $0.level += 1 },
            { $0.header.removeLast() },
            { $0.lineCache = Data([1]) },
            { $0.rangeTags = [.init(start: 5, end: 2, tag: 0)] },
        ]
        for (index, change) in changes.enumerated() {
            var broken = content
            change(&broken)
            expect { try bench.codec.source(of: broken) }
                .to(throwError(errorType: HwpEditError.self), description: "change \(index)")
        }
        // 다른 깊이에서 온 메모 목록
        let memo = try Hwp5SectionBench("memo")
        var moved = try memo.content(0)
        moved.trailingGroups = [SectionRecordBuilder.record(
            tagId: HwpSectionTag.memoList.rawValue, level: 2, payload: Data(count: 4)
        )]
        expect { try memo.codec.source(of: moved) }
            .to(throwError(errorType: HwpEditError.self))

        var wide = content
        wide.paraShapeId = 70000
        expect { try bench.codec.source(of: wide) }
            .to(throwError(errorType: HwpEditError.self))
    }

    // MARK: 모델

    /// 우리가 쓴 바이트를 못 읽으면 빈 문단으로 덮지 말고 편집이 실패해야 한다. 앱이 여는
    /// `.viewer`는 메모 문단을 복구하므로 그 옵션을 그대로 쓰면 메모가 조용히 빈다.
    func testModelsAreNeverRecoveredPlaceholders() throws {
        let streams = try Hwp5FixtureStreams.load("memo")
        let codec = Hwp5ParagraphCodec(version: streams.version)
        var records = try Hwp5TestRecord.records(of: streams.sections[0])
        let intact = try codec.model(of: streams.sections[0], isLast: true)
        expect(intact.memoParagraphArray?.count) == 1
        let memo = try XCTUnwrap(records.lastIndex { $0.tag == .paraCharShape })
        records[memo].payload.removeLast(4)
        expect { try codec.model(of: Hwp5TestRecord.stream(records), isLast: true) }
            .to(throwError(errorType: HwpError.self))
    }

    func testModelsFollowTheListPositionAndTheReadLimits() throws {
        let bench = try Hwp5SectionBench("inline-table-actual-height")
        let (index, control, _) = try bench.firstTable()
        let host = bench.source.paragraphs[index]
        let cell = try bench.codec.cellParagraphs(in: host, control: control, cell: 0)[0]
        for bytes in [host, cell] {
            for isLast in [true, false] {
                let model = try bench.codec.model(of: bytes, isLast: isLast)
                expect(model.paraHeader.isLastInList) == isLast
            }
        }
        // 낯선 레코드의 level까지 다시 연 문서와 같다.
        let foreign = SectionRecordBuilder.record(tagId: 200, level: 3, payload: Data([7]))
        expect(try bench.codec.model(of: cell + foreign, isLast: true).unknownChildren.map(\.level))
            == [3]
        // 문서를 열 때 쓴 한도가 다시 읽을 때도 걸린다.
        let limited = Hwp5ParagraphCodec(
            version: bench.codec.version, readLimits: HwpReadLimits(maxNestingDepth: 3)
        )
        expect { try limited.model(of: host, isLast: false) }.to(throwError())
    }

    // MARK: 머리

    func testHeaderHelpersTouchOnlyTheirFields() throws {
        let bytes = Data((0 ..< 24).map { UInt8($0 + 0x80) })
        let tail = try codec.headerForSplit(from: bytes)
        // 마지막 표시(3의 최상위 비트)·나누기 종류(11)·고유 번호(18...21)만 바뀐다.
        var expected = bytes
        expected[3] &= 0x7F
        for offset in [11, 18, 19, 20, 21] {
            expected[offset] = 0
        }
        expect(tail) == expected
        expected = bytes
        expected[10] = 3
        expect(try self.codec.header(bytes, adoptingStyleOf: Data(repeating: 3, count: 24)))
            == expected

        let paragraph = try Hwp5SectionBench("plain-text-minimal").source.paragraphs[0]
        let cleared = try codec.markingLast(false, in: paragraph)
        expect(zip(paragraph, cleared).filter { $0 != $1 }.count) == 1
        expect(try self.codec.markingLast(true, in: cleared)) == paragraph
        for short in [Data(), Data([1, 2])] {
            expect { try self.codec.headerForSplit(from: short) }.to(throwError())
            expect { try self.codec.header(bytes, adoptingStyleOf: short) }.to(throwError())
            expect { try self.codec.markingLast(true, in: short) }.to(throwError())
            expect { try self.codec.removingLineCache(from: short) }.to(throwError())
            expect { try self.codec.model(of: short, isLast: true) }.to(throwError())
        }
    }

    // MARK: 임의 손상

    /// 레코드 머리 4바이트와 글자 수 4바이트 뒤가 컨트롤 마스크다.
    private static func withoutMask(_ paragraph: Data) -> Data {
        paragraph.prefix(8) + paragraph.dropFirst(12)
    }

    /// 바이트를 아무렇게나 바꿔도 죽지 않아야 한다. 코덱이 받아들인 문단은 되써도 같다.
    func testRandomDamageNeverTraps() throws {
        var generator = SplitMix(state: 5)
        for id in ["memo", "inline-table-actual-height", "footnote-endnote"] {
            let streams = try Hwp5FixtureStreams.load(id)
            let codec = Hwp5ParagraphCodec(version: streams.version)
            let counts = try XCTUnwrap(HwpDocumentIntegrity.referenceCounts(of: streams.docInfo))
            for _ in 0 ..< 150 {
                let section = damaged(streams.sections[0], &generator)
                _ = HwpDocumentIntegrity.check(
                    section: section, at: 0, version: streams.version, counts: counts
                )
                let source: HwpSectionSource
                do {
                    source = try HwpRecordScanner.section(of: section)
                } catch {
                    expect(error).to(beAKindOf(HwpError.self))
                    continue
                }
                expect(source.data == section).to(beTrue())
                for paragraph in source.paragraphs {
                    do {
                        let content = try codec.content(of: paragraph)
                        // 컨트롤 마스크만은 글자에서 다시 센다. 검사기는 코덱과 따로 센다.
                        let rewritten = try codec.source(of: content)
                        expect(Self.withoutMask(rewritten) == Self.withoutMask(paragraph)).to(beTrue())
                        let wrongMasks = HwpDocumentIntegrity.check(
                            section: rewritten, at: 0, version: streams.version, counts: counts
                        ).violations.filter {
                            $0.rule == .controlMask && $0.location == "section 0 > paragraph 0"
                        }
                        expect(wrongMasks).to(beEmpty())
                    } catch {
                        expect(error).to(beAKindOf(HwpEditError.self))
                    }
                }
            }
            for _ in 0 ..< 60 {
                let docInfo = damaged(streams.docInfo, &generator)
                _ = HwpDocumentIntegrity.violations(
                    docInfo: docInfo, version: streams.version, sectionCount: 1
                )
                do {
                    _ = try Hwp5DocInfoEditor(docInfo, version: streams.version)
                } catch {
                    expect(error).to(beAKindOf(HwpEditError.self))
                }
            }
        }
    }

    private func damaged(_ data: Data, _ generator: inout SplitMix) -> Data {
        var data = data
        for _ in 0 ..< Int.random(in: 1 ... 4, using: &generator) {
            data[Int.random(in: 0 ..< data.count, using: &generator)]
                = UInt8.random(in: 0 ... 255, using: &generator)
        }
        return generator.next() % 4 == 0
            ? Data(data.prefix(Int.random(in: 0 ..< data.count, using: &generator))) : data
    }
}

/// 실패를 재현할 수 있게 씨앗이 고정된 난수.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
