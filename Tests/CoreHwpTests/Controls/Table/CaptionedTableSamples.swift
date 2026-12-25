@testable import CoreHwp
import Foundation

/// 표에 캡션을 붙여 만든 두 포맷의 문서.
///
/// 레코드와 요소의 꼴은 한글이 저장한 공개 예시 문서의 것이다. 그 문서들은 저장소에 넣지 않는다.
enum CaptionedTableSamples {
    /// 첫 표에 캡션을 붙일 픽스처
    static let fixture = "inline-table-actual-height"

    // MARK: .hwp

    /// 첫 표의 TABLE 레코드 앞에 캡션을 넣은 문서.
    static func hwp(_ property: HwpCaptionProperty = HwpCaptionProperty()) throws -> Data {
        let original = try CompoundFileSamples.data(fixture)
        let streams = try Hwp5FixtureStreams.load(fixture)
        let records = try insertingCaption(
            property, into: Hwp5TestRecord.records(of: streams.sections[0])
        )
        return try HwpCompoundFile(data: original).replacing([
            ["BodyText", "Section0"]: HwpCompressedStream.encode(Hwp5TestRecord.stream(records)),
        ])
    }

    static func insertingCaption(
        _ property: HwpCaptionProperty = HwpCaptionProperty(), into records: [Hwp5TestRecord]
    ) throws -> [Hwp5TestRecord] {
        var records = records
        let table = try EditableDocumentSupport.unwrapped(
            records.firstIndex { $0.tag == .table }
        )
        records.insert(
            contentsOf: captionRecords(property, level: records[table].level), at: table
        )
        return records
    }

    /// "표 " 뒤에 표 번호가 오는 한 문단짜리 캡션.
    static func captionRecords(
        _ property: HwpCaptionProperty = HwpCaptionProperty(), level: Int
    ) -> [Hwp5TestRecord] {
        let autoNumber = HwpOtherCtrlId.autoNumber.rawValue
        let units: [UInt16] = [0xD45C, 0x20, 18] + [
            UInt16(truncatingIfNeeded: autoNumber), UInt16(truncatingIfNeeded: autoNumber >> 16),
        ] + [0, 0, 0, 0, 18, 13]
        return [
            Hwp5TestRecord(tag: .listHeader, level: level, payload: listHeader(property)),
            Hwp5TestRecord(tag: .paraHeader, level: level, payload: bytes(
                UInt32(units.count) | 1 << 31, UInt32(1 << 18), UInt32(0), UInt32(1), UInt32(0),
                UInt32(0)
            )),
            Hwp5TestRecord(tag: .paraText, level: level + 1, payload: units.reduce(into: Data()) {
                $0 += bytes($1)
            }),
            Hwp5TestRecord(
                tag: .paraCharShape, level: level + 1, payload: bytes(UInt32(0), UInt32(0))
            ),
            // 표 142: 종류 4(표), 저장된 번호 7
            Hwp5TestRecord(
                tag: .ctrlHeader, level: level + 1,
                payload: bytes(autoNumber, UInt32(4), UInt32(7), UInt32(0))
            ),
        ]
    }

    /// 문단 하나, 가운데 정렬. 캡션 속성 뒤에는 8바이트가 더 있다.
    static func listHeader(_ property: HwpCaptionProperty) -> Data {
        bytes(UInt16(1), UInt32(1 << 21), UInt16(0))
            + bytes(property.rawValue, property.width, property.gap, property.maximumTextWidth)
            + Data(repeating: 0, count: 8)
    }

    static func bytes(_ values: any FixedWidthInteger...) -> Data {
        values.reduce(into: Data()) { $0 += SectionRecordBuilder.littleEndian($1) }
    }

    // MARK: .hwpx

    static let hwpxCaption = """
    <hp:caption side="TOP" fullSz="1" width="8504" gap="850" lastWidth="20000">\
    <hp:subList vertAlign="CENTER"><hp:p id="0" paraPrIDRef="0" styleIDRef="0">\
    <hp:run charPrIDRef="0"><hp:t>표 </hp:t><hp:ctrl><hp:autoNum num="7" numType="TABLE">\
    <hp:autoNumFormat type="DIGIT" userChar="" prefixChar="" suffixChar="" supscript="0"/>\
    </hp:autoNum></hp:ctrl></hp:run></hp:p></hp:subList></hp:caption>
    """

    /// 두 칸짜리 표가 있는 문서.
    static func hwpx(caption: String = hwpxCaption) -> Data {
        let cells = ["가", "나"].enumerated().map { column, text in
            "<hp:tc name=\"\" header=\"0\" borderFillIDRef=\"1\"><hp:subList vertAlign=\"TOP\">"
                + HwpxEditingSupport.text(text) + "</hp:subList>"
                + "<hp:cellAddr colAddr=\"\(column)\" rowAddr=\"0\"/>"
                + "<hp:cellSpan colSpan=\"1\" rowSpan=\"1\"/>"
                + "<hp:cellSz width=\"10000\" height=\"1282\"/></hp:tc>"
        }.joined()
        let table = "<hp:tbl id=\"1\" numberingType=\"TABLE\" textWrap=\"TOP_AND_BOTTOM\""
            + " pageBreak=\"CELL\" rowCnt=\"1\" colCnt=\"2\" borderFillIDRef=\"1\">"
            + "<hp:sz width=\"20000\" height=\"1282\"/><hp:pos treatAsChar=\"1\"/>"
            + "<hp:outMargin left=\"283\" right=\"283\" top=\"283\" bottom=\"283\"/>" + caption
            + "<hp:inMargin left=\"510\" right=\"510\" top=\"141\" bottom=\"141\"/>"
            + "<hp:tr>\(cells)</hp:tr></hp:tbl>"
        return HwpxEditingSupport.archive(section: HwpxEditingSupport.section(
            HwpxEditingSupport.firstParagraph
                + HwpxEditingSupport.paragraph("<hp:run charPrIDRef=\"0\">\(table)</hp:run>")
        ))
    }

    // MARK: 읽기

    /// 문서의 첫 표와 그 자리.
    static func firstTable(
        in file: HwpFile
    ) throws -> (path: HwpEditPath, control: Int, table: HwpTable) {
        for (index, paragraph) in file.sectionArray[0].paragraph.enumerated() {
            for (control, value) in (paragraph.ctrlHeaderArray ?? []).enumerated() {
                if case let .table(table) = value {
                    return (HwpEditPath(section: 0, paragraph: index), control, table)
                }
            }
        }
        throw EditableDocumentSupport.MissingValue()
    }
}
