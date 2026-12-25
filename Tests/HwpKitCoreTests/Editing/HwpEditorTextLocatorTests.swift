@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 픽스처에 드문 배치 — 쪽을 넘는 셀, 되풀이된 제목 행, 단·쪽에 걸친 본문, 다시 매긴 각주 번호.
final class HwpEditorTextLocatorTests: XCTestCase {
    private static func lay(
        controls: [HwpCtrlId], body: [HwpParagraph]
    ) async throws -> EditorFixture.Laid {
        try await EditorFixture.lay(
            sections: [HwpSynthetic.section(
                firstParagraphControls: controls, bodyParagraphs: body
            )],
            index: HwpIndex(from: HwpFile())
        )
    }

    private static func host(of table: HwpTable) throws -> HwpParagraph {
        var paragraph = HwpParagraph()
        paragraph.paraText = HwpParaText(rawPayload: Data(), charArray: [
            HwpChar(type: .extended, value: 11), HwpChar(type: .char, value: 13),
        ])
        paragraph.paraLineSeg.paraLineSegInternalArray = []
        paragraph.ctrlHeaderArray = [.table(table)]
        return paragraph
    }

    private func expectRoundTrip(
        _ laid: EditorFixture.Laid, _ path: HwpEditPath, file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let map = try XCTUnwrap(laid.locator.sourceMap(of: path), file: file, line: line)
        for offset in map.firstCaretOffset ... map.lastCaretOffset
            where map.wcharOffset(forOutput: map.outputOffset(forWchar: offset)) == offset
        {
            let position = HwpEditPosition(path: path, offset: offset)
            for affinity in [HwpCaretAffinity.downstream, .upstream] {
                let drawn = laid.locator.textPosition(for: position, affinity: affinity)
                expect(drawn.flatMap { laid.locator.editPosition(for: $0) }) == position
            }
        }
    }

    // MARK: 표

    /// 두 쪽에 걸친 표: 셀 문단이 나뉜 조각은 시작 자리를 들고 있고, 다음 쪽에 되풀이된 제목 행은
    /// 편집 자리가 아니다.
    func testCellSplitAcrossPagesAndRepeatedHeader() async throws {
        let long = String(repeating: "가나다라마바사아자차", count: 120)
        let table = try HwpSynthetic.table(
            cellWidth: 20000, rowHeights: [2000, 2000], property: 0b101, headerRowCount: 1,
            cellParagraphs: [
                [[HwpSynthetic.textParagraph("제목")], [HwpSynthetic.textParagraph("둘째")]],
                [[HwpSynthetic.textParagraph("앞"), HwpSynthetic.textParagraph(long)], []],
            ]
        )
        let laid = try await Self.lay(
            controls: [
                .section(HwpSynthetic.sectionDef(pageHeight: 30000)), .column(HwpColumn()),
            ],
            body: [Self.host(of: table)]
        )
        let body = HwpEditPath(
            section: 0, paragraph: 1, steps: [.init(control: 0, cell: 2, paragraph: 1)]
        )
        let header = HwpEditPath(
            section: 0, paragraph: 1, steps: [.init(control: 0, cell: 1, paragraph: 0)]
        )
        let pages = try XCTUnwrap(laid.locator.pageRange(of: body))
        expect(pages.count) >= 2
        expect(laid.locator.pageRange(of: header)) == 0 ... 0
        try expectRoundTrip(laid, body)
        try expectRoundTrip(laid, header)

        // 조각마다 시작 자리가 이어진다 — 다시 나뉜 조각(셋째 쪽)도 문단 전체 기준이다.
        let path = try XCTUnwrap(laid.locator.paragraphPath(for: body))
        expect(path.steps) == [.init(controlIndex: 0, childIndex: 3)]
        let fragments = try XCTUnwrap(laid.locator.laidOutParagraph(at: path, near: nil)?.fragments)
        expect(fragments.count) >= 3
        for (previous, next) in zip(fragments, fragments.dropFirst()) {
            expect(next.output.lowerBound) == previous.output.upperBound
            expect(HwpParagraphLayout.sourceFragmentStart(
                of: laid.locator.unit(of: next).attributedString
            )) == next.output.lowerBound
        }

        // 제목 행은 자리가 나는 쪽에만 되풀이된다 — 쪽을 정해 두지 않고 찾는다.
        var clones: [String] = []
        for page in laid.document.pages.indices {
            for unit in laid.geometry.units(forPage: page)
                where HwpSelectionGeometry.isRepeatedHeaderClone(unit.attributedString)
            {
                clones.append(unit.attributedString.string)
                // 클론도 경로는 원본의 것이다 — 가리는 것은 표식이다.
                expect(unit.paragraphPath).toNot(beNil())
                let position = HwpTextPosition(
                    pageIndex: page, blockIndex: unit.blockIndex, unitIndex: unit.unitIndex,
                    characterOffset: 0
                )
                expect(laid.locator.editPosition(for: position)).to(beNil())
                let center = CGPoint(x: unit.rect.midX, y: unit.rect.midY)
                expect(laid.locator.caret(at: center, pageIndex: page)).to(beNil())
            }
        }
        expect(clones) == ["제목", "둘째"]
    }

