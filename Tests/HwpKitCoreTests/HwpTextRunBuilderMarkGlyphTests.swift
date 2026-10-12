import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    import CoreText

    /// 속성에 담긴 크기만 검사하면 CoreText가 합성한 á의 실제 라틴 크기를 놓친다 (#261).
    /// 한글 PDF는 a(라틴) + acute(기호)를 서로 다른 크기로 그리므로 CTLine의 실제 run을 잰다.
    extension HwpTextRunBuilderTests {
        private func shapedGlyphs(
            in text: NSAttributedString
        ) -> [Int: (font: CTFont, glyph: CGGlyph)] {
            let line = CTLineCreateWithAttributedString(text)
            var result: [Int: (font: CTFont, glyph: CGGlyph)] = [:]
            for value in CTLineGetGlyphRuns(line) as NSArray {
                let reference = value as CFTypeRef
                guard CFGetTypeID(reference) == CTRunGetTypeID() else { continue }
                let run = unsafeBitCast(reference, to: CTRun.self)
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let fontValue = attributes[kCTFontAttributeName],
                      CFGetTypeID(fontValue as CFTypeRef) == CTFontGetTypeID()
                else { continue }
                let font = unsafeBitCast(fontValue as CFTypeRef, to: CTFont.self)
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var indices = [CFIndex](repeating: 0, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
                CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
                for (index, glyph) in zip(indices, glyphs) {
                    result[index] = (font, glyph)
                }
            }
            return result
        }

        private func markGlyphShape() throws -> CoreHwp.HwpCharShape {
            try charShape(faceRelativeSize: [50, 100, 70, 60, 90, 80, 110])
        }

        func testLatinAcuteKeepsItsSymbolFontInShapedGlyphs() throws {
            let text = builder(shapes: [0: try markGlyphShape()])
                .build(paragraph: paragraph(text: "a\u{0301} a", runs: [(0, 0)]))
            let glyphs = shapedGlyphs(in: text)
            let base = try XCTUnwrap(glyphs[0])
            let mark = try XCTUnwrap(glyphs[1])
            expect(CTFontGetSize(base.font)).to(beCloseTo(12, within: 0.001))
            expect(CTFontGetSize(mark.font)).to(beCloseTo(9.6, within: 0.001))
            expect(mark.glyph) != 0
            expect(Array(text.string.utf16)) == Array("a\u{0301} a".utf16)
        }

        func testAcuteAfterNonLatinBasesKeepsItsSelectedSymbolFont() throws {
            let textBuilder = builder(shapes: [0: try markGlyphShape()])
            for base in ["가", "中", "א"] {
                let text = textBuilder.build(paragraph: paragraph(
                    text: base + "\u{0301}\u{0300} a", runs: [(0, 0)]
                ))
                let glyphs = shapedGlyphs(in: text)
                for index in [1, 2] {
                    let mark = try XCTUnwrap(glyphs[index])
                    expect(CTFontGetSize(mark.font))
                        .to(beCloseTo(9.6, within: 0.001), description: base)
                    expect(mark.glyph) != 0
                }
            }
        }

        func testComplexClustersAndInvisibleControlsKeepCoreTextShaping() throws {
            let textBuilder = builder(shapes: [0: try markGlyphShape()])
            for string in [
                "א\u{05B0}", "ب\u{064B}", "क\u{093F}", "ก\u{0E34}", "a\u{034F}",
                "👨\u{200D}👩", "\u{2764}\u{FE0F}",
            ] {
                let text = textBuilder.build(paragraph: paragraph(text: string, runs: [(0, 0)]))
                for index in 0 ..< text.length {
                    expect(text.attribute(
                        kCTGlyphInfoAttributeName as NSAttributedString.Key,
                        at: index, effectiveRange: nil
                    )).to(beNil(), description: string)
                }
            }
        }

        func testSameFontAcrossSlotsDoesNotForceSeparateGlyphs() throws {
            let text = builder(shapes: [0: try charShape()])
                .build(paragraph: paragraph(text: "a\u{0301}", runs: [(0, 0)]))
            expect(text.attribute(
                kCTGlyphInfoAttributeName as NSAttributedString.Key, at: 1, effectiveRange: nil
            )).to(beNil())
        }

        func testAbsentDirectMarkGlyphKeepsTheFallbackPath() throws {
            let font = CTFontCreateWithName("Menlo-Regular" as CFString, 16, nil)
            var character: UniChar = 0x093F
            var glyph = CGGlyph()
            expect(CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)) == false
            let mark = NSAttributedString(string: "\u{093F}", attributes: [
                kCTFontAttributeName as NSAttributedString.Key: font,
            ])
            let textBuilder = builder(shapes: [0: try charShape()])
            let result = textBuilder.preservingMarkGlyphs(
                in: mark, preceding: HwpTextRunBuilder.MarkGlyphBase(shapeId: 0, script: .english),
                paragraph: paragraph(text: "a\u{093F}", runs: [(0, 0)])
            )
            expect(result.attribute(
                kCTGlyphInfoAttributeName as NSAttributedString.Key, at: 0, effectiveRange: nil
            )).to(beNil())
        }

        func testLongMixedMarkSequenceKeepsTheOriginalBaseContext() throws {
            let textBuilder = builder(shapes: [0: try markGlyphShape()])
            let string = "א" + String(repeating: "\u{0301}\u{05B0}", count: 1000)
            let text = textBuilder.build(paragraph: paragraph(text: string, runs: [(0, 0)]))
            let key = kCTGlyphInfoAttributeName as NSAttributedString.Key
            expect(text.length) == 2001
            // 1,000번 슬롯이 왕복해도 기본 글자는 히브리다. 마지막 acute만 다른 슬롯이고
            // sheva는 기본 글자와 같은 외국어 슬롯이므로 CoreText 결합을 유지한다.
            expect(text.attribute(key, at: 1999, effectiveRange: nil)).toNot(beNil())
            expect(text.attribute(key, at: 2000, effectiveRange: nil)).to(beNil())
        }
    }
#endif
