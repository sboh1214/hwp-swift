@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 일부러 망가뜨린 본문을 검사기가 규칙마다 잡아내는가. 우리 파서는 대부분을 그냥 읽어 넘기므로
/// 여기서 못 잡으면 깨진 파일이 저장된다.
final class Hwp5IntegrityCheckerTests: XCTestCase {
    private typealias Rule = HwpDocumentIntegrity.Rule
    private typealias Records = [Hwp5TestRecord]

    /// 손상을 넣어 검사한다. 넣기 전에는 위반이 없음을 먼저 확인해, 원래 있던 위반을 손상이
    /// 잡힌 것으로 세지 않는다.
    private func rules(
        _ fixture: String, viewText: Bool = false, line: UInt = #line,
        damage: (inout Records) throws -> Void
    ) throws -> Set<Rule> {
        let streams = try Hwp5FixtureStreams.load(fixture)
        let stream = viewText ? streams.viewSections[0] : streams.sections[0]
        var records = try Hwp5TestRecord.records(of: stream)
        let counts = try XCTUnwrap(HwpDocumentIntegrity.referenceCounts(of: streams.docInfo))
        func check(_ records: Records) -> [HwpDocumentIntegrity.Violation] {
            HwpDocumentIntegrity.check(
                section: Hwp5TestRecord.stream(records), at: 0, version: streams.version,
                counts: counts
            ).violations
        }
        expect(line: line, check(records)).to(beEmpty())
        let before = records
        try damage(&records)
        expect(line: line, records == before).to(beFalse(), description: "no damage was made")
        return Set(check(records).map(\.rule))
    }

    private func index(
        of tag: HwpSectionTag, in records: Records, after start: Int = 0,
        where matches: (Hwp5TestRecord) -> Bool = { _ in true }
    ) throws -> Int {
        try XCTUnwrap(records.indices.first {
            $0 >= start && records[$0].tag == tag && matches(records[$0])
        })
    }

    // MARK: 문단 머리

    func testWrongParagraphHeaderFieldsAreReported() throws {
        // 글자 수
        for delta in [-1, 1] {
            expect(try self.rules("plain-text-minimal") {
                $0[0].set(UInt32(Int($0[0].uint32(at: 0)) + delta), at: 0)
            }).to(contain(.characterCount))
        }
        // 마지막 문단 표시가 빠지거나 남는다
        expect(try self.rules("CharShape") {
            let last = try XCTUnwrap($0.lastIndex { $0.tag == .paraHeader && $0.level == 0 })
            $0[last].set($0[last].uint32(at: 0) & 0x7FFF_FFFF, at: 0)
        }) == [.lastParagraph]
        expect(try self.rules("CharShape") {
            $0[0].set($0[0].uint32(at: 0) | 0x8000_0000, at: 0)
        }) == [.lastParagraph]
        // 마스크 비트가 빠지거나 남는다
        for bit in [UInt32(2), 9, 13] {
            expect(try self.rules("plain-text-minimal") {
                $0[0].set($0[0].uint32(at: 4) ^ 1 << bit, at: 4)
            }) == [.controlMask]
        }
        // 버전과 다른 길이
        expect(try self.rules("plain-text-minimal") {
            $0[0].payload.removeLast(2)
        }).to(contain(.headerLength))
    }

    func testWrongEntryCountsAreReported() throws {
        for (offset, rule) in [
            (12, Rule.charShapePosition), (14, .rangeTag), (16, .lineSegment),
        ] {
            for delta in [-1, 1] {
                expect(try self.rules("track-changes", viewText: true) { records in
                    let header = try self.index(of: .paraHeader, in: records) {
                        $0.uint16(at: 14) > 0 && $0.uint16(at: 16) > 0
                    }
                    let count = Int(records[header].uint16(at: offset))
                    records[header].set(UInt16(count + delta), at: offset)
                }) == [rule]
            }
        }
        // 줄 캐시 레코드만 지우고 개수를 남긴 문단
        expect(try self.rules("plain-text-minimal") {
            $0.remove(at: try self.index(of: .paraLineSeg, in: $0))
        }) == [.lineSegment]
    }

    // MARK: 본문

