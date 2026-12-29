import Foundation

/// `hp:tbl`을 `HwpTable`로 옮긴다.
///
/// 셀의 `hp:subList` 문단이 `HwpxParagraphMapper`로 재귀하므로 깊이는
/// `HwpxMappingContext.descending()`이 가드한다 (`maxNestingDepth`).
enum HwpxTableMapper {
    static func map(
        _ node: HwpxXMLNode,
        context: HwpxMappingContext
    ) throws -> HwpTable {
        // 표 구조(tr·tc·셀 문단)는 정의상 paragraph vocabulary다 — 전역 known
        // 매칭이면 <hh:tr> 같은 동명 요소가 진짜 행이 된다. hc: 자식 혼재가
        // 없는 자리라 좁혀도 교차 vocabulary를 놓치지 않는다.
        let rows = node.paragraphChildren(named: "tr")
        // 행 수·행당 셀 수는 UInt16 필드(rowCount·rowSize)다 — 접으면
        // 배열과 어긋난 모델이 나간다 (문단 메타데이터와 같은 계약, 복구
        // 모드에선 문단 placeholder로 흡수).
        guard rows.count <= Int(UInt16.max),
              rows.allSatisfy({ $0.paragraphChildren(named: "tc").count <= Int(UInt16.max) })
        else {
            throw HwpError.invalidXML(
                entry: context.entry,
                reason: "table rows or per-row cells exceed \(UInt16.max)"
            )
        }

        var tableProperty = HwpTableProperty()
        // 선언 rowCnt는 쓰지 않는다 — rowSize·셀이 파싱된 <hp:tr>에서
        // 만들어지므로, 어긋난 선언을 믿으면 조판이 빈 행을 깔거나 grid
        // 상한 가드로 표를 통째로 거부한다.
        tableProperty.rowCount = UInt16(clamping: rows.count)
        tableProperty.columnCount = node.uint16Attribute("colCnt", default: 0)
        tableProperty.cellSpacing = Int16(
            clamping: node.intAttribute("cellSpacing", default: 0)
        )
        if let inMargin = node.paragraphFirstChild(named: "inMargin") {
            tableProperty.leftInnerMargin = Int16(
                clamping: inMargin.intAttribute("left", default: 0)
            )
            tableProperty.rightInnerMargin = Int16(
                clamping: inMargin.intAttribute("right", default: 0)
            )
            tableProperty.topInnerMargin = Int16(
                clamping: inMargin.intAttribute("top", default: 0)
            )
            tableProperty.bottomInnerMargin = Int16(
                clamping: inMargin.intAttribute("bottom", default: 0)
            )
        }
        tableProperty.borderFillId = context.idTables.borderFillId(
            of: node.attribute("borderFillIDRef")
        )
        // 표 76: bits 0-1 쪽 경계 나눔 (0 없음/1 셀 단위/2 나눔) + bit 2 제목
        // 줄 반복. HWPX는 이름 붙은 값이다 (한컴 기본값 TABLE = 나눔).
        var propertyBits = UInt32(
            Self.pageBreakModes[node.attribute("pageBreak") ?? "TABLE"] ?? 2
        )
        if node.boolAttribute("repeatHeader") {
            propertyBits |= 1 << 2
        }
        tableProperty.property = propertyBits
        // rowSize는 행별 셀 개수의 LE UInt16 나열이다.
        var rowSize: [BYTE] = []
        for row in rows {
            let count = UInt16(clamping: row.paragraphChildren(named: "tc").count)
            rowSize.append(UInt8(count & 0xFF))
            rowSize.append(UInt8(count >> 8))
        }
        tableProperty.rowSize = rowSize

        var cells: [HwpTableCell] = []
        var coveredColumns = 0
        for row in rows {
            for cell in row.paragraphChildren(named: "tc") {
                let mapped = try Self.mapCell(cell, context: context)
                if let property = mapped.header.cellProperty {
                    coveredColumns = max(
                        coveredColumns,
                        Int(property.columnAddress) + Int(property.columnSpan)
                    )
                }
                cells.append(mapped)
            }
        }
        // 행 범위(rowAddr+rowSpan vs 파싱된 행 수)는 검증하지 않는다 —
        // 바이너리 경로(`HwpTableCellProperty`)와 동일한 관용이고, 모델은
        // 주장을 UInt16 그대로 담아 변조가 없다. 존재하지 않는 행을 덮는
        // 충실한 렌더는 정의상 없어 조판의 클램프·폴백(`HwpTableLayout
        // .placement`, 셀은 절대 거부하지 않는다)이 유일한 렌더다. 여기서
        // 거부하면 복구 모드가 표 내용 전체를 문단 placeholder로 소실시켜
        // 모든 경우에 현행보다 나쁘다. 아래 colCnt 가드는 UInt16 표현 불가
        // (클램프 = 조용한 변조)에만 발동하는 다른 계열이다.
        // colCnt가 셀 주소+span이 덮는 폭보다 작으면 (colCnt="0" 포함) 조판의
        // grid 가드가 셀을 거부하거나 표를 통째로 지운다 — 파싱 구조가 덮는
        // 폭 밑으로 내려가지 않게 올리고, 더 큰 선언은 그대로 믿는다.
        // colAddr·colSpan이 각각 UInt16이라 덮는 폭은 131,070까지 나오는데
        // columnCount는 UInt16이다 — 클램프하면 셀이 주장하는 범위보다 작은
        // 폭이 나가고, 조판이 격자 밖 셀을 떨어뜨리거나 다른 자리로 옮기는데
        // 문서는 성공한 파스로 보고된다 (BinData id 공간 가드와 같은 계열).
        guard coveredColumns <= Int(UInt16.max) else {
            throw HwpError.invalidXML(
                entry: context.entry,
                reason: "table column extent exceeds the 65,535-column field"
            )
        }
        tableProperty.columnCount = max(
            tableProperty.columnCount, UInt16(coveredColumns)
        )

        return HwpTable(
            commonCtrlProperty: HwpxObjectCommonMapper.map(node, ctrlId: .table),
            tableProperty: tableProperty,
            rawPayload: Data(),
            rawTrailing: Data(),
            cellArray: cells,
            unknownChildren: unknownRecords(of: node, rows: rows, context: context),
            caption: try node.paragraphFirstChild(named: "caption").map {
                try HwpxCaptionMapper.map($0, context: context)
            }
        )
    }

