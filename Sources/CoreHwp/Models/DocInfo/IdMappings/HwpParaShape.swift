import Foundation

/**
 문단 모양

 Tag ID : HWPTAG_PARA_SHAPE
 */
public struct HwpParaShape {
    /** 원본 payload */
    @ExcludeEquatable
    public var rawPayload: Data
    /** 속성 1 */
    public let property1: UInt32
    /** 속성 1 bit field */
    public let property1Info: HwpParaShapeProperty1
    /** 왼쪽 여백 */
    public let marginLeft: Int32
    /** 오른쪽 여백 */
    public let marginRight: Int32
    /** 들여 쓰기/내어 쓰기 */
    public let indent: Int32
    /** 문단 간격 위 */
    public let paragraphSpacingTop: Int32
    /** 문단 간격 아래 */
    public let paragraphSpacingBottom: Int32
    /** 줄 간격. 한글 2007 이하 버전(5.0.2.5 버전 미만)에서 사용. */
    public let lineSpacing: Int32
    /** 탭 정의 아이디(TabDef ID) 참조 값 */
    public let tabDefId: UInt16
    /** 번호 문단 ID(Numbering ID) 또는 글머리표 문단 모양 ID(Bullet ID) 참조 값 */
    public let numberingOrBulletId: UInt16
    /** 테두리/배경 모양 ID(BorderFill ID) 참조 값 */
    public let borderFillId: UInt16
    /** 문단 테두리 왼쪽 간격 */
    public let borderSpacingLeft: Int16
    /** 문단 테두리 오른쪽 간격 */
    public let borderSpacingRight: Int16
    /** 문단 테두리 위쪽 간격 */
    public let borderSpacingTop: Int16
    /** 문단 테두리 아래쪽 간격 */
    public let borderSpacingBottom: Int16
    /** 속성 2(표 40 참조) (5.0.1.7 버전 이상) */
    public var property2: UInt32?
    /** 속성 3(표 41 참조) (5.0.2.5 버전 이상) */
    public var property3: UInt32?
    /** 줄 간격(5.0.2.5 버전 이상) */
    public var lineSpacing2: UInt32?
    /** Unknown */
    public var unknown: UInt32?
}

extension HwpParaShape: HwpFromDataWithVersion {
    init(_ reader: inout DataReader, _ version: HwpVersion) throws {
        let startOffset = reader.byteOffset
        rawPayload = Data()
        property1 = try reader.read(UInt32.self)
        property1Info = try HwpParaShapeProperty1.load(property1)
        marginLeft = try reader.read(Int32.self)
        marginRight = try reader.read(Int32.self)
        indent = try reader.read(Int32.self)
        paragraphSpacingTop = try reader.read(Int32.self)
        paragraphSpacingBottom = try reader.read(Int32.self)
        lineSpacing = try reader.read(Int32.self)
        tabDefId = try reader.read(UInt16.self)
        numberingOrBulletId = try reader.read(UInt16.self)
        borderFillId = try reader.read(UInt16.self)
        borderSpacingLeft = try reader.read(Int16.self)
        borderSpacingRight = try reader.read(Int16.self)
        borderSpacingTop = try reader.read(Int16.self)
        borderSpacingBottom = try reader.read(Int16.self)
        // 5.0.1.5를 적고도 아래를 모두 담은 저장본과, 5.0.2.5를 적고도 뒤의 둘이 없는 저장본이
        // 있다. 한글은 모두 연다.
        let hasEveryField = reader.remainBytes >= 3 * MemoryLayout<UInt32>.size
        if hasEveryField || version >= HwpVersion(5, 0, 1, 7) {
            property2 = try reader.read(UInt32.self)
        }
        if hasEveryField || version >= HwpVersion(5, 0, 2, 5) && !reader.isEOF {
            property3 = try reader.read(UInt32.self)
            lineSpacing2 = try reader.read(UInt32.self)
        }
        if !reader.isEOF {
            unknown = try reader.read(UInt32.self)
        }
        rawPayload = try reader.consumedData(from: startOffset)
    }

    static func load(
        _ data: Data,
        _ version: HwpVersion,
        options: HwpLoadOptions = .default
    ) throws -> Self {
        var reader = DataReader(data, options: options)
        var paraShape = try self.init(&reader, version)
        if !reader.isEOF {
            throw HwpError.bytesAreNotEOF(model: Self.self, remain: reader.remainBytes)
        }
        paraShape.rawPayload = options.preservedPayload(data)
        return paraShape
    }
}

