import Foundation

/**
 캡션 (표 72)

 캡션이 놓이는 방향과 크기를 나타낸다. 폭과 간격은 HWPUNIT이다.
 */
public struct HwpCaptionProperty: HwpPrimitive {
    /** 원본 bit field (표 73). 뜻이 정해지지 않은 상위 비트에는 임의의 값이 남아 있기도 하다. */
    public var rawValue: UInt32
    /** 캡션이 놓이는 방향 */
    public var direction: HwpCaptionDirection
    /** 캡션 폭에 개체의 바깥 여백을 포함할지 여부 (위·아래 캡션에만 쓴다) */
    public var includesMargin: Bool
    /** 캡션 폭 (왼쪽·오른쪽 캡션에만 쓴다) */
    public var width: HWPUNIT
    /** 캡션과 개체 사이 간격 */
    public var gap: HWPUNIT16
    /** 텍스트의 최대 길이 (= 개체의 폭) */
    public var maximumTextWidth: HWPUNIT

    /// 기본값은 한글이 새 캡션에 쓰는 값이다.
    public init(
        direction: HwpCaptionDirection = .bottom,
        includesMargin: Bool = false,
        width: HWPUNIT = 8504,
        gap: HWPUNIT16 = 850,
        maximumTextWidth: HWPUNIT = 0
    ) {
        rawValue = UInt32(direction.rawValue) | (includesMargin ? 1 << 2 : 0)
        self.direction = direction
        self.includesMargin = includesMargin
        self.width = width
        self.gap = gap
        self.maximumTextWidth = maximumTextWidth
    }

    static let byteCount = 14

    /// 문단 리스트 헤더 뒤의 바이트에서 캡션 속성을 읽는다. 모자라면 기본값이다.
    static func decode(from data: Data) -> HwpCaptionProperty {
        guard data.count >= byteCount else { return HwpCaptionProperty() }
        do {
            let rawValue = try data.readLittleEndianUInt32(at: 0)
            var property = HwpCaptionProperty(
                direction: HwpCaptionDirection(rawValue: Int(rawValue & 0b11)) ?? .bottom,
                includesMargin: rawValue & (1 << 2) != 0,
                width: try data.readLittleEndianUInt32(at: 4),
                gap: try data.readLittleEndianInt16(at: 8),
                maximumTextWidth: try data.readLittleEndianUInt32(at: 10)
            )
            property.rawValue = rawValue
            return property
        } catch {
            return HwpCaptionProperty()
        }
    }
}

/** 캡션 방향 (표 73 bits 0-1) */
public enum HwpCaptionDirection: Int, HwpPrimitive {
    /** 왼쪽 */
    case left = 0
    /** 오른쪽 */
    case right = 1
    /** 위 */
    case top = 2
    /** 아래 */
    case bottom = 3
}
