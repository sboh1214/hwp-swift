@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 실문서에서 모델 자리 ↔ 화면 자리 왕복. 조판이 실은 경로·조각 시작이 실제로 이어지는지를
/// 문단마다, 캐럿이 설 수 있는 WCHAR 자리마다 본다.
final class HwpEditorTextLocatorFixtureTests: XCTestCase {
    private static let ids = [
        "noori", "wide-tables", "page-end-line-box", "numbering-sequence", "footnote-endnote",
    ]

    func testHwpRoundTripsEveryCaretSlot() async throws {
        for id in Self.ids {
            try await checkRoundTrip(EditorFixture.lay(EditorFixture.hwp(id)))
        }
    }

    func testHwpxRoundTripsEveryCaretSlot() async throws {
        for id in Self.ids {
            try await checkRoundTrip(EditorFixture.lay(EditorFixture.hwpx(id)))
        }
    }

    /// 화면의 단위마다: 조각 시작 표식이 가리키는 문단 조판 문자열의 그 자리와 글자가 같고,
    /// 편집할 수 있는 단위(본문·표 셀)는 모델 자리를 얻으며 나머지는 nil이다.
    func testEveryUnitIsTheExpectedSubstring() async throws {
        var checked = 0
        for id in Self.ids {
            let laid = try await EditorFixture.lay(EditorFixture.hwp(id))
            let builder = HwpTextRunBuilder(index: laid.index, fontResolver: .testDeterministic)
            for page in laid.document.pages.indices {
                for unit in laid.geometry.units(forPage: page) {
                    let start = HwpTextPosition(
                        pageIndex: page, blockIndex: unit.blockIndex, unitIndex: unit.unitIndex,
                        characterOffset: 0
                    )
                    guard let path = unit.paragraphPath,
                          let editPath = laid.locator.editPath(for: path),
                          !HwpSelectionGeometry.isRepeatedHeaderClone(unit.attributedString)
                    else {
                        expect(laid.locator.editPosition(for: start)).to(beNil())
                        continue
                    }
                    let paragraph = try XCTUnwrap(laid.locator.paragraph(at: editPath))
                    let whole = builder.build(
                        paragraph: paragraph,
                        controlReplacements: Self.replacements(drawnIn: laid, path: path),
                        number: laid.numbering.number(at: path)
                    ).string as NSString
                    let offset = HwpParagraphLayout.sourceFragmentStart(of: unit.attributedString)
                    let range = NSRange(location: offset, length: unit.attributedString.length)
                    expect(whole.length) >= NSMaxRange(range)
                    expect(whole.substring(with: range)) == unit.attributedString.string
                    expect(laid.locator.editPosition(for: start)?.path) == editPath
                    checked += 1
                }
            }
        }
        expect(checked) >= 250
    }

    // MARK: - 지원

    private func checkRoundTrip(_ laid: EditorFixture.Laid) throws {
        var slots = 0
        var undrawn: [HwpEditPath] = []
        var failures: [String] = []
        for path in laid.editablePaths() {
            guard let map = laid.locator.sourceMap(of: path) else {
                undrawn.append(path)
                continue
            }
            for offset in Self.caretSlots(of: map) {
                slots += 1
                let position = HwpEditPosition(path: path, offset: offset)
                for affinity in [HwpCaretAffinity.downstream, .upstream] {
                    let drawn = laid.locator.textPosition(for: position, affinity: affinity)
                    let back = drawn.flatMap { laid.locator.editPosition(for: $0) }
                    if back != position {
                        failures.append("\(path)@\(offset) → \(String(describing: drawn)) → "
                            + String(describing: back))
                    }
                }
            }
        }
        expect(failures.prefix(5).joined(separator: "\n")).to(equal(""), description: laid.id)
        expect(undrawn).to(beEmpty(), description: "\(laid.id): 놓이지 않은 문단")
        expect(slots).to(beGreaterThan(20), description: laid.id)
    }

    /// 캐럿이 설 수 있는 WCHAR 자리 — 구간의 경계와, 글자 구간의 모든 자리.
    private static func caretSlots(of map: HwpTextSourceMap) -> [Int] {
        var slots: Set<Int> = [map.firstCaretOffset, map.lastCaretOffset]
        for segment in map.segments {
            switch segment.kind {
            case .text:
                slots.formUnion(segment.wchar.lowerBound ... segment.wchar.upperBound)
            case .surrogatePair, .tab, .control:
                slots.formUnion([segment.wchar.lowerBound, segment.wchar.upperBound])
            case .heading, .dropped, .anchor:
                slots.insert(segment.wchar.lowerBound)
            }
        }
        // 안 보이는 글자(하이픈 24) 바로 뒤는 그 앞과 같은 화면 자리라 앞으로 붙는다.
        for segment in map.segments where segment.kind == .dropped {
            slots.remove(segment.wchar.upperBound)
        }
        return slots.filter { (map.firstCaretOffset ... map.lastCaretOffset).contains($0) }.sorted()
    }

    private static func replacements(
        drawnIn laid: EditorFixture.Laid, path: HwpParagraphPath
    ) -> [Int: HwpControlMarkerReplacement] {
        var result: [Int: HwpControlMarkerReplacement] = [:]
        for page in laid.document.pages.indices {
            for unit in laid.geometry.units(forPage: page) where unit.paragraphPath == path {
                unit.attributedString.enumerateAttribute(
                    HwpAttributedStringKey.controlIndex,
                    in: NSRange(location: 0, length: unit.attributedString.length)
                ) { value, range, _ in
                    let text = unit.attributedString.attributedSubstring(from: range).string
                    guard let ordinal = value as? Int, text != "\u{FFFC}" else { return }
                    result[ordinal] = HwpControlMarkerReplacement(text: text)
                }
            }
        }
        return result
    }
}
