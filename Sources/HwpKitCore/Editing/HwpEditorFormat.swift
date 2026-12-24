import CoreGraphics
import CoreHwp
import Foundation

/// 편집 중인 문서의 파일 포맷이다. 편집기는 언제나 연 포맷 그대로 저장한다.
public enum HwpEditorFileFormat: String, Hashable, Sendable, CaseIterable {
    /// 한글 5.0 바이너리 문서
    case hwp
    /// 개방형 문서 (OWPML)
    case hwpx

    /// 저장할 때 쓰는 파일 확장자 (점 없음).
    public var fileExtension: String {
        rawValue
    }

    init(_ format: HwpDocumentFormat) {
        self = switch format {
        case .hwp: .hwp
        case .hwpx: .hwpx
        }
    }

    var documentFormat: HwpDocumentFormat {
        switch self {
        case .hwp: .hwp
        case .hwpx: .hwpx
        }
    }
}

/// 편집기가 문서를 읽기 전용으로 연 이유다.
///
/// 읽기 전용이어도 보기·선택·복사는 할 수 있다. 사용자에게 보일 문장은
/// `description`에 있다.
public enum HwpEditorReadOnlyReason: Hashable, Sendable {
    /// 표시용 본문이 따로 저장된 문서다 (변경 추적 저장본 등). 한글은 그 본문을 그리므로
    /// 원본 본문만 고치면 화면과 저장 내용이 갈린다.
    case containsDisplayText
    /// 변경 추적 표시가 본문에 들어 있는 문서다.
    case containsTrackedChanges
    /// 손상된 부분을 건너뛰고 연 문서다. 저장하면 건너뛴 내용을 잃는다.
    case recoveredFromDamage
    /// 원본 그대로 다시 저장할 수 없는 구조가 있는 문서다. 연관 값은 그 설명이다.
    case unsupportedStructure(String)

    init(_ reason: HwpDocumentReadOnlyReason) {
        self = switch reason {
        case .containsViewText: .containsDisplayText
        case .containsTrackedChanges: .containsTrackedChanges
        case .recoveredFromDamage: .recoveredFromDamage
        case let .unsupportedStructure(detail): .unsupportedStructure(detail)
        }
    }

    private var documentReason: HwpDocumentReadOnlyReason {
        switch self {
        case .containsDisplayText: .containsViewText
        case .containsTrackedChanges: .containsTrackedChanges
        case .recoveredFromDamage: .recoveredFromDamage
        case let .unsupportedStructure(detail): .unsupportedStructure(detail)
        }
    }
}

extension HwpEditorReadOnlyReason: CustomStringConvertible {
    public var description: String {
        documentReason.description
    }
}

/// 편집기의 글자색이다. 한글 문서는 불투명한 sRGB 색만 저장한다.
public struct HwpEditorColor: Hashable, Sendable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let black = HwpEditorColor(red: 0, green: 0, blue: 0)

    init(_ color: HwpColor) {
        red = UInt8(clamping: color.red)
        green = UInt8(clamping: color.green)
        blue = UInt8(clamping: color.blue)
    }

    var hwpColor: HwpColor {
        HwpColor(Int(red), Int(green), Int(blue))
    }
}

/// 선택 구간의 글자 모양이다. 구간 안에서 값이 갈리는 항목은 nil이다.
public struct HwpEditorCharacterFormat: Hashable, Sendable {
    public var isBold: Bool?
    public var isItalic: Bool?
    public var isUnderlined: Bool?
    public var isStruckThrough: Bool?
    /// 글자 크기 (pt)
    public var fontSize: Double?
    public var textColor: HwpEditorColor?

    public init(
        isBold: Bool? = nil, isItalic: Bool? = nil, isUnderlined: Bool? = nil,
        isStruckThrough: Bool? = nil, fontSize: Double? = nil, textColor: HwpEditorColor? = nil
    ) {
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.isStruckThrough = isStruckThrough
        self.fontSize = fontSize
        self.textColor = textColor
    }

    /// 한글이 받아들이는 글자 크기 범위 (pt).
    public static let fontSizeRange: ClosedRange<Double> = 1 ... 4096

    init(_ format: HwpCharFormat) {
        self.init(
            isBold: format.isBold, isItalic: format.isItalic,
            isUnderlined: format.isUnderlined, isStruckThrough: format.isStruckThrough,
            fontSize: format.baseSize.map { Double($0) / 100 },
            textColor: format.textColor.map(HwpEditorColor.init)
        )
    }

    /// nil이 아닌 항목만 바꾸는 엔진 명령.
    var change: HwpCharShapeChange {
        HwpCharShapeChange(
            isBold: isBold, isItalic: isItalic, isUnderlined: isUnderlined,
            isStruckThrough: isStruckThrough,
            baseSize: clampingFontSize().fontSize.map { Int32(($0 * 100).rounded()) },
            textColor: textColor?.hwpColor
        )
    }

    /// 크기를 받아들이는 범위로 맞춘다. 숫자가 아닌 크기(NaN)는 바꾸지 않는 것으로 본다.
    func clampingFontSize() -> HwpEditorCharacterFormat {
        var format = self
        format.fontSize = fontSize.flatMap { size in
            let range = Self.fontSizeRange
            return size.isNaN ? nil : min(max(size, range.lowerBound), range.upperBound)
        }
        return format
    }

    /// 다른 값의 nil이 아닌 항목을 덮어쓴다.
    func overridden(by other: HwpEditorCharacterFormat) -> HwpEditorCharacterFormat {
        HwpEditorCharacterFormat(
            isBold: other.isBold ?? isBold,
            isItalic: other.isItalic ?? isItalic,
            isUnderlined: other.isUnderlined ?? isUnderlined,
            isStruckThrough: other.isStruckThrough ?? isStruckThrough,
            fontSize: other.fontSize ?? fontSize,
            textColor: other.textColor ?? textColor
        )
    }
}

/// 문단 정렬 방식이다.
public enum HwpEditorAlignment: Hashable, Sendable, CaseIterable {
    /// 양쪽 정렬 (한글의 기본값)
    case justified
    case left
    case right
    case center
    /// 배분 정렬 — 글자 사이를 벌려 줄을 채운다.
    case distributed
    /// 나눔 정렬 — 낱말 사이를 벌려 줄을 채운다.
    case distributedWords

    init(_ alignment: HwpParagraphAlignment) {
        self = switch alignment {
        case .justify: .justified
        case .left: .left
        case .right: .right
        case .center: .center
        case .distribute: .distributed
        case .distributeSpace: .distributedWords
        }
    }

    var paragraphAlignment: HwpParagraphAlignment {
        switch self {
        case .justified: .justify
        case .left: .left
        case .right: .right
        case .center: .center
        case .distributed: .distribute
        case .distributedWords: .distributeSpace
        }
    }
}
