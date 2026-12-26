import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸 안에서 캡션 있는 표를 쌓는 자리와, 함께 겹치는 개체의 순서.
    final class HwpNestedCaptionStackTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 문단들을 담은 한 칸짜리 표의 칸.
        private func cell(
            _ paragraphs: [CoreHwp.HwpParagraph], index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile()),
            height: UInt32 = 100, alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top
        ) async throws -> HwpTableCellFrame {
            var table = HwpSynthetic.placed(
                try Support.table(caption: nil, cell: paragraphs), treatAsChar: false
            )
            table.cellArray[0].header.cellProperty?.height = height
            table.cellArray[0].header.propertyInfo.verticalAlignment = alignment
            let blocks = try await Support.pages(
                in: [Support.section([Support.host(table)])], index: index
            ).flatMap(\.blocks)
            return try XCTUnwrap(blocks.lazy.compactMap { block -> HwpTableCellFrame? in
                guard case let .table(frame) = block.payload else { return nil }
                return frame.rows.first?.cells.first
            }.first)
        }

        /// 줄 간격이 글자보다 좁은 줄 아래에 쌓는 캡션 표는 그 줄의 글과도, 다음 문단과도 겹치지 않는다.
        func testStackedTableStaysBelowATightLine() async throws {
            let shape = CoreHwp.HwpParaShape(
                property1: 0, marginLeft: 0, lineSpacing: 60, tabDefId: 0, lineSpacing2: 60
            )
            let index = try HwpNumberingHeadingRenderTests.index(paraShape: shape)
            for direction in [Support.Direction.top, .bottom] {
                var host = try HwpSynthetic.columnCacheParagraph("앞", segments: [], paraShapeId: 1)
                host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(direction)), treatAsChar: false
                ))]
                let after = try HwpSynthetic.columnCacheParagraph(
                    "다음", segments: [], paraShapeId: 1
                )
                let cell = try await cell([host, after], index: index)
                let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                // 줄 상자는 10pt이고 전진량은 6pt다.
                expect(cell.paragraphs[0].rect.height).to(beCloseTo(6, within: 0.01))
                expect(box.minY).to(beCloseTo(
                    cell.paragraphs[0].rect.minY + 10, within: 0.01
                ), description: "\(direction)")
                expect(cell.paragraphs[1].rect.minY)
                    .to(beCloseTo(box.maxY, within: 0.01), description: "\(direction)")
                expect(cell.paragraphs[1].rect.minY + 10)
                    .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: "\(direction)")
            }
        }

        /// 저장된 줄에 안 담겨 쌓는 표는 글자처럼 취급해도 제 글자를 글로 보지 않는다. 글이 없으면 다음 문단이
        /// 비워 둔 자리에 놓여 다음 문단이 저장된 자리에 남는다.
        func testInlineTableStackedBelowABlankLineUsesTheSavedGap() async throws {
            for direction in [Support.Direction.top, .bottom] {
                // 표와 캡션은 38pt다. 글이 있으면 10pt 줄과 6pt 줄 간격이 더해진다.
                for (prefix, distance, gap) in [("", CGFloat(45), CGFloat(0)), ("앞", 54, 6)] {
                    var host = try HwpSynthetic.columnCacheParagraph(prefix, segments: [
                        .init(textIndex: 0, location: 0, height: 1000, width: 40000),
                    ])
                    host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
                    var table = HwpSynthetic.placed(
                        try Support.table(caption: Support.caption(direction))
                    )
                    table.commonCtrlProperty.width = 20000
                    table.commonCtrlProperty.height = 2000
                    host.ctrlHeaderArray = [.table(table)]
                    let after = try HwpSynthetic.columnCacheParagraph("다음", segments: [
                        .init(textIndex: 0, location: 4500, height: 1000, width: 40000),
                    ])
                    let cell = try await cell([host, after])
                    let name = "\(direction) \(prefix)"
                    let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                    expect(box.height).to(beCloseTo(38, within: 0.01), description: name)
                    let (first, last) = (cell.paragraphs[0].rect, cell.paragraphs[1].rect)
                    expect(last.minY - first.minY)
                        .to(beCloseTo(distance, within: 0.01), description: name)
                    expect(box.maxY).to(beCloseTo(last.minY - gap, within: 0.01), description: name)
                }
            }
        }

        /// 저장된 줄에서 글 뒤에 있던 표도 줄이 갈리면 앞 글줄을 덮지 않는다.
        func testTableWrappedToItsOwnLineClearsTheTextBeforeIt() async throws {
            for direction in [Support.Direction.top, .bottom, .left] {
                for lineCount in 1 ... 3 {
                    let text = String(repeating: "가", count: lineCount * 12)
                    var host = try HwpSynthetic.columnCacheParagraph(text, segments: [
                        .init(textIndex: 0, location: 0, height: 3800, width: 40000),
                    ])
                    host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
                    host.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                        try Support.table(caption: Support.caption(direction))
                    ))]
                    let after = try HwpSynthetic.columnCacheParagraph("다음", segments: [
                        .init(textIndex: 0, location: 4400, height: 1000, width: 40000),
                    ])
                    let cell = try await cell([host, after])
                    let name = "\(direction) \(lineCount)"
                    let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                    let drawn = try XCTUnwrap(cell.paragraphs.first)
                    // 10pt 글자의 줄 상자는 베이스라인 아래로 1.5pt까지다.
                    let bottom = try XCTUnwrap(HwpDrawnTextLayout.lines(
                        attributedString: drawn.attributedString,
                        origin: drawn.rect.origin, lineWidth: drawn.rect.width
                    ).dropLast().last).baselineOrigin.y + 1.5
                    expect(box.minY).to(beGreaterThanOrEqualTo(bottom - 0.01), description: name)
                    let last = try XCTUnwrap(cell.paragraphs.last).rect
                    expect(last.minY)
                        .to(beGreaterThanOrEqualTo(box.maxY - 0.01), description: name)
                    expect(last.minY + 10)
                        .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: name)
                }
            }
        }

        /// 저장된 줄에서 표 뒤에 있던 글도 줄이 갈리면 표나 다음 문단과 겹치지 않는다.
        func testTextWrappedBelowItsTableClearsTheNextParagraph() async throws {
            for direction in [Support.Direction.top, .bottom, .left] {
                for lineCount in 1 ... 3 {
                    var host = try HwpSynthetic.columnCacheParagraph(
                        String(repeating: "가", count: lineCount * 15), segments: [
                            .init(textIndex: 0, location: 0, height: 3800, width: 40000),
                        ]
                    )
                    host.paraText?.charArray.insert(
                        CoreHwp.HwpChar(type: .extended, value: 11), at: 0
                    )
                    host.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                        try Support.table(caption: Support.caption(direction))
                    ))]
                    let after = try HwpSynthetic.columnCacheParagraph("다음", segments: [
                        .init(textIndex: 0, location: 4400, height: 1000, width: 40000),
                    ])
                    let cell = try await cell([host, after])
                    let name = "\(direction) \(lineCount)"
                    let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                    let drawn = try XCTUnwrap(cell.paragraphs.first)
                    // 10pt 글자의 줄 상자는 베이스라인 위 8.5pt, 아래 1.5pt다.
                    let baselines = HwpDrawnTextLayout.lines(
                        attributedString: drawn.attributedString,
                        origin: drawn.rect.origin, lineWidth: drawn.rect.width
                    ).dropFirst().map(\.baselineOrigin.y)
                    expect(try XCTUnwrap(baselines.first) - 8.5)
                        .to(beGreaterThanOrEqualTo(box.maxY - 0.01), description: name)
                    let last = try XCTUnwrap(cell.paragraphs.last).rect
                    expect(last.minY).to(
                        beGreaterThanOrEqualTo(try XCTUnwrap(baselines.last) + 1.49), description: name
                    )
                    expect(last.minY + 10)
                        .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: name)
                }
            }
        }

        /// 표가 저장된 줄의 넓은 줄 간격까지 썼는데 우리 줄 간격이 그보다 좁아도 뒤 글줄은 표와 겹치지 않는다.
        func testTextAfterATableHeldByWideLineSpacingClearsIt() async throws {
            for direction in [Support.Direction.top, .bottom] {
                for height in [Int32(2600), 2900, 3200, 3800] {
                    // 표와 캡션은 38pt이고 우리 줄 간격은 6pt다.
                    let spacing = max(600, 3800 - height)
                    var host = try HwpSynthetic.columnCacheParagraph("", segments: [
                        .init(
                            textIndex: 0, location: 0, height: height, width: 40000, spacing: spacing
                        ),
                        .init(textIndex: 9, location: height + spacing, height: 1000, width: 40000),
                    ])
                    host.paraText?.charArray = [
                        CoreHwp.HwpChar(type: .extended, value: 11), CoreHwp.HwpChar(type: .char, value: 10),
                    ] + "뒤".utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
                    host.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                        try Support.table(caption: Support.caption(direction))
                    ))]
                    let cell = try await cell([host])
                    let name = "\(direction) \(height)"
                    let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                    let drawn = try XCTUnwrap(cell.paragraphs.first)
                    let last = try XCTUnwrap(HwpDrawnTextLayout.lines(
                        attributedString: drawn.attributedString,
                        origin: drawn.rect.origin, lineWidth: drawn.rect.width
                    ).last).baselineOrigin.y
                    expect(last - 8.5)
                        .to(beGreaterThanOrEqualTo(box.maxY - 0.01), description: name)
                    expect(last + 1.5)
                        .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: name)
                }
            }
        }

        /// 저장된 줄의 넓은 줄 간격까지 쓴 표의 다음 줄에 있는 표도 앞 표와 겹치지 않는다.
        func testTableAfterATableHeldByWideLineSpacingClearsIt() async throws {
            for direction in [Support.Direction.top, .bottom] {
                var host = try HwpSynthetic.columnCacheParagraph("", segments: [
                    .init(textIndex: 0, location: 0, height: 1800, width: 40000, spacing: 2000),
                    .init(textIndex: 9, location: 3800, height: 3800, width: 40000),
                ])
                host.paraText?.charArray = [
                    CoreHwp.HwpChar(type: .extended, value: 11), CoreHwp.HwpChar(type: .char, value: 10),
                    CoreHwp.HwpChar(type: .extended, value: 11),
                ]
                host.ctrlHeaderArray = try (0 ..< 2).map { _ in
                    try .table(HwpSynthetic.placed(
                        Support.table(caption: Support.caption(direction))
                    ))
                }
                let cell = try await cell([host])
                let boxes = cell.nestedTables.map(\.boxRect)
                expect(boxes.count) == 2
                expect(boxes[1].minY).to(
                    beGreaterThanOrEqualTo(boxes[0].maxY - 0.01), description: "\(direction)"
                )
                expect(boxes[1].maxY).to(
                    beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: "\(direction)"
                )
            }
        }

        /// 저장된 줄이 없는 문단(편집한 문단이 그렇다)에서도 글자처럼 취급 표는 캡션과 함께 제 줄에 놓인다.
        func testTableStaysOnItsLineWithoutSavedLines() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                for prefix in ["", "앞글"] {
                    var host = HwpSynthetic.paragraphWithInlineControl(prefix: prefix, suffix: "뒤")
                    var table = HwpSynthetic.table(
                        cellWidth: 5000, rowHeights: [2000],
                        cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
                    )
                    table.caption = Support.caption(direction)
                    host.ctrlHeaderArray = [.table(HwpSynthetic.placed(table))]
                    let cell = try await cell([host, HwpSynthetic.textParagraph("다음")])
                    let name = "\(direction) \(prefix)"
                    let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                    let paragraph = cell.paragraphs[0].rect
                    expect(box.minY).to(beCloseTo(paragraph.minY, within: 0.01), description: name)
                    expect(box.maxY)
                        .to(beLessThanOrEqualTo(paragraph.maxY + 0.01), description: name)
                    expect(box.minX > paragraph.minX + 10)
                        .to(equal(!prefix.isEmpty), description: name)
                    expect(paragraph.height)
                        .to(beLessThanOrEqualTo(box.height + 6.01), description: name)
                    expect(cell.paragraphs[1].rect.minY)
                        .to(beCloseTo(paragraph.maxY, within: 0.01), description: name)
                }
            }
        }

        /// 가운데나 아래로 맞춘 칸은 글 앞·뒤로 놓인 표의 아래 끝까지 넣어 맞춘다 (한글 12.30 실측).
        func testAlignmentCountsOverlaidTables() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.behindText, .inFrontOfText] {
                let captioned = Support.host(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.top)), treatAsChar: false
                ))
                let floating = Support.host(HwpSynthetic.placed(
                    try Support.table(rows: 8, caption: nil), treatAsChar: false, textWrap: wrap
                ))
                let paragraphs = [captioned, floating, try HwpSynthetic.textParagraph("끝")]
                func placed(_ alignment: CoreHwp.HwpListHeaderVerticalAlignment) async throws
                    -> (tops: [CGFloat], textTop: CGFloat, room: CGFloat)
                {
                    let cell = try await cell(paragraphs, height: 40000, alignment: alignment)
                    let tables = cell.nestedTables.map(\.boxRect)
                    let text = try XCTUnwrap(cell.paragraphs.last).rect
                    let bottom = try XCTUnwrap(tables.last).maxY
                    // 떠 있는 표가 글보다 아래까지 내려간다.
                    expect(bottom) > text.maxY + 50
                    return (tables.map(\.minY), text.minY, cell.cellFrame.maxY - bottom)
                }
                let top = try await placed(.top)
                for (alignment, share) in [
                    (CoreHwp.HwpListHeaderVerticalAlignment.center, CGFloat(0.5)), (.bottom, 1),
                ] {
                    let moved = try await placed(alignment)
                    let offset = moved.textTop - top.textTop
                    expect(moved.room).to(beCloseTo(top.room - offset, within: 0.01))
                    expect(offset).to(beCloseTo(top.room * share, within: 3), description: "\(wrap) \(alignment)")
                    for (before, after) in zip(top.tops, moved.tops) {
                        expect(after - before).to(beCloseTo(offset, within: 0.01))
                    }
                }
            }
        }

        /// 옆 캡션이 있는 표도 글 앞·뒤로 놓이면 칸을 키우거나 뒤 글을 밀지 않는다.
        func testOverlaidTableWithASideCaptionDoesNotPushTheText() async throws {
            for direction in [Support.Direction.left, .right] {
                for wrap in [CoreHwp.HwpCommonCtrlTextWrap.behindText, .inFrontOfText] {
                    let floating = Support.host(HwpSynthetic.placed(
                        try Support.table(rows: 8, caption: Support.caption(direction)),
                        treatAsChar: false, textWrap: wrap
                    ))
                    let cell = try await cell([floating, HwpSynthetic.textParagraph("끝")])
                    let name = "\(direction) \(wrap)"
                    let nested = try XCTUnwrap(cell.nestedTables.first)
                    expect(cell.paragraphs[1].rect.minY)
                        .to(beCloseTo(cell.paragraphs[0].rect.maxY, within: 0.01), description: name)
                    expect(nested.boxRect.maxY).to(beGreaterThan(cell.cellFrame.maxY), description: name)
                    expect(nested.paintsBehindText).to(equal(wrap == .behindText), description: name)
                }
            }
        }

        /// 글 앞·뒤로 놓인 표는 다른 문단에 있어도 앞의 표를 덮지 않는다. 글은 밀지 않는다.
        func testOverlaidTablesOfDifferentParagraphsDoNotCoverEachOther() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.behindText, .inFrontOfText] {
                func floating(_ caption: CoreHwp.HwpCaption?) throws -> CoreHwp.HwpParagraph {
                    Support.host(HwpSynthetic.placed(
                        try Support.table(rows: 3, caption: caption), treatAsChar: false, textWrap: wrap
                    ))
                }
                let cell = try await cell([
                    floating(Support.caption(.top)), floating(nil), HwpSynthetic.textParagraph("끝"), floating(nil),
                ])
                let boxes = cell.nestedTables.map(\.boxRect)
                expect(boxes.count) == 3
                for (above, below) in zip(boxes, boxes.dropFirst()) {
                    expect(below.minY).to(beCloseTo(above.maxY, within: 0.01), description: "\(wrap)")
                }
                for (above, below) in zip(cell.paragraphs, cell.paragraphs.dropFirst()) {
                    expect(below.rect.minY).to(beCloseTo(above.rect.maxY, within: 0.01), description: "\(wrap)")
                }
            }
        }

        /// 글 뒤에서 겹치는 표와 그림은 저장된 차례로 그린다.
        func testOverlaidTablesKeepTheOrderOfTheirControls() async throws {
            let captioned = CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top)), treatAsChar: false
            ))
            let table = CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(
                try Support.table(caption: nil), treatAsChar: false, textWrap: .behindText
            ))
            let shape = CoreHwp.HwpCtrlId.genShapeObject(HwpSynthetic.floatingShapeObject(
                width: 4000, height: 2000, textWrap: .behindText
            ))
            let orders: [[CoreHwp.HwpCtrlId]] = [
                [captioned, table, shape], [captioned, shape, table], [table, shape, table, captioned],
                [shape, captioned, table, shape],
            ]
            for controls in orders {
                var host = try HwpSynthetic.textParagraph("앞")
                host.paraText?.charArray += controls.map { _ in
                    CoreHwp.HwpChar(type: .extended, value: 11)
                }
                host.ctrlHeaderArray = controls
                let cell = try await cell([host, host])
                let painted = HwpBlockContentWalker.sortedCellObjects(cell)
                    .filter(\.paintsBehindText).compactMap { object -> Int? in
                        switch object {
                        case let .shape(shape): shape.controlIndex
                        case let .nestedTable(nested): nested.controlIndex
                        case .image, .textbox: nil
                        }
                    }
                let behind = controls.indices.filter { controls[$0] != captioned }
                expect(painted) == behind + behind
            }
        }

        /// 오른쪽에서 왼쪽으로 쓰는 글 사이에 놓인 표도 줄이 비운 자리에 놓여 앞뒤의 글을 덮지 않는다.
        func testTableBetweenRightToLeftTextKeepsItsPlace() async throws {
            for (prefix, suffix) in [
                ("ab", "cde"), ("אב", "גדה"), ("ab", "גדה"), ("אב", "cde"), ("ab\u{202B}", "\u{202C}cde"),
            ] {
                for direction in [Support.Direction.top, .left] {
                    var host = HwpSynthetic.paragraphWithInlineControl(prefix: prefix, suffix: suffix)
                    host.ctrlHeaderArray = [.table(HwpSynthetic.placed(HwpSynthetic.table(
                        cellWidth: 5000, rowHeights: [2000],
                        cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
                    )))]
                    if case var .table(table)? = host.ctrlHeaderArray?.first {
                        table.caption = Support.caption(direction)
                        host.ctrlHeaderArray = [.table(table)]
                    }
                    let cell = try await cell([host])
                    let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                    let text = cell.paragraphs[0]
                    let regions = HwpDrawnTextLayout.textRegions(
                        of: HwpDrawnTextLayout.lines(
                            attributedString: text.attributedString, origin: text.rect.origin,
                            lineWidth: text.rect.width
                        ), in: text.attributedString
                    )
                    let name = "\(prefix) \(direction) \(box) \(regions)"
                    expect(regions.count).to(equal(2), description: name)
                    expect(regions.first?.maxX).to(beCloseTo(box.minX, within: 0.01), description: name)
                    expect(regions.last?.minX).to(beCloseTo(box.maxX, within: 0.01), description: name)
                }
            }
        }

        /// 저장된 줄의 높이가 0이고 줄 간격만 있어도 표가 그 줄의 글을 덮지 않는다.
        func testTableOnASavedLineWithoutHeightDoesNotCoverTheText() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                for prefix in ["", "앞글"] {
                    var host = try HwpSynthetic.columnCacheParagraph("", segments: [
                        .init(textIndex: 0, location: 0, height: 0, width: 40000, spacing: 6000),
                    ])
                    host.paraText?.charArray = prefix.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
                        + [CoreHwp.HwpChar(type: .extended, value: 11)]
                        + "뒤글".utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
                    var table = HwpSynthetic.table(
                        cellWidth: 5000, rowHeights: [2000],
                        cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
                    )
                    table.caption = Support.caption(direction)
                    host.ctrlHeaderArray = [.table(HwpSynthetic.placed(table))]
                    let cell = try await cell([host])
                    let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                    let text = cell.paragraphs[0]
                    for region in HwpDrawnTextLayout.textRegions(
                        of: HwpDrawnTextLayout.lines(
                            attributedString: text.attributedString, origin: text.rect.origin,
                            lineWidth: text.rect.width
                        ), in: text.attributedString
                    ) {
                        expect(region.insetBy(dx: 0.01, dy: 0.01).intersects(box)).to(
                            beFalse(), description: "\(direction) \(prefix) \(region) \(box)"
                        )
                    }
                }
            }
        }
    }
#endif