    func testNestedTablePathsConvertBothWays() async throws {
        let inner = try HwpSynthetic.table(
            cellWidth: 4000, rowHeights: [1000],
            cellParagraphs: [[[], [HwpSynthetic.textParagraph("안쪽")]]]
        )
        var hostCell = try HwpSynthetic.textParagraph("바깥")
        hostCell.ctrlHeaderArray = [.table(inner)]
        let outer = try HwpSynthetic.table(
            cellWidth: 12000, rowHeights: [3000],
            cellParagraphs: [[
                [HwpSynthetic.textParagraph("왼쪽")], [HwpSynthetic.textParagraph("위"), hostCell],
            ]]
        )
        let laid = try await Self.lay(
            controls: [.section(HwpSynthetic.sectionDef()), .column(HwpColumn())],
            body: [Self.host(of: outer)]
        )
        let path = HwpEditPath(section: 0, paragraph: 1, steps: [
            .init(control: 0, cell: 1, paragraph: 1), .init(control: 0, cell: 1, paragraph: 0),
        ])
        let laidOut = try XCTUnwrap(laid.locator.paragraphPath(for: path))
        // 문단 없는 셀(안쪽 표의 첫 셀)은 서수를 쓰지 않는다.
        expect(laidOut.steps) == [
            .init(controlIndex: 0, childIndex: 2), .init(controlIndex: 0, childIndex: 0),
        ]
        expect(laid.locator.editPath(for: laidOut)) == path
        try expectRoundTrip(laid, path)
        // 모델에 없는 자리는 어느 쪽으로도 풀리지 않는다.
        for bad in [
            HwpEditPath(section: 1, paragraph: 0),
            HwpEditPath(section: 0, paragraph: -1),
            HwpEditPath(section: 0, paragraph: 1, steps: [.init(control: 1, cell: 0, paragraph: 0)]),
            HwpEditPath(section: 0, paragraph: 1, steps: [.init(control: 0, cell: 9, paragraph: 0)]),
            HwpEditPath(section: 0, paragraph: 1, steps: [.init(control: 0, cell: 0, paragraph: 4)]),
        ] {
            expect(laid.locator.paragraphPath(for: bad)).to(beNil())
            expect(laid.locator.textPosition(for: HwpEditPosition(path: bad, offset: 0))).to(beNil())
        }
        expect(laid.locator.editPath(for: HwpParagraphPath(
            sectionIndex: 0, paragraphIndex: 1
        ).appending(controlIndex: 0, childIndex: 99))).to(beNil())
    }

