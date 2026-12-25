@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 대응표의 규칙을 글자 종류마다 본다 — 픽스처에 드문 대리 쌍·짝 없는 대리·하이픈이 여기 있다.
final class HwpTextSourceMapTests: XCTestCase {
    private typealias Kind = HwpTextSourceMap.Segment.Kind

    private static func character(_ value: UInt16) -> HwpChar {
        HwpChar(type: .char, value: value)
    }

    private static func characters(_ text: String) -> [HwpChar] {
        text.utf16.map(character)
    }

    private static func joining(_ parts: [HwpChar]...) -> [HwpChar] {
        parts.reduce(into: []) { $0 += $1 }
    }

    private static let paragraphEnd = character(13)
    private static let definition = HwpChar(type: .extended, value: 2)
    private static let tab = HwpChar(type: .inline, value: 9)
    private static let object = HwpChar(type: .extended, value: 11)

    private func map(
        _ chars: [HwpChar]?,
        replacements: [Int: HwpControlMarkerReplacement] = [:]
    ) -> HwpTextSourceMap {
        var paragraph = HwpParagraph()
        paragraph.paraText = chars.map { HwpParaText(rawPayload: Data(), charArray: $0) }
        let builder = HwpTextRunBuilder(
            index: HwpIndex(from: HwpFile()), fontResolver: .testDeterministic
        )
        let map = HwpTextSourceMap(
            paragraph: paragraph, builder: builder, controlReplacements: replacements
        )
        let built = builder.build(paragraph: paragraph, controlReplacements: replacements)
        expect(map.outputText) == built.string
        return map
    }

    func testPlainTextMapsOneToOne() {
        let map = map(Self.characters("가나 다") + [Self.paragraphEnd])
        expect(map.segments.map(\.kind)) == [.text, .dropped]
        expect((0 ... 4).map(map.wcharOffset(forOutput:))) == [0, 1, 2, 3, 4]
        expect((0 ... 5).map(map.outputOffset(forWchar:))) == [0, 1, 2, 3, 4, 4]
        expect(map.lastCaretOffset) == 4
        // 범위 밖은 양 끝으로 붙는다.
        expect(map.wcharOffset(forOutput: -3)) == 0
        expect(map.wcharOffset(forOutput: 99)) == 4
        expect(map.outputOffset(forWchar: -3)) == 0
    }

    func testControlsAreEightWideAndSnapToTheirFront() {
        let map = map(
            Self.joining(
                Self.characters("가"), [Self.tab], Self.characters("나"), [Self.object],
                Self.characters("다"), [Self.paragraphEnd]
            )
        )
        expect(map.segments.map(\.kind)) == [
            .text, .tab, .text, .control(ordinal: 0), .text, .dropped,
        ]
        expect((0 ... 5).map(map.wcharOffset(forOutput:))) == [0, 1, 9, 10, 18, 19]
        expect(map.outputOffset(forWchar: 5)) == 1
        expect(map.outputOffset(forWchar: 13)) == 3
        expect(map.outputOffset(forWchar: 18)) == 4
        expect(map.outputRange(ofControl: 0)) == 3 ..< 4
        expect(map.outputRange(ofControl: 1)).to(beNil())
    }

    /// 각주 참조처럼 여러 글자로 나온 제어 문자는 한 덩이다.
    func testReplacedControlIsAtomic() {
        let map = map(
            Self.joining(
                Self.characters("가"), [Self.object], Self.characters("나"), [Self.paragraphEnd]
            ),
            replacements: [0: HwpControlMarkerReplacement(text: "12)")]
        )
        expect(map.outputText) == "가12)나"
        expect((0 ... 5).map(map.wcharOffset(forOutput:))) == [0, 1, 1, 1, 9, 10]
        expect(map.outputOffset(forWchar: 9)) == 4
    }

    func testSectionDefinitionsAreNotCaretSlots() {
        let map = map(
            Self.joining(
                [Self.definition, Self.definition], Self.characters("가"), [Self.paragraphEnd]
            )
        )
        expect(map.firstCaretOffset) == 16
        expect((0 ... 3).map(map.wcharOffset(forOutput:))) == [16, 16, 16, 17]
        expect(map.outputOffset(forWchar: 0)) == 2
        expect(map.outputOffset(forWchar: 16)) == 2
    }

