@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 캡션은 셀이 아니라 표에 따로 붙은 문단 리스트다 (표 71~73).
final class TableCaptionTests: XCTestCase {
    private typealias Samples = CaptionedTableSamples

    private func numberInfo(_ paragraph: HwpParagraph) -> HwpOtherControlAutoNumberInfo? {
        guard case let .autoNumber(control)? = paragraph.ctrlHeaderArray?.first else { return nil }
        return control.autoNumberInfo
    }

    // MARK: .hwp

    func testListBeforeTheTableRecordIsTheCaption() throws {
        let plain = try HwpFile(fromData: CompoundFileSamples.data(Samples.fixture))
        let expected = try Samples.firstTable(in: plain).table
        expect(expected.caption).to(beNil())

        for direction in [HwpCaptionDirection.left, .right, .top, .bottom] {
            let property = HwpCaptionProperty(
                direction: direction, includesMargin: direction == .top, width: 9000, gap: -3,
                maximumTextWidth: 41954
            )
            var table = try Samples.firstTable(in: HwpFile(fromData: Samples.hwp(property))).table
            let caption = try XCTUnwrap(table.caption)
            expect(caption.header.captionProperty) == property
            expect(caption.header.propertyInfo.verticalAlignment) == .center
            expect(caption.header.paragraphCount) == 1
            expect(caption.header.unknownChildren).to(beEmpty())
            expect(caption.header.rawPayload) == Samples.listHeader(property)
            expect(caption.header.rawTrailing) == Samples.listHeader(property).dropFirst(8)
            expect(caption.paragraphArray.map(\.plainText)) == ["표 "]
            expect(self.numberInfo(caption.paragraphArray[0])?.kind) == .table

            // 캡션 말고는 캡션이 없을 때와 같다.
            table.caption = nil
            expect(table == expected).to(beTrue(), description: "\(direction)")
        }
    }

    /// 상위 비트에 다른 값이 남아 있는 저장본이 많다. 방향과 여백 포함 여부만 읽는다.
    func testUndefinedPropertyBitsAreKeptButIgnored() {
        for (rawValue, direction, includesMargin) in [
            (UInt32(3_538_995), HwpCaptionDirection.bottom, false),
            (50, .top, false),
            (805_306_403, .bottom, false),
            (0xFFFF_FFFC, .left, true),
        ] {
            var data = Samples.bytes(rawValue)
            data += Samples.bytes(HWPUNIT(1), HWPUNIT16(2), HWPUNIT(3))
            let property = HwpCaptionProperty.decode(from: data)
            expect(property.rawValue) == rawValue
            expect(property.direction) == direction
            expect(property.includesMargin) == includesMargin
            expect(property.width) == 1
            expect(property.gap) == 2
            expect(property.maximumTextWidth) == 3
            expect(HwpCaptionProperty.decode(from: data.dropLast())) == HwpCaptionProperty()
        }
    }

    func testViewerOptionsDropTheRawBytesOnly() throws {
        let file = try HwpFile(fromData: Samples.hwp(), options: .viewer)
        let caption = try XCTUnwrap(Samples.firstTable(in: file).table.caption)
        expect(caption.header.rawPayload).to(beEmpty())
        expect(caption.header.rawTrailing).to(beEmpty())
        expect(caption.header.captionProperty) == HwpCaptionProperty()
        expect(caption.paragraphArray.map(\.plainText)) == ["표 "]
    }

    /// 캡션만 있고 셀이 없는 표는 셀 없는 표로 거절된다.
    func testCaptionDoesNotStandInForMissingCells() {
        var children: [HwpRecord] = []
        for record in Samples.captionRecords(level: 2) {
            let child = HwpRecord(
                tagId: record.tag.rawValue, level: UInt32(record.level),
                payload: record.payload
            )
            if record.level == 2 {
                children.append(child)
            } else {
                children.last?.children.append(child)
            }
        }
        children.append(HwpRecord(
            tagId: HwpSectionTag.table.rawValue, level: 2,
            payload: Samples.bytes(
                UInt32(0), UInt16(1), UInt16(1), UInt64(0), UInt32(0), UInt32(0), UInt16(0)
            )
        ))
        let control = HwpRecord(
            tagId: HwpSectionTag.ctrlHeader.rawValue, level: 1,
            payload: Samples.bytes(HwpCommonCtrlId.table.rawValue) + Data(repeating: 0, count: 42)
        )
        control.children = children
        expect { try HwpTable.load(control, HwpVersion(5, 1, 0, 1)) }.to(throwError { error in
            guard case let HwpError.recordDoesNotExist(tag) = error else {
                return fail("Expected recordDoesNotExist, got \(error)")
            }
            expect(tag) == HwpSectionTag.listHeader.rawValue
        })
    }

