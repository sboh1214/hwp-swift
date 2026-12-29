import Foundation

/**
 개체에 붙은 캡션 (표 71)

 표 바깥의 위·아래·왼쪽·오른쪽에 놓이는 문단 리스트다. 자리는 `header.captionProperty`가,
 글은 `paragraphArray`가 갖는다. "표 1"의 번호는 글자가 아니라 문단 안 자동 번호 컨트롤
 (`HwpCtrlId.autoNumber`)이고, 컨트롤에 저장된 값은 마지막으로 저장한 프로그램이 적은
 사본이라 실제 번호와 다를 수 있다.
 */
public struct HwpCaption: HwpPrimitive {
    public var header: HwpCaptionHeader
    public var paragraphArray: [HwpParagraph]

    public init(header: HwpCaptionHeader, paragraphArray: [HwpParagraph]) {
        self.header = header
        self.paragraphArray = paragraphArray
    }
}

/**
 캡션의 문단 리스트 헤더 (표 71)

 문단 리스트 헤더 뒤에 캡션 속성(표 72)이 이어진다.
 */
public struct HwpCaptionHeader {
    public var paragraphCount: Int32
    /** LIST_HEADER의 텍스트 방향, 줄바꿈 방식, 세로 정렬 속성 */
    public var property: UInt32
    /** `property`를 bit field로 해석한 값 */
    public var propertyInfo: HwpListHeaderProperty
    /** 캡션 방향, 폭, 간격 (표 72) */
    public var captionProperty: HwpCaptionProperty
    /** 문단 리스트 헤더 뒤의 원본 바이트. 캡션 속성도 들어 있다. */
    public var rawTrailing: Data
    public var rawPayload: Data
    public var unknownChildren: [HwpUnknownRecord]

    public init(
        paragraphCount: Int32,
        property: UInt32,
        propertyInfo: HwpListHeaderProperty,
        captionProperty: HwpCaptionProperty,
        rawTrailing: Data = Data(),
        rawPayload: Data = Data(),
        unknownChildren: [HwpUnknownRecord] = []
    ) {
        self.paragraphCount = paragraphCount
        self.property = property
        self.propertyInfo = propertyInfo
        self.captionProperty = captionProperty
        self.rawTrailing = rawTrailing
        self.rawPayload = rawPayload
        self.unknownChildren = unknownChildren
    }
}

extension HwpCaptionHeader: HwpTagValidatedRecord, HwpRawPayloadRestoringRecord {
    static let expectedTag: HwpSectionTag = .listHeader

    // MARK: loader contract exemption - preserves caption header trailing payload

    init(_ reader: inout DataReader, _ children: [HwpRecord]) throws {
        let startOffset = reader.byteOffset
        paragraphCount = Int32(try reader.read(UInt16.self))
        property = try reader.read(UInt32.self)
        propertyInfo = try HwpListHeaderProperty.load(property)
        // 셀이라면 확장 속성이 놓이는 두 바이트. 캡션에서는 늘 0이다.
        _ = try reader.read(UInt16.self)
        let trailing = try reader.readToEnd()
        rawTrailing = reader.options.preservedPayload(trailing)
        captionProperty = HwpCaptionProperty.decode(from: trailing)
        rawPayload = try reader.consumedData(from: startOffset)
        unknownChildren = children.map(HwpUnknownRecord.init)
    }
}
