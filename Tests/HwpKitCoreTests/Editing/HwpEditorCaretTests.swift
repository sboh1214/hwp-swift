import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 편집 캐럿의 자리·누르기·이동.
final class HwpEditorCaretTests: XCTestCase {
    private static func lay(
        _ body: [HwpParagraph], sectionDef: HwpSectionDef = HwpSynthetic.sectionDef()
    ) async throws -> EditorFixture.Laid {
        try await EditorFixture.lay(
            sections: [HwpSynthetic.section(
                firstParagraphControls: [.section(sectionDef), .column(HwpColumn())],
                bodyParagraphs: body
            )],
            index: HwpIndex(from: HwpFile())
        )
    }

    private static func host(of table: HwpTable) -> HwpParagraph {
        var paragraph = HwpParagraph()
        paragraph.paraText = HwpParaText(rawPayload: Data(), charArray: [
            HwpChar(type: .extended, value: 11), HwpChar(type: .char, value: 13),
        ])
        paragraph.paraLineSeg.paraLineSegInternalArray = []
        paragraph.ctrlHeaderArray = [.table(table)]
        return paragraph
    }

    private func rect(
        _ laid: EditorFixture.Laid, _ paragraph: Int, _ offset: Int,
        _ affinity: HwpCaretAffinity = .downstream
    ) throws -> CGRect {
        let position = try XCTUnwrap(laid.locator.textPosition(
            for: HwpEditPosition(
                path: HwpEditPath(section: 0, paragraph: paragraph), offset: offset
            ),
            affinity: affinity
        ))
        return try XCTUnwrap(laid.geometry.editorCaretRect(at: position, affinity: affinity))
    }

    // MARK: 자리

    func testCaretAdvancesAfterEachTrailingSpace() async throws {
        let laid = try await Self.lay([HwpSynthetic.textParagraph("가나   ")])
        let positions = try (0 ... 5).map { try rect(laid, 1, $0).minX }
        for (previous, next) in zip(positions, positions.dropFirst()) {
            expect(next) > previous + 1
        }
        // 대조: 선택 끝점 캐럿은 뒤 공백을 뺀 폭에서 멈춘다.
        let end = try XCTUnwrap(laid.locator.textPosition(
            for: HwpEditPosition(path: HwpEditPath(section: 0, paragraph: 1), offset: 5)
        ))
        let handle = try XCTUnwrap(laid.geometry.caretRect(at: end, affinity: .downstream))
        expect(handle.minX).to(beCloseTo(positions[2], within: 0.5))
    }

    /// 줄 끝에 매달린 빈칸은 단의 오른쪽 끝에서 멈춘다.
    func testHangingSpacesStayInsideTheColumn() async throws {
        let laid = try await Self.lay([
            HwpSynthetic.textParagraph("가" + String(repeating: " ", count: 400)),
        ])
        let unit = try XCTUnwrap(laid.geometry.units(forPage: 0).last)
        for offset in stride(from: 0, through: 401, by: 20) {
            for affinity in [HwpCaretAffinity.downstream, .upstream] {
                expect(try self.rect(laid, 1, offset, affinity).maxX) <= unit.rect.maxX + 0.5
            }
        }
    }

    func testForcedLineBreakStartsTheNextLine() async throws {
        let laid = try await Self.lay([
            HwpSynthetic.textParagraph("가나\n다"), HwpSynthetic.textParagraph("라\n\r"),
        ])
        for affinity in [HwpCaretAffinity.downstream, .upstream] {
            let before = try rect(laid, 1, 2, affinity)
            let after = try rect(laid, 1, 3, affinity)
            expect(after.minY) > before.minY + 5
            expect(after.minX) < before.minX
            // 문단 끝의 한 줄 끝 뒤에도 빈 줄이 하나 있다.
            let last = try rect(laid, 2, 1, affinity)
            let empty = try rect(laid, 2, 2, affinity)
            expect(empty.minY) > last.minY + 5
            let start = try rect(laid, 2, 0)
            expect(empty.minX).to(beCloseTo(start.minX, within: 0.5))
        }
    }

