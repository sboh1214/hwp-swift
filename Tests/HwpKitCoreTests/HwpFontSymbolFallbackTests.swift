import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    import CoreText

    final class HwpFontSymbolFallbackTests: XCTestCase {
        func testNooriSymbolFallbackDoesNotChangeTheKoreanFont() {
            let map = HwpFontMap.default
            expect(map.candidates(forFaceName: "한양신명조", script: .symbol).first) == "HCR Batang"
            expect(map.candidates(forFaceName: "한양신명조", script: .korean).first) == "AppleMyungjo"
            expect(map.candidates(forFaceName: "#한양 신명조", script: .symbol).first) == "HCR Batang"
            expect(map.candidates(forFaceName: "휴먼명조", script: .symbol).first) == "AppleMyungjo"
        }

        func testCallerFontMapKeepsItsSymbolChoice() throws {
            let map = HwpFontMap(entries: ["한양신명조": ["Menlo"]])
            expect(map.candidates(forFaceName: "한양신명조", script: .symbol)) == ["Menlo"]
            try XCTSkipIf(originalIsRegistered, "원본 폰트가 있으면 호출자 대체 목록보다 우선")
            let resolver = HwpFontResolver(fontMap: map, usesInstalledHancomFonts: false)
            let font = resolver.resolve(faceName: "한양신명조", script: .symbol, size: 15)
            expect(CTFontCopyFamilyName(font) as String) == "Menlo"
        }

        func testInstalledOriginalStillPrecedesSymbolFallbacks() {
            let map = HwpFontMap(entries: ["Menlo": ["HCR Batang", "AppleMyungjo"]])
            let resolver = HwpFontResolver(fontMap: map, usesInstalledHancomFonts: false)
            let font = resolver.resolve(faceName: "Menlo", script: .symbol, size: 15)
            expect(CTFontCopyFamilyName(font) as String) == "Menlo"
        }

        func testLegacyBatangOverrideKeepsOtherSlotsAndCallerMaps() {
            let map = HwpFontMap.default
            expect(map.candidates(forFaceName: "바탕", script: .symbol).prefix(3).map { $0 })
                == ["Batang", "한컴바탕", "HCR Batang"]
            expect(map.candidates(forFaceName: "바탕", script: .korean)) == ["Batang", "AppleMyungjo"]
            expect(map.candidates(forFaceName: "바탕체", script: .symbol).first) == "BatangChe"
            let custom = HwpFontMap(entries: ["바탕": ["Menlo"]])
            expect(custom.candidates(forFaceName: "바탕", script: .symbol)) == ["Menlo"]
        }

        /// legacy 각주에서 실측한 전각 기호는 9pt 한컴바탕 (장평 적용 전 진행 폭 9pt).
        func testLegacyBatangSymbolsUseTheMeasuredFontWithHancomOptIn() throws {
            try XCTSkipUnless(HwpInstalledHancomFonts.isEnabled, "한컴 번들 실측은 opt-in 환경에서만 검증")
            try XCTSkipIf(batangIsRegistered, "원본 바탕이 있으면 대체 대상이 아님")
            try XCTSkipUnless(
                HwpInstalledHancomFonts.descriptor(forFaceName: "한컴바탕") != nil,
                "한컴오피스 번들이 있는 환경에서 실측 대체 폰트를 검증"
            )
            let resolver = HwpFontResolver(usesInstalledHancomFonts: true)
            let font = resolver.resolve(faceName: "바탕", script: .symbol, size: 9)
            expect(CTFontCopyPostScriptName(font) as String) == "Haansoft-Batang"
            let characters: [UniChar] = [0x300C, 0x300D, 0x2460, 0x2160]
            for var character in characters {
                var glyph = CGGlyph()
                expect(CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)) == true
                let width = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
                expect(width).to(beCloseTo(9, within: 0.01))
            }
        }

        func testLegacyBatangSymbolsKeepTheNonOptInFallback() throws {
            try XCTSkipIf(batangIsRegistered, "원본 바탕이 있으면 대체 대상이 아님")
            let families = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
            try XCTSkipUnless(families.contains("HCR Batang"), "함초롬바탕이 설치된 환경에서 대체를 검증")
            try XCTSkipIf(isRegistered("한컴바탕"), "시스템 등록 한컴바탕은 번들 opt-in과 무관")
            let resolver = HwpFontResolver(usesInstalledHancomFonts: false)
            let font = resolver.resolve(faceName: "바탕", script: .symbol, size: 9)
            expect(CTFontCopyPostScriptName(font) as String) == "HCRBatang"
        }

        /// noori의 □ 네 개: 한글 PDF에서 15pt HCRBatang, 잉크 약 11.6 × 11.4pt.
        /// 일반 명조 대체(AppleMyungjo)의 6.8 × 6.7pt로 작아지는 회귀를 직접 잡는다.
        func testNooriSquareKeepsTheMeasuredInkSizeWhenFontIsAvailable() throws {
            let families = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
            try XCTSkipUnless(families.contains("HCR Batang"), "함초롬바탕이 설치된 환경에서 실측 폰트를 검증")
            try XCTSkipIf(originalIsRegistered, "원본 폰트가 있으면 대체 대상이 아님")
            let resolver = HwpFontResolver(usesInstalledHancomFonts: false)
            let font = resolver.resolve(faceName: "한양신명조", script: .symbol, size: 15)
            expect(CTFontCopyPostScriptName(font) as String) == "HCRBatang"
            var character: UniChar = 0x25A1
            var glyph = CGGlyph()
            expect(CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)) == true
            let bounds = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1)
            expect(bounds.width).to(beCloseTo(11.6, within: 0.15))
            expect(bounds.height).to(beCloseTo(11.4, within: 0.15))
        }

        private var originalIsRegistered: Bool {
            isRegistered("한양신명조")
        }

        private var batangIsRegistered: Bool {
            isRegistered("바탕") || isRegistered("Batang")
        }

        private func isRegistered(_ name: String) -> Bool {
            let families = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
            let names = CTFontManagerCopyAvailablePostScriptNames() as? [String] ?? []
            return (families + names).contains(name)
        }
    }
#endif