    func testParagraphEndCharacterIsChecked() throws {
        // 끝 문자가 없다 (글자 수는 맞춘다)
        expect(try self.rules("plain-text-minimal") { records in
            let text = try self.index(of: .paraText, in: records)
            records[text].payload.removeLast(2)
            records[0].set(records[0].uint32(at: 0) - 1, at: 0)
        }).to(contain(.paragraphEnd))
        // 가운데 하나 더 있다
        expect(try self.rules("plain-text-minimal") { records in
            let text = try self.index(of: .paraText, in: records)
            records[text].payload.insert(contentsOf: [13, 0], at: 32)
            records[0].set(records[0].uint32(at: 0) + 1, at: 0)
        }) == [.paragraphEnd]
        // 빈 문단에 PARA_TEXT가 남았다
        expect(try self.rules("inline-table-actual-height") { records in
            let empty = try self.index(of: .paraHeader, in: records) {
                $0.uint32(at: 0) & 0x7FFF_FFFF == 1
            }
            records.insert(
                Hwp5TestRecord(
                    tag: .paraText, level: records[empty].level + 1, payload: Data([13, 0])
                ),
                at: empty + 1
            )
        }) == [.characterCount]
    }

    func testBrokenCharactersAreReported() throws {
        // 제어 문자의 꼬리 코드
        expect(try self.rules("plain-text-minimal") { records in
            let text = try self.index(of: .paraText, in: records)
            records[text].set(UInt16(3), at: 14)
        }).to(contain(.controlCharacter))
        // 대리 쌍의 한쪽
        for half in [UInt16(0xD83D), 0xDE00] {
            expect(try self.rules("plain-text-minimal") { records in
                let text = try self.index(of: .paraText, in: records)
                records[text].set(half, at: 32)
            }) == [.surrogatePair]
        }
    }

    /// 제어 문자 안쪽·문단 밖·뒷걸음치는 위치. 편집 뒤 남은 옛 줄 캐시도 이 모양이 된다.
    func testPositionsMustBeCharacterStartsInOrder() throws {
        for position in [UInt32(3), 5000] {
            expect(try self.rules("plain-text-minimal") { records in
                let shape = try self.index(of: .paraCharShape, in: records)
                records[shape].payload.append(SectionRecordBuilder.littleEndian(position))
                records[shape].payload.append(SectionRecordBuilder.littleEndian(UInt32(0)))
                records[0].set(records[0].uint16(at: 12) + 1, at: 12)
            }) == [.charShapePosition]
        }
        expect(try self.rules("plain-text-minimal") { records in
            let shape = try self.index(of: .paraCharShape, in: records)
            records[shape].set(UInt32(1), at: 0)
        }) == [.charShapePosition]
        for position in [UInt32(3), 5000] {
            expect(try self.rules("plain-text-minimal") { records in
                let lines = try self.index(of: .paraLineSeg, in: records)
                records[lines].payload.append(records[lines].payload.prefix(36))
                records[lines].set(position, at: 36)
                records[0].set(records[0].uint16(at: 16) + 1, at: 16)
            }) == [.lineSegment]
        }
        // 앞 항목과 같은 자리에서 시작한다 (항목이 하나뿐인 문단에 같은 것을 한 번 더 붙인다)
        for (tag, countOffset, rule) in [
            (HwpSectionTag.paraCharShape, 12, Rule.charShapePosition),
            (.paraLineSeg, 16, .lineSegment),
        ] {
            expect(try self.rules("plain-text-minimal") { records in
                let entries = try self.index(of: tag, in: records)
                records[entries].payload.append(records[entries].payload)
                records[0].set(UInt16(2), at: countOffset)
            }) == [rule]
        }
        // 첫 줄이 문단 처음에서 시작하지 않는다
        expect(try self.rules("plain-text-minimal") { records in
            let lines = try self.index(of: .paraLineSeg, in: records)
            records[lines].set(UInt32(16), at: 0)
        }) == [.lineSegment]
        // 시작이 끝보다 뒤인 구간
        expect(try self.rules("track-changes", viewText: true) { records in
            let tag = try self.index(of: .paraRangeTag, in: records)
            let start = records[tag].uint32(at: 0)
            records[tag].set(records[tag].uint32(at: 4), at: 0)
            records[tag].set(start, at: 4)
        }) == [.rangeTag]
        expect(try self.rules("track-changes", viewText: true) { records in
            let tag = try self.index(of: .paraRangeTag, in: records)
            records[tag].set(UInt32(5000), at: 4)
        }) == [.rangeTag]
    }

    /// 글자가 있다고 적힌 문단에 PARA_TEXT가 없다.
    func testMissingParagraphTextIsReported() throws {
        expect(try self.rules("CharShape") { records in
            let text = try self.index(of: .paraText, in: records, after: 8) { $0.level == 1 }
            records.remove(at: text)
        }).to(contain(.characterCount))
    }

