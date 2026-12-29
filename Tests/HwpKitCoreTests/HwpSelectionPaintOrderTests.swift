import CoreGraphics
@testable import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 겹쳐 그려진 글에서 점이 고르는 단위 — 블록 배열은 문서 순서라 위에 그려진 것이 뒤에 온다는 보장이 없다.
final class HwpSelectionPaintOrderTests: XCTestCase {
    /// 겹친 자리에서는 위에 그려진 블록의 글을 고른다 (PR 리뷰) — 평면, zOrder, 놓인 차례의 순이다.
    func testTheTopmostPaintedTextIsPicked() {
        typealias Layer = (plane: HwpBlockPaintPlane, zOrder: Int32)
        let cases: [(blocks: [Layer], topmost: Int)] = [
            ([(.normal, 0), (.normal, 0)], 1),
            ([(.front, 0), (.normal, 0)], 0),
            ([(.normal, 0), (.behind, 9)], 0),
            ([(.front, 2), (.front, 1), (.normal, 5)], 0),
            ([(.behind, 0), (.front, 1), (.front, 1), (.normal, 0)], 2),
        ]
        let frame = CGRect(x: 50, y: 100, width: 200, height: 20)
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        for (blocks, topmost) in cases {
            let page = HwpPage(
                size: CGSize(width: 595, height: 842),
                margins: HwpPageMargins(top: 0, left: 0, bottom: 0, right: 0),
                blocks: blocks.enumerated().map { index, layer in
                    AnyHwpBlock(
                        frame: frame, kind: .text,
                        attributedString: NSAttributedString(
                            string: "글 \(index)",
                            attributes: [kCTFontAttributeName as NSAttributedString.Key: font]
                        ),
                        paintPlane: layer.plane, zOrder: layer.zOrder
                    )
                },
                pageNumber: 1
            )
            let point = CGPoint(x: 55, y: 110)
            let picked = Self.geometry([page]).position(nearest: point, pageIndex: 0)
            expect(picked?.blockIndex).to(equal(topmost), description: "\(blocks)")
            // 누름 판정과 같은 블록이다.
            guard case let .text(hit, _)? = HwpHitTester().hit(page: page, point: point) else {
                fail("\(blocks): 글이 아니다")
                continue
            }
            expect(picked?.blockIndex).to(equal(hit), description: "\(blocks)")
        }
    }

    #if canImport(CoreText)
        /// 글 앞으로 표의 이어진 조각은 쪽의 본문보다 먼저 놓이지만, 눌러 고르는 것은 보이는 표의 글이다 (PR 리뷰).
        func testTextOfAContinuedFloatingTableIsPickedOverTheCoveredText() async throws {
            typealias Support = TablePageBreakSupport
            let covered = String(repeating: "가려진 본문 ", count: 200)
            let pages = try await Support.pages(bodyParagraphs: [
                try Support.host(rowCount: 20),
                try HwpSynthetic.textParagraph(covered), try HwpSynthetic.textParagraph(covered),
                try HwpSynthetic.textParagraph(covered),
            ])
            let index = 1
            let blocks = try XCTUnwrap(pages.dropFirst(index).first).blocks
            // 이어진 조각이 앞에 있고 그 아래에 본문이 깔려 있다.
            expect(blocks.first?.kind) == .table
            let geometry = Self.geometry(pages)
            let units = geometry.units(forPage: index)
            let cells = units.filter { blocks[$0.blockIndex].kind == .table }
            let body = units.filter { blocks[$0.blockIndex].kind == .text }
            expect(cells.count) >= 2
            var coveredCount = 0
            for cell in cells {
                let point = CGPoint(x: cell.rect.minX + 3, y: cell.rect.midY)
                coveredCount += body.contains { $0.rect.contains(point) } ? 1 : 0
                let picked = geometry.position(nearest: point, pageIndex: index)
                expect(picked?.blockIndex) == cell.blockIndex
                expect(picked?.unitIndex) == cell.unitIndex
            }
            expect(coveredCount) >= 2
        }
    #endif

    /// 단위의 상자는 단 폭 전체라, 위에 놓인 짧은 줄의 상자가 옆에 보이는 다른 글을 덮는다 — 그 자리에 보이는 글을 고른다
    /// (PR 리뷰). 칠한 칸에 가려진 글은 보이지 않으므로 그 칸의 글이다.
    func testTheVisibleTextIsPickedUnderAnEmptyPartOfAnotherParagraph() throws {
        let short = Self.text("짧은 줄")
        let long = Self.text(String(repeating: "옆으로 긴 줄 ", count: 4))
        let overShort = CGPoint(x: 55, y: 106)
        let overLong = CGPoint(x: 180, y: 106)
        let blank = CGPoint(x: 345, y: 106)
        let body = Self.block(short)
        // 글 뒤로 표 위의 본문, 본문 위의 글 앞으로 표
        try Self.expectPicks(
            [body, Self.table(long, plane: .behind)],
            [(overShort, 0), (overLong, 1), (blank, 0)]
        )
        try Self.expectPicks(
            [Self.table(short, plane: .front), Self.block(long)],
            [(overShort, 0), (overLong, 1), (blank, 0)]
        )
        let white = HwpRGBColor(red: 1, green: 1, blue: 1)
        try Self.expectPicks(
            [Self.table(short, plane: .front, fill: white), Self.block(long)],
            [(overShort, 0), (overLong, 0), (blank, 0)]
        )
    }