    /// 캡션 자리에 리스트가 더 있으면 첫째만 캡션이고 나머지는 해석하지 않은 레코드로 보고한다.
    func testUnreadRecordsInAndAroundTheCaptionAreReported() throws {
        let bench = try Hwp5SectionBench(Samples.fixture)
        var records = try Samples.insertingCaption(into: Samples.insertingCaption(
            into: Hwp5TestRecord.records(of: bench.source.data)
        ))
        let first = try XCTUnwrap(records.firstIndex { $0.tag == .listHeader })
        records.insert(
            Hwp5TestRecord(tag: .memoList, level: records[first].level + 1, payload: Data([1])),
            at: first + 1
        )
        var file = try HwpFile(fromData: CompoundFileSamples.data(Samples.fixture))
        expect(file.parseDiagnostics()).to(beEmpty())
        file.sectionArray[0] = try HwpSection.load(
            Hwp5TestRecord.stream(records), bench.codec.version
        )
        let (path, control, table) = try Samples.firstTable(in: file)
        expect(table.caption?.paragraphArray.count) == 1
        let prefix = "section[0].paragraph[\(path.paragraph)].ctrl[\(control)]"
        expect(file.parseDiagnostics().filter { !$0.path.contains(".child[") }.map(\.path)) == [
            "\(prefix).unknownChild[0]", "\(prefix).unknownChild[1]",
            "\(prefix).caption.unknownChild[0]",
        ]
    }

    // MARK: .hwpx

    func testPackageCaptionMapsToTheSameModel() throws {
        let table = try Samples.firstTable(in: HwpFile(fromData: Samples.hwpx())).table
        let caption = try XCTUnwrap(table.caption)
        expect(caption.header.captionProperty) == HwpCaptionProperty(
            direction: .top, includesMargin: true, maximumTextWidth: 20000
        )
        expect(caption.header.propertyInfo.verticalAlignment) == .center
        expect(caption.header.paragraphCount) == 1
        expect(caption.paragraphArray.map(\.plainText)) == ["표 "]
        expect(self.numberInfo(caption.paragraphArray[0])?.kind) == .table
        expect(table.cellArray.map { $0.paragraphArray.map(\.plainText) }) == [["가"], ["나"]]
        expect(table.unknownChildren).to(beEmpty())
    }

    /// 속성이 없으면 한글이 그리는 대로 왼쪽, 폭 0, 간격 850이다.
    func testPackageCaptionDefaults() throws {
        let table = try Samples.firstTable(in: HwpFile(
            fromData: Samples.hwpx(caption: "<hp:caption/>")
        )).table
        let caption = try XCTUnwrap(table.caption)
        expect(caption.header.captionProperty) == HwpCaptionProperty(direction: .left, width: 0)
        expect(caption.paragraphArray).to(beEmpty())
    }

    /// 글 방향과 줄 나눔도 `.hwp`와 같은 값이다. 모르는 값은 가로쓰기와 일반 줄 나눔이다.
    func testPackageCaptionKeepsItsDirectionAndLineWrap() throws {
        for (direction, wrap, bits) in [
            ("HORIZONTAL", "BREAK", UInt32(0)), ("VERTICAL", "SQUEEZE", 1 | 1 << 3),
            ("VERTICALALL", "KEEP", 2 | 2 << 3), ("OTHER", "OTHER", 0),
        ] {
            let caption = Samples.hwpxCaption.replacingOccurrences(
                of: "<hp:subList ",
                with: "<hp:subList textDirection=\"\(direction)\" lineWrap=\"\(wrap)\" "
            )
            let table = try Samples.firstTable(in: HwpFile(fromData: Samples.hwpx(caption: caption))).table
            let header = try XCTUnwrap(table.caption).header
            // 세로 정렬은 가운데다.
            let expected = try HwpListHeaderProperty.load(bits | 1 << 5)
            expect(header.propertyInfo).to(equal(expected), description: direction)
            expect(header.property).to(equal(expected.rawValue), description: direction)
        }
    }

    func testUnreadPackageElementsAreReported() throws {
        let caption = "<hp:caption><hp:subList><hp:extra/></hp:subList><hp:other/></hp:caption>"
        let file = try HwpFile(fromData: Samples.hwpx(caption: caption + Samples.hwpxCaption))
        let (path, control, table) = try Samples.firstTable(in: file)
        func names(_ records: [HwpUnknownRecord]) -> [String] {
            records.map { String(decoding: $0.payload, as: UTF8.self) }
        }
        expect(names(table.unknownChildren)) == ["caption"]
        expect(names(table.caption?.header.unknownChildren ?? [])) == ["other", "extra"]
        let prefix = "section[0].paragraph[\(path.paragraph)].ctrl[\(control)].caption"
        expect(file.parseDiagnostics().map(\.path)).to(contain(
            "\(prefix).unknownChild[0]", "\(prefix).unknownChild[1]"
        ))
    }

    /// 캡션 안 표도 셀 안 표처럼 중첩 한도로 끊는다.
    func testPackageCaptionNestingIsBounded() {
        let caption = (0 ..< 80).reduce("") { inner, _ in
            "<hp:caption><hp:subList><hp:p><hp:run><hp:tbl>\(inner)</hp:tbl></hp:run></hp:p>"
                + "</hp:subList></hp:caption>"
        }
        expect { try HwpFile(fromData: Samples.hwpx(caption: caption)) }.to(throwError())
    }
}