    // MARK: 자식 레코드

    /// 빠진 레코드와 낯선 레코드를 따로 본다. 태그를 바꾸는 손상은 둘을 한꺼번에 일으켜 한쪽
    /// 검사가 사라져도 드러나지 않는다.
    func testMissingAndUnexpectedChildrenAreReported() throws {
        expect(try self.rules("plain-text-minimal") { records in
            try records.remove(at: self.index(of: .paraCharShape, in: records))
        }).to(contain(.childOrder))
        expect(try self.rules("plain-text-minimal") { records in
            let line = try self.index(of: .paraLineSeg, in: records)
            records.insert(
                Hwp5TestRecord(tag: .shapeComponent, level: 1, payload: Data(count: 4)),
                at: line + 1
            )
        }) == [.childOrder]
    }

    func testChildOrderIsChecked() throws {
        expect(try self.rules("plain-text-minimal") { records in
            let shape = try self.index(of: .paraCharShape, in: records)
            records.swapAt(shape, shape + 1)
        }) == [.childOrder]
        expect(try self.rules("track-changes", viewText: true) { records in
            let tag = try self.index(of: .paraRangeTag, in: records)
            records.swapAt(tag, tag - 1)
        }) == [.childOrder]
        expect(try self.rules("plain-text-minimal") { records in
            let shape = try self.index(of: .paraCharShape, in: records)
            records.insert(records[shape], at: shape)
        }) == [.childOrder]
        expect(try self.rules("plain-text-minimal") { records in
            let shape = try self.index(of: .paraCharShape, in: records)
            records[shape].tag = .shapeComponent
        }).to(contain(.childOrder))
    }

    func testControlRecordsMustMatchTheCharacters() throws {
        expect(try self.rules("footnote-endnote") { records in
            // 마지막 CTRL_HEADER와 그 자손을 통째로 지운다.
            let control = try XCTUnwrap(records.lastIndex { $0.tag == .ctrlHeader && $0.level == 1 })
            let end = records[(control + 1)...].firstIndex { $0.level <= 1 } ?? records.count
            records.removeSubrange(control ..< end)
        }) == [.controlRecord]
        expect(try self.rules("plain-text-minimal") { records in
            // 순서가 바뀐 컨트롤 — 렌더러는 순번으로 찾으므로 엉뚱한 개체가 그려진다.
            let first = try self.index(of: .ctrlHeader, in: records)
            let second = try self.index(of: .ctrlHeader, in: records, after: first + 1)
            records.swapAt(first, second)
        }).to(contain(.controlRecord))
    }

    /// 문자와 레코드의 id가 달라도 되는 것은 메모 필드뿐이다.
    func testOnlyMemoFieldsMayHaveAnotherRecordId() throws {
        expect(try self.rules("hyperlink-click-band") { records in
            let link = try self.index(of: .ctrlHeader, in: records) {
                $0.uint32(at: 0) == HwpFieldCtrlId.hyperLink.rawValue
            }
            records[link].set(HwpFieldCtrlId.unknown.rawValue, at: 0)
        }) == [.controlRecord]
    }

    func testMemoFieldNeedsItsMemoList() throws {
        expect(try self.rules("memo") { records in
            let memo = try self.index(of: .memoList, in: records)
            records.removeSubrange(memo...)
        }) == [.memoList]
        expect(try self.rules("memo") { records in
            let list = try self.index(of: .listHeader, in: records)
            records.remove(at: list)
        }).to(contain(.childOrder))
        // 메모 본문의 마지막 문단 표시
        expect(try self.rules("memo") { records in
            let paragraph = try XCTUnwrap(records.lastIndex { $0.tag == .paraHeader })
            records[paragraph].set(records[paragraph].uint32(at: 0) & 0x7FFF_FFFF, at: 0)
        }) == [.lastParagraph]
    }

