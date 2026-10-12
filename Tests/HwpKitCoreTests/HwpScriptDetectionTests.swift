import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

final class HwpScriptDetectionTests: XCTestCase {
    /// 한글 12.30.0 build 6523의 PDF에서 글자 크기로 판별한 언어 항목 (#261).
    /// 2026-10-03 `so249-charclass-HWP201X-u1`·`so249-charclass-MS_WORD-u0`의
    /// 285개 표본 중 글리프 없는 ₿를 빼고 중복 Ω·Å·¹를 합친 281자다. 두 문서의
    /// 글자 크기는 전부 같고, 상대 크기 50/100/70/60/90/80/110%가 슬롯을 구별한다.
    /// 뒤 빈칸으로 판별하면 히브리·아랍 두 글자가 라틴으로 잘못 분류되므로 글자 자체를 잰다.
    func testLanguageSlotsMatchAllMeasuredHancomCharacters() {
        let samples: [(HwpScript, String)] = [
            (.english, "!\"#$%&'()*+,-./09:;<=>?@A[\\]^_`z{|}~"
                + "¡¢£¤¥¦§¨©ª«¬®¯°±²³´µ¶·¸¹º»¼½¾¿"
                + "ÀÁÂÃÄÅÆÇÈÉÊËÌÍÎÏÐÑÒÓÔÕÖ×ØÙÚÛÜÝÞß"
                + "àáâãäåæçèéêëìíîïðñòóôõö÷øùúûüýþÿĀąŁőœšžƒ‘’‚‛“”„‟"),
            (.symbol, "ΑΩάαωАяёก‐‑‒–—―‖‗†‡•‣․‥…‧‰‱′″‴‵‶‷‸‹›※‼‽‾"
                + "⁰⁴ⁿ₁₩℃℉№™⅓ⅠⅫⅰ←↑→↓↔⇒∀∂∃∈∑−∞≠≤≥⌒①⑴⒜ⓐ"
                + "─│┼▒■□▲△◆○◎●★☆☎♠♥♪、。〈〉《》「」『』【】〔〕"
                + "㈀㉠㉮㎎㎏㎝㏄！，．０：；？Ａｚ｡ｱ￥￦"),
            (.etc, "אب"),
            (.japanese, "〓あア"),
            (.korean, "ㄱㅏ가"),
            (.chinese, "中"),
        ]
        expect(samples.reduce(0) { $0 + $1.1.unicodeScalars.count }) == 281
        expect(Set(samples.flatMap { Array($0.1.unicodeScalars) }).count) == 281
        for (expected, characters) in samples {
            for scalar in characters.unicodeScalars {
                expect(HwpScript.detect(from: scalar)).to(
                    equal(expected), description: String(format: "U+%04X", scalar.value)
                )
            }
        }
    }

    /// 같은 날 별도 `so249-more-HWP201X-u1`의 `ab € cd`: €는 기호 15.96pt다.
    func testEuroSignUsesTheMeasuredSymbolSlot() throws {
        let euro = try XCTUnwrap("€".unicodeScalars.first)
        expect(HwpScript.detect(from: euro)) == .symbol
    }
}