public extension HwpParaShape {
    /**
     실제 적용할 줄 간격 종류.

     5.0.2.5 이상 저장본은 속성3 (표 46 bit 0-4)과 `lineSpacing2`가 우선하고,
     그 미만은 속성1 (표 44 bit 0-1)과 `lineSpacing`을 사용한다
     (noori 실측: 속성3 종류와 속성1 종류가 일치).
     */
    var resolvedLineSpacingKind: HwpLineSpacingKind {
        if let property3, lineSpacing2 != nil {
            return HwpLineSpacingKind(rawValue: property3 & 0b11111) ?? .percent
        }
        return property1Info.lineSpacingKind
    }

    /** 종류와 짝을 이루는 줄 간격 값 — `percent`면 %, 나머지는 HWPUNIT */
    var resolvedLineSpacingValue: Int32 {
        if property3 != nil, let lineSpacing2 {
            return Int32(clamping: lineSpacing2)
        }
        return lineSpacing
    }
}

extension HwpParaShape {
    /// HWPX 매퍼 전용 전체 필드 init — 속성1 bit는 재합성한 값을 그대로 싣고
    /// 5.0.2.5 이상 필드(속성3·lineSpacing2)까지 채운다.
    init(
        hwpxProperty1 property1: UInt32,
        marginLeft: Int32,
        marginRight: Int32,
        indent: Int32,
        paragraphSpacingTop: Int32,
        paragraphSpacingBottom: Int32,
        lineSpacing: Int32,
        tabDefId: UInt16,
        numberingOrBulletId: UInt16,
        borderFillId: UInt16,
        borderSpacingLeft: Int16,
        borderSpacingRight: Int16,
        borderSpacingTop: Int16,
        borderSpacingBottom: Int16,
        property3: UInt32,
        lineSpacing2: UInt32
    ) {
        rawPayload = Data()
        self.property1 = property1
        property1Info = HwpParaShapeProperty1(rawValue: property1)
        self.marginLeft = marginLeft
        self.marginRight = marginRight
        self.indent = indent
        self.paragraphSpacingTop = paragraphSpacingTop
        self.paragraphSpacingBottom = paragraphSpacingBottom
        self.lineSpacing = lineSpacing
        self.tabDefId = tabDefId
        self.numberingOrBulletId = numberingOrBulletId
        self.borderFillId = borderFillId
        self.borderSpacingLeft = borderSpacingLeft
        self.borderSpacingRight = borderSpacingRight
        self.borderSpacingTop = borderSpacingTop
        self.borderSpacingBottom = borderSpacingBottom
        property2 = 0
        self.property3 = property3
        self.lineSpacing2 = lineSpacing2
        unknown = nil
    }

    public init() {
        rawPayload = Data()
        property1 = 0
        property1Info = HwpParaShapeProperty1(rawValue: 0)
        marginLeft = 0
        marginRight = 0
        indent = 0
        paragraphSpacingTop = 0
        paragraphSpacingBottom = 0
        lineSpacing = 160
        tabDefId = 0
        numberingOrBulletId = 0
        borderFillId = 2
        borderSpacingLeft = 0
        borderSpacingRight = 0
        borderSpacingTop = 0
        borderSpacingBottom = 0
        property2 = nil
        property3 = nil
        lineSpacing2 = nil
        unknown = nil
    }

    init(property1: UInt32, marginLeft: Int32, indent: Int32 = 0,
         paragraphSpacingTop: Int32 = 0, paragraphSpacingBottom: Int32 = 0,
         lineSpacing: Int32 = 160, tabDefId: UInt16, lineSpacing2: UInt32 = 160,
         numberingOrBulletId: UInt16 = 0, unknown: UInt32 = 0)
    {
        rawPayload = Data()
        self.property1 = property1
        property1Info = HwpParaShapeProperty1(rawValue: property1)
        self.marginLeft = marginLeft
        marginRight = 0
        self.indent = indent
        self.paragraphSpacingTop = paragraphSpacingTop
        self.paragraphSpacingBottom = paragraphSpacingBottom
        self.lineSpacing = lineSpacing
        self.tabDefId = tabDefId
        self.numberingOrBulletId = numberingOrBulletId
        borderFillId = 2
        borderSpacingLeft = 0
        borderSpacingRight = 0
        borderSpacingTop = 0
        borderSpacingBottom = 0
        property2 = 0
        property3 = 0
        self.lineSpacing2 = lineSpacing2
        self.unknown = unknown
    }
}
