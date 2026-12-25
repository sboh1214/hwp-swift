@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 대응표가 조판과 같은 문자열을 말하는가 — 두 포맷의 픽스처 전 문단(표 셀·글상자·각주 포함)에서
/// `HwpTextRunBuilder.build`의 결과와 맞대고, 모든 자리를 왕복한다.
final class HwpTextSourceMapFixtureTests: XCTestCase {
    /// 조각이 하나도 안 걸리는 순회 회귀를 막는 하한 — 값은 문단 수 실측의 아래쪽이다.
    private static let minimumParagraphs = 900

    func testMapMatchesBuiltStringForEveryParagraph() throws {
        var paragraphs = 0
        var failures: [String] = []
        for source in try EditorFixture.all() {
            let index = HwpIndex(from: source.file)
            let builder = HwpTextRunBuilder(index: index, fontResolver: .testDeterministic)
            let sections = source.file.displaySectionArray
            let numbering = HwpParagraphNumbering.generate(sections: sections, index: index)
            EditorFixture.forEachParagraph(in: sections) { paragraph, path in
                paragraphs += 1
                // 치환된 번호(각주 참조·쪽 번호)도 함께 태운다 — 길이가 1이 아닌 제어 문자다.
                let replacements = Self.replacements(for: paragraph)
                let number = numbering.number(at: path)
                let built = builder.build(
                    paragraph: paragraph, controlReplacements: replacements, number: number
                )
                let map = HwpTextSourceMap(
                    paragraph: paragraph, builder: builder,
                    controlReplacements: replacements, number: number
                )
                if map.outputText != built.string || map.outputLength != built.length {
                    failures.append("[\(source.id)] \(path) 조판 문자열이 다르다")
                } else if let failure = Self.structureFailure(of: map, paragraph)
                    ?? Self.roundTripFailure(of: map)
                {
                    failures.append("[\(source.id)] \(path) \(failure)")
                }
            }
        }
        expect(failures.prefix(10).joined(separator: "\n")) == ""
        expect(paragraphs) >= Self.minimumParagraphs
    }

    private static func replacements(
        for paragraph: HwpParagraph
    ) -> [Int: HwpControlMarkerReplacement] {
        var result: [Int: HwpControlMarkerReplacement] = [:]
        for (ordinal, control) in (paragraph.ctrlHeaderArray ?? []).enumerated() {
            switch control {
            case .footnote, .endnote, .autoNumber:
                result[ordinal] = HwpControlMarkerReplacement(text: "12)", isSuperscript: true)
            default:
                continue
            }
        }
        return result
    }

    /// 구간이 두 축을 빈틈없이 덮고, WCHAR 폭이 모델과 같은가.
    private static func structureFailure(
        of map: HwpTextSourceMap, _ paragraph: HwpParagraph
    ) -> String? {
        var output = 0
        var wchar = 0
        for segment in map.segments {
            guard segment.output.lowerBound == output, segment.wchar.lowerBound == wchar else {
                return "구간이 이어지지 않는다: \(segment)"
            }
            output = segment.output.upperBound
            wchar = segment.wchar.upperBound
        }
        let expected = (paragraph.paraText?.charArray ?? []).reduce(0) {
            $0 + ($1.type == .char ? 1 : 8)
        }
        guard output == map.outputLength, wchar == map.wcharLength, wchar == expected else {
            return "끝이 다르다: \(output)/\(wchar), 모델 \(expected)"
        }
        return nil
    }

    private static func roundTripFailure(of map: HwpTextSourceMap) -> String? {
        var previous = 0
        for output in 0 ... map.outputLength {
            let wchar = map.wcharOffset(forOutput: output)
            guard wchar >= previous, wchar <= map.lastCaretOffset else {
                return "조판 \(output) → WCHAR \(wchar)이 순서를 거스른다"
            }
            previous = wchar
            // 되돌린 자리는 원래 자리이거나, 캐럿을 둘 수 없는 구간에서 붙은 자리다.
            let back = map.outputOffset(forWchar: wchar)
            guard back == output || !isCaretSlot(output, in: map) else {
                return "조판 \(output) → WCHAR \(wchar) → 조판 \(back)"
            }
            guard map.wcharOffset(forOutput: back) == wchar else {
                return "WCHAR \(wchar)이 한 번 더 돌면 바뀐다"
            }
        }
        return nil
    }

    private static func isCaretSlot(_ output: Int, in map: HwpTextSourceMap) -> Bool {
        !map.segments.contains { segment in
            switch segment.kind {
            case .text, .dropped:
                false
            case .heading, .anchor:
                segment.output.lowerBound < output || segment.kind == .heading
                    && segment.output.contains(output)
            case .surrogatePair, .tab, .control:
                segment.output.lowerBound < output && output < segment.output.upperBound
                    || segment.wchar.lowerBound < map.firstCaretOffset
                    && segment.output.contains(output)
            }
        }
    }
}