    /// 한 칸 안에서 겹친 문단도 보이는 글을 고른다.
    func testTheVisibleTextOfOverlappingCellParagraphsIsPicked() throws {
        let table = try Self.table(
            Self.text(String(repeating: "옆으로 긴 줄 ", count: 4)), Self.text("짧은 줄"),
            plane: .normal
        )
        let geometry = Self.geometry([Self.page([table])])
        for (x, unit) in [(55, 1), (180, 0), (345, 1)] {
            let picked = geometry.position(nearest: CGPoint(x: x, y: 106), pageIndex: 0)
            expect(picked?.unitIndex).to(equal(unit), description: "\(x)")
        }
    }

    /// 글자 위치로 옮겨진 글자는 옮겨진 자리에서 고른다 (PR 리뷰) — 줄 상자가 아니라 글자가 보이는 자리다. 제 상자 밖까지
    /// 나간 글자도 같다.
    func testShiftedGlyphsArePickedWhereTheyAreDrawn() {
        let shifted = NSMutableAttributedString(attributedString: Self.text("내린 글"))
        shifted.addAttribute(
            HwpAttributedStringKey.glyphBaselineOffset, value: NSNumber(value: -26),
            range: NSRange(location: 0, length: shifted.length)
        )
        let background = Self.text(String(repeating: "옆으로 긴 줄 ", count: 4))
        for height in [60, 14] as [CGFloat] {
            let blocks = [
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 300, height: height), kind: .text,
                    attributedString: shifted, paintPlane: .front
                ),
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: 126, width: 300, height: 20), kind: .text,
                    attributedString: background
                ),
            ]
            let geometry = Self.geometry([Self.page(blocks)])
            for (x, block) in [(55, 0), (180, 1)] {
                let picked = geometry.position(nearest: CGPoint(x: x, y: 132), pageIndex: 0)
                expect(picked?.blockIndex).to(equal(block), description: "\(height) \(x)")
            }
        }
    }

    /// 글자가 옮겨져도 음영은 제자리에 칠해진다 — 글자가 떠난 자리도 그 글의 것이다.
    func testTheShadeOfShiftedGlyphsStaysTheirs() {
        for isShaded in [false, true] {
            let shifted = NSMutableAttributedString(attributedString: Self.text("내린 글"))
            let range = NSRange(location: 0, length: shifted.length)
            shifted.addAttribute(
                HwpAttributedStringKey.glyphBaselineOffset, value: NSNumber(value: -26), range: range
            )
            if isShaded {
                shifted.addAttribute(
                    HwpAttributedStringKey.shadeColor, value: CGColor(gray: 0.8, alpha: 1), range: range
                )
            }
            let geometry = Self.geometry([Self.page([
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: 100, width: 300, height: 60), kind: .text,
                    attributedString: shifted, paintPlane: .front
                ),
                Self.block(Self.text(String(repeating: "옆으로 긴 줄 ", count: 4))),
            ])])
            for (x, block) in [(55, isShaded ? 0 : 1), (180, 1)] {
                let picked = geometry.position(nearest: CGPoint(x: x, y: 106), pageIndex: 0)
                expect(picked?.blockIndex).to(equal(block), description: "\(isShaded) \(x)")
            }
        }
    }

    /// 옮겨진 글자를 누르면 그 글자의 줄에서 고른다 (PR 리뷰) — 옮겨 간 자리에 있는 다음 줄의 끝이 아니다. 줄이 통째로 옮겨져
    /// 다음 줄이 비운 자리에 있어도 같다.
    func testShiftedGlyphsArePickedOnTheirOwnLine() {
        // 앞 두 줄은 글꼴이 같아 줄 높이만큼 내리면 다음 줄 자리에 꼭 놓인다.
        for shiftsWhole in [false, true] {
            let first = "WWWWWWWWWWWWWWWW"
            let text = NSMutableAttributedString(attributedString: Self.text(first + "\nWW\nWW"))
            let frame = CGRect(x: 50, y: 100, width: 300, height: 60)
            let block = { AnyHwpBlock(frame: frame, kind: .text, attributedString: text) }
            let plain = Self.geometry([Self.page([block()])])
            let lines = plain.drawnLines(pageIndex: 0, unitOrdinal: 0).map(\.selectionRect)
            expect(lines.count) == 3
            text.addAttribute(
                HwpAttributedStringKey.glyphBaselineOffset,
                value: NSNumber(value: Double(lines[0].minY - lines[1].minY)),
                range: NSRange(location: 0, length: shiftsWhole ? text.length : first.count)
            )
            let geometry = Self.geometry([Self.page([block()])])
            for x in [lines[1].maxX + 40, lines[1].minX + 3] {
                let picked = geometry.position(
                    nearest: CGPoint(x: x, y: lines[1].midY), pageIndex: 0
                )
                // 둘째 줄의 글자가 제자리에 있으면 겹친 자리에서는 나중에 그려진 그 줄이다.
                let isFirst = shiftsWhole || x > lines[1].maxX
                expect((picked?.characterOffset ?? .max) <= first.count)
                    .to(equal(isFirst), description: "\(shiftsWhole) \(x)")
            }
        }
    }

    /// 옮겨지지 않은 글자도 제 상자 밖으로 나갈 수 있다 (PR 리뷰) — 캐시 높이가 글꼴보다 짧은 칸의 글이다. 그 자리에서도
    /// 보이는 앞의 글을 고른다.
    func testGlyphsBelowAShortBoxArePickedWhereTheyAreDrawn() {
        let blocks = [
            AnyHwpBlock(
                frame: CGRect(x: 50, y: 100, width: 300, height: 4), kind: .text,
                attributedString: Self.text("낮은 글"), paintPlane: .front
            ),
            Self.block(Self.text(String(repeating: "옆으로 긴 줄 ", count: 4))),
        ]
        let geometry = Self.geometry([Self.page(blocks)])
        for (x, block) in [(55, 0), (180, 1)] {
            let picked = geometry.position(nearest: CGPoint(x: x, y: 109), pageIndex: 0)
            expect(picked?.blockIndex).to(equal(block), description: "\(x)")
        }
    }

    /// 리더 없는 탭이나 길게 늘어놓은 빈칸은 아무것도 그리지 않는다 (PR 리뷰) — 그 자리에 비쳐 보이는 뒤의 글을 고른다.
    /// 밑줄·음영처럼 빈칸에도 칠해지는 장식은 그린 것이고, 낱말 사이의 빈칸은 그 줄의 것이다.
    func testTheTextBehindAWideGapIsPicked() throws {
        let spaces = String(repeating: " ", count: 40)
        let underline = [HwpAttributedStringKey.underlineStyle: NSNumber(value: 1)]
        let leader = [HwpAttributedStringKey.tabLeader: NSNumber(value: 1)]
        let cases: [(gap: String, attributes: [NSAttributedString.Key: Any], isBlank: Bool)] = [
            ("\t\t\t", [:], true), (spaces, [:], true), (spaces, underline, false),
            ("\t\t\t", leader, false),
        ]
        for (gap, attributes, isBlank) in cases {
            for leads in [true, false] {
                let text = NSMutableAttributedString(attributedString: Self.text(
                    leads ? gap + "앞 글" : "앞 글" + gap + "뒤"
                ))
                let range = (text.string as NSString).range(of: gap)
                text.addAttributes(attributes, range: range)
                let geometry = Self.geometry([Self.page([
                    Self.block(Self.text(String(repeating: "옆으로 긴 줄 ", count: 4))),
                    try Self.table(text, plane: .front),
                ])])
                let line = try XCTUnwrap(geometry.drawnLines(pageIndex: 0, unitOrdinal: 1).first)
                let ends = [range.location, range.upperBound].map {
                    line.baselineOrigin.x + CTLineGetOffsetForStringIndex(line.line, $0, nil)
                }
                let label = "\(gap.count)자 \(attributes.keys) \(leads)"
                expect(ends[1] - ends[0]).to(beGreaterThan(50), description: label)
                func pick(_ x: CGFloat) -> Int? {
                    geometry.position(nearest: CGPoint(x: x, y: 106), pageIndex: 0)?.blockIndex
                }
                expect(pick((ends[0] + ends[1]) / 2)).to(equal(isBlank ? 0 : 1), description: label)
                // 글자와 낱말 사이 빈칸
                let word = (text.string as NSString).range(of: "앞 글").location
                for offset in 0 ..< 3 {
                    let x = [word + offset, word + offset + 1].map {
                        CTLineGetOffsetForStringIndex(line.line, $0, nil)
                    }.reduce(0, +) / 2
                    expect(pick(line.baselineOrigin.x + x)).to(equal(1), description: label)
                }
            }
        }
    }

    /// 겹친 블록이 많아도 블록마다 쪽의 글을 모두 훑지 않는다 (PR 리뷰).
    func testManyOverlappingBlocksAreIndexedOnce() {
        let count = 6000
        let blocks = (0 ..< count).map { Self.block(Self.text("글 \($0)")) }
        let geometry = Self.geometry([Self.page(blocks)])
        expect(geometry.units(forPage: 0).count) == count
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            let blank = geometry.position(nearest: CGPoint(x: 345, y: 106), pageIndex: 0)
            expect(blank?.blockIndex) == count - 1
        }
        print("HWP_PERF overlapped blocks: N=\(count) \(elapsed)")
        expect(elapsed) < .seconds(2)
    }

    /// 글을 끌어 고르는 동안 점마다 묻는다 (PR 리뷰) — 한 칸에 겹친 글이 많아도 쪽의 그리기 목록과 글줄을 다시 만들지
    /// 않는다.
    func testManyOverlappingParagraphsAreMeasuredOnce() throws {
        let count = 1500
        let block = try Self.table((0 ..< count).map { Self.text("글 \($0)") }, plane: .normal)
        let geometry = Self.geometry([Self.page([block])])
        let blank = CGPoint(x: 345, y: 106)
        expect(geometry.position(nearest: blank, pageIndex: 0)?.unitIndex) == count - 1
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for step in 0 ..< 100 {
                let point = CGPoint(x: 340 + CGFloat(step) / 20, y: 106)
                expect(geometry.position(nearest: point, pageIndex: 0)?.unitIndex) == count - 1
            }
        }
        print("HWP_PERF overlapped selection: N=\(count) 100 points \(elapsed)")
        expect(elapsed) < .seconds(3)
    }

    private static func expectPicks(
        _ blocks: [AnyHwpBlock], _ picks: [(point: CGPoint, block: Int)]
    ) throws {
        let geometry = geometry([page(blocks)])
        expect(geometry.units(forPage: 0).map(\.blockIndex)) == [0, 1]
        for pick in picks {
            expect(geometry.position(nearest: pick.point, pageIndex: 0)?.blockIndex)
                .to(equal(pick.block), description: "\(pick.point)")
        }
    }

    /// 여기부터는 `HwpSelectionInkTests`도 쓴다.
    static let frame = CGRect(x: 50, y: 100, width: 300, height: 20)

    static func text(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            kCTFontAttributeName as NSAttributedString.Key:
                CTFontCreateWithName("Helvetica" as CFString, 12, nil),
        ])
    }

    static func block(_ text: NSAttributedString) -> AnyHwpBlock {
        AnyHwpBlock(frame: frame, kind: .text, attributedString: text)
    }

    /// 겹쳐 놓인 문단들을 담은 한 칸 표
    private static func table(
        _ texts: NSAttributedString..., plane: HwpBlockPaintPlane, fill: HwpRGBColor? = nil
    ) throws -> AnyHwpBlock {
        try table(texts, plane: plane, fill: fill)
    }

    static func table(
        _ texts: [NSAttributedString], plane: HwpBlockPaintPlane, fill: HwpRGBColor? = nil,
        images: [HwpCellImage] = []
    ) throws -> AnyHwpBlock {
        let model = try XCTUnwrap(TablePageEndCutPerformanceTests.row(paragraphCount: 1).cells.first)
        let bounds = CGRect(origin: .zero, size: frame.size)
        let paragraph = try XCTUnwrap(model.paragraphs.first)
        let cell = HwpTableCellFrame(
            cellFrame: bounds, row: 0, column: 0, rowSpan: 1, columnSpan: 1,
            paragraphs: texts.map {
                HwpLaidOutParagraph(
                    attributedString: $0, frame: paragraph.frame, rect: bounds, paragraphId: 0
                )
            },
            borders: model.borders, fillColor: fill, nestedTables: [], images: images, shapes: [],
            textboxes: []
        )
        return AnyHwpBlock(
            frame: frame, kind: .table, payload: .table(HwpTableFrame(
                outerFrame: bounds, rows: [HwpTableRowFrame(rowFrame: bounds, cells: [cell])],
                borderColor: HwpRGBColor(red: 0, green: 0, blue: 0), borderWidth: 0
            )), paintPlane: plane
        )
    }

    static func page(_ blocks: [AnyHwpBlock]) -> HwpPage {
        HwpPage(
            size: CGSize(width: 595, height: 842),
            margins: HwpPageMargins(top: 0, left: 0, bottom: 0, right: 0), blocks: blocks,
            pageNumber: 1
        )
    }

    static func geometry(_ pages: [HwpPage]) -> HwpSelectionGeometry {
        HwpSelectionGeometry(document: HwpDocument(
            pages: pages, metadata: HwpDocumentMetadata(pageCount: pages.count),
            unsupportedElements: []
        ))
    }
}