    /// 글상자·각주·머리말은 편집 대상이 아니다.
    func testContainersOtherThanTablesAreNotEditable() async throws {
        var host = HwpParagraph()
        host.paraText = HwpParaText(rawPayload: Data(), charArray: [
            HwpChar(type: .extended, value: 11), HwpChar(type: .extended, value: 17),
            HwpChar(type: .char, value: 0xAC00), HwpChar(type: .char, value: 13),
        ])
        host.paraLineSeg.paraLineSegInternalArray = []
        host.ctrlHeaderArray = try [
            .genShapeObject(HwpSynthetic.inlineTextboxObject(
                width: 9000, height: 3000, text: "상자"
            )),
            .footnote(HwpSynthetic.listControl(
                ctrlId: .footnote, paragraphs: [HwpSynthetic.textParagraph("각주")]
            )),
        ]
        let laid = try await Self.lay(
            controls: [
                .section(HwpSynthetic.sectionDef()), .column(HwpColumn()),
                .header(HwpSynthetic.listControl(
                    ctrlId: .header, paragraphs: [HwpSynthetic.textParagraph("머리말")]
                )),
            ],
            body: [host]
        )
        let units = laid.geometry.units(forPage: 0)
        var editable: [String] = []
        for unit in units {
            let position = HwpTextPosition(
                pageIndex: 0, blockIndex: unit.blockIndex, unitIndex: unit.unitIndex,
                characterOffset: 0
            )
            if laid.locator.editPosition(for: position) != nil {
                editable.append(unit.attributedString.string)
            }
        }
        expect(units.map(\.attributedString.string)).to(contain("상자", "각주"))
        expect(editable.contains { $0.contains("상자") || $0.contains("각주") }) == false
        expect(editable.last).to(contain("가"))
        // 글상자 문단에도 조판이 경로를 실었다 — 거르는 것은 "표가 아님"이다.
        let textbox = try XCTUnwrap(units.first { $0.attributedString.string == "상자" })
        expect(textbox.paragraphPath?.steps) == [.init(controlIndex: 0, childIndex: 0)]
        try expectRoundTrip(laid, HwpEditPath(section: 0, paragraph: 1))
    }

    // MARK: 본문 조각

    func testBodySplitAcrossColumnsAndPages() async throws {
        let laid = try await Self.lay(
            controls: [
                .section(HwpSynthetic.sectionDef(pageHeight: 24000)),
                .column(HwpSynthetic.column(count: 2, spacing: 1000)),
            ],
            body: [
                HwpSynthetic.textParagraph("앞 문단"),
                HwpSynthetic.textParagraph(String(repeating: "가나다라마바사아자차", count: 100)),
                HwpSynthetic.textParagraph("뒤 문단"),
            ]
        )
        let path = HwpEditPath(section: 0, paragraph: 2)
        let laidOut = try XCTUnwrap(laid.locator.laidOutParagraph(
            at: HwpParagraphPath(sectionIndex: 0, paragraphIndex: 2), near: nil
        ))
        expect(laidOut.fragments.count) >= 3
        expect(Set(laidOut.fragments.map(\.pageIndex)).count) >= 2
        try expectRoundTrip(laid, path)

        // 조각 경계의 한 자리는 affinity가 앞 조각의 끝과 뒤 조각의 처음으로 가른다.
        let boundary = HwpEditPosition(path: path, offset: laidOut.fragments[0].output.upperBound)
        let before = try XCTUnwrap(laid.locator.textPosition(for: boundary, affinity: .upstream))
        let after = try XCTUnwrap(laid.locator.textPosition(for: boundary))
        expect(before) < after
        expect(before.characterOffset) == laidOut.fragments[0].output.count
        expect(after.characterOffset) == 0
    }

