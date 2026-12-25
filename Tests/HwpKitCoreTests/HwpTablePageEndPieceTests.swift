import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에서 가른 칸 조각의 내용 기하 (`HwpTableCellPieces`) — 문단 위 간격과, 저장본 줄 캐시가 우리 줄
    /// 나눔과 다른 문단. 글줄은 줄 상자 10pt + 간격 6pt다.
    final class HwpTablePageEndPieceTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 통째로 다음 조각으로 가는 문단은 문단 위 간격을 조각 맨 위에서도 지킨다 — 한글 12.30 실측
        /// (2026-12-25, 간격 20pt). 문단 안에서 갈린 나머지 줄에는 간격이 없다.
        func testMovedParagraphKeepsItsSpacingBefore() throws {
            // 저장값은 두 배다 — 1번은 문단 위 10pt
            let index = try Self.index(shapes: [0, 1].reduce(into: [:]) {
                $0[$1] = CoreHwp.HwpParaShape(
                    property1: 0, marginLeft: 0, paragraphSpacingTop: Int32($1) * 2000,
                    tabDefId: 0, lineSpacing2: 160
                )
            })
            for (text, movesWhole) in [("간격", true), (String(repeating: "가", count: 60), false)] {
                var spaced = try HwpSynthetic.textParagraph(text)
                spaced.paraHeader = try HwpSynthetic.outlineParaHeader(
                    paraShapeId: 1, paraStyleId: 0
                )
                let rows = try Self.rows([try HwpSynthetic.textParagraph("앞"), spaced], index: index)
                let paragraphs = rows[0].cells[0].paragraphs
                expect(paragraphs[1].rect.minY - paragraphs[0].rect.maxY)
                    .to(beCloseTo(10, within: 0.01))
                // 앞 16 + 간격 10 + 줄 상자 10 = 36
                let cut: CGFloat = movesWhole ? 30 : 40
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: cut)
                )
                let next = try XCTUnwrap(fill.replacement)
                let first = try XCTUnwrap(next.cells[0].paragraphs.first)
                let lead: CGFloat = movesWhole ? 10 : 0
                expect(first.rect.minY - next.rowFrame.minY).to(beCloseTo(lead, within: 0.01))
                if movesWhole {
                    // 행 높이에도 든다: 간격 10 + 줄 상자 10
                    expect(next.rowFrame.height).to(beGreaterThanOrEqualTo(20 - 0.01))
                }
            }
        }

        /// 저장본 줄 캐시로 잰 높이가 우리 줄 수보다 작은 문단은, 캐시 높이가 들어가면 가르지 않고 갈라도 두
        /// 조각의 높이가 양수다 — 줄 전진량만 더하면 아래 조각의 높이가 음수가 된다.
        func testParagraphShorterThanItsLinesKeepsValidPieces() throws {
            let text = String(repeating: "가", count: 80)
            for (cachedLines, cut, splits) in [(1, CGFloat(28), false), (2, 28, false), (3, 28, true)] {
                let paragraph = try HwpSynthetic.lineSegParagraph(
                    text, segments: (0 ..< cachedLines).map { (Int32($0) * 1600, 1000) }
                )
                let rows = try Self.rows([paragraph, try HwpSynthetic.textParagraph("뒤")])
                let whole = rows[0].cells[0].paragraphs[0]
                expect(whole.frame.lines.count) > cachedLines
                expect(whole.rect.height).to(beCloseTo(CGFloat(cachedLines) * 16, within: 0.5))
                let label = "캐시 \(cachedLines)줄"
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: cut), label
                )
                let top = try XCTUnwrap(fill.segment.first?.cells.first?.paragraphs)
                let next = try XCTUnwrap(fill.replacement)
                let bottom = next.cells[0].paragraphs
                expect(top.count + bottom.count).to(equal(splits ? 3 : 2), description: label)
                expect((top + bottom).allSatisfy { $0.rect.height > 0 })
                    .to(beTrue(), description: label)
                expect((top + bottom).filter { $0.attributedString.string != "뒤" }
                    .reduce(0) { $0 + $1.rect.height })
                    .to(beCloseTo(whole.rect.height, within: 0.01), description: label)
                // 아래 조각의 문단들은 행 안에서 위부터 겹치지 않고 선다.
                var cursor = next.rowFrame.minY
                for paragraph in bottom {
                    expect(paragraph.rect.minY)
                        .to(beGreaterThanOrEqualTo(cursor - 0.01), description: label)
                    cursor = paragraph.rect.maxY
                }
            }
        }

        /// 300pt 도형을 `index`번째 문단에 단 세 문단 칸 하나짜리 행.
        private static func rowsWithShape(
            at index: Int, wrap: CoreHwp.HwpCommonCtrlTextWrap, restricted: Bool,
            relativeTo: CoreHwp.HwpCommonCtrlVerticalRelativeTo = .paragraph
        ) throws -> [HwpTableRowFrame] {
            var shape = HwpSynthetic.floatingShapeObject(
                width: 5000, height: 30000, verticalRelativeTo: relativeTo, textWrap: wrap
            )
            shape.commonCtrlProperty.propertyInfo.restrictInPage = restricted
            var paragraphs = try Support.lines("줄", 3)
            paragraphs[index].ctrlHeaderArray = [.genShapeObject(shape)]
            return try rows(paragraphs, rowHeight: 4800)
        }

        /// 쪽 영역 안으로 제한하지 않은 글 앞·뒤로 개체와 쪽에 걸린 개체는 이어지는 조각을 키우지 않는다 —
        /// 큰 워터마크 하나로 쪽이 늘었다. 제한한 겹침 개체와 자리를 차지하는 개체는 키운다 (한글 12.30 실측).
        func testUnrestrictedOverlaysDoNotGrowTheContinuation() throws {
            struct Placement {
                let wrap: CoreHwp.HwpCommonCtrlTextWrap
                let restricted: Bool
                var relativeTo = CoreHwp.HwpCommonCtrlVerticalRelativeTo.paragraph
                let grows: Bool
            }
            for placement in [
                Placement(wrap: .behindText, restricted: false, grows: false),
                Placement(wrap: .inFrontOfText, restricted: false, grows: false),
                Placement(wrap: .behindText, restricted: true, relativeTo: .page, grows: false),
                Placement(wrap: .behindText, restricted: true, grows: true),
                Placement(wrap: .inFrontOfText, restricted: true, grows: true),
                Placement(wrap: .topAndBottom, restricted: true, grows: true),
            ] {
                let label = "\(placement)"
                let rows = try Self.rowsWithShape(
                    at: 1, wrap: placement.wrap, restricted: placement.restricted,
                    relativeTo: placement.relativeTo
                )
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 14), label
                )
                let next = try XCTUnwrap(fill.replacement)
                expect(fill.segment[0].cells[0].paragraphs.count).to(equal(1), description: label)
                expect(next.cells[0].shapes.count + next.cells[0].textboxes.count)
                    .to(equal(1), description: label)
                expect(next.rowFrame.height > 290)
                    .to(equal(placement.grows), description: label)
            }
        }

        /// 그런 개체는 쪽 끝에 걸쳐도 행이 갈리는 것을 막지 않는다 — 한글은 글을 줄 단위로 나누고 개체를 앵커
        /// 쪽에 넘친 채 둔다 (한글 12.30 실측). 칸이 담는 개체에 걸리면 행째 넘긴다.
        func testUnrestrictedOverlaysDoNotKeepTheRowWhole() throws {
            for (restricted, cuts) in [(false, true), (true, false)] {
                let rows = try Self.rowsWithShape(at: 0, wrap: .behindText, restricted: restricted)
                let fill = HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 14)
                expect(fill != nil).to(equal(cuts), description: "제한 \(restricted)")
                guard let fill else { continue }
                let top = fill.segment[0].cells[0]
                expect(top.shapes.count + top.textboxes.count) == 1
                expect(top.cellFrame.height).to(beCloseTo(14, within: 0.01))
            }
        }

        /// 그런 개체는 세로 오프셋이 있어도 앵커 문단과 같은 조각에 남는다 — 그려진 자리로 가르면 이 쪽에 있어야
        /// 할 도형이 다음 쪽으로 가거나 그 반대가 된다.
        func testUnrestrictedOverlaysStayWithTheirAnchorParagraph() throws {
            for relativeTo in [CoreHwp.HwpCommonCtrlVerticalRelativeTo.paragraph, .page] {
                for (index, offset) in [(0, Int32(2000)), (1, -1500), (1, 0), (2, -3000)] {
                    var shape = HwpSynthetic.floatingShapeObject(
                        width: 5000, height: 500, verticalRelativeTo: relativeTo,
                        verticalOffset: offset, textWrap: .inFrontOfText
                    )
                    shape.commonCtrlProperty.propertyInfo.restrictInPage = false
                    var paragraphs = try Support.lines("줄", 3)
                    paragraphs[index].ctrlHeaderArray = [.genShapeObject(shape)]
                    let rows = try Self.rows(paragraphs, rowHeight: 4800)
                    let whole = rows[0].cells[0]
                    let fill = try XCTUnwrap(
                        HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 14)
                    )
                    let pieces = [fill.segment[0], try XCTUnwrap(fill.replacement)].map { $0.cells[0] }
                    let label = "\(relativeTo), \(index)번째 문단, \(offset)"
                    let drawn = pieces.map { $0.shapes.map(\.rect) + $0.textboxes.map(\.rect) }
                    expect(drawn.map(\.count))
                        .to(equal(index == 0 ? [1, 0] : [0, 1]), description: label)
                    // 앵커 문단과의 거리도 그대로다.
                    let piece = index == 0 ? 0 : 1
                    let anchor = pieces[piece].paragraphs[index - piece].rect.minY
                    let original = whole.shapes.map(\.rect) + whole.textboxes.map(\.rect)
                    expect(drawn[piece].first.map { $0.minY - anchor }).to(beCloseTo(
                        original[0].minY - whole.paragraphs[index].rect.minY, within: 0.01
                    ), description: label)
                }
            }
        }

        /// 저장본 줄 캐시로 잰 문단은 캐시의 마지막 줄 상자가 정본이다 — 문단 아래 간격까지 글로 세면 들어가는
        /// 문단을 가른다.
        func testCachedParagraphEndsAtItsLastLineBox() throws {
            // 저장값은 두 배다 — 문단 아래 10pt
            let index = try Self.index(shapes: [0: CoreHwp.HwpParaShape(
                property1: 0, marginLeft: 0, paragraphSpacingBottom: 2000, tabDefId: 0,
                lineSpacing2: 160
            )])
            for length in [30, 80] {
                let paragraph = try HwpSynthetic.lineSegParagraph(
                    String(repeating: "가", count: length), segments: [(0, 1000)]
                )
                let rows = try Self.rows(
                    [paragraph, try HwpSynthetic.textParagraph("뒤")], index: index
                )
                let whole = rows[0].cells[0].paragraphs[0]
                expect(whole.frame.lines.count) > 1
                // 줄 상자 10 + 줄 간격 6 + 문단 아래 10
                expect(whole.rect.height).to(beCloseTo(26, within: 0.01))
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 14)
                )
                expect(fill.segment[0].cells[0].paragraphs.map(\.frame.lines.count))
                    .to(equal([whole.frame.lines.count]), description: "\(length)자")
                expect(fill.replacement?.cells[0].paragraphs.map(\.attributedString.string))
                    .to(equal(["뒤"]), description: "\(length)자")
            }
        }

        /// 문단 아래 간격이 커서 우리 줄들이 문단 높이 안에 다 들어가도, 캐시의 마지막 줄 상자가 정본이다.
        func testSpacingAfterDoesNotHideLinesPastTheCache() throws {
            let index = try Self.index(shapes: [0: CoreHwp.HwpParaShape(
                property1: 0, marginLeft: 0, paragraphSpacingBottom: 6000, tabDefId: 0,
                lineSpacing2: 160
            )])
            for length in [30, 45, 60, 80] {
                let paragraph = try HwpSynthetic.lineSegParagraph(
                    String(repeating: "가", count: length), segments: [(0, 1000)]
                )
                let rows = try Self.rows(
                    [paragraph, try HwpSynthetic.textParagraph("뒤")], index: index
                )
                let whole = rows[0].cells[0].paragraphs[0]
                expect(whole.frame.lines.count) > 1
                // 줄 상자 10 + 줄 간격 6 + 문단 아래 30
                expect(whole.rect.height).to(beCloseTo(46, within: 0.01))
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 14)
                )
                expect(fill.segment[0].cells[0].paragraphs.map(\.frame.lines.count))
                    .to(equal([whole.frame.lines.count]), description: "\(length)자")
            }
        }

        /// 저장본의 줄이 우리 줄보다 많은 문단(글꼴이 달라 한 줄로 줄었다)도 캐시의 마지막 줄 상자까지 차지한다 —
        /// 우리 줄만 보면 가른 조각의 가운데·아래 정렬이 표를 놓을 때와 달라지고, 뒤 줄의 높이가 사라진다.
        func testParagraphWithFewerLinesThanItsCacheKeepsItsExtent() throws {
            // 캐시 두 줄: 줄 상자 바닥 26, 문단 32
            let cached = try HwpSynthetic.lineSegParagraph("한 줄", segments: [(0, 1000), (1600, 1000)])
            let line = try HwpSynthetic.textParagraph("앞")
            for (alignment, share) in [
                (CoreHwp.HwpListHeaderVerticalAlignment.bottom, CGFloat(1)), (.center, 0.5),
            ] {
                var table = HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [20000],
                    cellParagraphs: [[[line, cached, line, line]]]
                )
                table.cellArray[0].header.propertyInfo.verticalAlignment = alignment
                let rows = try Self.rows(table, index: Self.index(lineSpacing: 160))
                expect(rows[0].cells[0].paragraphs[1].frame.lines.count) == 1
                expect(rows[0].cells[0].paragraphs[1].rect.height).to(beCloseTo(32, within: 0.01))
                // 앞 16 + 캐시 상자 26 = 42는 들어가고, 다음 줄(48 + 10)은 안 들어간다.
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 56)
                )
                let top = fill.segment[0].cells[0]
                expect(top.paragraphs.count).to(equal(2), description: "\(alignment)")
                expect(top.paragraphs[0].rect.minY - top.cellFrame.minY)
                    .to(beCloseTo((56 - 42) * share, within: 0.01), description: "\(alignment)")
            }
            // 캐시의 둘째 줄이 안 들어가면 문단째 넘어가고, 다음 조각이 그 높이를 담는다.
            let rows = try Self.rows([line, cached], rowHeight: 4200)
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 30))
            expect(fill.segment[0].cells[0].paragraphs.count) == 1
            expect(fill.replacement?.cells[0].paragraphs.count) == 1
            expect(fill.replacement?.rowFrame.height).to(beCloseTo(26, within: 0.01))
        }

        /// 칸의 첫 문단이면 그 첫 줄이 들어가는 한 행을 가른다 (한글의 규칙) — 저장본의 줄이 더 많다고 행째 넘기지
        /// 않는다.
        func testFirstLineOfATallerCacheStillStartsTheRow() throws {
            let cached = try HwpSynthetic.lineSegParagraph("한 줄", segments: [(0, 1000), (1600, 1000)])
            let rows = try Self.rows([cached, try HwpSynthetic.textParagraph("뒤")])
            let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 20))
            expect(fill.segment[0].cells[0].paragraphs.map(\.attributedString.string)) == ["한 줄"]
            expect(fill.replacement?.cells[0].paragraphs.map(\.attributedString.string)) == ["뒤"]
            expect(HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 11)).to(beNil())
        }

        /// 가른 조각의 세로 정렬도 표를 놓을 때처럼 **마지막 줄** 상자에 맞춘다 — 겹쳐서 더 아래까지 내려가는 앞
        /// 줄은 칸 밖으로 흐른다 (#193 한글 실측).
        func testPieceIsAlignedByItsLastLineBox() throws {
            for (alignment, share) in [
                (CoreHwp.HwpListHeaderVerticalAlignment.bottom, CGFloat(1)), (.center, 0.5),
            ] {
                for cached in [false, true] {
                    var table = try HwpSynthetic.table(
                        cellWidth: 20000, rowHeights: [20000], cellParagraphs: [[(0 ..< 3).map {
                            _ in try HwpContainerContentExtentTests
                                .overlappingParagraph(cached: cached)
                        }]]
                    )
                    table.cellArray[0].header.propertyInfo.verticalAlignment = alignment
                    let rows = try Self.rows(
                        table, index: HwpContainerContentExtentTests.overlappingIndex()
                    )
                    // 문단마다 30pt 줄(16pt 간격)과 10pt 줄이다 — 문단은 32pt, 마지막 줄 상자의 바닥은 26pt다.
                    let fill = try XCTUnwrap(
                        HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 40)
                    )
                    let pieces = (fill.segment + fill.replacements).map { $0.cells[0] }
                    let label = "\(alignment), 캐시 \(cached)"
                    expect(pieces.map(\.paragraphs.count)).to(equal([1, 2]), description: label)
                    for cell in pieces {
                        let placement = cell.contentPlacement
                        let content = 32 * CGFloat(cell.paragraphs.count - 1) + 26
                        let slack = cell.cellFrame.height - placement.topMargin
                            - placement.bottomMargin - content
                        expect(cell.paragraphs[0].rect.minY - cell.cellFrame.minY).to(
                            beCloseTo(placement.topMargin + slack * share, within: 0.01),
                            description: label
                        )
                    }
                }
            }
        }

        /// 줄 간격이 글자보다 좁은 문단은 마지막 줄 상자가 문단 바닥 아래로 나간다 — 아래 정렬한 조각도 그
        /// 상자까지 담는다.
        func testTightLastLineStaysInsideABottomAlignedPiece() throws {
            let index = try Self.index(lineSpacing: 60)
            for bottom in [true, false] {
                var table = try HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [6000],
                    cellParagraphs: [[try ["가", "나", "다"].map(HwpSynthetic.textParagraph)]]
                )
                if bottom {
                    table.cellArray[0].header.propertyInfo.verticalAlignment = .bottom
                }
                let rows = try Self.rows(table, index: index)
                let whole = rows[0].cells[0].paragraphs[0]
                expect(whole.rect.height).to(beCloseTo(6, within: 0.01))
                let fill = try XCTUnwrap(
                    HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 18)
                )
                for row in fill.segment + fill.replacements {
                    guard let last = row.cells[0].paragraphs.last,
                          let line = last.frame.lines.last else { continue }
                    expect(last.rect.minY + line.boxHeight)
                        .to(beLessThanOrEqualTo(row.cells[0].cellFrame.maxY + 0.01))
                }
            }
        }

        /// 병합 칸에 모두 가려져 시작하는 칸이 없는 행도 쪽 끝에서 갈린다 — 통째로 미루면 앞 행을 쪽 끝까지
        /// 늘이고도 그 행의 높이를 다음 쪽에서 다시 다 쓴다.
        func testFullyCoveredRowIsCutWithItsSpan() throws {
            var table = try HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [2000, 30000],
                cellParagraphs: [[try Support.lines("줄", 3)], [try Support.lines("빈", 1)]]
            )
            table.cellArray[0].header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 0, rowAddress: 0, rowSpan: 2, width: 20000, height: 32000
            )
            table.cellArray.remove(at: 1)
            let rows = try Self.rows(table)
            let total = try XCTUnwrap(rows.last).rowFrame.maxY
            let fill = try XCTUnwrap(
                HwpTableSplitter.fillToPageEnd(rows: rows[...], remaining: 200)
            )
            let top = try XCTUnwrap(fill.segment.last).rowFrame.maxY - rows[0].rowFrame.minY
            expect(top).to(beCloseTo(200, within: 0.01))
            var rest = rows[...]
            fill.advance(&rest)
            let first = try XCTUnwrap(rest.first)
            let bottom = try XCTUnwrap(rest.last).rowFrame.maxY - first.rowFrame.minY
            expect(top + bottom).to(beCloseTo(total, within: 0.01))
            expect(first.cells.first?.cellFrame.maxY)
                .to(beCloseTo(first.rowFrame.minY + bottom, within: 0.01))
        }

        static func index(lineSpacing: UInt32) throws -> HwpIndex {
            try index(shapes: [0: CoreHwp.HwpParaShape(
                property1: 0, marginLeft: 0, lineSpacing: Int32(lineSpacing), tabDefId: 0,
                lineSpacing2: lineSpacing
            )])
        }

        private static func index(shapes: [UInt32: CoreHwp.HwpParaShape]) throws -> HwpIndex {
            HwpIndex(
                charShapes: [0: try HwpNumberingHeadingRenderTests.charShape(baseSize: 1000)],
                paraShapes: shapes,
                borderFills: [:], tabDefs: [:], styles: [:], bullets: [:], numberings: [:],
                binData: [:], faceNamesKorean: [:], faceNamesEnglish: [:], faceNamesChinese: [:],
                faceNamesJapanese: [:], faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
        }

        private static func rows(
            _ paragraphs: [CoreHwp.HwpParagraph], rowHeight: CoreHwp.HWPUNIT = 8000,
            index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) throws -> [HwpTableRowFrame] {
            try rows(HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [rowHeight], cellParagraphs: [[paragraphs]]
            ), index: index)
        }

        private static func rows(
            _ table: CoreHwp.HwpTable, index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) throws -> [HwpTableRowFrame] {
            try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: index
            ).get().rows
        }
    }
#endif