    /// 표와 행, 단일 래퍼에서 읽지 않은 자식.
    private static func unknownRecords(
        of node: HwpxXMLNode, rows: [HwpxXMLNode], context: HwpxMappingContext
    ) -> [HwpUnknownRecord] {
        let depthLimit = context.unknownDepthLimit
        var tableUnknowns = node.unconsumedChildRecords(
            consumed: ["sz", "pos", "outMargin", "inMargin", "caption", "tr"],
            in: HwpxNamespace.paragraph,
            maxDepth: depthLimit
        )
        // tr은 목록이라 전부 소비되지만 래퍼 4종과 캡션은 단일 조회다.
        tableUnknowns += node.duplicateSingletonRecords(
            of: ["sz", "pos", "outMargin", "inMargin", "caption"],
            in: HwpxNamespace.paragraph,
            maxDepth: depthLimit
        )
        for row in rows {
            tableUnknowns += row.unconsumedChildRecords(
                consumed: ["tc"], in: HwpxNamespace.paragraph, maxDepth: depthLimit
            )
        }
        for wrapperName in ["sz", "pos", "outMargin", "inMargin"] {
            if let wrapper = node.paragraphFirstChild(named: wrapperName) {
                tableUnknowns += wrapper.unconsumedChildRecords(
                    consumed: [], maxDepth: depthLimit
                )
            }
        }
        return tableUnknowns
    }

