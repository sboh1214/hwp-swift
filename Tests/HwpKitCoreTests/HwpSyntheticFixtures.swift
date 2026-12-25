@testable import CoreHwp
import Foundation
@testable import HwpKitCore

/// 합성 CoreHwp 모델 빌더 — paginator 통합 테스트 전용.
enum HwpSynthetic {
    /// UTF-16LE로 인코딩한 PARA_TEXT payload
    static func utf16Data(_ text: String) -> Data {
        var data = Data()
        for unit in text.utf16 {
            withUnsafeBytes(of: unit.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// 지정한 텍스트 한 줄을 가진 문단 (라인 세그먼트 캐시 없음 → CT 레이아웃 사용)
    static func textParagraph(_ text: String) throws -> CoreHwp.HwpParagraph {
        var paragraph = CoreHwp.HwpParagraph()
        paragraph.paraText = try CoreHwp.HwpParaText.load(utf16Data(text))
        // 빈 문서 템플릿의 라인 캐시(10pt)가 CT 레이아웃 높이를 덮어쓰지 않게 비운다.
        paragraph.paraLineSeg.paraLineSegInternalArray = []
        return paragraph
    }

    /// 라인 세그먼트 캐시가 있는 문단 (단위: HWPUNIT).
    /// 일부 저장본 (한/글 2007 계열)처럼 lineLocation을 페이지 내 절대 y로 준
    /// 케이스와 문단-상대 (0 시작) 케이스를 모두 만들 수 있다.
    static func lineSegParagraph(
        _ text: String,
        segments: [(location: Int32, height: Int32)]
    ) throws -> CoreHwp.HwpParagraph {
        var paragraph = try textParagraph(text)
        var payload = Data()
        for segment in segments {
            withUnsafeBytes(of: UInt32(0).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.location.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.height.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.height.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(850).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(600).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(0).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(42520).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(393_216).littleEndian) { payload.append(contentsOf: $0) }
        }
        paragraph.paraLineSeg = try CoreHwp.HwpParaLineSeg.load(payload)
        return paragraph
    }

    /// 페이지에 걸친 (캐시 run 여러 개) 문단 + 줄 안 각주 참조 마커 (#95).
    /// `splitParagraphWithControlMarkers`의 각주 참조(코드 17) 형태.
    static func splitParagraphWithNoteMarkers(
        lines: [(characters: Int, marker: Bool)],
        segments: [(location: Int32, height: Int32, textStart: UInt32)]
    ) throws -> CoreHwp.HwpParagraph {
        try splitParagraphWithControlMarkers(lines: lines, segments: segments, markerCode: 17)
    }

    /// 줄 끝에 extended 컨트롤 문자를 둔 여러 줄 문단 (#95·#164).
    ///
    /// `lines`는 줄마다 (평문 글자 수, 줄 끝 컨트롤 마커 유무)다. 줄 사이에
    /// 줄바꿈 문자(10)를 넣어 **CT 줄 수를 폰트와 무관하게 고정한다** — 각주
    /// 귀속·개체 앵커가 그려진 조각을 근거로 나뉘므로 (`controlOrdinalRanges`·
    /// 조각 줄 앵커) 줄 수가 흔들리면 조각 경계도 흔들려 테스트가 기기마다
    /// 갈린다. `segments`의 `location`이 줄어드는 지점이 한글의 페이지 절단점이고,
    /// 비어 있으면 라인 캐시 없는 문단(CT 흐름 배치)이다. `markerCode`는 컨트롤
    /// 문자 코드 — 17은 각주 참조, 11은 표·개체.
    static func splitParagraphWithControlMarkers(
        lines: [(characters: Int, marker: Bool)],
        segments: [(location: Int32, height: Int32, textStart: UInt32)],
        markerCode: CoreHwp.WCHAR
    ) throws -> CoreHwp.HwpParagraph {
        try splitParagraphWithMixedMarkers(
            lines: lines.map { ($0.characters, $0.marker ? [markerCode] : []) },
            segments: segments
        )
    }

    /// 줄마다 **여러 종류**의 컨트롤 문자를 둘 수 있는 변형 — 한 줄에 각주 참조(17)와
    /// 개체(11)를 나란히 두어야 하는 형상용이다. 마커는 적은 순서대로 줄 끝에 붙고,
    /// 그 순서가 곧 컨트롤 서수 순서다.
    static func splitParagraphWithMixedMarkers(
        lines: [(characters: Int, markers: [CoreHwp.WCHAR])],
        segments: [(location: Int32, height: Int32, textStart: UInt32)]
    ) throws -> CoreHwp.HwpParagraph {
        var paragraph = CoreHwp.HwpParagraph()
        var paraText = CoreHwp.HwpParaText()
        var chars: [CoreHwp.HwpChar] = []
        for (index, line) in lines.enumerated() {
            if index > 0 {
                chars.append(CoreHwp.HwpChar(type: .char, value: 10))
            }
            chars += Array(
                repeating: CoreHwp.HwpChar(type: .char, value: 0xAC00), count: line.characters
            )
            for marker in line.markers {
                chars.append(CoreHwp.HwpChar(type: .extended, value: marker))
            }
        }
        paraText.charArray = chars
        paragraph.paraText = paraText
        guard !segments.isEmpty else {
            paragraph.paraLineSeg.paraLineSegInternalArray = []
            return paragraph
        }

        var payload = Data()
        for segment in segments {
            withUnsafeBytes(of: segment.textStart.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.location.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.height.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.height.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(850).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(600).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(0).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(42520).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(393_216).littleEndian) { payload.append(contentsOf: $0) }
        }
        paragraph.paraLineSeg = try CoreHwp.HwpParaLineSeg.load(payload)
        return paragraph
    }

    /// 라인 캐시 + 줄 안 컨트롤 문자를 함께 가진 문단 — 글자처럼 취급 개체가
    /// **실제로 줄 앵커를 얻는** 실문서 형상이다 (헌법주석 459·883쪽). 캐시만
    /// 있고 컨트롤 문자가 없는 문단은 앵커가 없어 다른 경로를 탄다 (R40 #1).
    static func cachedInlineControlParagraph(
        segments: [(location: Int32, height: Int32)]
    ) throws -> CoreHwp.HwpParagraph {
        var paragraph = try lineSegParagraph("", segments: segments)
        paragraph.paraText = paragraphWithInlineControl(prefix: "", suffix: "").paraText
        return paragraph
    }

    /// columnCacheParagraph 세그먼트 사양
    struct ColumnCacheSegment {
        let textIndex: UInt32
        let location: Int32
        let height: Int32
        let width: Int32
        let spacing: Int32

        init(
            textIndex: UInt32, location: Int32, height: Int32, width: Int32, spacing: Int32 = 600
        ) {
            self.textIndex = textIndex
            self.location = location
            self.height = height
            self.width = width
            self.spacing = spacing
        }
    }

    /// 라인 세그먼트 캐시 (textStartingIndex/width까지 지정): 단 경계
    /// (loc 리셋 + width 변화)를 담은 다단 배분 캐시를 만든다.
    /// paraHeader.charCount도 텍스트 길이로 채운다 (단 배분의 비례 환산 분모).
    ///
    /// `charCount`는 헤더의 WCHAR 수 — 호출부가 `paraText`를 컨트롤 문자가 든 것으로
    /// 바꿀 때 그 스트림 길이(컨트롤 문자는 8)를 준다. nil이면 `text`의 길이다.
    static func columnCacheParagraph(
        _ text: String,
        segments: [ColumnCacheSegment],
        charCount: UInt32? = nil,
        paraShapeId: UInt16 = 0
    ) throws -> CoreHwp.HwpParagraph {
        var paragraph = try textParagraph(text)
        var payload = Data()
        for segment in segments {
            withUnsafeBytes(of: segment.textIndex.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.location.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.height.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.height.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(850).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.spacing.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(0).littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: segment.width.littleEndian) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(393_216).littleEndian) { payload.append(contentsOf: $0) }
        }
        paragraph.paraLineSeg = try CoreHwp.HwpParaLineSeg.load(payload)
        var headerPayload = Data()
        withUnsafeBytes(of: (charCount ?? UInt32(text.utf16.count)).littleEndian) {
            headerPayload.append(contentsOf: $0)
        }
        withUnsafeBytes(of: UInt32(0).littleEndian) { headerPayload.append(contentsOf: $0) }
        withUnsafeBytes(of: paraShapeId.littleEndian) { headerPayload.append(contentsOf: $0) }
        headerPayload.append(0) // paraStyleId
        headerPayload.append(0) // columnType
        withUnsafeBytes(of: UInt16(1).littleEndian) { headerPayload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(0).littleEndian) { headerPayload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { headerPayload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(0).littleEndian) { headerPayload.append(contentsOf: $0) }
        paragraph.paraHeader = try CoreHwp.HwpParaHeader.load(
            headerPayload,
            CoreHwp.HwpVersion(5, 0, 2, 2)
        )
        return paragraph
    }

    /// 단 정의 컨트롤 (표 138/139 없이 모델 직접 구성)
    static func column(
        count: Int,
        spacing: Int16? = nil,
        widths: [UInt16]? = nil,
        gaps: [UInt16]? = nil
    ) -> CoreHwp.HwpColumn {
        var column = CoreHwp.HwpColumn()
        column.property = CoreHwp.HwpColumnProperty(
            rawValue: 0,
            type: .general,
            count: count,
            direction: .left,
            isSameWidth: widths == nil
        )
        column.spacing = spacing
        column.widthArray = widths
        column.gapArray = gaps
        return column
    }

    /// 머리말/꼬리말/각주/미주 리스트 컨트롤.
    /// ctrl 헤더 payload는 ctrl id + 속성 u32 (표 140 prefix 레이아웃).
    static func listControl(
        ctrlId: CoreHwp.HwpOtherCtrlId,
        property: UInt32 = 0,
        paragraphs: [CoreHwp.HwpParagraph]
    ) -> CoreHwp.HwpListControl {
        var payload = Data()
        withUnsafeBytes(of: ctrlId.rawValue.littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: property.littleEndian) { payload.append(contentsOf: $0) }
        return CoreHwp.HwpListControl(
            header: CoreHwp.HwpCtrlHeader(ctrlId: ctrlId.rawValue, rawPayload: payload),
            listArray: [CoreHwp.HwpListControlList(
                header: CoreHwp.HwpListHeader(),
                headerRawPayload: Data(),
                headerUnknownChildren: [],
                paragraphArray: paragraphs
            )],
            unknownChildren: []
        )
    }

    /// 리스트 컨트롤을 HwpCtrlId 케이스로 감싼다.
    static func wrapped(
        _ control: CoreHwp.HwpListControl,
        as ctrlId: CoreHwp.HwpOtherCtrlId
    ) -> CoreHwp.HwpCtrlId? {
        switch ctrlId {
        case .header: .header(control)
        case .footer: .footer(control)
        case .footnote: .footnote(control)
        case .endnote: .endnote(control)
        default: nil
        }
    }

    /// 페이지 크기를 지정한 구역 정의 (단위: HWPUNIT).
    /// 머리말/꼬리말 여백은 본문 밖 예약 영역이라 본문 높이를 줄인다
    /// (HwpPageGeometry, 표 137) — 합성 테스트는 본문 높이 산정이 단순하도록
    /// 0으로 둔다 (본문 = 페이지 높이 − 위/아래 여백).
    static func sectionDef(
        pageWidth: UInt32 = 59528,
        pageHeight: UInt32 = 84188,
        footnoteNumberingMode: UInt32 = 0,
        footnoteStartingNumber: UInt16 = 0,
        outlineNumberingId: UInt16 = 1,
        pageStartsOn: CoreHwp.HwpSectionPageStartsOn = .both,
        pageStartNumber: UInt16 = 0
    ) -> CoreHwp.HwpSectionDef {
        var sectionDef = CoreHwp.HwpSectionDef()
        sectionDef.pageDef.width = pageWidth
        sectionDef.pageDef.height = pageHeight
        sectionDef.pageDef.marginHeader = 0
        sectionDef.pageDef.marginFootnote = 0
        // 구역 시작 종류 (표 130 bits 20-21)와 사용자 지정 시작 쪽 번호 — 세 표현
        // (property·propertyInfo.rawValue·파생 필드)을 함께 세운다 (HWPX 매퍼와 같은 규약).
        sectionDef.property |= UInt32(pageStartsOn.rawValue) << 20
        sectionDef.propertyInfo.rawValue = sectionDef.property
        sectionDef.propertyInfo.newPageNumberApplyRawValue = pageStartsOn.rawValue
        sectionDef.pageStartNumber = pageStartNumber
        // 개요 번호 정의 참조 (1-based, 0 = 없음) — 빈 문서 기본값은 1이다 (#152).
        sectionDef.numberParaShapeId = outlineNumberingId
        // 각주 번호 매김 방식은 표 134 bits 10-11 (0 이어서 / 1 구역마다 / 2 쪽마다)
        sectionDef.footNoteShape.property = footnoteNumberingMode << 10
        sectionDef.footNoteShape.startingNumber = footnoteStartingNumber
        return sectionDef
    }

    /// 앞/뒤 텍스트 사이에 extended 컨트롤 문자(코드 11)가 있는 문단
    static func paragraphWithInlineControl(
        prefix: String,
        suffix: String
    ) -> CoreHwp.HwpParagraph {
        var paragraph = CoreHwp.HwpParagraph()
        var paraText = CoreHwp.HwpParaText()
        paraText.charArray = prefix.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
            + [CoreHwp.HwpChar(type: .extended, value: 11)]
            + suffix.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
        paragraph.paraText = paraText
        paragraph.paraLineSeg.paraLineSegInternalArray = []
        return paragraph
    }

    /// 쪽 나누기 (문단 헤더 columnType bit 2)로 시작하는 문단
    static func pageBreakParagraph(_ text: String) throws -> CoreHwp.HwpParagraph {
        var paragraph = try textParagraph(text)
        var payload = Data()
        let charCount = UInt32(0x8000_0000) | UInt32(text.utf16.count)
        withUnsafeBytes(of: charCount.littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(0).littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(0).littleEndian) { payload.append(contentsOf: $0) }
        payload.append(0) // paraStyleId
        payload.append(0b100) // columnType: 쪽 나누기
        withUnsafeBytes(of: UInt16(1).littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(0).littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(0).littleEndian) { payload.append(contentsOf: $0) }
        paragraph.paraHeader = try CoreHwp.HwpParaHeader.load(
            payload,
            CoreHwp.HwpVersion(5, 0, 2, 2)
        )
        return paragraph
    }

    /// 글자처럼 취급 (treatAsChar) gso 개체.
    /// 빈 shape component 하나 → 크기 bounding box 도형으로 렌더된다.
    static func inlineShapeObject(
        width: UInt32,
        height: UInt32,
        instanceId: UInt32 = 0
    ) -> CoreHwp.HwpGenShapeObject {
        var common = CoreHwp.HwpCommonCtrlProperty(commonCtrlId: .genShapeObject)
        common.width = width
        common.height = height
        common.instanceId = instanceId
        var info = CoreHwp.HwpCommonCtrlPropertyInfo()
        info.treatAsChar = true
        // width/height는 절대 HWPUNIT 크기 — basis를 .absolute로 둔다 (기본
        // .paper는 objectSize가 기준 프레임 퍼센트로 해석한다).
        info.widthRelativeToRawValue = 4
        info.widthRelativeTo = .absolute
        info.heightRelativeToRawValue = 2
        info.heightRelativeTo = .absolute
        common.propertyInfo = info
        return CoreHwp.HwpGenShapeObject(
            commonCtrlProperty: common,
            rawPayload: Data(),
            rawTrailing: Data(),
            shapeComponentArray: [CoreHwp.HwpShapeComponent(
                rawCtrlId: nil,
                ctrlId: nil,
                rawPayload: Data(),
                rawTrailing: nil,
                pictureArray: [],
                oleArray: [],
                oleRecords: [],
                ctrlDataRecords: [],
                textBoxListArray: [],
                unknownChildren: []
            )],
            ctrlDataRecords: [],
            unknownChildren: []
        )
    }

    /// 그림 컴포넌트 (BinData 참조)를 가진 treatAsChar gso 개체
    static func inlinePictureObject(
        width: UInt32,
        height: UInt32,
        binItemId: UInt16,
        instanceId: UInt32 = 0
    ) -> CoreHwp.HwpGenShapeObject {
        var object = inlineShapeObject(width: width, height: height, instanceId: instanceId)
        var component = object.shapeComponentArray[0]
        component.pictureArray = [CoreHwp.HwpShapeComponentPicture(
            rawPayload: Data(),
            binaryDataId: binItemId,
            rawTrailing: nil,
            unknownChildren: []
        )]
        object.shapeComponentArray[0] = component
        return object
    }

    /// 글상자 리스트 (문단 1개)를 가진 treatAsChar gso 개체
    static func inlineTextboxObject(
        width: UInt32,
        height: UInt32,
        text: String,
        instanceId: UInt32 = 0
    ) throws -> CoreHwp.HwpGenShapeObject {
        var object = inlineShapeObject(width: width, height: height, instanceId: instanceId)
        var component = object.shapeComponentArray[0]
        component.textBoxListArray = [CoreHwp.HwpListControlList(
            header: CoreHwp.HwpListHeader(),
            headerRawPayload: Data(),
            headerUnknownChildren: [],
            paragraphArray: [try textParagraph(text)]
        )]
        object.shapeComponentArray[0] = component
        return object
    }

    /// 떠 있는 (글자처럼 취급 아님) gso 개체. 기본은 세로 기준 '문단'·오프셋 0·
    /// 자리 차지 — 한글 줄 캐시에 잡히지 않는 개체를 재현한다 (#91). 기본 배치
    /// 방식이 `.topAndBottom`인 것은 noori 형상 행 개체의 실측값이라서다.
    /// 쪽/종이 기준·저작 세로 오프셋·글 뒤로 같은 오버레이 배치는 컨테이너 높이
    /// 하한 경계를 태우기 위해 지정할 수 있다.
    static func floatingShapeObject(
        width: UInt32,
        height: UInt32,
        instanceId: UInt32 = 0,
        verticalRelativeTo: CoreHwp.HwpCommonCtrlVerticalRelativeTo = .paragraph,
        verticalOffset: Int32 = 0,
        textWrap: CoreHwp.HwpCommonCtrlTextWrap = .topAndBottom
    ) -> CoreHwp.HwpGenShapeObject {
        var object = inlineShapeObject(width: width, height: height, instanceId: instanceId)
        var info = object.commonCtrlProperty.propertyInfo
        info.treatAsChar = false
        info.verticalRelativeToRawValue = verticalRelativeTo.rawValue
        info.verticalRelativeTo = verticalRelativeTo
        info.textWrapRawValue = textWrap.rawValue
        info.textWrap = textWrap
        object.commonCtrlProperty.propertyInfo = info
        object.commonCtrlProperty.verticalOffset = UInt32(bitPattern: verticalOffset)
        return object
    }
}

// MARK: - 표/셀 빌더

extension HwpSynthetic {
    /// 셀 하나 (주소/크기 지정, 단위: HWPUNIT)
    static func tableCell(
        row: Int,
        column: Int,
        width: UInt32,
        height: UInt32,
        paragraphs: [CoreHwp.HwpParagraph],
        isHeader: Bool = false
    ) -> CoreHwp.HwpTableCell {
        CoreHwp.HwpTableCell(
            header: CoreHwp.HwpTableCellHeader(
                paragraphCount: Int32(paragraphs.count),
                property: 0,
                propertyInfo: CoreHwp.HwpListHeaderProperty(),
                listHeaderWidthRef: isHeader ? 1 << 2 : 0,
                cellPropertyInfo: CoreHwp.HwpTableCellHeaderProperty(
                    rawValue: isHeader ? 1 << 2 : 0
                ),
                isHeader: isHeader,
                cellProperty: CoreHwp.HwpTableCellProperty(
                    columnAddress: UInt16(column),
                    rowAddress: UInt16(row),
                    width: width,
                    height: height
                ),
                rawTrailing: Data(),
                rawPayload: Data(),
                unknownChildren: []
            ),
            paragraphArray: paragraphs
        )
    }

    /// 표 컨트롤. cellParagraphs는 [행][열] 순서의 문단 배열.
    /// property는 표 76 속성 u32 (bits 0-1 = 쪽 경계 나눔: 0 없음, 2 나눔;
    /// bit 2 = 제목 줄 자동 반복). headerRowCount는 앞에서부터 제목 셀로 표시할 행 수.
    static func table(
        cellWidth: UInt32,
        rowHeights: [UInt32],
        property: UInt32 = 2,
        headerRowCount: Int = 0,
        cellSpacing: CoreHwp.HWPUNIT16 = 0,
        cellParagraphs: [[[CoreHwp.HwpParagraph]]]
    ) -> CoreHwp.HwpTable {
        let rowCount = cellParagraphs.count
        let columnCount = cellParagraphs.first?.count ?? 0
        var rowSize = Data()
        for _ in 0 ..< rowCount {
            withUnsafeBytes(of: UInt16(columnCount).littleEndian) {
                rowSize.append(contentsOf: $0)
            }
        }
        var cells: [CoreHwp.HwpTableCell] = []
        for (rowIndex, columns) in cellParagraphs.enumerated() {
            for (columnIndex, paragraphs) in columns.enumerated() {
                cells.append(tableCell(
                    row: rowIndex,
                    column: columnIndex,
                    width: cellWidth,
                    height: rowHeights[rowIndex],
                    paragraphs: paragraphs,
                    isHeader: rowIndex < headerRowCount
                ))
            }
        }
        // 한글이 저장한 표처럼 폭 기준은 절대값이고 공통 폭은 칸 폭 합 + 셀 간격이다 — 기준 비트를
        // 0(종이)으로 두면 상대 기준 표라 종이 폭에 맞춰진다 (#254).
        var table = CoreHwp.HwpTable(
            property: CoreHwp.HwpTableProperty(
                property: property,
                rowCount: UInt16(rowCount),
                columnCount: UInt16(columnCount),
                cellSpacing: cellSpacing,
                leftInnerMargin: 0,
                rightInnerMargin: 0,
                topInnerMargin: 0,
                bottomInnerMargin: 0,
                rowSize: [UInt8](rowSize),
                borderFillId: 0,
                validZoneInfoSize: nil,
                zonePropertyArray: nil,
                rawPayload: Data(),
                rawTrailing: Data()
            ),
            cellArray: cells
        )
        table.commonCtrlProperty.width = cellWidth * UInt32(columnCount)
            + UInt32(max(0, cellSpacing)) * UInt32(columnCount + 1)
        table.commonCtrlProperty.propertyInfo.widthRelativeToRawValue =
            CoreHwp.HwpCommonCtrlObjectWidthRelativeTo.absolute.rawValue
        table.commonCtrlProperty.propertyInfo.widthRelativeTo = .absolute
        return table
    }

    /// 빈 문서의 첫 구역을 기반으로, 첫 문단 컨트롤과 본문 문단을 구성한 구역을 만든다.
    static func section(
        firstParagraphControls: [CoreHwp.HwpCtrlId],
        bodyParagraphs: [CoreHwp.HwpParagraph]
    ) -> CoreHwp.HwpSection {
        let file = CoreHwp.HwpFile()
        var section = file.sectionArray[0]
        var first = section.paragraph[0]
        first.ctrlHeaderArray = firstParagraphControls
        section.paragraph[0] = first
        section.paragraph.append(contentsOf: bodyParagraphs)
        return section
    }
}

// MARK: - 각주/미주 안 개체 빌더 (#94)

extension HwpSynthetic {
    /// 표 컨트롤의 본문 배치 속성을 지정한 사본. 각주 안 표는 한글 실측에서
    /// **글자처럼 취급**이라 (헌법주석 883쪽 각주 29) 기본값을 그렇게 둔다.
    /// 떠 있는 표의 컨테이너 높이 하한 경계를 태우려면 인자로 바꾼다. 가로 기준은 한글이 새 표에
    /// 주는 '문단'이 기본이다 — 비트 0(종이)으로 두면 자리 차지 표가 종이 왼쪽에 놓인다 (#254).
    static func placed(
        _ table: CoreHwp.HwpTable,
        treatAsChar: Bool = true,
        verticalRelativeTo: CoreHwp.HwpCommonCtrlVerticalRelativeTo = .paragraph,
        verticalOffset: Int32 = 0,
        textWrap: CoreHwp.HwpCommonCtrlTextWrap = .topAndBottom,
        margins: [CoreHwp.HWPUNIT16] = [0, 0, 0, 0],
        horizontalRelativeTo: CoreHwp.HwpCommonCtrlHorizontalRelativeTo = .paragraph,
        horizontalAlignment: CoreHwp.HwpCommonCtrlRelativeAlignment = .topOrLeft,
        horizontalOffset: Int32 = 0
    ) -> CoreHwp.HwpTable {
        var placed = table
        var info = placed.commonCtrlProperty.propertyInfo
        info.treatAsChar = treatAsChar
        info.verticalRelativeToRawValue = verticalRelativeTo.rawValue
        info.verticalRelativeTo = verticalRelativeTo
        info.horizontalRelativeToRawValue = horizontalRelativeTo.rawValue
        info.horizontalRelativeTo = horizontalRelativeTo
        info.horizontalAlignmentRawValue = horizontalAlignment.rawValue
        info.horizontalAlignment = horizontalAlignment
        placed.commonCtrlProperty.horizontalOffset = UInt32(bitPattern: horizontalOffset)
        info.textWrapRawValue = textWrap.rawValue
        info.textWrap = textWrap
        placed.commonCtrlProperty.propertyInfo = info
        placed.commonCtrlProperty.verticalOffset = UInt32(bitPattern: verticalOffset)
        // 개체 바깥 4방향 여백 (왼쪽/오른쪽/위쪽/아래쪽) — 자리 차지 표의 띠
        // 판정이 위·아래 몫을 읽는다 (#161).
        placed.commonCtrlProperty.marginArray = margins
        return placed
    }

    /// 종이 기준 **상대** 크기 (10000 = 100%) 글자처럼 취급 개체.
    /// 줄 높이가 `HwpObjectSizeResolver` 기하의 함수가 되는 최소 형상이라,
    /// 측정 캐시가 기하를 키에 넣는지 태울 수 있다 (R39 #1).
    static func paperRelativeInlineObject(
        widthPercent: UInt32,
        heightPercent: UInt32,
        instanceId: UInt32 = 0
    ) -> CoreHwp.HwpGenShapeObject {
        var object = inlineShapeObject(
            width: widthPercent, height: heightPercent, instanceId: instanceId
        )
        var info = object.commonCtrlProperty.propertyInfo
        info.widthRelativeToRawValue = CoreHwp.HwpCommonCtrlObjectWidthRelativeTo.paper.rawValue
        info.widthRelativeTo = .paper
        info.heightRelativeToRawValue = CoreHwp.HwpCommonCtrlObjectHeightRelativeTo.paper.rawValue
        info.heightRelativeTo = .paper
        object.commonCtrlProperty.propertyInfo = info
        return object
    }

    /// **단** 기준 상대 크기 (10000 = 100%) 글자처럼 취급 개체. 각주 해석기가
    /// 현재 단 폭에 흔들리지 않는지 태우는 최소 형상이다 (R46 #2).
    static func columnRelativeInlineObject(
        widthPercent: UInt32,
        heightPercent: UInt32,
        instanceId: UInt32 = 0
    ) -> CoreHwp.HwpGenShapeObject {
        var object = inlineShapeObject(
            width: widthPercent, height: heightPercent, instanceId: instanceId
        )
        var info = object.commonCtrlProperty.propertyInfo
        info.widthRelativeToRawValue = CoreHwp.HwpCommonCtrlObjectWidthRelativeTo.column.rawValue
        info.widthRelativeTo = .column
        // 높이에는 '단' 기준이 없다 (표 70) — 폭만 단 기준으로 두고 높이는 쪽 기준
        info.heightRelativeToRawValue = CoreHwp.HwpCommonCtrlObjectHeightRelativeTo.page.rawValue
        info.heightRelativeTo = .page
        object.commonCtrlProperty.propertyInfo = info
        return object
    }

    /// 각주/미주 리스트 컨트롤 — 문단마다 컨트롤을 붙여 만든다.
    static func noteControl(
        _ ctrlId: CoreHwp.HwpOtherCtrlId,
        paragraphs: [CoreHwp.HwpParagraph]
    ) -> CoreHwp.HwpCtrlId? {
        wrapped(listControl(ctrlId: ctrlId, paragraphs: paragraphs), as: ctrlId)
    }
}