    func testSurrogatePairIsAtomicAndLoneHalvesAreOneCharacter() {
        let pair = map(Self.characters("a😀b") + [Self.paragraphEnd])
        expect(pair.segments.map(\.kind)) == [.text, .surrogatePair, .text, .dropped]
        expect((0 ... 4).map(pair.wcharOffset(forOutput:))) == [0, 1, 1, 3, 4]
        expect(pair.outputOffset(forWchar: 2)) == 1

        // 짝 없는 상위 대리 뒤에 글자·제어 문자·상위 대리·문단 끝이 오는 네 경우.
        let high: UInt16 = 0xD83D
        for follower in [Self.character(0x61), Self.object, Self.character(high)] {
            let map = map([Self.character(high), follower, Self.paragraphEnd])
            expect(map.outputText.utf16.first) == 0xFFFD
            expect(map.wcharOffset(forOutput: 1)) == 1
        }
        let atEnd = map([Self.character(high), Self.paragraphEnd])
        expect(atEnd.outputText) == "\u{FFFD}"
        expect((0 ... 1).map(atEnd.wcharOffset(forOutput:))) == [0, 1]
        let low = map([Self.character(0xDE00), Self.character(0x61), Self.paragraphEnd])
        expect((0 ... 2).map(low.wcharOffset(forOutput:))) == [0, 1, 2]
        // 스트림 자체가 상위 대리로 끝나는 손상 입력.
        let truncated = map([Self.character(0x61), Self.character(high)])
        expect(truncated.outputText) == "a\u{FFFD}"
        expect(truncated.lastCaretOffset) == 2
    }

    /// 짝 없는 대리의 U+FFFD 뒤에 결합 문자가 오면 Swift `Character` 하나로 합쳐진다 — 글자 단위로
    /// 자르면 결합 문자까지 앞 글자의 것이 된다.
    func testLoneSurrogateBeforeCombiningMark() {
        let map = map([
            Self.character(0xD83D), Self.character(0x0301), Self.paragraphEnd,
        ])
        expect(map.outputLength) == 2
        expect((0 ... 2).map(map.wcharOffset(forOutput:))) == [0, 1, 2]
    }

    func testHiddenHyphenKeepsItsWidthInTheStream() {
        let map = map(
            Self.joining(
                Self.characters("가"), [Self.character(24)], Self.characters("나"), [Self.paragraphEnd]
            )
        )
        expect(map.outputText) == "가나"
        // 화면에서 같은 자리면 안 보이는 글자의 앞이다.
        expect((0 ... 2).map(map.wcharOffset(forOutput:))) == [0, 1, 3]
        expect((0 ... 3).map(map.outputOffset(forWchar:))) == [0, 1, 1, 2]
    }

    func testTrailingLineBreakAnchorIsTheParagraphEnd() {
        let map = map(
            Self.characters("가") + [Self.character(10), Self.paragraphEnd]
        )
        expect(map.outputText) == "가\n "
        expect(map.segments.map(\.kind)) == [.text, .anchor]
        expect((0 ... 3).map(map.wcharOffset(forOutput:))) == [0, 1, 2, 2]
        expect(map.outputOffset(forWchar: 2)) == 2
        expect(map.lastCaretOffset) == 2
    }

    /// 빈 문단의 세 형태(PARA_TEXT 없음·빈 배열·문단 끝 하나)는 캐럿 자리가 하나다.
    func testEmptyParagraphHasOneSlot() {
        for chars in [nil, [], [Self.paragraphEnd]] as [[HwpChar]?] {
            let map = map(chars)
            expect(map.outputLength) == 1
            expect(map.segments.last?.kind) == .anchor
            expect((0 ... 1).map(map.wcharOffset(forOutput:))) == [0, 0]
            expect(map.outputOffset(forWchar: 0)) == 0
            expect(map.lastCaretOffset) == 0
        }
    }
}
