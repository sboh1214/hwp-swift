import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸 안의 글자처럼 취급 표 (`HwpTableLayout.PlacedNestedTable.anchored`) — 한글 12.30
    /// 실측(2026-12-25): 표의 바깥 상자(그려지는 높이 + 위·아래 바깥 여백)가 줄의 한 글자다. 종전에는 줄이
    /// 그 높이를 이미 담는데도 표를 문단 아래에 또 쌓아 뒤 글과 행을 덮었다.
    ///
    /// 칸 여백은 0이고 글줄은 줄 상자 10pt + 간격 6pt다. 표는 10pt 행 `rows`개, 저작 높이는 행마다
    /// 2.82pt라 그려지는 높이를 써야만 기대값이 나온다.
    final class HwpTableNestedInlineTests: XCTestCase {
        private typealias Inline = InlineTableActualHeightSupport
        private typealias Fit = HwpPageEndLineBoxFitTests

        /// 바깥 여백 — 왼쪽 3, 오른쪽 2, 위 4, 아래 5pt
        private static let margins: [CoreHwp.HWPUNIT16] = [300, 200, 400, 500]

        // MARK: 줄 안의 자리

        /// 표는 앞 글자 뒤, 줄 상단에서 위 바깥 여백만큼 아래에 놓이고, 줄이 표를 담은 만큼만 뒤 문단이
        /// 내려간다. 글 앞으로·글 뒤로 값과 오프셋은 글자처럼 취급 표에서 보지 않는다.
        func testTableSitsInItsLineAndIsCountedOnce() throws {
            let wraps: [CoreHwp.HwpCommonCtrlTextWrap] = [
                .topAndBottom, .inFrontOfText, .behindText,
            ]
            for wrap in wraps {
                var table = try Inline.staleTable(rows: 4, instanceId: 1, margins: Self.margins)
                table.commonCtrlProperty.propertyInfo.textWrap = wrap
                table.commonCtrlProperty.verticalOffset = 3000
                table.commonCtrlProperty.horizontalOffset = 3000
                let cell = try Self.cell([
                    try HwpSynthetic.textParagraph("앞"),
                    Inline.host(prefix: "가", table: table, suffix: "나"),
                    try HwpSynthetic.textParagraph("뒤"),
                ])
                let nested = try XCTUnwrap(cell.nestedTables.first)
                let anchor = try XCTUnwrap(
                    cell.paragraphs[1].frame.lines.first?.inlineAnchors.first
                )
                expect(nested.sitsInLine) == true
                expect(anchor.xOffset) > 5
                expect(nested.rect.minX).to(beCloseTo(anchor.xOffset + 3, within: 0.01))
                expect(nested.rect.minY).to(beCloseTo(16 + 4, within: 0.01))
                expect(nested.rect.height).to(beCloseTo(40, within: 0.01))
                // 그리는 문자열도 같은 높이를 예약한다 — 저작 높이면 글줄만 표 위쪽으로 올라간다.
                let marker = cell.paragraphs[1].attributedString.attribute(
                    HwpAttributedStringKey.inlineObjectHeight, at: 1, effectiveRange: nil
                ) as? NSNumber
                expect(marker?.doubleValue).to(beCloseTo(49, within: 0.01))
                // 표 줄 = 4 + 40 + 5, 간격 6 → 뒤 문단 16 + 55, 행 = 71 + 마지막 줄 상자 10
                expect(cell.paragraphs[2].rect.minY).to(beCloseTo(71, within: 0.01))
                expect(cell.cellFrame.height).to(beCloseTo(81, within: 0.01))
            }
        }

        /// 줄 캐시가 표를 담으면 그 높이를, 표보다 낮으면(낡은 저장본) 버리고 다시 잰 높이를 쓴다 —
        /// 어느 쪽이든 표와 뒤 문단의 자리가 같다. 표를 담는 캐시가 재현 문서의 꼴이다.
        func testFreshAndStaleLineCachesPlaceTheTableAlike() throws {
            for height: Int32 in [4900, 1000] {
                var host = try HwpSynthetic.cachedInlineControlParagraph(segments: [(0, height)])
                host.ctrlHeaderArray = [
                    .table(try Inline.staleTable(rows: 4, instanceId: 1, margins: Self.margins)),
                ]
                let cell = try Self.cell([host, try HwpSynthetic.textParagraph("뒤")])
                let nested = try XCTUnwrap(cell.nestedTables.first)
                expect(nested.rect.minY).to(beCloseTo(4, within: 0.01), description: "\(height)")
                expect(cell.paragraphs[1].rect.minY)
                    .to(beCloseTo(55, within: 0.01), description: "\(height)")
                expect(nested.rect.maxY) <= cell.paragraphs[1].rect.minY
            }
        }

        /// 한 줄에 선 두 표는 나란하고, 큰 표가 줄 높이를 정한다 (베이스라인 0.85 자리 맞춤).
        func testTwoTablesShareALine() throws {
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
            host.ctrlHeaderArray = [
                .table(try Inline.staleTable(rows: 4, instanceId: 1, width: 8000)),
                .table(try Inline.staleTable(rows: 2, instanceId: 2, width: 6000)),
            ]
            let cell = try Self.cell([host])
            expect(cell.nestedTables.count) == 2
            let first = cell.nestedTables[0].rect
            let second = cell.nestedTables[1].rect
            expect(second.minX).to(beCloseTo(first.maxX, within: 0.01))
            expect(first.minY).to(beCloseTo(0, within: 0.01))
            expect(second.minY).to(beCloseTo(0.85 * (40 - 20), within: 0.01))
            expect(cell.cellFrame.height).to(beCloseTo(40, within: 0.01))
        }

        /// 표 안의 표 안에서도 같은 규칙이다 — 안쪽 표가 키운 높이가 바깥 줄들의 예약에 실린다.
        func testInnerTableGrowsTheLinesAroundIt() throws {
            var middle = try Inline.staleTable(rows: 1, instanceId: 1)
            middle.cellArray[0].paragraphArray = [Inline.host(
                table: try Inline.staleTable(rows: 3, instanceId: 2, width: 5000), suffix: "안"
            )]
            let cell = try Self.cell([
                Inline.host(table: middle, suffix: ""), try HwpSynthetic.textParagraph("뒤"),
            ])
            let outer = try XCTUnwrap(cell.nestedTables.first)
            expect(outer.rect.height).to(beCloseTo(30, within: 0.01))
            let inner = try XCTUnwrap(outer.table.rows.first?.cells.first?.nestedTables.first)
            expect(inner.rect.minY).to(beCloseTo(0, within: 0.01))
            expect(cell.paragraphs[1].rect.minY).to(beCloseTo(36, within: 0.01))
        }

        /// 줄에 마커가 없는 표는 놓을 자리가 없으므로 종전대로 문단 아래에 쌓는다.
        func testTableWithoutAMarkerStillStacksBelow() throws {
            var host = try HwpSynthetic.textParagraph("앵커")
            host.ctrlHeaderArray = [.table(try Inline.staleTable(rows: 4, instanceId: 1))]
            let cell = try Self.cell([host, try HwpSynthetic.textParagraph("뒤")])
            let nested = try XCTUnwrap(cell.nestedTables.first)
            expect(nested.sitsInLine) == false
            expect(nested.rect.minY) >= cell.paragraphs[0].rect.minY + 10
            expect(cell.paragraphs[1].rect.minY) >= nested.rect.maxY
        }

        // MARK: 세로 정렬

        /// 세로 정렬은 줄까지로 잰다 — 아래 정렬 칸의 표 줄은 칸 바닥에 닿는다. 고정 줄 간격이 표보다
        /// 낮으면 한글도 줄 밖으로 나간 표를 세지 않아, 표가 칸 바닥을 넘는다.
        func testVerticalAlignmentMeasuresLineBoxes() throws {
            let host = Inline.host(
                table: try Inline.staleTable(rows: 4, instanceId: 1, margins: Self.margins),
                suffix: ""
            )
            let cell = try Self.cell([host], height: 10000, alignment: .bottom)
            let nested = try XCTUnwrap(cell.nestedTables.first)
            expect(nested.rect.maxY).to(beCloseTo(100 - 5, within: 0.01))

            var fixed = host
            fixed.paraHeader = try HwpSynthetic.outlineParaHeader(paraShapeId: 1, paraStyleId: 0)
            let index = try Fit.index(shape: Fit.fixedShape(points: 16))
            let tight = try Self.cell(
                [fixed, try HwpSynthetic.textParagraph("뒤")],
                height: 10000, alignment: .bottom, index: index
            )
            // 표 줄은 16pt만 나아가고, 뒤 글줄(10pt)이 칸 바닥에 선다 — 표는 그 아래로 넘친다.
            expect(tight.paragraphs.map(\.rect.minY)).to(equal([74, 90]))
            expect(tight.nestedTables.first?.rect.maxY) > 100
        }

        // MARK: 쪽 끝

        /// 쪽 끝에서는 표를 담은 **줄** 단위로 나뉜다 — 같은 문단의 앞 줄은 남고, 표 줄부터 다음 쪽이다.
        /// 표 줄이 들어가면 표도 남는다. 문단 id가 모두 같은 문서에서도 표는 제 줄을 따라간다.
        func testTableFollowsItsLineAcrossThePageEnd() throws {
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "가\n", suffix: "\n나")
            host.ctrlHeaderArray = [.table(try Inline.staleTable(rows: 4, instanceId: 1))]
            let row = try Self.row([host, host])
            expect(row.cells[0].nestedTables.map(\.rect.minY)).to(equal([16, 16 + 78]))

            // 줄: 글 0..10, 표 16..56, 글 62..72 / 둘째 문단은 78부터 같은 꼴
            for (remaining, lines, tables) in [(40, 1, 0), (60, 2, 1), (90, 4, 1), (140, 5, 2)] {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                    rows: [row][...], remaining: CGFloat(remaining)
                ))
                let top = try XCTUnwrap(fill.segment.first?.cells.first)
                let bottom = try XCTUnwrap(fill.replacement?.cells.first)
                expect(top.paragraphs.reduce(0) { $0 + $1.frame.lines.count })
                    .to(equal(lines), description: "\(remaining)")
                expect(top.nestedTables.count).to(equal(tables), description: "\(remaining)")
                expect(bottom.nestedTables.count).to(equal(2 - tables), description: "\(remaining)")
                // 아래로 간 표는 제 줄 상단(바깥 여백 0)에 그대로 붙어 있다.
                if tables == 0 {
                    expect(bottom.nestedTables[0].rect.minY)
                        .to(beCloseTo(bottom.paragraphs[0].rect.minY, within: 0.01))
                }
            }
        }

        /// 표 줄이 첫 줄인데 안 들어가면 행을 자르지 않는다.
        func testRowMovesWholeWhenItsFirstLineHoldsTheTable() throws {
            let host = Inline.host(
                table: try Inline.staleTable(rows: 4, instanceId: 1), suffix: "나"
            )
            let row = try Self.row([host, try HwpSynthetic.textParagraph("뒤")])
            expect(HwpTableSplitter.fillToPageEnd(rows: [row][...], remaining: 40)).to(beNil())
            expect(HwpTableSplitter.fillToPageEnd(rows: [row][...], remaining: 42)).toNot(beNil())
        }

        /// 고정 줄 간격이면 표가 제 줄 전진량 아래로 넘친다 — 넘친 만큼이 행을 못 자르게 막거나 문단째
        /// 밀지 않고, 줄 상자가 들어가는지로만 정한다.
        func testTableOverflowingAFixedLineFollowsItsLine() throws {
            var host = Inline.host(
                table: try Inline.staleTable(rows: 4, instanceId: 1), suffix: "나"
            )
            host.paraHeader = try HwpSynthetic.outlineParaHeader(paraShapeId: 1, paraStyleId: 0)
            let index = try Fit.index(shape: Fit.fixedShape(points: 16))
            let lines = try (0 ..< 4).map { try HwpSynthetic.textParagraph("줄 \($0)") }
            let row = try Self.row([lines[0], host] + lines[1...], index: index)
            // 줄 상단: 0 / 표 16(상자 40, 전진 16) / 32 / 48 / 64
            for (remaining, paragraphs, tables) in [(50, 1, 0), (60, 4, 1)] {
                let fill = try XCTUnwrap(HwpTableSplitter.fillToPageEnd(
                    rows: [row][...], remaining: CGFloat(remaining)
                ))
                let top = try XCTUnwrap(fill.segment.first?.cells.first)
                expect(top.paragraphs.count).to(equal(paragraphs), description: "\(remaining)")
                expect(top.nestedTables.count).to(equal(tables), description: "\(remaining)")
                expect(fill.replacement?.cells.first?.nestedTables.count) == 1 - tables
            }
            // 표 줄이 잇달으면 앞 표(16..56)가 잘리는 자리(둘째 표 줄 상단 32)를 지나 넘친다 — 그래도 자른다.
            let double = try Self.row([lines[0], host, host], index: index)
            let fill = try XCTUnwrap(
                HwpTableSplitter.fillToPageEnd(rows: [double][...], remaining: 60)
            )
            expect(fill.segment.first?.cells.first?.paragraphs.count) == 2
            expect(fill.segment.first?.cells.first?.nestedTables.count) == 1
            expect(fill.replacement?.cells.first?.nestedTables.count) == 1
        }

        /// 줄 안 표식은 사본을 떠도 남는다 — 정렬·쪽 나누기·반복 제목이 모두 사본을 뜬다.
        func testInlineMarkSurvivesCopies() throws {
            let cell = try Self.cell([
                Inline.host(table: try Inline.staleTable(rows: 1, instanceId: 1), suffix: ""),
            ])
            let nested = try XCTUnwrap(cell.nestedTables.first)
            expect(nested.sitsInLine) == true
            expect(nested.withRect(.zero).sitsInLine) == true
            expect(nested.withTable(nested.table).sitsInLine) == true
            expect(nested.withWrapperURL("https://example.com").sitsInLine) == true
        }

        // MARK: 도우미

        /// `paragraphs`를 담은 1×1 표(폭 300pt)의 칸
        private static func cell(
            _ paragraphs: [CoreHwp.HwpParagraph],
            height: UInt32 = 1000,
            alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top,
            index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) throws -> HwpTableCellFrame {
            try XCTUnwrap(try row(
                paragraphs, height: height, alignment: alignment, index: index
            ).cells.first)
        }

        private static func row(
            _ paragraphs: [CoreHwp.HwpParagraph],
            height: UInt32 = 1000,
            alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top,
            index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) throws -> HwpTableRowFrame {
            var table = HwpSynthetic.table(
                cellWidth: 30000, rowHeights: [height], cellParagraphs: [[paragraphs]]
            )
            table.cellArray[0].header.propertyInfo.verticalAlignment = alignment
            return try XCTUnwrap(try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: index
            ).get().rows.first)
        }
    }
#endif
