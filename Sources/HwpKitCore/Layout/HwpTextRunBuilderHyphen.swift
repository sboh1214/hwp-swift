import CoreHwp
import CoreText
import Foundation

/// 하이픈(제어 문자 24, HWPX `<hp:hypen/>`)의 표식.
extension HwpTextRunBuilder {
    /// 문단에서 만난 하이픈 하나.
    struct SoftHyphen {
        /// 조판 문자열에서의 자리 (앞 글자의 끝)
        let location: Int
        let shapeId: UInt32
        /// 원본 WCHAR 스트림 위치 (변경 추적 구간용)
        let position: UInt32
    }

    static func isSoftHyphen(_ hwpChar: CoreHwp.HwpChar) -> Bool {
        hwpChar.type == .char && hwpChar.value == 24
    }

    /// 하이픈 앞 글자에 줄 끝에서 그릴 "-"를 단다 (`HwpAttributedStringKey.softHyphen`).
    ///
    /// 문단이나 줄의 맨 앞(번호 라벨 뒤 포함)에 있는 하이픈은 나눌 자리가 아니라서 표식을 달지 않는다.
    /// 잇닿은 하이픈은 하나와 같다.
    ///
    /// 표식은 글자 묶음 전체에 단다 — 묶음 안에 속성 경계가 생기면 CoreText가 글리프를 나눠 만든다.
    func attachSoftHyphens(
        _ hyphens: [SoftHyphen],
        to output: NSMutableAttributedString,
        bodyStart: Int,
        paragraph: CoreHwp.HwpParagraph
    ) {
        guard !hyphens.isEmpty else { return }
        let string = output.string as NSString
        for hyphen in hyphens where hyphen.location > bodyStart {
            guard !HwpLineAdvance.isParagraphSeparator(string.character(at: hyphen.location - 1))
            else { continue }
            let cluster = string.rangeOfComposedCharacterSequence(at: hyphen.location - 1)
            guard NSMaxRange(cluster) == hyphen.location else { continue }
            var next = hyphen.location
            while next < string.length, HwpLetterSpacing.isZeroWidthControlMarker(
                string.character(at: next), in: output, at: next
            ) {
                next += 1
            }
            let isDrawn = next < string.length
                && !Self.hidesSoftHyphen(string.character(at: next))
            output.addAttribute(
                HwpAttributedStringKey.softHyphen,
                value: lineEndHyphen(for: hyphen, paragraph: paragraph, isDrawn: isDrawn),
                range: cluster
            )
        }
    }

    /// 바로 앞의 하이픈이 "-"를 그리지 않게 하는 글자 — 빈칸·탭·줄과 문단의 끝, 줄 머리에 올 수 없는
    /// 글자. 한글 12.30 실측 (2026-12-25): 그런 하이픈도 낱말의 폭에는 "-"만큼 더해지고, 줄 머리에 올 수
    /// 없는 글자 앞에서는 "-" 없이 줄이 나뉜다.
    private static func hidesSoftHyphen(_ unit: UniChar) -> Bool {
        unit == 0x20 || unit == 0x09 || HwpLineAdvance.isParagraphSeparator(unit)
            || lineStartProhibited.contains(unit)
    }

    /// 한글에서 하이픈 뒤에 하나씩 놓아 "-"가 사라진 글자들. `'`·`"`·`/`·`-`·`*`·`¢`·여는 괄호 앞에서는
    /// "-"를 그린다.
    private static let lineStartProhibited = Set(
        ".,:;!?)]}%’”」』》〉】〕。、·‥…～′″°℃℉‰）］｝，．：；！？％＞ー々゛ぁァ♪".utf16
    )

    /// 줄 끝에 그릴 "-" — 하이픈 자신의 글자 모양과 라틴 슬롯 글꼴을 쓴다. 색·그림자·외곽선·강조점은
    /// 따르고 밑줄·취소선·음영은 붙지 않으며 자간이 없다 (한글 12.30 실측 2026-12-25).
    private func lineEndHyphen(
        for hyphen: SoftHyphen, paragraph: CoreHwp.HwpParagraph, isDrawn: Bool
    ) -> NSAttributedString {
        var attributes = attributes(
            for: resolvedShape(id: hyphen.shapeId, paragraph: paragraph), script: .english
        )
        applyTrackChangeMark(
            Self.trackChangeMark(at: hyphen.position, in: paragraph), to: &attributes
        )
        for key in Self.softHyphenDroppedKeys {
            attributes.removeValue(forKey: key)
        }
        attributes[kCTKernAttributeName as NSAttributedString.Key] = NSNumber(value: 0)
        if !isDrawn {
            attributes[HwpAttributedStringKey.hiddenSoftHyphen] = true
        }
        return NSAttributedString(string: "-", attributes: attributes)
    }

    private static let softHyphenDroppedKeys: [NSAttributedString.Key] = [
        HwpAttributedStringKey.underlineStyle,
        HwpAttributedStringKey.underlineAboveStyle,
        HwpAttributedStringKey.underlineColor,
        HwpAttributedStringKey.underlineShape,
        HwpAttributedStringKey.strikethroughStyle,
        HwpAttributedStringKey.strikethroughColor,
        HwpAttributedStringKey.strikethroughShape,
        HwpAttributedStringKey.trackInsertUnderline,
        HwpAttributedStringKey.shadeColor,
    ]
}
