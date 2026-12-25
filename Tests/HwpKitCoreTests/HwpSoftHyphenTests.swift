import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    import CoreText

    /// 하이픈(제어 문자 24, HWPX `<hp:hypen/>`)의 줄 나눔과 줄 끝 "-".
    ///
    /// 기대값의 줄 나눔은 한글 12.30.0에서 줄 폭을 바꿔 가며 잰 것이다 (2026-12-25, Menlo 10pt에서 줄
    /// 캐시 없이). 여기서는 같은 글꼴의 12pt라 폭을 글자 수로 적는다: 라틴 글자와 "-"는 `cell`, 빈칸은
    /// 6pt다.
    extension HwpTextRunBuilderTests {
        enum HyphenAlignment: UInt32 {
            case justify = 0
            case left = 1
            case right = 2
            case center = 3
        }

        /// Menlo 12pt 라틴 글자와 "-"의 전진량.
        var cell: CGFloat {
            CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(
                string: "a",
                attributes: [kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName(
                    "Menlo-Regular" as CFString, 12, nil
                )]
            )), nil, nil, nil))
        }

        /// `~`를 하이픈으로 읽은 조판 문자열.
        func hyphenated(
            _ text: String, alignment: HyphenAlignment = .left, spacing: Int8 = 0
        ) throws -> NSAttributedString {
            let shape = try charShape(faceSpacing: Array(repeating: spacing, count: 7))
            let documentIndex = HwpIndex(
                charShapes: [0: shape],
                paraShapes: [0: CoreHwp.HwpParaShape(
                    property1: alignment.rawValue << 2, marginLeft: 0, tabDefId: 0
                )],
                borderFills: [:], tabDefs: [:], styles: [:], bullets: [:], numberings: [:],
                binData: [:], faceNamesKorean: [:], faceNamesEnglish: [:], faceNamesChinese: [:],
                faceNamesJapanese: [:], faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
            return HwpTextRunBuilder(index: documentIndex, fontResolver: .testDeterministic).build(
                paragraph: paragraph(
                    text: text.replacingOccurrences(of: "~", with: "\u{18}"), runs: [(0, 0)]
                )
            )
        }

        func hyphenLines(_ attributed: NSAttributedString, width: CGFloat) -> [HwpDrawnLine] {
            HwpDrawnTextLayout.lines(
                attributedString: attributed, origin: .zero, lineWidth: width
            )
        }

        /// 줄마다 그려진 글자 — 줄 끝에 그린 "-"는 `-`로 붙고, 줄 끝 빈칸은 뺀다.
        func drawnTexts(_ attributed: NSAttributedString, width: CGFloat) -> [String] {
            hyphenLines(attributed, width: width).map { line in
                let text = (attributed.string as NSString).substring(with: line.stringRange)
                let hasHyphen = CTLineGetStringRange(line.line).length > line.stringRange.length
                return text.trimmingCharacters(in: .whitespacesAndNewlines) + (hasHyphen ? "-" : "")
            }
        }

        /// 줄에 그려지는 글리프의 x (줄 시작 기준, "-" 포함).
        private func glyphOrigins(in line: HwpDrawnLine) -> [CGFloat] {
            (CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []).flatMap { run in
                var positions = [CGPoint](repeating: .zero, count: CTRunGetGlyphCount(run))
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                return positions.map(\.x)
            }
        }

        /// 글자 `cells`개와 빈칸 `spaces`개가 드는 폭. 경계의 반올림에 걸리지 않게 조금 넓다.
        func fitting(_ cells: Int, spaces: Int = 0) -> CGFloat {
            CGFloat(cells) * cell + CGFloat(spaces) * 6 + 0.2
        }

        // MARK: - 줄 나눔

        func testLineBreaksAtTheHyphenAndDrawsTheDash() throws {
            let text = try hyphenated("aaaa~bbbb")
            expect(text.string) == "aaaabbbb"
            expect(self.drawnTexts(text, width: self.fitting(5))) == ["aaaa-", "bbbb"]
        }

        func testWordWithAHyphenNeedsRoomForTheDash() throws {
            // "-"를 그리지 않는 줄도 하이픈을 지났으면 "-"만큼 폭이 더 있어야 한다.
            let text = try hyphenated("aabbcc~dd")
            expect(self.drawnTexts(text, width: self.fitting(8))) == ["aabbcc-", "dd"]
            expect(self.drawnTexts(text, width: self.fitting(9))) == ["aabbccdd"]
        }

        func testSeveralHyphensShareOneDash() throws {
            let text = try hyphenated("aa~bb~~cc")
            expect(self.drawnTexts(text, width: self.fitting(3))) == ["aa-", "bb-", "cc"]
            expect(self.drawnTexts(text, width: self.fitting(5))) == ["aabb-", "cc"]
            expect(self.drawnTexts(text, width: self.fitting(7))) == ["aabbcc"]
        }

        func testNextWordFillsTheLineUpToItsHyphen() throws {
            // CoreText가 낱말 앞에서 끝낸 줄을 하이픈까지 늘린다.
            let text = try hyphenated("xx aaaa~bbbb")
            expect(self.drawnTexts(text, width: self.fitting(6, spaces: 1))) == ["xx", "aaaa-", "bbbb"]
            expect(self.drawnTexts(text, width: self.fitting(7, spaces: 1))) == ["xx aaaa-", "bbbb"]
            expect(self.drawnTexts(text, width: self.fitting(11, spaces: 1))) == ["xx aaaabbbb"]
        }

        func testSpaceEndsTheReachOfTheHyphen() throws {
            // 빈칸을 지나면 "-"의 폭이 사라진다.
            let text = try hyphenated("aa~bb cccc")
            expect(self.drawnTexts(text, width: self.fitting(8, spaces: 1))) == ["aabb cccc"]
        }

        func testDashThatDoesNotFitStaysOnTheNextLine() throws {
            // "-"가 들지 않으면 "-" 없이 나누고, 다음 줄의 첫 낱말이 그 폭을 진다.
            let text = try hyphenated("aaaa~bbbb")
            expect(self.drawnTexts(text, width: self.fitting(4))) == ["aaaa", "bbb", "b"]
        }

        func testHangulSyllablesKeepRoomForTheDash() throws {
            let text = try hyphenated("그노도~로모보소")
            let syllable = CGFloat(CTLineGetTypographicBounds(
                CTLineCreateWithAttributedString(try hyphenated("그")), nil, nil, nil
            ))
            // 다섯 음절은 "-" 폭까지 있어야 든다. 모자라면 하이픈에서 나눈다.
            expect(self.drawnTexts(text, width: syllable * 3 + self.cell + 0.2))
                == ["그노도-", "로모보", "소"]
            expect(self.drawnTexts(text, width: syllable * 5 + self.cell - 0.2).first) == "그노도로"
            expect(self.drawnTexts(text, width: syllable * 5 + self.cell + 0.2).first) == "그노도로모"
        }

        func testDashRoomReachesTheHangulAfterALatinWord() throws {
            // 낱말은 빈칸까지다 — 라틴 낱말에 바로 붙은 한글에도 "-"의 폭이 더해진다.
            let text = try hyphenated("aa~bb가나")
            let syllable = CGFloat(CTLineGetTypographicBounds(
                CTLineCreateWithAttributedString(try hyphenated("가")), nil, nil, nil
            ))
            let word = cell * 4 + syllable
            expect(self.drawnTexts(text, width: word + 0.2)) == ["aabb", "가나"]
            expect(self.drawnTexts(text, width: word + self.cell + 0.2)) == ["aabb가", "나"]
        }

        func testHyphenBeforeASpaceOnlyWidensTheWord() throws {
            let text = try hyphenated("xx aa~ bb")
            expect(self.drawnTexts(text, width: self.fitting(4, spaces: 1))) == ["xx", "aa bb"]
            expect(self.drawnTexts(text, width: self.fitting(5, spaces: 1))) == ["xx aa", "bb"]
        }

        func testHyphenAtTheEndOfTheParagraphOrLineDrawsNothing() throws {
            expect(try self.drawnTexts(self.hyphenated("aa~"), width: self.fitting(3))) == ["aa"]
            expect(try self.drawnTexts(self.hyphenated("aa~\u{0A}bb"), width: self.fitting(3)))
                == ["aa", "bb"]
            expect(try self.drawnTexts(self.hyphenated("~aa"), width: self.fitting(3))) == ["aa"]
        }

        func testHyphenBeforeAPeriodBreaksWithoutTheDash() throws {
            let text = try hyphenated("xx aa~.bb")
            expect(self.drawnTexts(text, width: self.fitting(6, spaces: 1))) == ["xx aa", ".bb"]
            // 여는 괄호 앞에서는 그린다.
            let bracket = try hyphenated("xx aa~(bb")
            expect(self.drawnTexts(bracket, width: self.fitting(6, spaces: 1))) == ["xx aa-", "(bb"]
        }

        // MARK: - 정렬과 자간

        func testDashSitsAtTheLineEndForEveryAlignment() throws {
            let width = fitting(8, spaces: 1)
            let content = 6 * cell + 6
            let expected: [(HyphenAlignment, CGFloat, CGFloat)] = [
                (.left, 0, content),
                (.right, width - content, width),
                (.center, (width - content) / 2, (width + content) / 2),
                (.justify, 0, width),
            ]
            for (alignment, start, end) in expected {
                let text = try hyphenated("xx aaa~bbbbbbbb", alignment: alignment)
                expect(self.drawnTexts(text, width: width).first) == "xx aaa-"
                let line = try XCTUnwrap(hyphenLines(text, width: width).first)
                let advance = CGFloat(CTLineGetTypographicBounds(line.line, nil, nil, nil))
                expect(line.baselineOrigin.x).to(beCloseTo(start, within: 0.05))
                expect(line.baselineOrigin.x + advance).to(beCloseTo(end, within: 0.05))
            }
        }

        func testJustifiedLineWithoutSpacesSpreadsTheLettersButNotTheDash() throws {
            let width = fitting(6)
            let text = try hyphenated("aaaa~bbbbbb", alignment: .justify)
            expect(self.drawnTexts(text, width: width).first) == "aaaa-"
            let line = try XCTUnwrap(hyphenLines(text, width: width).first)
            let origins = glyphOrigins(in: line)
            expect(origins.count) == 5
            let gaps = zip(origins.dropFirst(), origins).map { $0 - $1 }
            let spread = (width - 5 * cell) / 3
            for gap in gaps.prefix(3) {
                expect(gap).to(beCloseTo(cell + spread, within: 0.05))
            }
            expect(gaps[3]).to(beCloseTo(cell, within: 0.05))
        }

        func testDashFollowsTheLastLetterWithoutItsSpacing() throws {
            // 드는지는 앞 글자의 자간까지 넣어 정하고, 그릴 때는 앞 글자도 "-"도 자간이 없다.
            for spacing in [Int8(20), -20] {
                let ratio = CGFloat(spacing) / 100
                let text = try hyphenated("aa~bbbb", spacing: spacing)
                let needed = cell * (3 + 2 * ratio)
                expect(self.drawnTexts(text, width: needed + 0.2).first) == "aa-"
                expect(self.drawnTexts(text, width: needed - 0.2).first) != "aa-"
                let line = try XCTUnwrap(hyphenLines(text, width: needed + 0.2).first)
                expect(CGFloat(CTLineGetTypographicBounds(line.line, nil, nil, nil)))
                    .to(beCloseTo(min(cell * (3 + ratio), needed + 0.2), within: 0.05))
            }
        }

        // MARK: - 표식과 글자 모양

        func testDashUsesTheShapeOfTheHyphenWithoutItsLines() throws {
            // 밑줄 + 취소선 + 진하게인 하이픈 — "-"는 진하게만 따른다.
            let decorated = try charShape(property: 1 << 1 | 1 << 2 | 1 << 18)
            let result = try builder(shapes: [0: charShape(), 1: decorated]).build(
                paragraph: paragraph(text: "aa\u{18}bb", runs: [(0, 0), (2, 1), (3, 0)])
            )
            expect(result.string) == "aabb"
            let dash = try XCTUnwrap(result.attribute(
                HwpAttributedStringKey.softHyphen, at: 1, effectiveRange: nil
            ) as? NSAttributedString)
            expect(dash.string) == "-"
            let attributes = dash.attributes(at: 0, effectiveRange: nil)
            expect(attributes[HwpAttributedStringKey.underlineStyle]).to(beNil())
            expect(attributes[HwpAttributedStringKey.strikethroughStyle]).to(beNil())
            let font = try XCTUnwrap(fontRanges(in: dash).first?.font)
            let plain = try XCTUnwrap(fontRanges(in: result).first?.font)
            expect(CTFontCopyPostScriptName(font)) != CTFontCopyPostScriptName(plain)
            // 표식은 하이픈 바로 앞 글자에만 있다.
            for index in [0, 2, 3] {
                expect(result.attribute(
                    HwpAttributedStringKey.softHyphen, at: index, effectiveRange: nil
                )).to(beNil())
            }
        }

        // MARK: - 측정·조각·선택

        func testMeasurementAndRenderSeeTheSameLines() throws {
            let source = "aa~bbb cc~dd~ee f ggg~hhhh, i~ jj~kk~llll mm 그노~도로 모보~소오조 nn~"
            for alignment in [HyphenAlignment.justify, .left, .right, .center] {
                let text = try hyphenated(source, alignment: alignment)
                for cells in 1 ... 24 {
                    let width = fitting(cells)
                    let measured = HwpParagraphLayout().layout(
                        attributedString: text, paraShape: CoreHwp.HwpParaShape(), columnWidth: width
                    )
                    let drawn = hyphenLines(text, width: width).map(\.stringRange)
                    expect(measured.lines.map(\.attributedRange)) == drawn
                    // 줄이 문자열을 빈틈없이 덮는다.
                    expect(drawn.reduce(0) { $0 == $1.location ? NSMaxRange($1) : -1 }) == text.length
                }
            }
        }

        func testContinuedFragmentKeepsTheDashAtItsEnd() throws {
            // 쪽·단이 하이픈에서 갈리면 앞 조각의 마지막 줄에도 "-"가 있다.
            let text = try hyphenated("aaaa~bbbb")
            let fragment = NSMutableAttributedString(
                attributedString: text.attributedSubstring(from: NSRange(location: 0, length: 4))
            )
            expect(self.drawnTexts(fragment, width: self.fitting(5))) == ["aaaa"]
            fragment.addAttribute(
                HwpAttributedStringKey.continuedParagraphFragment, value: true,
                range: NSRange(location: 0, length: 4)
            )
            expect(self.drawnTexts(fragment, width: self.fitting(5))) == ["aaaa-"]
        }

        func testClickingTheDashStaysInsideTheLine() throws {
            // "-"는 문자열에 없는 글자다 — 그 위를 눌러도 줄의 끝이고 다음 줄로 넘어가지 않는다.
            let text = try hyphenated("aaaa~bbbb")
            let geometry = HwpSelectionGeometry(document: .empty)
            let line = try XCTUnwrap(hyphenLines(text, width: fitting(5)).first)
            for column in [CGFloat(4.2), 4.9, 6] {
                expect(geometry.characterOffset(in: line, atX: column * self.cell)) == 4
            }
            expect(geometry.characterOffset(in: line, atX: 2.1 * self.cell)) == 2
            let caret = HwpSelectionGeometry.caretRect(in: line, offset: 4)
            expect(caret.minX).to(beCloseTo(4 * cell, within: 0.05))
        }
    }
#endif
