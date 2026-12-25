import Foundation

public struct HwpCharShapeProperty {
    /** 원본 bit field */
    @ExcludeEquatable
    public var rawValue: UInt32
    /** 기울임 여부 */
    public var isItalic: Bool
    /** 진하게 여부 */
    public var isBold: Bool
    /** 밑줄 종류 */
    public var underlineType: HwpUnderlineType
    /**
     밑줄 모양 (표 35 bit 4~7 → 표 25: 0 실선 · 1 긴 점선 · 2 점선 · 3 -.-.-. · 4 -..-.. ·
     5 긴 파선 · 6 원형 점선 · 7 2중선 · 8 가는+굵은 · 9 굵은+가는 · 10 가는+굵은+가는 ·
     11 물결 · 12 물결 2중선 · 13 두꺼운 3D · 14 두꺼운 3D(광원 반대) · 15 3D 단선).
     테두리선(`HwpBorderType`)과 달리 **실선이 0**이고 4비트라 3D 단선(광원 반대)은
     담기지 않는다 — 한글 12.30.0 실측 (#177).
     */
    public var underlineShape: Int
    /** 외곽선 종류 */
    public var borderlineType: HwpBorderLineType
    /** 그림자 종류 */
    public var shadowType: HwpShadowType
    /** 양각 여부 */
    public var isRelief: Bool
    /** 음각 여부 */
    public var isCounterRelief: Bool
    /** 위 첨자 여부 */
    public var isSuperscript: Bool
    /** 아래 첨자 여부 */
    public var isSubscript: Bool
    /** Reserved */
    public var reserved: Bool
    /** 취소선 여부 */
    public var strikethrough: Int
    /** 강조점 종류. 부분 복구 모드에서 모르는 번호는 `.none`이고, 그 번호는 `rawValue`에 남는다. */
    public var emphasisType: HwpEmphasisType
    /** 글꼴에 어울리는 빈칸 사용 여부 */
    public var doesAdjustBlank: Bool
    /** 취소선 모양 (표 35 bit 26~29 → 표 25) — 값은 `underlineShape`와 같은 표다. */
    public var strikethroughShape: Int
    /** Kerning 여부 */
    public var isKerning: Bool
}

extension HwpCharShapeProperty: HwpFromUInt {
    typealias UIntType = UInt32

    init(_ reader: inout BitsReader<UIntType>) throws {
        rawValue = 0
        isItalic = try reader.readBit()
        isBold = try reader.readBit()

        let underlineTypeLawValue = try reader.readInt(2)
        guard let underlineType = HwpUnderlineType(rawValue: underlineTypeLawValue) else {
            throw HwpError.invalidRawValueForEnum(
                model: HwpUnderlineType.self,
                rawValue: underlineTypeLawValue
            )
        }
        self.underlineType = underlineType

        underlineShape = try reader.readInt(4)

        let borderlineTypeLawValue = try reader.readInt(3)
        guard let borderlineType = HwpBorderLineType(rawValue: borderlineTypeLawValue) else {
            throw HwpError.invalidRawValueForEnum(
                model: HwpBorderLineType.self,
                rawValue: borderlineTypeLawValue
            )
        }
        self.borderlineType = borderlineType

        let shadowTypeLawValue = try reader.readInt(2)
        guard let shadowType = HwpShadowType(rawValue: shadowTypeLawValue) else {
            throw HwpError.invalidRawValueForEnum(
                model: HwpShadowType.self,
                rawValue: shadowTypeLawValue
            )
        }
        self.shadowType = shadowType

        isRelief = try reader.readBit()
        isCounterRelief = try reader.readBit()
        isSuperscript = try reader.readBit()
        isSubscript = try reader.readBit()
        reserved = try reader.readBit()
        strikethrough = try reader.readInt(3)

        let emphasisTypeLawValue = try reader.readInt(4)
        guard let emphasisType = HwpEmphasisType(rawValue: emphasisTypeLawValue) else {
            throw HwpError.invalidRawValueForEnum(
                model: HwpEmphasisType.self,
                rawValue: emphasisTypeLawValue
            )
        }
        self.emphasisType = emphasisType

        doesAdjustBlank = try reader.readBit()
        strikethroughShape = try reader.readInt(4)
        isKerning = try reader.readBit()

        try reader.readBits(1)
    }

    static func load(_ uint: UIntType) throws -> Self {
        var reader = BitsReader(from: uint)
        var property = try self.init(&reader)
        if !reader.isEOF {
            throw HwpError.bitsAreNotEOF(model: Self.self, remain: reader.remainBits)
        }
        property.rawValue = uint
        return property
    }

    /// 공개 문서는 강조점 번호를 6까지만 적지만 7을 쓴 실제 저장본이 있고, 한글은 연다.
    ///
    /// - Parameter recovering: 부분 복구 모드인가. 켜지면 모르는 강조점 하나로 문서를 거부하지
    ///   않고 강조점만 없는 것으로 읽는다.
    static func load(_ uint: UInt32, recovering: Bool) throws -> Self {
        let emphasisBits = UInt32(0b1111) << 21
        guard recovering, HwpEmphasisType(rawValue: Int((uint & emphasisBits) >> 21)) == nil else {
            return try load(uint)
        }
        var property = try load(uint & ~emphasisBits)
        property.rawValue = uint
        return property
    }
}

