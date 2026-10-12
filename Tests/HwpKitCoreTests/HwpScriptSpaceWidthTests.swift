import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    import CoreText

    /// 한글 12.30.0 build 6523의 `ExpandedHWP201XU1`·`ExpandedMSWORDU0` PDF 실측
    /// (2026-10-13, #261). 글자 크기와 뒤 빈칸의 폭을 따로 재야 슬롯 차이가 드러난다.
    final class HwpScriptSpaceWidthTests: XCTestCase {
        func testFollowingSpaceHasItsOwnMeasuredSlot() {
            let samples: [(HwpScript, String)] = [
                (.english, "א\u{05BE}\u{05F4}ب\u{061B}\u{061F}\u{0660}\u{066B}"
                    + "\u{06E5}\u{06FA}\u{0710}\u{072C}\u{0780}\u{07B1}"
                    + "\u{FB1D}\u{FB1F}\u{FB28}\u{FB2A}\u{FB4F}"
                    + "\u{FB50}\u{FBB1}\u{FBD3}\u{FD3D}\u{FD50}\u{FD8F}"
                    + "\u{FD92}\u{FDC7}\u{FDF0}\u{FDFC}\u{FE70}\u{FEFC}"),
                (.etc, "\u{05C6}\u{05EF}\u{060C}\u{061E}\u{0620}\u{063B}\u{066A}"
                    + "\u{06DE}\u{06E9}\u{06EE}\u{06F0}\u{06FF}\u{FBB2}"
                    + "\u{FD3E}\u{FD90}\u{FDC8}\u{FDFD}\u{FB1E}\u{FB29}"),
                (.symbol, "\u{072D}\u{072F}\u{07CA}\u{08A0}कঅกไΩ①□ｱ"),
            ]
            for (slot, characters) in samples {
                for scalar in characters.unicodeScalars {
                    expect(HwpSpaceWidthMetrics.fontWidthSlot(after: scalar)).to(
                        equal(slot), description: String(format: "U+%04X", scalar.value)
                    )
                }
            }
        }

        func testPresentationFormsDoNotTriggerMsWordFontSpaces() {
            // 한글 문서의 글꼴 폭 표본과 달리 MS 워드 u0의 842개 히브리·아랍 표현형 표본은
            // 모두 고정 폭이다. 일반 히브리·아랍·시리아·타나는 라틴 이웃 판정을 유지한다.
            let presentationForms = "\u{FB1D}\u{FB1E}\u{FB29}\u{FB50}\u{FBB2}\u{FE70}\u{FEFC}"
            for scalar in presentationForms.unicodeScalars {
                expect(HwpSpaceWidthMetrics.isMsWordLatinNeighbor(scalar)) == false
            }
            for scalar in "אب\u{0710}\u{0780}\u{07CA}".unicodeScalars {
                expect(HwpSpaceWidthMetrics.isMsWordLatinNeighbor(scalar)) == true
            }
        }
    }

    extension HwpTextRunBuilderTests {
        private func measuredScriptShape(useFontSpace: Bool) throws -> CoreHwp.HwpCharShape {
            try charShape(
                property: useFontSpace ? 1 << 25 : 0,
                faceRelativeSize: [50, 100, 70, 60, 90, 80, 110]
            )
        }

        func testHebrewAndArabicUseForeignGlyphsAndLatinSpaceWidths() throws {
            for useFontSpace in [false, true] {
                let shapes = [UInt32(0): try measuredScriptShape(useFontSpace: useFontSpace)]
                for character in ["א", "ب"] {
                    let text = build("a \(character) a", shapes: shapes, target: .msWord)
                    let value = try XCTUnwrap(text.attribute(
                        kCTFontAttributeName as NSAttributedString.Key, at: 2, effectiveRange: nil
                    ))
                    let reference = value as CFTypeRef
                    expect(CFGetTypeID(reference)) == CTFontGetTypeID()
                    let font = unsafeBitCast(reference, to: CTFont.self)
                    expect(CTFontGetSize(font)).to(beCloseTo(10.8, within: 0.001))
                    expect(self.spaceAdvances(in: text).last)
                        .to(beCloseTo(menloSpaceEm * 12, within: 0.01))
                }
            }
        }

        func testConsecutiveRtlSpacesInheritTheMeasuredAssignment() throws {
            let shapes = [UInt32(0): try measuredScriptShape(useFontSpace: true)]
            let samples: [(String, CGFloat)] = [
                ("א", 12), ("ب", 12), ("\u{0710}", 12), ("\u{0780}", 12),
                ("\u{07CA}", 9.6), ("\u{08A0}", 9.6),
            ]
            for (character, size) in samples {
                for count in [2, 3] {
                    let string = "a \(character)" + String(repeating: " ", count: count) + "a"
                    let advances = spaceAdvances(in: build(string, shapes: shapes))
                    expect(advances.count) == count + 1
                    for advance in advances.suffix(count) {
                        expect(advance).to(beCloseTo(menloSpaceEm * size, within: 0.01))
                    }
                }
            }
        }

        func testMsWordConsecutiveRtlSpacesKeepTheFixedWidth() throws {
            let shapes = [UInt32(0): try measuredScriptShape(useFontSpace: false)]
            for character in ["א", "ب", "\u{0710}", "\u{0780}", "\u{07CA}"] {
                let text = build("a \(character)  a", shapes: shapes, target: .msWord)
                for advance in spaceAdvances(in: text).suffix(2) {
                    expect(advance).to(beCloseTo(3, within: 0.01))
                }
            }
        }

        func testSymbolSlotChangesBothGlyphSizeAndFollowingSpaceWidth() throws {
            let shapes = [UInt32(0): try measuredScriptShape(useFontSpace: true)]
            for character in ["Ω", "ก", "ไ", "क", "অ", "□", "①", "ｱ"] {
                let text = build("a \(character) a", shapes: shapes)
                let value = try XCTUnwrap(text.attribute(
                    kCTFontAttributeName as NSAttributedString.Key, at: 2, effectiveRange: nil
                ))
                let reference = value as CFTypeRef
                expect(CFGetTypeID(reference)) == CTFontGetTypeID()
                let font = unsafeBitCast(reference, to: CTFont.self)
                expect(CTFontGetSize(font)).to(beCloseTo(9.6, within: 0.001))
                expect(self.spaceAdvances(in: text).last)
                    .to(beCloseTo(menloSpaceEm * 9.6, within: 0.01))
            }
        }

        func testArabicPresentationSpaceUsesTheFontOnlyWhenEnabled() throws {
            for useFontSpace in [false, true] {
                let shapes = [UInt32(0): try measuredScriptShape(useFontSpace: useFontSpace)]
                let text = build("a \u{FB50} a", shapes: shapes, target: .msWord)
                let expected: CGFloat = useFontSpace ? menloSpaceEm * 12 : 3
                expect(self.spaceAdvances(in: text).last).to(beCloseTo(expected, within: 0.01))
            }
        }

        func testMeasuredMarksUseTheirOwnGlyphAndSpaceSlots() throws {
            let shapes = [UInt32(0): try measuredScriptShape(useFontSpace: true)]
            let samples: [(String, CGFloat)] = [
                ("\u{0301}", 9.6), ("\u{0483}", 9.6), ("\u{0484}", 9.6),
                ("\u{0485}", 9.6), ("\u{0486}", 9.6), ("\u{0487}", 9.6),
                ("\u{0488}", 9.6), ("\u{0489}", 9.6),
                ("\u{05B0}", 10.8), ("\u{064B}", 10.8),
                ("\u{0711}", 9.6), ("\u{0730}", 9.6), ("\u{07A6}", 9.6),
                ("\u{093F}", 9.6), ("\u{0E34}", 9.6), ("\u{302E}", 9.6),
            ]
            for (mark, size) in samples {
                // 단독·라틴 부착 모두 마크 자신의 글자 크기와 빈칸 배정이다.
                for prefix in ["", "a", "a "] {
                    let string = prefix + mark + " a"
                    let text = build(string, shapes: shapes)
                    let value = try XCTUnwrap(text.attribute(
                        kCTFontAttributeName as NSAttributedString.Key,
                        at: prefix.utf16.count, effectiveRange: nil
                    ))
                    let reference = value as CFTypeRef
                    expect(CFGetTypeID(reference)) == CTFontGetTypeID()
                    let font = unsafeBitCast(reference, to: CTFont.self)
                    expect(CTFontGetSize(font)).to(beCloseTo(size, within: 0.001))
                    expect(self.spaceAdvances(in: text).last)
                        .to(beCloseTo(menloSpaceEm * size, within: 0.01), description: string)
                }
            }
        }

        func testMarkedRtlSequencesKeepLatinSpaceAssignment() throws {
            let shapes = [UInt32(0): try measuredScriptShape(useFontSpace: true)]
            for sequence in [
                "א\u{05B0}", "ب\u{064B}", "\u{0710}\u{0711}", "\u{0780}\u{07A6}",
                "א\u{0301}", "א\u{05B0}\u{0300}", "ب\u{064B}\u{0300}",
            ] {
                let text = build("a \(sequence)   a", shapes: shapes)
                for advance in spaceAdvances(in: text).suffix(3) {
                    expect(advance).to(beCloseTo(menloSpaceEm * 12, within: 0.01))
                }
            }
        }
    }
#endif