    func testSoftWrapAffinityPicksTheLine() async throws {
        let laid = try await Self.lay([
            HwpSynthetic.textParagraph(String(repeating: "가나다라마", count: 40)),
        ])
        let ordinal = try XCTUnwrap(laid.geometry.units(forPage: 0).indices.last)
        let lines = laid.geometry.drawnLines(pageIndex: 0, unitOrdinal: ordinal)
        expect(lines.count) >= 3
        let boundary = lines[1].stringRange.location
        let end = try rect(laid, 1, boundary, .upstream)
        let start = try rect(laid, 1, boundary, .downstream)
        expect(start.minY) > end.minY + 5
        expect(end.minX) > start.minX + 100
    }

    func testEmptyParagraphHasOneVisibleSlot() async throws {
        let laid = try await Self.lay([
            HwpSynthetic.textParagraph(""), HwpSynthetic.textParagraph("뒤"),
        ])
        let caret = try rect(laid, 1, 0)
        expect(caret.height) > 5
        let next = try rect(laid, 2, 0)
        expect(caret.minX).to(beCloseTo(next.minX, within: 0.5))
        let path = HwpEditPath(section: 0, paragraph: 1)
        let slot = try XCTUnwrap(laid.locator.textPosition(
            for: HwpEditPosition(path: path, offset: 0)
        ))
        for offset in 0 ... 1 {
            let position = HwpTextPosition(
                pageIndex: slot.pageIndex, blockIndex: slot.blockIndex,
                unitIndex: slot.unitIndex, characterOffset: offset
            )
            expect(laid.locator.editPosition(for: position)) == HwpEditPosition(path: path, offset: 0)
        }
    }

    // MARK: 누르기

    func testClickRightOfForcedBreakStaysOnTheLine() async throws {
        let laid = try await Self.lay([HwpSynthetic.textParagraph("가나\n다라마바")])
        let line = try rect(laid, 1, 0)
        let caret = try XCTUnwrap(laid.locator.caret(
            at: CGPoint(x: line.minX + 300, y: line.midY), pageIndex: 0
        ))
        expect(laid.locator.editPosition(for: caret.position)?.offset) == 2
        // 접힌 줄의 오른쪽 여백은 그 줄의 끝이다.
        let wrapped = try await Self.lay([
            HwpSynthetic.textParagraph(String(repeating: "가나다라마", count: 40)),
        ])
        let first = try rect(wrapped, 1, 0)
        let end = try XCTUnwrap(wrapped.locator.caret(
            at: CGPoint(x: 5000, y: first.midY), pageIndex: 0
        ))
        expect(end.affinity) == .upstream
        let drawn = try XCTUnwrap(wrapped.geometry.editorCaretRect(
            at: end.position, affinity: end.affinity
        ))
        expect(drawn.midY).to(beCloseTo(first.midY, within: 1))
    }

    /// 셀의 빈 자리는 그 셀의 가장 가까운 줄이다 — 옆 셀의 글자가 더 가까워도 새지 않는다.
    func testClickInBlankCellAreaStaysInTheCell() async throws {
        let tall = try (0 ..< 12).map { try HwpSynthetic.textParagraph("옆 줄 \($0)") }
        let table = try HwpSynthetic.table(
            cellWidth: 20000, rowHeights: [2000],
            cellParagraphs: [[[HwpSynthetic.textParagraph("왼쪽")], tall]]
        )
        let laid = try await Self.lay([Self.host(of: table)])
        let frame = try Self.tableFrame(on: 0, of: laid)
        let cell = frame.cells[0]
        let point = CGPoint(x: cell.maxX - 2, y: cell.maxY - 2)
        let caret = try XCTUnwrap(laid.locator.caret(at: point, pageIndex: 0))
        expect(laid.locator.editPosition(for: caret.position)) == HwpEditPosition(
            path: HwpEditPath(
                section: 0, paragraph: 1, steps: [.init(control: 0, cell: 0, paragraph: 0)]
            ),
            offset: 2
        )
        // 전제: 선택의 히트 테스트는 여기서 옆 셀로 샌다.
        let leaked = try XCTUnwrap(laid.geometry.position(nearest: point, pageIndex: 0))
        expect(laid.locator.editPosition(for: leaked)?.path.steps.first?.cell) == 1
        // 쪽 밖·없는 쪽.
        expect(laid.locator.caret(at: CGPoint(x: -900, y: -900), pageIndex: 0)).toNot(beNil())
        expect(laid.locator.caret(at: .zero, pageIndex: 7)).to(beNil())
        expect(laid.locator.caret(at: .zero, pageIndex: -1)).to(beNil())
    }

