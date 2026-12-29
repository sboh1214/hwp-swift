import Foundation

public struct HwpTable {
    public var commonCtrlProperty: HwpCommonCtrlProperty
    public var tableProperty: HwpTableProperty
    public var rawPayload: Data
    public var rawTrailing: Data
    public var cellArray: [HwpTableCell]
    /** 표 바깥에 놓이는 캡션. 셀이 아니므로 `cellArray`에 들어 있지 않다. */
    public var caption: HwpCaption?
    public var unknownChildren: [HwpUnknownRecord]

    public init(property: HwpTableProperty, cellArray: [HwpTableCell]) {
        commonCtrlProperty = HwpCommonCtrlProperty(commonCtrlId: .table)
        tableProperty = property
        rawPayload = Data()
        rawTrailing = Data()
        self.cellArray = cellArray
        caption = nil
        unknownChildren = []
    }

    /** 캡션이 없는 표. */
    public init(
        commonCtrlProperty: HwpCommonCtrlProperty,
        tableProperty: HwpTableProperty,
        rawPayload: Data,
        rawTrailing: Data,
        cellArray: [HwpTableCell],
        unknownChildren: [HwpUnknownRecord]
    ) {
        self.init(
            commonCtrlProperty: commonCtrlProperty, tableProperty: tableProperty,
            rawPayload: rawPayload, rawTrailing: rawTrailing, cellArray: cellArray,
            unknownChildren: unknownChildren, caption: nil
        )
    }

    public init(
        commonCtrlProperty: HwpCommonCtrlProperty,
        tableProperty: HwpTableProperty,
        rawPayload: Data,
        rawTrailing: Data,
        cellArray: [HwpTableCell],
        unknownChildren: [HwpUnknownRecord],
        caption: HwpCaption?
    ) {
        self.commonCtrlProperty = commonCtrlProperty
        self.tableProperty = tableProperty
        self.rawPayload = rawPayload
        self.rawTrailing = rawTrailing
        self.cellArray = cellArray
        self.caption = caption
        self.unknownChildren = unknownChildren
    }
}

extension HwpTable: HwpTagValidatedRecordWithVersion, HwpRawPayloadRestoringRecord {
    static let expectedTag: HwpSectionTag = .ctrlHeader
    /// 커스텀 load 시절 EOF를 검사하지 않던 현행 동작 보존 (#83) —
    /// init이 trailing까지 전부 소비하므로 강제 전환은 후속 이슈에서 켠다.
    static let enforcesEOF = false

    // MARK: loader contract exemption - preserves table control trailing payload

    init(_ reader: inout DataReader, _ children: [HwpRecord], _ version: HwpVersion) throws {
        let startOffset = reader.byteOffset
        commonCtrlProperty = try HwpCommonCtrlProperty(&reader)
        guard commonCtrlProperty.commonCtrlId == .table else {
            throw HwpError.invalidCtrlId(ctrlId: commonCtrlProperty.commonCtrlId.rawValue)
        }
        rawTrailing = reader.options.preservedPayload(try reader.readToEnd())
        rawPayload = try reader.consumedData(from: startOffset)
        guard let tablePropertyIndex = children.firstIndex(where: {
            $0.tagId == HwpSectionTag.table.rawValue
        }) else {
            throw HwpError.recordDoesNotExist(tag: HwpSectionTag.table.rawValue)
        }
        tableProperty = try HwpTableProperty.load(
            children[tablePropertyIndex].payload,
            version,
            options: reader.options
        )

        let parsedChildren = try Self.parseChildren(
            children,
            excluding: tablePropertyIndex,
            version: version
        )
        if tableProperty.rowCount > 0, tableProperty.columnCount > 0, parsedChildren.cells.isEmpty {
            throw HwpError.recordDoesNotExist(tag: HwpSectionTag.listHeader.rawValue)
        }
        cellArray = parsedChildren.cells
        caption = parsedChildren.caption
        unknownChildren = parsedChildren.unknownChildren
    }

    private struct ParsedChildren {
        var cells = [HwpTableCell]()
        var caption: HwpCaption?
        var unknownChildren = [HwpUnknownRecord]()
    }