    /// 쪽마다 각주 번호를 새로 매기면 뒤 조각의 번호 길이가 조판 때와 달라진다 (10) → 9)) — 그 뒤
    /// 조각의 시작 표식이 한 글자 어긋나도 자리를 찾는다.
    func testRenumberedNoteMarkersKeepLaterFragmentsAligned() async throws {
        var host = try HwpSynthetic.splitParagraphWithNoteMarkers(
            lines: [
                (characters: 5, marker: true), (characters: 5, marker: true),
                (characters: 5, marker: true),
            ],
            segments: [
                (location: 6920, height: 1500, textStart: 0),
                (location: 4820, height: 1500, textStart: 14),
                (location: 2720, height: 1500, textStart: 28),
            ]
        )
        host.ctrlHeaderArray = (1 ... 3).map { index in
            .footnote(HwpSynthetic.listControl(
                ctrlId: .footnote,
                paragraphs: [HwpSynthetic.noteParagraph(
                    " 각주 \(index)",
                    autoNumber: HwpSynthetic.autoNumberControl(kind: 1, decorationTail: ")")
                )]
            ))
        }
        let tail = try (0 ..< 2).map {
            try HwpSynthetic.lineSegParagraph(
                "뒤 문단 \($0)", segments: [(location: Int32(4820 + $0 * 2100), height: 1500)]
            )
        }
        let laid = try await Self.lay(
            controls: [.section(HwpSynthetic.sectionDef(
                footnoteNumberingMode: 2, footnoteStartingNumber: 9
            ))],
            body: [host] + tail
        )
        let laidOut = try XCTUnwrap(laid.locator.laidOutParagraph(
            at: HwpParagraphPath(sectionIndex: 0, paragraphIndex: 1), near: nil
        ))
        expect(laidOut.fragments.count) == 3
        guard laidOut.fragments.count == 3 else { return }
        // 전제: 셋째 조각의 표식은 정말 어긋나 있다.
        let last = laidOut.fragments[2]
        expect(HwpParagraphLayout.sourceFragmentStart(
            of: laid.locator.unit(of: last).attributedString
        )).toNot(equal(last.output.lowerBound))
        expect(last.output.upperBound) == laidOut.map.outputLength
        try expectRoundTrip(laid, HwpEditPath(section: 0, paragraph: 1))
    }

    /// 조판과 모델이 어긋나면 엉뚱한 자리 대신 nil이다.
    func testStaleSectionsAreRejected() async throws {
        let laid = try await Self.lay(
            controls: [.section(HwpSynthetic.sectionDef()), .column(HwpColumn())],
            body: [HwpSynthetic.textParagraph("원래 글"), HwpSynthetic.textParagraph("그대로")]
        )
        var sections = laid.sections
        sections[0].paragraph[1] = try HwpSynthetic.textParagraph("바뀐 글")
        let stale = HwpEditorTextLocator(
            geometry: laid.geometry, sections: sections, index: laid.index,
            fontResolver: .testDeterministic
        )
        let changed = HwpEditPosition(path: HwpEditPath(section: 0, paragraph: 1), offset: 0)
        let same = HwpEditPosition(path: HwpEditPath(section: 0, paragraph: 2), offset: 1)
        expect(stale.textPosition(for: changed)).to(beNil())
        expect(stale.textPosition(for: same)).toNot(beNil())
    }

    // MARK: 색인

    /// 긴 문서에서 캐럿 하나를 찾는 데 문서를 훑지 않는다.
    func testLocatingIndexesFewPages() async throws {
        let laid = try await Self.lay(
            controls: [
                .section(HwpSynthetic.sectionDef(pageHeight: 14000)), .column(HwpColumn()),
            ],
            body: (0 ..< 600).map { try HwpSynthetic.textParagraph("문단 \($0)") }
        )
        let pageCount = laid.document.pages.count
        expect(pageCount) >= 100
        let position = HwpEditPosition(path: HwpEditPath(section: 0, paragraph: 431), offset: 3)
        let found = try XCTUnwrap(laid.locator.textPosition(for: position))
        expect(laid.locator.editPosition(for: found)) == position
        expect(laid.locator.pageIndexes.count) <= 20

        let hinted = HwpEditorTextLocator(
            geometry: laid.geometry, sections: laid.sections, index: laid.index,
            fontResolver: .testDeterministic, numbering: laid.numbering
        )
        expect(hinted.textPosition(for: position, nearPage: found.pageIndex)) == found
        expect(hinted.pageIndexes.count) <= 5
        // 범위 밖 힌트는 힌트가 없는 것과 같다.
        for outside in [9999, -5, .max, .min] {
            let locator = HwpEditorTextLocator(
                geometry: laid.geometry, sections: laid.sections, index: laid.index,
                fontResolver: .testDeterministic, numbering: laid.numbering
            )
            expect(locator.textPosition(for: position, nearPage: outside)) == found
        }
    }
}
