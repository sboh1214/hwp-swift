import CoreGraphics
@testable import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 구역·단 정의 표식 줄과 단보다 넓은 개체 줄을 합친 줄(`HwpLineBreaker.joiningControlOnlyLines`)의 자리와
    /// 담는 것. 한글 12.30 미리보기 실측(2026-12-25): 줄보다 넓은 개체는 정렬과 무관하게 줄머리(첫 줄
    /// 들여쓰기) 자리에서 시작해 오른쪽으로 넘치고, 뒤 글은 다음 줄에서 새로 조판된다.
    extension HwpTextRunBuilderTests {
        private enum ObjectLineAlignment: UInt32, CaseIterable {
            case both = 0, left, right, center
        }

        /// 구역·단 정의 표식 `markers`개, 다른 컨트롤 `controls`, 폭 `objectWidth` HWPUNIT의 글자처럼 취급
        /// 개체, `suffix`를 이은 문단. 글꼴은 Menlo 12pt다.
        private func objectParagraph(
            objectWidth: UInt32, suffix: String = "", markers: Int = 2,
            controls: [CoreHwp.WCHAR] = [],
            alignment: ObjectLineAlignment = .both, indent: Int32 = 0, spacing: Int8 = 0,
            prefix: String = "", tabDef: CoreHwp.HwpTabDef? = nil
        ) throws -> NSAttributedString {
            var paragraph = CoreHwp.HwpParagraph()
            var text = CoreHwp.HwpParaText()
            func chars(_ type: CoreHwp.HwpCharType, _ values: [CoreHwp.WCHAR]) -> [CoreHwp.HwpChar] {
                values.map { CoreHwp.HwpChar(type: type, value: $0) }
            }
            text.charArray = chars(.char, Array(prefix.utf16))
                + chars(.extended, Array(repeating: 2, count: markers) + controls + [11])
                + chars(.char, Array(suffix.utf16) + [13])
            paragraph.paraText = text
            paragraph.ctrlHeaderArray = Array(
                repeating: .column(HwpSynthetic.column(count: 1, spacing: 0)), count: markers
            ) + controls.map { _ in HwpSynthetic.bookmarkControl("표식") } + [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: objectWidth, height: 3000)),
            ]
            let index = HwpIndex(
                charShapes: [0: try charShape(
                    faceSpacing: Array(repeating: spacing, count: 7)
                )],
                paraShapes: [0: CoreHwp.HwpParaShape(
                    property1: alignment.rawValue << 2, marginLeft: 0, indent: indent, tabDefId: 0
                )],
                borderFills: [:], tabDefs: tabDef.map { [0: $0] } ?? [:], styles: [:], bullets: [:], numberings: [:],
                binData: [:], faceNamesKorean: [:], faceNamesEnglish: [:], faceNamesChinese: [:],
                faceNamesJapanese: [:], faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
            return HwpTextRunBuilder(index: index, fontResolver: .testDeterministic)
                .build(paragraph: paragraph)
        }

        /// 줄마다 (글자 범위, 왼쪽 자리) — 측정과 렌더가 같은 줄을 내는지도 함께 본다.
        private func drawnLines(
            _ attributed: NSAttributedString, width: CGFloat = 400
        ) -> [(range: NSRange, originX: CGFloat)] {
            let drawn = HwpDrawnTextLayout.lines(
                attributedString: attributed, origin: .zero, lineWidth: width
            )
            let measured = HwpParagraphLayout().layout(
                attributedString: attributed,
                paraShape: CoreHwp.HwpParaShape(property1: 0, marginLeft: 0, tabDefId: 0),
                columnWidth: width
            )
            expect(measured.lines.count) == drawn.count
            // 개체를 놓는 자리는 측정 줄의 것이다.
            for (line, drawn) in zip(measured.lines, drawn) {
                expect(line.origin.x).to(beCloseTo(drawn.baselineOrigin.x, within: 0.01))
            }
            return drawn.map {
                let range = $0.stringRange
                return (NSRange(location: range.location, length: range.length), $0.baselineOrigin.x)
            }
        }

        func testJoinedLineOverwideObjectStartsAtTheLineHeadForEveryAlignment() throws {
            // 41000은 한 줄 허용(6%) 안쪽, 43000은 바깥이다.
            for alignment in ObjectLineAlignment.allCases {
                for (width, indent, head) in [
                    (UInt32(41000), Int32(0), CGFloat(0)), (43000, 0, 0), (43000, 4000, 20),
                ] {
                    let lines = drawnLines(try objectParagraph(
                        objectWidth: width, alignment: alignment, indent: indent
                    ))
                    expect(lines.count) == 1
                    expect(lines.first?.originX).to(
                        beCloseTo(head, within: 0.01),
                        description: "\(alignment) \(width) \(indent)"
                    )
                }
            }
        }

        /// 줄에 드는 개체는 뒤 글자가 붙어 함께 넘쳐도 정렬을 따른다 (PR 리뷰) — 표식이 없을 때와 같은 자리다.
        func testJoinedLineObjectThatFitsFollowsTheAlignment() throws {
            // 첫 줄 폭은 400pt − 들여쓰기, 개체는 거기서 5pt 모자란다. 12pt 글자 하나는 7.2pt다.
            for (indent, head) in [(Int32(0), CGFloat(0)), (4000, 20)] {
                for (alignment, slack) in [
                    (ObjectLineAlignment.both, CGFloat(0)), (.left, 0), (.right, 5), (.center, 2.5),
                ] {
                    for suffix in ["", "가", ".", ")", "\u{A0}", ". 다음 글"] {
                        for markers in [0, 1, 2] {
                            let lines = drawnLines(try objectParagraph(
                                objectWidth: UInt32((395 - head) * 100), suffix: suffix,
                                markers: markers, alignment: alignment, indent: indent
                            ))
                            let label = "\(alignment) '\(suffix)' 표식 \(markers) 들여쓰기 \(head)"
                            expect(lines.first?.range.length).to(equal(markers + 1), description: label)
                            expect(lines.first?.originX).to(
                                beCloseTo(head + slack, within: 0.01), description: label
                            )
                        }
                    }
                }
            }
        }

        /// 구역·단 정의가 아닌 컨트롤은 폭이 없어도 제 줄을 남기고 개체는 다음 줄에 놓인다 — 한글 12.30 미리보기
        /// 실측 (2026-12-25): 링크 시작·머리말·쪽 감추기·책갈피. 정의 뒤에 섞여도 그렇다.
        func testOtherControlsBeforeTheObjectKeepTheirOwnLine() throws {
            for (markers, control) in [(2, 3), (2, 16), (2, 21), (2, 22), (0, 22)] {
                let lines = drawnLines(try objectParagraph(
                    objectWidth: 43000, markers: markers, controls: [CoreHwp.WCHAR(control)]
                ))
                expect(lines.map(\.range)).to(equal([
                    NSRange(location: 0, length: markers + 1),
                    NSRange(location: markers + 1, length: 1),
                ]), description: "정의 \(markers), 코드 \(control)")
            }
        }

        /// 첫 줄 들여쓰기 때문에만 넘치는 개체 뒤의 글은 다음 줄로 간다 — 합친 줄에 딸려 단 밖에
        /// 그려지지 않는다.
        func testJoinedLineTextAfterTheObjectIsBrokenAgain() throws {
            // 첫 줄 폭 350pt, 이어지는 줄 400pt, 개체 370pt
            let attributed = try objectParagraph(
                objectWidth: 37000, suffix: "abcd " + String(repeating: "efgh ", count: 30),
                alignment: .left, indent: 10000
            )
            let lines = drawnLines(attributed)
            expect(lines.first?.range) == NSRange(location: 0, length: 3)
            expect(lines.first?.originX).to(beCloseTo(50, within: 0.01))
            // 나머지는 개체 없이 새로 조판한 것과 같다 — 한 줄에 55자(글자 7.22pt)까지 든다.
            let next = try XCTUnwrap(lines.dropFirst().first)
            expect(next.range.location) == 3
            expect(next.range.length) > 40
            expect(next.originX).to(beCloseTo(0, within: 0.01))
            // 빠지거나 겹치는 글자가 없다.
            expect(lines.last.map { $0.range.location + $0.range.length }) == attributed.length
            for (line, following) in zip(lines, lines.dropFirst()) {
                expect(following.range.location) == line.range.location + line.range.length
            }
        }

        /// 개체 뒤 공백과 줄 나눔은 그 줄에 매달린다 — 빈 줄을 더 만들지 않는다.
        func testJoinedLineTrailingSpacesAndLineBreaksStayOnTheObjectLine() throws {
            for (objectWidth, indent) in [(UInt32(43000), Int32(0)), (37000, 10000)] {
                let spaced = drawnLines(try objectParagraph(
                    objectWidth: objectWidth, suffix: "  ", alignment: .left, indent: indent
                ))
                expect(spaced.map(\.range)) == [NSRange(location: 0, length: 5)]
                let broken = drawnLines(try objectParagraph(
                    objectWidth: objectWidth, suffix: "\u{0A}abcd", alignment: .left,
                    indent: indent
                ))
                expect(broken.map(\.range.location)).to(equal([0, 4]))
            }
        }

        /// 줄에 드는 개체 뒤로 글이 이어진 보통 줄은 표식이 앞서도 줄 끝 자간 규칙(#260)을 받는다 — 표식이
        /// 없는 같은 문단과 같은 자리에서 나뉜다.
        func testJoinedLineOrdinaryLineKeepsTheLineEndSpacingRule() throws {
            let suffix = String(repeating: "aaaaa ", count: 30)
            for width in stride(from: UInt32(3000), through: 4500, by: 50) {
                let marked = drawnLines(try objectParagraph(
                    objectWidth: width, suffix: suffix, alignment: .left, spacing: -20
                ))
                let plain = drawnLines(try objectParagraph(
                    objectWidth: width, suffix: suffix, markers: 0, alignment: .left, spacing: -20
                ))
                expect(marked.first?.range.length).to(
                    equal((plain.first?.range.length ?? 0) + 2), description: "\(width)"
                )
            }
        }

        /// 줄 예산이 표식·개체 사이나 개체에 매달린 공백에서 글자를 끊어도 표식만의 줄을 내지 않는다 — 예산이
        /// 모자라면 그 빈 줄 때문에 개체가 사라진다.
        func testJoinedLineSurvivesATightLineBudget() throws {
            for (markers, prefix) in [(1, ""), (2, ""), (3, ""), (2, "ab\u{0A}")] {
                for suffix in ["", " ", " \t \t"] {
                    let object = try objectParagraph(
                        objectWidth: 43000, suffix: suffix, markers: markers, alignment: .left
                    )
                    let attributed = NSMutableAttributedString(
                        string: prefix, attributes: object.attributes(at: 0, effectiveRange: nil)
                            .filter { $0.key == .init(kCTFontAttributeName as String) }
                    )
                    attributed.append(object)
                    let whole = drawnLines(attributed).map(\.range)
                    for budget in 1 ... attributed.length {
                        let text = (prefix + suffix).debugDescription
                        let label = "표식 \(markers), \(text), \(budget)줄"
                        let drawn = HwpDrawnTextLayout.lines(
                            attributedString: attributed, origin: .zero, lineWidth: 400,
                            maxLineFrames: budget
                        ).map(\.stringRange).map {
                            NSRange(location: $0.location, length: $0.length)
                        }
                        expect(drawn).to(equal(Array(whole.prefix(budget))), description: label)
                        let measured = HwpParagraphLayout().layout(
                            attributedString: attributed,
                            paraShape: CoreHwp.HwpParaShape(
                                property1: 0, marginLeft: 0, tabDefId: 0
                            ),
                            columnWidth: 400, maxLineFrames: budget
                        )
                        expect(measured.lines.map(\.attributedRange))
                            .to(equal(drawn), description: label)
                    }
                }
            }
        }

        /// 매달린 공백이 아주 길어도 줄 예산만큼만 조판한다 — 빈칸과 탭이 번갈아 오면 두 글자마다 한 줄이라
        /// 공백 끝까지 조판하면 수만 줄이 된다. 넘치는 개체의 합친 줄은 그래도 공백을 다 담는다.
        func testJoinedLineLongHangingSpaceStaysWithinTheLineBudget() throws {
            let suffix = String(repeating: " \t", count: 4000)
            for (objectWidth, joins) in [(UInt32(500), false), (43000, true)] {
                for trailing in ["", "\u{0A}뒤", "뒤"] {
                    let attributed = try objectParagraph(
                        objectWidth: objectWidth, suffix: suffix + trailing
                    )
                    let label = "폭 \(objectWidth), \(trailing.debugDescription)"
                    for budget in [1, 7] {
                        let chunk = try XCTUnwrap(HwpLineBreaker.nextFrameChunk(
                            framesetter: CTFramesetterCreateWithAttributedString(attributed),
                            typesetter: CTTypesetterCreateWithAttributedString(attributed),
                            attributedString: attributed, startLocation: 0,
                            fullLength: attributed.length, remainingLineBudget: budget,
                            lineWidth: 30
                        ), label)
                        expect(chunk.lines.count).to(beLessThan(1100), description: label)
                        expect(chunk.keepCount)
                            .to(beLessThanOrEqualTo(budget), description: label)
                        guard joins else { continue }
                        // 표식 둘 + 개체 + 공백 (+ 줄 나눔)
                        let joined = 3 + suffix.utf16.count + (trailing.hasPrefix("\u{0A}") ? 1 : 0)
                        expect(chunk.nextStart).to(
                            trailing.isEmpty ? beGreaterThanOrEqualTo(joined) : equal(joined),
                            description: label
                        )
                    }
                }
            }
        }

        /// 줄 끝 자간 재조판도 매달린 공백을 끝까지 조판하지 않는다 — 앞줄을 고친 뒤의 창에서 표식과 개체를
        /// 합칠 때 공백 전부를 한 번에 조판하면 줄 예산과 무관하게 수천 줄이 된다.
        func testJoinedLineRefitWindowStaysBounded() throws {
            // 자간 −20%인 `aaaaa` 일곱 단어가 CT로는 들어가고 줄 끝 자간을 빼면 넘치는 폭 — 앞줄마다 고친다.
            let prefix = Array(repeating: "aaaaa", count: 40).joined(separator: " ") + "\u{0A}"
            let spaces = String(repeating: " \t", count: 4000)
            let attributed = try objectParagraph(
                objectWidth: 43000, suffix: spaces, alignment: .left, spacing: -20, prefix: prefix
            )
            let seven = NSRange(location: 0, length: 41)
            let width = HwpLineBreaker.contentWidth(of: CTLineCreateWithAttributedString(
                attributed.attributedSubstring(from: seven)
            )) - HwpLetterSpacing.lineEndExcess(in: attributed, range: seven) / 2
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            var longest = 0
            func frame(_ start: Int, _ length: Int) -> (lines: [CTLine], origins: [CGPoint])? {
                longest = max(longest, length)
                let path = CGPath(
                    rect: CGRect(x: 0, y: 0, width: width, height: 10_000_000), transform: nil
                )
                let created = CTFramesetterCreateFrame(
                    framesetter, CFRange(location: start, length: length), path, nil
                )
                let lines = CTFrameGetLines(created) as? [CTLine] ?? []
                var origins = [CGPoint](repeating: .zero, count: lines.count)
                CTFrameGetLineOrigins(created, CFRange(location: 0, length: 0), &origins)
                return HwpLineBreaker.joiningControlOnlyLines(
                    lines, origins: origins, typesetter: typesetter, in: attributed,
                    containerWidth: width
                )
            }
            let first = try XCTUnwrap(frame(0, prefix.utf16.count))
            let refit = try XCTUnwrap(HwpLineBreaker.lineEndSpacingRefit(
                chunk: first, keepCount: first.lines.count,
                context: HwpLineBreaker.RefitContext(
                    typesetter: typesetter, attributedString: attributed, lineWidth: width,
                    chunkEnd: attributed.length, cutBeforeEnd: false, lineBudget: 60
                ),
                frame: frame
            ))
            expect(longest) <= 4096
            // 개체 줄은 그래도 표식·개체와 매달린 공백을 다 담는다.
            let joined = refit.lines.map(CTLineGetStringRange).first {
                $0.location == prefix.utf16.count
            }
            expect(joined?.length) == 3 + spaces.utf16.count
        }

        /// 합친 줄의 탭도 줄이 놓이는 자리에서 잰다 (PR 리뷰) — 탭 자리는 단의 왼쪽 끝에서 세므로, 들여쓴 줄을 0에서 재면
        /// 탭이 다른 자리에서 끝난다. 넓은 단에서 나뉘지 않은 같은 줄과 견준다.
        func testJoinedLineTabsAreMeasuredFromTheIndent() throws {
            // 탭 자리는 480pt다 (저장값은 두 배).
            var reader = DataReader(Data([0, 0, 0, 0, 1, 0, 0, 0, 0x00, 0x77, 0x01, 0, 0, 3, 0, 0]))
            let tabDef = try CoreHwp.HwpTabDef(&reader)
            for indent in [Int32(0), 1400, 4000, 9000] {
                let attributed = try objectParagraph(
                    objectWidth: 43000, suffix: "\t", alignment: .left, indent: indent,
                    tabDef: tabDef
                )
                let ends = [CGFloat(400), 2000].map { width -> [CGFloat] in
                    HwpDrawnTextLayout.lines(
                        attributedString: attributed, origin: .zero, lineWidth: width
                    ).map {
                        $0.baselineOrigin.x + CTLineGetTypographicBounds($0.line, nil, nil, nil)
                    }
                }
                expect(ends[0].count).to(equal(1), description: "\(indent)")
                expect(ends[1].count).to(equal(1), description: "\(indent)")
                for end in ends {
                    expect(end.first).to(beCloseTo(480, within: 0.01), description: "\(indent)")
                }
            }
        }
    }
#endif