    func testSectionMustStartWithItsDefinitions() throws {
        expect(try self.rules("CharShape") { records in
            // 첫 문단을 통째로 지운 구역
            let second = try XCTUnwrap(records.indices.dropFirst().first { records[$0].level == 0 })
            records.removeSubrange(0 ..< second)
        }) == [.sectionStart]
        expect(try self.rules("CharShape") { records in
            // 첫 문단이 뒤에 한 번 더 온다
            let second = try XCTUnwrap(records.indices.dropFirst().first { records[$0].level == 0 })
            records.insert(contentsOf: records[0 ..< second], at: second)
        }) == [.sectionStart]
        // 첫 문단의 셋째 제어 문자(미주)와, 그 목록 안의 제어 문자(자동 번호)를 구역 정의로 바꾼다
        for level in [1, 3] {
            expect(try self.rules("footnote-endnote") { records in
                let control = try self.index(of: .ctrlHeader, in: records, after: 12) {
                    $0.level == level
                }
                let id = records[control].payload.prefix(4)
                let text = try XCTUnwrap(records[..<control].lastIndex {
                    $0.tag == .paraText && $0.level == level
                })
                let place = try XCTUnwrap(records[text].payload.range(of: id)).lowerBound
                records[control].set(HwpOtherCtrlId.section.rawValue, at: 0)
                records[text].set(HwpOtherCtrlId.section.rawValue, at: place)
            }) == [.sectionStart]
        }
        // 구역 정의 앞에 글자가 있다
        expect(try self.rules("plain-text-minimal") { records in
            let text = try self.index(of: .paraText, in: records)
            records[text].payload.insert(contentsOf: [0x20, 0], at: 0)
            records[0].set(records[0].uint32(at: 0) + 1, at: 0)
        }) == [.sectionStart]
    }

    // MARK: 목록과 표

    func testListParagraphCountsAreChecked() throws {
        // 셀·각주·글상자·머리말
        for fixture in ["inline-table-actual-height", "footnote-endnote", "text-box", "header-footer"] {
            for delta in [-1, 1] {
                expect(try self.rules(fixture) { records in
                    let list = try self.index(of: .listHeader, in: records)
                    let count = Int(records[list].uint16(at: 0))
                    records[list].set(UInt16(count + delta), at: 0)
                }) == [.listCount]
            }
            expect(try self.rules(fixture) { records in
                let list = try self.index(of: .listHeader, in: records)
                let count = records[list].uint32(at: 0) & 0xFFFF
                let level = records[list].level
                let paragraphs = records.indices.filter {
                    $0 > list && records[$0].tag == .paraHeader && records[$0].level == level
                }
                let last = paragraphs[Int(count) - 1]
                records[last].set(records[last].uint32(at: 0) & 0x7FFF_FFFF, at: 0)
            }) == [.lastParagraph]
        }
    }

    func testListsWithoutHeaderOrParagraphsAreReported() throws {
        expect(try self.rules("footnote-endnote") { records in
            records.remove(at: try self.index(of: .listHeader, in: records))
        }) == [.listCount]
        // 개수도 0이고 문단도 없는 목록. 한글은 빈 목록에도 문단 하나를 둔다.
        expect(try self.rules("footnote-endnote") { records in
            let list = try self.index(of: .listHeader, in: records)
            let end = try XCTUnwrap(records[(list + 1)...].firstIndex { $0.level < 2 })
            records[list].set(UInt16(0), at: 0)
            records.removeSubrange(list + 1 ..< end)
        }) == [.listCount]
    }

    func testTableRowCountsAreChecked() throws {
        expect(try self.rules("inline-table-actual-height") { records in
            records.remove(at: try self.index(of: .table, in: records))
        }) == [.tableRow]
        for size in [4, 19] {
            expect(try self.rules("inline-table-actual-height") { records in
                let table = try self.index(of: .table, in: records)
                records[table].payload = records[table].payload.prefix(size)
            }) == [.tableRow]
        }
        expect(try self.rules("inline-table-actual-height") { records in
            let table = try self.index(of: .table, in: records)
            records[table].set(records[table].uint16(at: 18) + 1, at: 18)
        }) == [.tableRow]
        expect(try self.rules("inline-table-actual-height") { records in
            // 셀 하나(LIST_HEADER와 그 문단들)를 지운다.
            let table = try self.index(of: .table, in: records)
            let first = try self.index(of: .listHeader, in: records, after: table)
            let second = try self.index(of: .listHeader, in: records, after: first + 1)
            records.removeSubrange(first ..< second)
        }) == [.tableRow]
        expect(try self.rules("inline-table-actual-height") { records in
            let cell = try self.index(of: .listHeader, in: records)
            records[cell].set(UInt16(999), at: 10)
        }) == [.tableRow]
    }

    // MARK: 모양 번호

    func testDanglingShapeIdsAreReported() throws {
        for offset in [8, 10] {
            expect(try self.rules("plain-text-minimal") {
                $0[0].payload[offset] = 0xFE
            }) == [.shapeReference]
        }
        expect(try self.rules("plain-text-minimal") { records in
            let shape = try self.index(of: .paraCharShape, in: records)
            records[shape].set(UInt32(5000), at: 4)
        }) == [.shapeReference]
    }

