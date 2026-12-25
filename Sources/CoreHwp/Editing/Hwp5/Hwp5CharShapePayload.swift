import Foundation

/// CHAR_SHAPE payload에서 편집기가 바꾸는 항목만 고친다.
struct Hwp5CharShapePayload {
    private enum Offset {
        static let baseSize = 42
        static let property = 46
        static let textColor = 52
        static let underlineColor = 56
        /// 5.0.3.0부터 있다. 그 전 저장본은 취소선 색을 따로 두지 않는다.
        static let strikeColor = 70
    }

    /// 속성 u32의 비트 묶음
    private struct Field {
        var shift: UInt32
        var width: UInt32

        static let italic = Field(shift: 0, width: 1)
        static let bold = Field(shift: 1, width: 1)
        static let underlineType = Field(shift: 2, width: 2)
        static let underlineShape = Field(shift: 4, width: 4)
        static let strike = Field(shift: 18, width: 3)
        static let strikeShape = Field(shift: 26, width: 4)
    }

    private enum UnderlineType {
        static let none: UInt32 = 0
        static let below: UInt32 = 1
        static let center: UInt32 = 2
    }

    private var payload: Data
    private var property: UInt32

    init(_ payload: Data) throws {
        self.payload = payload
        property = try payload.readLittleEndianUInt32(at: Offset.property)
    }

    func applying(_ change: HwpCharShapeChange) throws -> Data {
        var shape = self
        if let isBold = change.isBold {
            shape[.bold] = isBold ? 1 : 0
        }
        if let isItalic = change.isItalic {
            shape[.italic] = isItalic ? 1 : 0
        }
        try shape.setLines(isUnderlined: change.isUnderlined, isStruck: change.isStruckThrough)
        try Hwp5Bytes.patch(shape.property, at: Offset.property, in: &shape.payload)
        if let baseSize = change.baseSize {
            guard Self.baseSizes.contains(baseSize) else {
                throw HwpEditError.unsupportedContent("character size \(baseSize)")
            }
            try Hwp5Bytes.patch(baseSize, at: Offset.baseSize, in: &shape.payload)
        }
        if let color = change.textColor {
            try shape.setTextColor(color)
        }
        return shape.payload
    }

    /// 기준 크기의 스펙 범위 (0pt~4096pt, 1/100 pt). 0은 보이지 않는 글자라 뺀다.
    private static let baseSizes: ClosedRange<Int32> = 1 ... 409_600

    private subscript(field: Field) -> UInt32 {
        get { (property >> field.shift) & ((1 << field.width) - 1) }
        set {
            let mask: UInt32 = (1 << field.width) - 1
            property = property & ~(mask << field.shift) | (newValue & mask) << field.shift
        }
    }

    // MARK: 색

    /// 모델은 COLORREF의 최상위 바이트를 버린다. 같은 색이면 원본 바이트를 남긴다.
    private mutating func setTextColor(_ color: HwpColor) throws {
        let current = try payload.readLittleEndianUInt32(at: Offset.textColor)
        guard HwpColor(current) != color else {
            return
        }
        func component(_ value: Int) -> UInt32 {
            UInt32(UInt8(clamping: value))
        }
        let value = component(color.red) | component(color.green) << 8
            | component(color.blue) << 16
        try Hwp5Bytes.patch(value, at: Offset.textColor, in: &payload)
    }

    // MARK: 밑줄·취소선

    /// 밑줄과 취소선은 서로의 필드를 빌려 써서 함께 정한다.
    ///
    /// 한글은 "취소선만"을 취소선 비트만으로 적지 않는다 — 밑줄 종류 2(가운데)를 함께 켜고
    /// 취소선의 모양과 색을 밑줄 필드에 복사한다. 렌더러도 그때는 밑줄 필드를 읽는다. 그래서
    /// 밑줄을 끌 때는 이 꼴로 돌아가야 하고, 이 꼴에서 밑줄을 켤 때는 밑줄 필드에 남은 취소선의
    /// 값을 비워야 한다.
    private mutating func setLines(isUnderlined: Bool?, isStruck: Bool?) throws {
        let type = self[.underlineType]
        let isCenter = type == UnderlineType.center
        let wasUnderlined = type != UnderlineType.none && !isCenter
        let wasStruck = self[.strike] != 0 || isCenter
        let underlined = isUnderlined ?? wasUnderlined
        let struck = isStruck ?? wasStruck
        guard underlined != wasUnderlined || struck != wasStruck else {
            return
        }

        if struck {
            if isCenter {
                // 취소선 비트 없이 가운데 밑줄만 켠 저장본도 있어, 모양과 색을 제 필드로 옮긴다.
                self[.strikeShape] = self[.underlineShape]
                try setStrikeColor(underlineColor())
            }
            self[.strike] = 1
        } else {
            self[.strike] = 0
            self[.strikeShape] = 0
        }

        if underlined {
            guard !wasUnderlined else {
                return
            }
            self[.underlineType] = UnderlineType.below
            if isCenter {
                try clearUnderlineLook()
            }
        } else if struck {
            self[.underlineType] = UnderlineType.center
            self[.underlineShape] = self[.strikeShape]
            try Hwp5Bytes.patch(strikeColor(), at: Offset.underlineColor, in: &payload)
        } else {
            self[.underlineType] = UnderlineType.none
            self[.underlineShape] = 0
            if isCenter {
                try clearUnderlineLook()
            }
        }
    }

    /// 취소선에서 빌려 온 모양과 색을 비운다. 남기면 다음에 켜는 밑줄이 취소선 색으로 그려진다.
    private mutating func clearUnderlineLook() throws {
        self[.underlineShape] = 0
        try Hwp5Bytes.patch(UInt32(0), at: Offset.underlineColor, in: &payload)
    }

    private func underlineColor() throws -> UInt32 {
        try payload.readLittleEndianUInt32(at: Offset.underlineColor)
    }

    private var hasStrikeColor: Bool {
        payload.count >= Offset.strikeColor + 4
    }

    /// 취소선 색이 없는 저장본의 취소선은 글자 색으로 그려진다.
    private func strikeColor() throws -> UInt32 {
        try payload.readLittleEndianUInt32(
            at: hasStrikeColor ? Offset.strikeColor : Offset.textColor
        )
    }

    private mutating func setStrikeColor(_ color: UInt32) throws {
        if hasStrikeColor {
            try Hwp5Bytes.patch(color, at: Offset.strikeColor, in: &payload)
        }
    }
}