    /// 그려진 캐럿을 누르면 그 자리다 — noori의 글자만 있는 문단 전부에서. 개체를 품은 문단은 캐럿이
    /// 표 위에 겹쳐 그려져 표의 칸이 먼저 잡히므로 뺀다.
    func testClickingADrawnCaretReturnsIt() async throws {
        let laid = try await EditorFixture.lay(EditorFixture.hwp("noori"))
        var checked = 0
        var failures: [String] = []
        for path in laid.editablePaths() {
            let map = try XCTUnwrap(laid.locator.sourceMap(of: path))
            for offset in [map.firstCaretOffset, map.lastCaretOffset] {
                let position = HwpEditPosition(path: path, offset: offset)
                let drawn = try XCTUnwrap(laid.locator.textPosition(for: position))
                let rect = try XCTUnwrap(laid.geometry.editorCaretRect(
                    at: drawn, affinity: .downstream
                ))
                // 어느 문단이든 캐럿은 보이는 높이다 (떠 있는 개체만 있는 문단 포함).
                expect(rect.height).to(beGreaterThan(1), description: "\(path)@\(offset)")
                let ordinal = try XCTUnwrap(laid.geometry.unitOrdinal(of: drawn))
                let unit = laid.geometry.units(forPage: drawn.pageIndex)[ordinal].rect
                let hasObjects = laid.locator.paragraph(at: path)?.ctrlHeaderArray?.isEmpty == false
                // 시험용 글꼴이 넓어 칸을 넘친 줄의 끝은 옆 칸 위에 있다.
                guard !hasObjects, rect.maxX < unit.maxX else { continue }
                checked += 1
                let hit = laid.locator.caret(
                    at: CGPoint(x: rect.minX, y: rect.midY), pageIndex: drawn.pageIndex
                )
                if hit.flatMap({ laid.locator.editPosition(for: $0.position) }) != position {
                    failures.append("\(path)@\(offset) → \(String(describing: hit))")
                }
            }
        }
        expect(failures.joined(separator: "\n")) == ""
        expect(checked) >= 100
    }

    // MARK: 이동

    func testVerticalMovementKeepsThePreferredColumn() async throws {
        let laid = try await Self.lay([
            HwpSynthetic.textParagraph("가나다라마바사"), HwpSynthetic.textParagraph("가"),
            HwpSynthetic.textParagraph("가나다라마바사"),
        ])
        let start = try XCTUnwrap(laid.locator.textPosition(
            for: HwpEditPosition(path: HwpEditPath(section: 0, paragraph: 1), offset: 5)
        ))
        let preferredX = try rect(laid, 1, 5).minX
        let short = try XCTUnwrap(laid.locator.caret(
            from: HwpEditorCaret(position: start), moving: .down, preferredX: preferredX
        ))
        expect(laid.locator.editPosition(for: short.position)) == HwpEditPosition(
            path: HwpEditPath(section: 0, paragraph: 2), offset: 1
        )
        let long = try XCTUnwrap(laid.locator.caret(
            from: short, moving: .down, preferredX: preferredX
        ))
        expect(laid.locator.editPosition(for: long.position)) == HwpEditPosition(
            path: HwpEditPath(section: 0, paragraph: 3), offset: 5
        )
        expect(laid.locator.caret(from: long, moving: .down, preferredX: preferredX)).to(beNil())
        let back = try XCTUnwrap(laid.locator.caret(from: long, moving: .up, preferredX: preferredX))
        expect(back.position) == short.position
    }