    /// TABLE 뒤의 LIST_HEADER는 셀이고 앞의 LIST_HEADER는 캡션이다.
    private static func parseChildren(
        _ children: [HwpRecord],
        excluding tablePropertyIndex: Int,
        version: HwpVersion
    ) throws -> ParsedChildren {
        var parsed = ParsedChildren()
        var index = 0

        while index < children.count {
            let child = children[index]
            index += 1
            if index - 1 == tablePropertyIndex {
                continue
            }
            // 캡션은 하나뿐이다. 더 있으면 해석하지 않은 레코드로 남긴다.
            let isCaption = index <= tablePropertyIndex
            guard child.tagId == HwpSectionTag.listHeader.rawValue,
                  !isCaption || parsed.caption == nil
            else {
                parsed.unknownChildren.append(HwpUnknownRecord(child))
                continue
            }

            // 두 헤더의 paragraphCount는 UInt16을 Int32로 승격해 읽으므로 항상 비음수다 —
            // 리스트/글상자와 달리 표 셀 헤더는 bytes 6-7이 셀 확장 속성(listHeaderWidthRef)이라
            // Int32로 넓혀 읽을 수 없고, 음수 가드도 도달 불가라 두지 않는다 (#67).
            if isCaption {
                let header = try HwpCaptionHeader.load(child)
                parsed.caption = HwpCaption(
                    header: header,
                    paragraphArray: try paragraphs(
                        Int(header.paragraphCount), of: "caption", in: children, at: &index,
                        version: version
                    )
                )
            } else {
                let header = try HwpTableCellHeader.load(child)
                parsed.cells.append(HwpTableCell(
                    header: header,
                    paragraphArray: try paragraphs(
                        Int(header.paragraphCount), of: "cell", in: children, at: &index,
                        version: version
                    )
                ))
            }
        }

        return parsed
    }

    private static func paragraphs(
        _ count: Int, of owner: String, in children: [HwpRecord], at index: inout Int,
        version: HwpVersion
    ) throws -> [HwpParagraph] {
        var paragraphs = [HwpParagraph]()
        for _ in 0 ..< count {
            guard index < children.count else {
                throw HwpError.invalidRecordTree(reason: "table \(owner) paragraph is missing")
            }
            let record = children[index]
            guard record.tagId == HwpSectionTag.paraHeader.rawValue else {
                throw HwpError.invalidRecordTree(
                    reason: "table \(owner) expected paragraph, got tag \(record.tagId)"
                )
            }
            paragraphs.append(try HwpParagraph.load(record, version))
            index += 1
        }
        return paragraphs
    }
}

public struct HwpTableCell {
    public var header: HwpTableCellHeader
    public var paragraphArray: [HwpParagraph]
}

extension HwpTableCell: HwpPrimitive {}

public struct HwpTableCellHeader {
    public var paragraphCount: Int32
    /** LIST_HEADER의 텍스트 방향, 줄바꿈 방식, 세로 정렬 속성 */
    public var property: UInt32
    /** `property`를 bit field로 해석한 값 */
    public var propertyInfo: HwpListHeaderProperty
    /** LIST_HEADER bytes 6-7의 셀 확장 속성 */
    public var listHeaderWidthRef: UInt16
    /** 셀 확장 속성을 bit field로 해석한 값 */
    public var cellPropertyInfo: HwpTableCellHeaderProperty
    /** 제목 셀 여부 */
    public var isHeader: Bool
    /** 셀 주소/병합/크기/여백/테두리 속성 (표 80). trailing이 26 byte 미만이면 nil. */
    public var cellProperty: HwpTableCellProperty?
    public var rawTrailing: Data
    public var rawPayload: Data
    public var unknownChildren: [HwpUnknownRecord]
}

extension HwpTableCellHeader: HwpTagValidatedRecord, HwpRawPayloadRestoringRecord {
    static let expectedTag: HwpSectionTag = .listHeader
    /// 커스텀 load 시절 EOF를 검사하지 않던 현행 동작 보존 (#83) —
    /// init이 trailing까지 전부 소비하므로 강제 전환은 후속 이슈에서 켠다.
    static let enforcesEOF = false

    // MARK: loader contract exemption - preserves table-cell header trailing payload

    init(_ reader: inout DataReader, _ children: [HwpRecord]) throws {
        let startOffset = reader.byteOffset
        paragraphCount = Int32(try reader.read(UInt16.self))
        property = try reader.read(UInt32.self)
        propertyInfo = try HwpListHeaderProperty.load(property)
        listHeaderWidthRef = try reader.read(UInt16.self)
        cellPropertyInfo = HwpTableCellHeaderProperty(rawValue: listHeaderWidthRef)
        isHeader = cellPropertyInfo.isHeader
        let trailing = try reader.readToEnd()
        rawTrailing = reader.options.preservedPayload(trailing)
        cellProperty = HwpTableCellProperty.decode(from: trailing)
        rawPayload = try reader.consumedData(from: startOffset)
        unknownChildren = children.map(HwpUnknownRecord.init)
    }
}