    static func mapCell(
        _ node: HwpxXMLNode,
        context: HwpxMappingContext
    ) throws -> HwpTableCell {
        let subList = node.paragraphFirstChild(named: "subList")
        let paragraphs = try Self.paragraphs(of: subList, context: context)

        let address = node.paragraphFirstChild(named: "cellAddr")
        let span = node.paragraphFirstChild(named: "cellSpan")
        let size = node.paragraphFirstChild(named: "cellSz")
        let margin = node.paragraphFirstChild(named: "cellMargin")
        let cellProperty = HwpTableCellProperty(
            columnAddress: address?.uint16Attribute("colAddr", default: 0) ?? 0,
            rowAddress: address?.uint16Attribute("rowAddr", default: 0) ?? 0,
            columnSpan: max(1, span?.uint16Attribute("colSpan", default: 1) ?? 1),
            rowSpan: max(1, span?.uint16Attribute("rowSpan", default: 1) ?? 1),
            width: size?.uint32Attribute("width", default: 0) ?? 0,
            height: size?.uint32Attribute("height", default: 0) ?? 0,
            marginArray: ["left", "right", "top", "bottom"].map {
                Int16(clamping: margin?.intAttribute($0, default: 0) ?? 0)
            },
            borderFillId: context.idTables.borderFillId(
                of: node.attribute("borderFillIDRef")
            )
        )

        let listProperty = Self.listProperty(of: subList)
        let isHeader = node.boolAttribute("header")
        let widthRef = Self.cellPropertyBits(of: node, isHeader: isHeader)
        let depthLimit = context.unknownDepthLimit
        var cellUnknowns = node.unconsumedChildRecords(
            consumed: ["subList", "cellAddr", "cellSpan", "cellSz", "cellMargin"],
            in: HwpxNamespace.paragraph,
            maxDepth: depthLimit
        )
        // 다섯 이름 모두 단일 조회다.
        cellUnknowns += node.duplicateSingletonRecords(
            of: ["subList", "cellAddr", "cellSpan", "cellSz", "cellMargin"],
            in: HwpxNamespace.paragraph,
            maxDepth: depthLimit
        )
        // 소비 래퍼 안 미지 자식 — subList는 문단만, 주소·크기 잎 4종은
        // 속성만 읽는다.
        if let subList {
            cellUnknowns += subList.unconsumedChildRecords(
                consumed: ["p"], in: HwpxNamespace.paragraph, maxDepth: depthLimit
            )
        }
        for leaf in [address, span, size, margin] {
            if let leaf {
                cellUnknowns += leaf.unconsumedChildRecords(
                    consumed: [], maxDepth: depthLimit
                )
            }
        }

        let header = HwpTableCellHeader(
            paragraphCount: Int32(paragraphs.count),
            property: listProperty.rawValue,
            propertyInfo: listProperty,
            listHeaderWidthRef: widthRef,
            cellPropertyInfo: HwpTableCellHeaderProperty(rawValue: widthRef),
            isHeader: isHeader,
            cellProperty: cellProperty,
            rawTrailing: Data(),
            rawPayload: Data(),
            unknownChildren: cellUnknowns
        )
        return HwpTableCell(header: header, paragraphArray: paragraphs)
    }
}

// MARK: - 셀과 캡션이 함께 쓰는 문단 리스트

extension HwpxTableMapper {
    /// `hp:subList`의 문단들. 한 겹 내려가므로 중첩 한도를 하나 쓴다.
    static func paragraphs(
        of subList: HwpxXMLNode?, context: HwpxMappingContext
    ) throws -> [HwpParagraph] {
        let context = try context.descending()
        let nodes = subList?.paragraphChildren(named: "p") ?? []
        return try nodes.enumerated().map { index, node in
            try HwpxParagraphMapper.map(
                node, context: context, isLastInList: index == nodes.count - 1
            )
        }
    }

    /// 문단 리스트의 세로 정렬 — 렌더는 typed verticalAlignment를 읽는다.
    static func listProperty(of subList: HwpxXMLNode?) -> HwpListHeaderProperty {
        var property = HwpListHeaderProperty()
        property.verticalAlignment = verticalAlignments[
            subList?.attribute("vertAlign") ?? "TOP"
        ] ?? .top
        property.verticalAlignmentRawValue = property.verticalAlignment?.rawValue ?? 0
        property.rawValue = property.synthesizedRawValue
        return property
    }
}

private extension HwpxTableMapper {
    /// 셀 리스트 헤더 속성 비트 — hasMargin은 bit 0(appliesInnerMargin)으로
    /// 옮겨야 조판이 파싱된 hp:cellMargin 값을 셀 고유 여백으로 쓴다
    /// (비트가 없으면 HwpTableLayout.cellMargins가 표 전체 여백으로 폴백).
    static func cellPropertyBits(of node: HwpxXMLNode, isHeader: Bool) -> UInt16 {
        var bits: UInt16 = isHeader ? 1 << 2 : 0
        if node.boolAttribute("hasMargin") {
            bits |= 1
        }
        return bits
    }

    /// 표 76 bits 0-1 대응 — noori HWP↔HWPX 실측: 바이너리 2(나눔)가
    /// pageBreak="CELL"로 저장된다 ([0,0,2,2,2] ↔ [NONE,NONE,CELL,CELL,CELL]).
    /// TABLE→1은 소거법 추론이다 (코퍼스에 TABLE 사례 0건 — 실물 확보 시 확정).
    static let pageBreakModes: [String: Int] = [
        "NONE": 0, "CELL": 2, "TABLE": 1,
    ]
}

extension HwpxTableMapper {
    /// OWPML `vertAlign` → 표 89 세로 정렬. 표 셀과 머리말·꼬리말
    /// (`HwpxHeaderFooterMapper`)이 같은 어휘를 쓰므로 한 곳에 둔다.
    static let verticalAlignments: [String: HwpListHeaderVerticalAlignment] = [
        "TOP": .top, "CENTER": .center, "BOTTOM": .bottom,
    ]
}