    /// 셀의 끝 줄에서는 같은 열의 아래 칸으로, 마지막 줄의 칸에서는 표 뒤 문단으로 나간다.
    func testVerticalMovementThroughTableCells() async throws {
        let table = try HwpSynthetic.table(
            cellWidth: 12000, rowHeights: [2000, 2000],
            cellParagraphs: [
                [[HwpSynthetic.textParagraph("가"), HwpSynthetic.textParagraph("나")],
                 [HwpSynthetic.textParagraph("다")]],
                [[HwpSynthetic.textParagraph("라")], [HwpSynthetic.textParagraph("마")]],
            ]
        )
        let laid = try await Self.lay([
            HwpSynthetic.textParagraph("앞"), Self.host(of: table), HwpSynthetic.textParagraph("뒤"),
        ])
        func visited(from cell: Int, _ direction: HwpEditorTextLocator.VerticalDirection) throws
            -> [String]
        {
            let path = HwpEditPath(
                section: 0, paragraph: 2, steps: [.init(control: 0, cell: cell, paragraph: 0)]
            )
            var caret = try HwpEditorCaret(position: XCTUnwrap(laid.locator.textPosition(
                for: HwpEditPosition(path: path, offset: 0)
            )))
            let preferredX = try XCTUnwrap(laid.geometry.editorCaretRect(
                at: caret.position, affinity: .downstream
            )).minX
            var texts: [String] = []
            for _ in 0 ..< 20 {
                guard let next = laid.locator.caret(
                    from: caret, moving: direction, preferredX: preferredX
                ) else { break }
                caret = next
                let ordinal = try XCTUnwrap(laid.geometry.unitOrdinal(of: next.position))
                texts.append(laid.geometry.units(forPage: next.position.pageIndex)[ordinal]
                    .attributedString.string)
            }
            return texts
        }
        expect(try visited(from: 0, .down).filter { !$0.contains("\u{FFFC}") }) == ["나", "라", "뒤"]
        expect(try visited(from: 1, .down).filter { !$0.contains("\u{FFFC}") }) == ["마", "뒤"]
        expect(try visited(from: 3, .up).filter { !$0.contains("\u{FFFC}") }) == ["다", "앞"]
    }

    /// 목록(본문·셀)마다 첫 줄에서 내려가면 그 목록의 모든 줄을 순서대로 한 번씩 지나고, 올라오면
    /// 거꾸로 같은 줄을 지난다. 끝없이 도는 이동도 여기서 걸린다.
    func testEveryLineOfNooriIsVisited() async throws {
        let laid = try await EditorFixture.lay(EditorFixture.hwp("noori"))
        var lists: [[HwpEditPath]] = []
        for path in laid.editablePaths() {
            if let index = lists.firstIndex(where: { $0[0].isInSameList(as: path) }) {
                lists[index].append(path)
            } else {
                lists.append([path])
            }
        }
        expect(lists.count) >= 10
        var total = 0
        for list in lists {
            let expected = try list.flatMap { try lines(of: $0, in: laid) }
            total += expected.count
            expect(try self.walk(.down, over: list, from: expected.first, in: laid)) == expected
            expect(try self.walk(.up, over: list, from: expected.last, in: laid))
                == expected.reversed()
        }
        expect(total) >= 60
    }