    // MARK: 깨진 입력·기준선

    func testUnreadableStreamsAreReportedNotTrapped() {
        let counts = HwpDocumentIntegrity.ReferenceCounts(charShapes: 1, paraShapes: 1, styles: 1)
        let version = HwpVersion(5, 1, 1, 0)
        let orphan = SectionRecordBuilder.record(tagId: 66, level: 3, payload: Data())
        for stream in [Data(), Data([1, 2, 3]), orphan] {
            let report = HwpDocumentIntegrity.check(
                section: stream, at: 0, version: version, counts: counts
            )
            expect(report.violations.map(\.rule)) == [.recordTree]
        }
    }

    /// 다른 프로그램이 만든 문서는 손대기 전부터 규칙을 어길 수 있다. 새로 생긴 것만 남긴다.
    func testBaselineHidesOnlyTheExistingViolations() throws {
        let streams = try Hwp5FixtureStreams.load("CharShape")
        let counts = try XCTUnwrap(HwpDocumentIntegrity.referenceCounts(of: streams.docInfo))
        var records = try Hwp5TestRecord.records(of: streams.sections[0])
        func check() -> [HwpDocumentIntegrity.Violation] {
            HwpDocumentIntegrity.check(
                section: Hwp5TestRecord.stream(records), at: 0, version: streams.version,
                counts: counts
            ).violations
        }
        let headers = records.indices.filter { records[$0].tag == .paraHeader }
        records[headers[1]].set(UInt32(1 << 20), at: 4)
        let baseline = check()
        expect(baseline.map(\.rule)) == [.controlMask]
        expect(HwpDocumentIntegrity.added(in: check(), since: baseline)).to(beEmpty())

        records[headers[2]].set(UInt32(1 << 20), at: 4)
        expect(HwpDocumentIntegrity.added(in: check(), since: baseline).map(\.rule))
            == [.controlMask]
    }

    /// 없는 모양을 가리키던 문단에서 Enter를 치면 같은 참조가 둘이 된다. 원래 있던 잘못이
    /// 늘어난 것이라 저장을 막으면 안 되고, 다른 번호가 새로 생긴 것은 막아야 한다.
    func testRepeatingAnExistingDanglingReferenceIsNotNew() throws {
        var bench = try Hwp5SectionBench("CharShape")
        func violations(_ bench: Hwp5SectionBench) -> [HwpDocumentIntegrity.Violation] {
            HwpDocumentIntegrity.check(
                section: bench.source.data, at: 0, version: bench.codec.version,
                counts: bench.counts
            ).violations
        }
        try bench.edit(1) { $0.paraShapeId = 60000 }
        let baseline = violations(bench)
        expect(baseline.map(\.rule)) == [.shapeReference]

        let content = try bench.content(1)
        let (head, tail) = try content.split(
            at: 1, tailHeader: bench.codec.headerForSplit(from: content.header)
        )
        try bench.replace(1, with: [head, tail])
        expect(violations(bench).count) == 2
        expect(HwpDocumentIntegrity.added(in: violations(bench), since: baseline)).to(beEmpty())

        // 하나를 고치고 다른 번호를 새로 어겨도 개수에 묻히지 않는다.
        try bench.edit(1) { $0.paraShapeId = 0 }
        try bench.edit(2) { $0.paraShapeId = 60001 }
        expect(HwpDocumentIntegrity.added(in: violations(bench), since: baseline).count) == 1
    }

    func testLocationNamesTheDamagedParagraph() throws {
        let streams = try Hwp5FixtureStreams.load("inline-table-actual-height")
        let counts = try XCTUnwrap(HwpDocumentIntegrity.referenceCounts(of: streams.docInfo))
        var records = try Hwp5TestRecord.records(of: streams.sections[0])
        let cell = try XCTUnwrap(records.firstIndex { $0.tag == .paraHeader && $0.level == 2 })
        records[cell].set(UInt32(1), at: 4)
        let violation = try XCTUnwrap(HwpDocumentIntegrity.check(
            section: Hwp5TestRecord.stream(records), at: 7, version: streams.version, counts: counts
        ).violations.first)
        expect(violation.location).to(match(
            "^section 7 > paragraph [0-9]+ > tbl\\. [0-9]+ > list 0 > paragraph 0$"
        ))
    }
}
