import CoreHwp
import CoreText
import Foundation

extension HwpTextRunBuilder {
    func detectScript(in text: String) -> HwpScript {
        text.unicodeScalars.first.map(HwpScript.detect(from:)) ?? .english
    }

    /// 형식 문자·변이 선택자는 직전 글꼴에 남겨 ZWJ/변이 시퀀스가 갈라지지 않게 한다.
    /// 실측한 결합 마크는 라틴에 붙어도 자기 언어 항목의 글꼴·크기를 쓴다 (#261):
    /// `a◌́`의 acute는 기호, `a◌ְ`의 sheva는 외국어다. 앞 chunk를 무조건 물려주면
    /// 각각 라틴으로 바뀐다. 실측 밖의 결합 마크는 기존 상속을 유지한다.
    func inheritsSurroundingScript(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .format:
                true
            case .nonspacingMark, .spacingMark, .enclosingMark:
                !Self.markUsesOwnScript(scalar)
            default:
                false
            }
        }
    }

    /// 언어별 상대 크기를 달리한 한글 PDF의 결합 마크 실측 범위 (2026-10-13).
    /// 형식 문자·변이 선택자까지 이 범위를 넓히면 이모지 등의 결합 run이 갈라진다.
    static func markUsesOwnScript(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0300 ... 0x036F, 0x0483 ... 0x0489, 0x0590 ... 0x0E7F,
             0x302A ... 0x302F, 0xFB1E:
            true
        default:
            false
        }
    }

    /// CoreText는 슬롯별 글꼴을 줘도 `a` + acute를 앞 글꼴의 á 하나로 합친다. 한글은
    /// 라틴 a와 기호 acute를 각각 그리므로, **다른 슬롯·다른 글꼴**로 선택된 선두 마크에만
    /// 직접 글리프를 지정한다 (#261). 글리프 0은 지정하지 않아 대체 글꼴 경로를 보존한다.
    /// 같은 슬롯의 히브리·아랍·인도계 결합열과 형식 문자·변이 선택자는 이 패스를 타지 않는다.
    func preservingMarkGlyphs(
        in string: NSAttributedString, preceding base: MarkGlyphBase?,
        paragraph: CoreHwp.HwpParagraph
    ) -> NSAttributedString {
        guard let first = string.string.unicodeScalars.first, Self.isOwnScriptMark(first),
              let base, base.script != HwpScript.detect(from: first),
              let fontValue = string.attribute(
                  kCTFontAttributeName as NSAttributedString.Key, at: 0, effectiveRange: nil
              ), let markFont = Self.scriptFont(fontValue)
        else { return string }
        let baseAttributes = attributes(
            for: resolvedShape(id: base.shapeId, paragraph: paragraph), script: base.script
        )
        guard let baseValue = baseAttributes[kCTFontAttributeName as NSAttributedString.Key],
              let baseFont = Self.scriptFont(baseValue),
              !CFEqual(markFont, baseFont)
        else { return string }
        var adjusted: NSMutableAttributedString?
        var location = 0
        for scalar in string.string.unicodeScalars {
            guard Self.isOwnScriptMark(scalar) else { break }
            // 실측 범위는 모두 BMP라 한 UTF-16 unit이다. markFont에 실제 있는 글리프만
            // 고정한다 — 폰트 폴백이 필요한 마크까지 .notdef로 바꾸지 않는다.
            var unit = UniChar(scalar.value)
            var glyph = CGGlyph()
            if CTFontGetGlyphsForCharacters(markFont, &unit, &glyph, 1), glyph != 0,
               let info = CTGlyphInfoCreateWithGlyph(glyph, markFont, String(scalar) as CFString)
            {
                if adjusted == nil {
                    adjusted = NSMutableAttributedString(attributedString: string)
                }
                adjusted?.addAttribute(
                    kCTGlyphInfoAttributeName as NSAttributedString.Key,
                    value: info, range: NSRange(location: location, length: 1)
                )
            }
            location += 1
        }
        return adjusted ?? string
    }

    private static func isOwnScriptMark(_ scalar: Unicode.Scalar) -> Bool {
        // CGJ는 보이는 마크가 아니라 결합 순서를 제어하는 글자다 — 글리프를 지정하면
        // 의미가 바뀔 수 있으므로 PDF의 글꼴 메타데이터 차이만으로 강제하지 않는다.
        guard scalar.value != 0x034F, markUsesOwnScript(scalar) else { return false }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark:
            return true
        default:
            return false
        }
    }

    struct MarkGlyphBase {
        let shapeId: UInt32
        let script: HwpScript
    }

    private static func scriptFont(_ value: Any) -> CTFont? {
        guard CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID() else { return nil }
        return unsafeBitCast(value as CFTypeRef, to: CTFont.self)
    }
}

extension HwpTextRunBuilder.Chunk {
    /// 자기 chunk만 한 번 훑는다. 마크만 이어지면 처음 받은 기본 글자를 다음 chunk로 넘겨
    /// 마크 N개가 슬롯을 번갈아도 O(N)이다 — 전체 출력에서 매번 역탐색하면 O(N²)가 된다.
    var followingMarkGlyphBase: HwpTextRunBuilder.MarkGlyphBase? {
        guard let script else { return nil }
        for scalar in text.unicodeScalars.reversed() {
            guard !HwpTextRunBuilder.isSpaceControl(scalar), !scalar.properties.isWhitespace
            else { return nil }
            switch scalar.properties.generalCategory {
            case .format, .nonspacingMark, .spacingMark, .enclosingMark:
                continue
            default:
                return HwpTextRunBuilder.MarkGlyphBase(shapeId: shapeId, script: script)
            }
        }
        return precedingMarkGlyphBase
    }
}
