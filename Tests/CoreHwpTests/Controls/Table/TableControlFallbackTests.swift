@testable import CoreHwp
import Foundation
import Nimble
import XCTest

final class TableControlFallbackTests: XCTestCase {
    func testTruncatedTableFallbackPreservesNestedChildren() throws {
        let rawPayload = tableFallbackLittleEndianData(HwpCommonCtrlId.table.rawValue)
        let tableRecord = tableFallbackNestedChildRecord(
            tagId: HwpSectionTag.table.rawValue,
            level: 2,
            payload: Data([0xAA]),
            nestedTagId: 0x2FD,
            nestedPayload: Data([0xCC])
        )
        let unknownRecord = tableFallbackNestedChildRecord(
            tagId: 0x2FE,
            level: 2,
            payload: Data([0xBB]),
            nestedTagId: 0x2FC,
            nestedPayload: Data([0xDD])
        )
        let controlRecord = HwpRecord(
            tagId: HwpSectionTag.ctrlHeader.rawValue,
            level: 1,
            payload: rawPayload
        )
        controlRecord.children = [tableRecord, unknownRecord]

        let paragraph = try HwpParagraph.load(
            tableFallbackParagraphRecord(children: [
                HwpRecord(tagId: HwpSectionTag.paraCharShape.rawValue, level: 1, payload: Data()),
                HwpRecord(tagId: HwpSectionTag.paraLineSeg.rawValue, level: 1, payload: Data()),
                controlRecord,
            ]),
            HwpVersion(5, 0, 1, 1)
        )

        assertTableFallbackControl(paragraph.ctrlHeaderArray?.first, rawPayload: rawPayload)
    }

    /// 읽지 못한 표도 번호를 차지한다. 원본 payload를 버리는 뷰어에서도 그 몫이 남는다.
    func testTruncatedTableStillCountsInTheObjectNumbers() throws {
        func control(_ ctrlId: UInt32, _ rest: Data, children: [HwpRecord], options: HwpLoadOptions) -> HwpRecord {
            let record = HwpRecord(
                tagId: HwpSectionTag.ctrlHeader.rawValue, level: 1,
                payload: tableFallbackLittleEndianData(ctrlId) + rest, options: options
            )
            record.children = children
            return record
        }
        for options in [HwpLoadOptions.default, .viewer] {
            // 셀에 든 새 번호(표, 7).
            let cell = HwpRecord(
                tagId: HwpSectionTag.paraHeader.rawValue, level: 2, payload: Data(), options: options
            )
            cell.children = [control(
                HwpOtherCtrlId.newNumber.rawValue, Data([4, 0, 0, 0, 7, 0]), children: [], options: options
            )]
            let table = control(
                HwpCommonCtrlId.table.rawValue, tableFallbackLittleEndianData(UInt32(2 << 26)),
                children: [
                    HwpRecord(
                        tagId: HwpSectionTag.table.rawValue, level: 2, payload: Data([0xAA]), options: options
                    ),
                    cell,
                ],
                options: options
            )
            let paragraph = try HwpParagraph.load(
                tableFallbackParagraphRecord(children: [
                    HwpRecord(tagId: HwpSectionTag.paraCharShape.rawValue, level: 1, payload: Data()),
                    HwpRecord(tagId: HwpSectionTag.paraLineSeg.rawValue, level: 1, payload: Data()),
                    table,
                ]),
                HwpVersion(5, 0, 1, 1)
            )
            guard case let .notImplemented(header) = paragraph.ctrlHeaderArray?.first else {
                return fail("Expected truncated table control to be preserved as notImplemented")
            }
            expect(header.numberingSteps) == [.object(.table), .newNumber(.table, 7)]
        }
    }
}

private func assertTableFallbackControl(_ control: HwpCtrlId?, rawPayload: Data) {
    guard case let .notImplemented(header) = control else {
        return fail("Expected truncated table control to be preserved as notImplemented")
    }

    expect(header.ctrlId) == HwpCommonCtrlId.table.rawValue
    expect(header.rawPayload) == rawPayload
    expect(header.unknownChildren) == [
        expectedTestUnknownRecord(
            tagId: HwpSectionTag.table.rawValue,
            level: 2,
            payload: Data([0xAA]),
            children: [
                expectedTestRecord(tagId: 0x2FD, level: 3, payload: Data([0xCC])),
            ]
        ),
        expectedTestUnknownRecord(
            tagId: 0x2FE,
            level: 2,
            payload: Data([0xBB]),
            children: [
                expectedTestRecord(tagId: 0x2FC, level: 3, payload: Data([0xDD])),
            ]
        ),
    ]
}

private func tableFallbackNestedChildRecord(
    tagId: UInt32,
    level: UInt32,
    payload: Data,
    nestedTagId: UInt32,
    nestedPayload: Data
) -> HwpRecord {
    let record = HwpRecord(tagId: tagId, level: level, payload: payload)
    record.children = [
        HwpRecord(tagId: nestedTagId, level: level + 1, payload: nestedPayload),
    ]
    return record
}

private func tableFallbackParagraphRecord(children: [HwpRecord]) -> HwpRecord {
    let record = HwpRecord(
        tagId: HwpSectionTag.paraHeader.rawValue,
        level: 0,
        payload: tableFallbackParagraphHeaderPayload()
    )
    record.children = children
    return record
}

private func tableFallbackParagraphHeaderPayload() -> Data {
    var data = Data()
    data.append(tableFallbackLittleEndianData(UInt32(0x8000_0000)))
    data.append(tableFallbackLittleEndianData(UInt32(0)))
    data.append(tableFallbackLittleEndianData(UInt16(0)))
    data.append(tableFallbackLittleEndianData(UInt8(0)))
    data.append(tableFallbackLittleEndianData(UInt8(0)))
    data.append(tableFallbackLittleEndianData(UInt16(0)))
    data.append(tableFallbackLittleEndianData(UInt16(0)))
    data.append(tableFallbackLittleEndianData(UInt16(0)))
    data.append(tableFallbackLittleEndianData(UInt32(1)))
    return data
}

private func tableFallbackLittleEndianData(_ value: some FixedWidthInteger) -> Data {
    var littleEndian = value.littleEndian
    return withUnsafeBytes(of: &littleEndian) { Data($0) }
}