    private func lines(
        of path: HwpEditPath, in laid: EditorFixture.Laid
    ) throws -> [HwpEditorTextLocator.LineLocation] {
        let key = try XCTUnwrap(laid.locator.paragraphPath(for: path))
        let paragraph = try XCTUnwrap(laid.locator.laidOutParagraph(at: key, near: nil))
        return paragraph.fragments.flatMap { fragment in
            laid.geometry.drawnLines(
                pageIndex: fragment.pageIndex, unitOrdinal: fragment.unitOrdinal
            ).indices.map {
                HwpEditorTextLocator.LineLocation(
                    pageIndex: fragment.pageIndex, unitOrdinal: fragment.unitOrdinal, lineIndex: $0
                )
            }
        }
    }

    /// 목록을 벗어날 때까지 지난 줄. 문서 끝까지 가도 줄 수보다 많이 움직이지 않아야 한다.
    private func walk(
        _ direction: HwpEditorTextLocator.VerticalDirection,
        over list: [HwpEditPath],
        from start: HwpEditorTextLocator.LineLocation?,
        in laid: EditorFixture.Laid
    ) throws -> [HwpEditorTextLocator.LineLocation] {
        var caret = try XCTUnwrap(laid.locator.caret(XCTUnwrap(start), atX: 0))
        var visited: [HwpEditorTextLocator.LineLocation] = []
        var steps = 0
        while let path = laid.locator.editPosition(for: caret.position)?.path {
            if path.isInSameList(as: list[0]) {
                try visited.append(XCTUnwrap(laid.locator.lineLocation(of: caret)))
            }
            guard let next = laid.locator.caret(from: caret, moving: direction, preferredX: 0)
            else { break }
            caret = next
            steps += 1
            guard steps < 1000 else {
                fail("이동이 끝나지 않는다: \(list[0])")
                break
            }
        }
        return visited
    }

    func testLineStartAndEnd() async throws {
        let laid = try await Self.lay([
            HwpSynthetic.textParagraph("가나 \n다라"),
            HwpSynthetic.textParagraph(String(repeating: "가나다라마", count: 40)),
        ])
        func offsets(_ paragraph: Int, _ offset: Int, _ affinity: HwpCaretAffinity = .downstream)
            throws -> [Int]
        {
            let caret = try HwpEditorCaret(
                position: XCTUnwrap(laid.locator.textPosition(
                    for: HwpEditPosition(
                        path: HwpEditPath(section: 0, paragraph: paragraph), offset: offset
                    ),
                    affinity: affinity
                )),
                affinity: affinity
            )
            let start = try XCTUnwrap(laid.locator.lineStart(of: caret))
            let end = try XCTUnwrap(laid.locator.lineEnd(of: caret))
            // 한 번 더 눌러도 제자리다 — 접힌 줄의 끝에서 다음 줄 끝으로 미끄러지지 않는다.
            expect(laid.locator.lineEnd(of: end)) == end
            expect(laid.locator.lineStart(of: end)) == start
            return try [start, end].map {
                try XCTUnwrap(laid.locator.editPosition(for: $0.position)).offset
            }
        }
        // 줄 끝은 한 줄 끝(10)의 앞, 뒤 공백의 뒤다.
        expect(try offsets(1, 1)) == [0, 3]
        expect(try offsets(1, 4)) == [4, 6]
        let ordinal = try XCTUnwrap(laid.geometry.units(forPage: 0).indices.last)
        let lines = laid.geometry.drawnLines(pageIndex: 0, unitOrdinal: ordinal)
        let boundary = lines[1].stringRange.location
        expect(try offsets(2, 2)) == [0, boundary]
        expect(try offsets(2, boundary, .upstream)) == [0, boundary]
        expect(try offsets(2, boundary)) == [boundary, lines[2].stringRange.location]
    }

    private static func tableFrame(
        on page: Int, of laid: EditorFixture.Laid
    ) throws -> (origin: CGPoint, cells: [CGRect]) {
        let block = try XCTUnwrap(laid.document.pages[page].blocks.first { $0.kind == .table })
        guard case let .table(table) = block.payload else { return (.zero, []) }
        let origin = block.frame.origin
        return (origin, table.rows.flatMap(\.cells).map {
            $0.cellFrame.offsetBy(dx: origin.x, dy: origin.y)
        })
    }
}