extension HwpCharShapeProperty {
    /// typed 필드에서 bit field를 되만든다 — 위 `init(_ reader:)`의 읽기
    /// 순서를 그대로 뒤집은 것이라 두 방향이 한 파일에서 대조된다.
    /// raw가 없는 합성 경로(HWPX)가 쓴다. 마지막 예약 1비트는 0으로 둔다.
    var synthesizedRawValue: UInt32 {
        var raw: UInt32 = 0
        var offset = 0
        func put(_ value: Int, width: Int) {
            raw |= UInt32(value & ((1 << width) - 1)) << offset
            offset += width
        }
        put(isItalic ? 1 : 0, width: 1)
        put(isBold ? 1 : 0, width: 1)
        put(underlineType.rawValue, width: 2)
        put(underlineShape, width: 4)
        put(borderlineType.rawValue, width: 3)
        put(shadowType.rawValue, width: 2)
        put(isRelief ? 1 : 0, width: 1)
        put(isCounterRelief ? 1 : 0, width: 1)
        put(isSuperscript ? 1 : 0, width: 1)
        put(isSubscript ? 1 : 0, width: 1)
        put(reserved ? 1 : 0, width: 1)
        put(strikethrough, width: 3)
        put(emphasisType.rawValue, width: 4)
        put(doesAdjustBlank ? 1 : 0, width: 1)
        put(strikethroughShape, width: 4)
        put(isKerning ? 1 : 0, width: 1)
        return raw
    }

    init() {
        rawValue = 0
        isItalic = false
        isBold = false
        underlineType = .none
        underlineShape = 0
        borderlineType = .none
        shadowType = .none
        isRelief = false
        isCounterRelief = false
        isSuperscript = false
        isSubscript = false
        reserved = false
        strikethrough = 0
        emphasisType = .none
        doesAdjustBlank = false
        strikethroughShape = 0
        isKerning = false
    }
}

/// 밑줄 종류 (표 33, bit 2~3). 2비트 필드의 네 값이 전부 케이스를 가져야
/// 한글.app 정상 저장본이 `invalidRawValueForEnum`으로 거부되지 않는다 (#149).
/// 값 이름의 정본은 한컴 공개 OWPML 모델의 `g_UnderlineTypeList`
/// (`ULT_NONE`·`ULT_BOTTOM`·`ULT_CENTER`·`ULT_TOP`)다 — 스펙 표는 값 2를
/// 빠뜨렸다 (#136).
public enum HwpUnderlineType: Int, HwpPrimitive {
    /** 0: 없음 */
    case none = 0
    /** 1: 글자 아래 */
    case under = 1
    /**
     2: 글자 가운데 — 스펙(표 33)의 표에는 빠져 있지만 한컴 공개 OWPML 모델이
     `ULT_CENTER = 2`로 못박은 값이다(pyhwp `LINE_THROUGH`, hwplib `Middle`).
     취소선과 **같은 선**이라 hwplib은 "취소선만"을 취소선 비트 + 이 값으로
     쓰고 읽는다(`StrikeUnderLineMode.OnlyStrike`). `CharShape`·
     `CharShapeProperty` 픽스처의 취소선 견본이 그 조합이고, 한글.app은 HWPX로
     재저장할 때 밑줄 없음(`type="NONE"`) + `<hh:strikeout>`으로 접는다.
     렌더도 취소선과 한 줄로 합류시킨다 (#136 실측).
     */
    case center = 2
    /** 3: 글자 위 — 한글.app이 밑줄 위치 '위쪽'으로 저장하는 값 (2026-09-05 실측) */
    case above = 3
}

public enum HwpBorderLineType: Int, HwpPrimitive {
    /** 0: 없음 */
    case none = 0
    /** 1: 실선 */
    case line = 1
    /** 2: 점선 */
    case dot = 2
    /** 3: 굵은 실선(두꺼운 선) */
    case thickLine = 3
    /** 4: 파선(긴 점선) */
    case loneDot = 4
    /** 5: 일점쇄선 (-.-.-.-.) */
    case oneDotOneLine = 5
    /** 6: 이점쇄선 (-..-..-..) */
    case twoDotsOneLine = 6
}

public enum HwpShadowType: Int, HwpPrimitive {
    /** 0: 없음 */
    case none = 0
    /** 1: 비연속 */
    case discontinuous = 1
    /** 2: 연속 */
    case continuous = 2
}

public enum HwpEmphasisType: Int, HwpPrimitive {
    /** 0: 없음 */
    case none = 0
    /** 1: 검정 동그라미 강조점 */
    case filledCircle = 1
    /** 2: 속 빈 동그라미 강조점 */
    case outlinedCircle = 2
    /** 3: ˇ(반대 곡절 부호) */
    case caron = 3
    /** 4:  ̃ (틸드) */
    case tilde = 4
    /** 5: ・ (가운뎃점) */
    case interpunct = 5
    /** 6: : (쌍점) */
    case colon = 6
}
