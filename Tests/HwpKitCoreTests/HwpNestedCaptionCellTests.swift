import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 저장된 줄이 있는 칸에서 캡션 있는 안쪽 표가 놓이는 자리와 칸의 높이.
    final class HwpNestedCaptionCellTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 문단들을 담은 한 칸짜리 표의 칸.
        private func cell(
            _ paragraphs: [CoreHwp.HwpParagraph], storedHeight: UInt32,
            index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) async throws -> HwpTableCellFrame {
            var table = HwpSynthetic.placed(
                try Support.table(caption: nil, cell: paragraphs), treatAsChar: false
            )
            table.cellArray[0].header.cellProperty?.height = storedHeight
            let blocks = try await Support.pages(
                in: [Support.section([Support.host(table)])], index: index
            ).flatMap(\.blocks)
            return try XCTUnwrap(blocks.lazy.compactMap { block -> HwpTableCellFrame? in
                guard case let .table(frame) = block.payload else { return nil }
                return frame.rows.first?.cells.first
            }.first)
        }

        /// 저장된 줄과 칸 높이가 있어도 칸은 안쪽 표의 캡션과 그 뒤 문단까지 담는다. 한글이 줄에 이미
        /// 담은 자리는 두 번 세지 않는다.
        func testCellWithStoredHeightHoldsTheNestedCaption() async throws {
            func row(
                _ caption: CoreHwp.HwpCaption?, treatAsChar: Bool = false,
                lineHeight: Int32 = 1000, trailingAt location: Int32? = nil,
                storedHeight: UInt32 = 4000
            ) async throws -> HwpTableCellFrame {
                var paragraph = try HwpSynthetic.cachedInlineControlParagraph(
                    segments: [(location: 0, height: lineHeight)]
                )
                paragraph.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try Support.table(caption: caption), treatAsChar: treatAsChar
                ))]
                let after = try location.map {
                    try HwpSynthetic.cachedInlineControlParagraph(
                        segments: [(location: $0, height: 1000)]
                    )
                }
                return try await cell([paragraph, after].compactMap { $0 }, storedHeight: storedHeight)
            }
            let plain = try await row(nil)
            expect(plain.cellFrame.height).to(beCloseTo(40, within: 0.01))
            for direction in [Support.Direction.top, .bottom] {
                let cell = try await row(Support.caption(direction))
                let nested = try XCTUnwrap(cell.nestedTables.first)
                expect(nested.boxRect.maxY)
                    .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: "\(direction)")
                let followed = try await row(Support.caption(direction), trailingAt: 0)
                expect(followed.paragraphs.count) == 2
                // 저장된 줄은 10pt다.
                expect(try XCTUnwrap(followed.paragraphs.last).rect.minY + 10).to(
                    beLessThanOrEqualTo(followed.cellFrame.maxY + 0.01), description: "\(direction)"
                )
                // 한글이 표 자리를 비우고 놓은 줄은 그 끝이 곧 칸의 끝이다.
                let spaced = try await row(Support.caption(direction), trailingAt: 4500)
                expect(spaced.cellFrame.height)
                    .to(beCloseTo(55, within: 0.01), description: "\(direction)")
                let reserved = try await row(
                    Support.caption(direction), treatAsChar: true, lineHeight: 4600
                )
                expect(reserved.cellFrame.height)
                    .to(beCloseTo(46, within: 0.01), description: "\(direction)")
                // 줄이 비운 자리에 놓는다. 줄 간격까지 써야 들어가면 칸이 그만큼 는다.
                let tight = try await row(
                    Support.caption(direction), treatAsChar: true, lineHeight: 3200, storedHeight: 100
                )
                for cell in [reserved, tight] {
                    let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                    expect(box.minY).to(
                        beGreaterThanOrEqualTo(cell.cellFrame.minY), description: "\(direction)"
                    )
                    expect(box.maxY).to(
                        beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: "\(direction)"
                    )
                }
            }
        }

        /// 옆 캡션이 있는 표도 칸이 담는다. 캡션은 표의 높이를 넘지 않는다.
        func testCellWithStoredHeightHoldsATableWithASideCaption() async throws {
            for direction in [Support.Direction.left, .right] {
                for next in [Int32(1000), 3600] {
                    var paragraph = try HwpSynthetic.cachedInlineControlParagraph(
                        segments: [(location: 0, height: 1000)]
                    )
                    paragraph.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                        try Support.table(caption: Support.caption(direction)), treatAsChar: false
                    ))]
                    let after = try HwpSynthetic.columnCacheParagraph("다음", segments: [
                        .init(textIndex: 0, location: next, height: 1000, width: 20000),
                    ])
                    let name = "\(direction) \(next)"
                    let alone = try await cell([paragraph], storedHeight: 100)
                    let box = try XCTUnwrap(alone.nestedTables.first).boxRect
                    expect(box.maxY)
                        .to(beLessThanOrEqualTo(alone.cellFrame.maxY + 0.01), description: name)
                    let followed = try await cell([paragraph, after], storedHeight: 100)
                    let text = try XCTUnwrap(followed.paragraphs.last).rect
                    expect(text.minY).to(beGreaterThanOrEqualTo(
                        try XCTUnwrap(followed.nestedTables.first).boxRect.maxY - 0.01
                    ), description: name)
                    expect(text.minY + 10)
                        .to(beLessThanOrEqualTo(followed.cellFrame.maxY + 0.01), description: name)
                }
            }
        }

        /// 표와 캡션이 줄 간격까지 꼭 맞게 채우는 줄에도 놓는다.
        func testTableThatExactlyFillsItsLineIsHeld() async throws {
            for gap in CoreHwp.HWPUNIT16(800) ..< 900 {
                // 표 20pt, 캡션 10pt, 줄 간격 6pt.
                var paragraph = try HwpSynthetic.cachedInlineControlParagraph(
                    segments: [(location: 0, height: 2400 + Int32(gap))]
                )
                paragraph.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.top, gap: gap))
                ))]
                let cell = try await cell([paragraph], storedHeight: 100)
                expect(cell.cellFrame.height)
                    .to(beCloseTo(30 + CGFloat(gap) / 100, within: 0.01), description: "\(gap)")
            }
        }

        /// 줄 아래에 놓이는 캡션 표는 다음 문단과 겹치지 않고 칸 안에 든다. 한글이 다음 줄을 내려 표
        /// 자리를 비워 두었으면 그 자리에 놓는다.
        func testTableBelowTheLineKeepsItsSavedPlace() async throws {
            // 표와 캡션은 38pt, 줄은 10pt와 줄 간격 6pt다.
            for (text, next, height) in [
                ("", Int32(1800), CGFloat(64)), ("", 4500, 55), ("", 5400, 64),
                ("앞", 1800, 64), ("앞", 4500, 64), ("앞", 4900, 59), ("앞", 5400, 64),
            ] {
                var host = try HwpSynthetic.columnCacheParagraph(text, segments: [
                    .init(textIndex: 0, location: 0, height: 1000, width: 20000),
                ])
                host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.bottom)), treatAsChar: false
                ))]
                let after = try HwpSynthetic.columnCacheParagraph("다음", segments: [
                    .init(textIndex: 0, location: next, height: 1000, width: 20000),
                ])
                let cell = try await cell([host, after], storedHeight: 100)
                let name = "\(text) \(next)"
                let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                expect(cell.cellFrame.height).to(beCloseTo(height, within: 0.01), description: name)
                expect(box.minY).to(beGreaterThanOrEqualTo(
                    cell.paragraphs[0].rect.minY + (text.isEmpty ? 0 : 9.99)
                ), description: name)
                expect(cell.paragraphs[1].rect.minY)
                    .to(beGreaterThanOrEqualTo(box.maxY - 0.01), description: name)
                expect(cell.paragraphs[1].rect.minY + 10)
                    .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: name)
            }
        }

        /// 글 앞·뒤로 놓이거나 쪽을 기준으로 놓인 표는 캡션이 있어도 칸을 키우지 않는다.
        func testOverlaidTableDoesNotGrowTheCell() async throws {
            func height(
                _ relativeTo: CoreHwp.HwpCommonCtrlVerticalRelativeTo,
                _ wrap: CoreHwp.HwpCommonCtrlTextWrap
            ) async throws -> CGFloat {
                var paragraph = try HwpSynthetic.cachedInlineControlParagraph(
                    segments: [(location: 0, height: 1000)]
                )
                paragraph.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.top)), treatAsChar: false,
                    verticalRelativeTo: relativeTo, textWrap: wrap
                ))]
                return try await cell([paragraph], storedHeight: 2000).cellFrame.height
            }
            for (relativeTo, wrap, expected) in [
                (.paragraph, .topAndBottom, 48), (.paragraph, .square, 48),
                (.paragraph, .behindText, 20), (.paragraph, .inFrontOfText, 20),
                (.page, .topAndBottom, 20), (.paper, .topAndBottom, 20),
            ] as [(CoreHwp.HwpCommonCtrlVerticalRelativeTo, CoreHwp.HwpCommonCtrlTextWrap, CGFloat)] {
                let height = try await height(relativeTo, wrap)
                expect(height)
                    .to(beCloseTo(expected, within: 0.01), description: "\(relativeTo) \(wrap)")
            }
        }

        /// 같은 칸에 캡션 있는 표를 쌓아도 글 앞·뒤로 놓인 표는 자리를 쓰지 않는다.
        func testOverlaidTableDoesNotPushTheCaptionedTable() async throws {
            for (isCached, overlayFirst) in [
                (true, true), (true, false), (false, true), (false, false),
            ] {
                func row(overlay: Bool) async throws -> HwpTableCellFrame {
                    let captioned = HwpSynthetic.placed(
                        try Support.table(caption: Support.caption(.top)), treatAsChar: false
                    )
                    var behind = HwpSynthetic.placed(
                        try Support.table(caption: nil), treatAsChar: false, textWrap: .behindText
                    )
                    behind.cellArray[0].header.cellProperty?.height = 9000
                    let tables = overlay
                        ? overlayFirst ? [behind, captioned] : [captioned, behind] : [captioned]
                    var host = isCached ? try HwpSynthetic.columnCacheParagraph("앞", segments: [
                        .init(textIndex: 0, location: 0, height: 1000, width: 40000),
                    ]) : try HwpSynthetic.textParagraph("앞")
                    host.paraText?.charArray.append(contentsOf: tables.map { _ in
                        CoreHwp.HwpChar(type: .extended, value: 11)
                    })
                    host.ctrlHeaderArray = tables.map { .table($0) }
                    return try await cell(
                        [host, try HwpSynthetic.textParagraph("뒤")], storedHeight: 100
                    )
                }
                let plain = try await row(overlay: false)
                let overlaid = try await row(overlay: true)
                let name = "\(isCached) \(overlayFirst)"
                expect(overlaid.nestedTables.count).to(equal(2), description: name)
                expect(overlaid.cellFrame.height)
                    .to(beCloseTo(plain.cellFrame.height, within: 0.01), description: name)
                expect(overlaid.nestedTables.first { $0.table.caption != nil }?.boxRect)
                    .to(equal(plain.nestedTables.first?.boxRect), description: name)
                expect(overlaid.paragraphs.last?.rect)
                    .to(equal(plain.paragraphs.last?.rect), description: name)
            }
        }

        /// 글머리표만 있는 줄도 빈 줄이 아니다 — 다음 문단이 비워 둔 자리가 좁아도 표가 그 줄을 덮지 않는다.
        func testBulletIsNotCoveredByTheTable() async throws {
            let index = try HwpNumberingHeadingRenderTests.index(
                paraShape: CoreHwp.HwpParaShape(
                    property1: 3 << 23, marginLeft: 0, tabDefId: 0, numberingOrBulletId: 1
                ),
                bullets: [0: CoreHwp.HwpBullet(
                    hwpxInfo: [UInt8](repeating: 0, count: 8), headCharShapeId: -1,
                    char: "□", checkChar: ""
                )]
            )
            for bullet in [false, true] {
                var host = try HwpSynthetic.columnCacheParagraph("", segments: [
                    .init(textIndex: 0, location: 0, height: 1000, width: 20000),
                ], paraShapeId: bullet ? 1 : 0)
                host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.bottom)), treatAsChar: false
                ))]
                let after = try HwpSynthetic.columnCacheParagraph("다음", segments: [
                    .init(textIndex: 0, location: 4500, height: 1000, width: 20000),
                ])
                let cell = try await cell([host, after], storedHeight: 100, index: index)
                expect(Support.text(of: cell.paragraphs[0]).contains("□")) == bullet
                // 줄은 10pt다. 빈 줄이면 표가 줄 위로 올라간다.
                let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                let isCovered = box.minY < cell.paragraphs[0].rect.minY + 9.99
                expect(isCovered) == !bullet
            }
        }

        /// 병적으로 높은 표도 저장된 줄과 견줄 수 있다.
        func testHugeTableIsComparedWithItsLine() async throws {
            var inner = HwpSynthetic.placed(try Support.table(
                rows: 110, caption: Support.caption(.bottom)
            ))
            for index in inner.cellArray.indices {
                inner.cellArray[index].header.cellProperty?.height = 20_000_000
            }
            var paragraph = try HwpSynthetic.cachedInlineControlParagraph(
                segments: [(location: 0, height: 1000)]
            )
            paragraph.ctrlHeaderArray = [.table(inner)]
            let pages = try await Support.pages([Support.host(HwpSynthetic.placed(
                try Support.table(caption: nil, cell: [paragraph]), treatAsChar: false
            ))])
            let nested = pages.flatMap(\.blocks).flatMap { block -> [HwpNestedTableFrame] in
                guard case let .table(table) = block.payload else { return [] }
                return table.rows.flatMap(\.cells).flatMap(\.nestedTables)
            }
            expect(nested.count) == 1
        }

        /// 저장된 줄마다 놓인 표는 저마다의 줄에 그려져 서로 겹치지 않는다. 줄이 담지 못하는 표는
        /// 문단 아래에 쌓는다.
        func testNestedTablesFollowTheirSavedLines() async throws {
            func boxes(lineHeights: [Int32]) async throws -> (boxes: [CGRect], cell: CGRect) {
                var location: Int32 = 0
                // 표 하나가 8 WCHAR이고 줄마다 하나씩이다.
                let segments = lineHeights.enumerated().map { index, height in
                    defer { location += height + 600 }
                    return HwpSynthetic.ColumnCacheSegment(
                        textIndex: UInt32(index * 8), location: location, height: height, width: 40000
                    )
                }
                var paragraph = try HwpSynthetic.columnCacheParagraph("", segments: segments)
                let tables = try lineHeights.map { _ in
                    HwpSynthetic.placed(try Support.table(caption: Support.caption(.bottom)))
                }
                paragraph.paraText?.charArray = tables.map { _ in
                    CoreHwp.HwpChar(type: .extended, value: 11)
                }
                paragraph.ctrlHeaderArray = tables.map { .table($0) }
                let cell = try await cell([paragraph], storedHeight: 4000)
                return (cell.nestedTables.map(\.boxRect), cell.cellFrame)
            }
            // 표와 캡션은 38pt다.
            for lineHeights in [
                [3800, 3800], [3800, 1000], [1000, 3800], [1000, 1000], [3200, 3200], [3800, 3200],
                [3200, 3200, 3200], [3200, 3800, 3200], [3800, 3200, 3200], [3200, 1000, 3200],
                [3200, 3200, 3200, 3200],
            ] as [[Int32]] {
                let (boxes, cell) = try await boxes(lineHeights: lineHeights)
                expect(boxes.count).to(equal(lineHeights.count), description: "\(lineHeights)")
                expect(boxes.map(\.minY).min()).to(
                    beGreaterThanOrEqualTo(cell.minY), description: "\(lineHeights)"
                )
                expect(boxes.map(\.maxY).max()).to(
                    beLessThanOrEqualTo(cell.maxY + 0.01), description: "\(lineHeights)"
                )
                let sorted = boxes.sorted { $0.minY < $1.minY }
                for (upper, lower) in zip(sorted, sorted.dropFirst()) {
                    expect(lower.minY).to(
                        beGreaterThanOrEqualTo(upper.maxY - 0.01), description: "\(lineHeights)"
                    )
                }
            }
            let (held, _) = try await boxes(lineHeights: [3800, 3800])
            expect(held[1].minY - held[0].minY).to(beCloseTo(44, within: 0.01))
        }

        /// 줄에 놓는 표는 바깥 여백까지 그 줄에 담는다.
        func testHeldTableKeepsItsOuterMargins() async throws {
            for direction in [Support.Direction.top, .bottom] {
                // 표와 캡션은 38pt고 줄은 줄 간격까지 44pt다.
                for margin in [CoreHwp.HWPUNIT16(0), 100, 200, 300, 400] {
                    var paragraph = try HwpSynthetic.columnCacheParagraph("", segments: [
                        .init(textIndex: 0, location: 0, height: 3800, width: 40000),
                    ])
                    paragraph.paraText?.charArray = [CoreHwp.HwpChar(type: .extended, value: 11)]
                    paragraph.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                        try Support.table(caption: Support.caption(direction)),
                        margins: [0, 0, margin, margin]
                    ))]
                    let cell = try await cell([paragraph], storedHeight: 1000)
                    let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                    let top = try XCTUnwrap(cell.paragraphs.first).rect.minY
                    let name = "\(direction) \(margin)"
                    let inset = CGFloat(margin) / 100
                    expect(box.minY - top).to(beCloseTo(inset, within: 0.01), description: name)
                    // 줄에 다 못 담는 여백은 아래쪽부터 줄어든다.
                    expect(cell.cellFrame.maxY).to(beGreaterThanOrEqualTo(
                        box.maxY + min(inset, 6 - inset) - 0.01
                    ), description: name)
                    expect(cell.cellFrame.maxY - top)
                        .to(beLessThanOrEqualTo(44.01), description: name)
                }
            }
        }

        /// 줄에 다 못 담는 바깥 여백은 뒤 글줄도 밀지 않는다.
        func testTrimmedMarginsDoNotPushTheNextLine() async throws {
            for margin in [CoreHwp.HWPUNIT16(0), 300, 1000, 5000] {
                // 표와 캡션은 38pt고 줄은 줄 간격까지 44pt다.
                var paragraph = try HwpSynthetic.columnCacheParagraph("\n뒤", segments: [
                    .init(textIndex: 0, location: 0, height: 3800, width: 40000),
                    .init(textIndex: 9, location: 4400, height: 1000, width: 40000),
                ])
                paragraph.paraText?.charArray.insert(
                    CoreHwp.HwpChar(type: .extended, value: 11), at: 0
                )
                paragraph.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.bottom)), margins: [0, 0, margin, margin]
                ))]
                let cell = try await cell([paragraph], storedHeight: 1000)
                let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                let text = try XCTUnwrap(cell.paragraphs.first)
                let last = try XCTUnwrap(HwpDrawnTextLayout.lines(
                    attributedString: text.attributedString,
                    origin: text.rect.origin, lineWidth: text.rect.width
                ).last)
                // 10pt 글자의 베이스라인은 줄 위에서 8.5pt다.
                expect(last.baselineOrigin.y - 8.5)
                    .to(beGreaterThanOrEqualTo(box.maxY - 0.01), description: "\(margin)")
                expect(last.baselineOrigin.y + 1.5)
                    .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: "\(margin)")
            }
        }

        /// 저장된 줄에 나란히 있던 표도 칸이 좁아 줄이 갈리면 서로 덮지 않는다.
        func testTablesThatNoLongerShareALineDoNotOverlap() async throws {
            for (count, direction) in [
                (2, .bottom), (3, .bottom), (2, .left), (3, .right),
            ] as [(Int, Support.Direction)] {
                var paragraph = try HwpSynthetic.columnCacheParagraph("", segments: [
                    .init(textIndex: 0, location: 0, height: 3800, width: 40000),
                ])
                paragraph.paraText?.charArray = Array(
                    repeating: CoreHwp.HwpChar(type: .extended, value: 11), count: count
                )
                paragraph.ctrlHeaderArray = try (0 ..< count).map { _ in
                    .table(HwpSynthetic.placed(try Support.table(caption: Support.caption(direction))))
                }
                let cell = try await cell(
                    [paragraph, HwpSynthetic.columnCacheParagraph("뒤", segments: [
                        .init(textIndex: 0, location: 4400, height: 1000, width: 40000),
                    ])],
                    storedHeight: 1000
                )
                let boxes = cell.nestedTables.map(\.boxRect).sorted { $0.minY < $1.minY }
                expect(boxes.count) == count
                let name = "\(count) \(direction)"
                for (upper, lower) in zip(boxes, boxes.dropFirst()) {
                    expect(lower.minY)
                        .to(beGreaterThanOrEqualTo(upper.maxY - 0.01), description: name)
                }
                let last = try XCTUnwrap(cell.paragraphs.last).rect.minY
                expect(last)
                    .to(beGreaterThanOrEqualTo((boxes.last?.maxY ?? .infinity) - 0.01), description: name)
                // 글줄은 10pt다.
                expect(cell.cellFrame.maxY)
                    .to(beGreaterThanOrEqualTo(last + 10 - 0.01), description: name)
            }
        }

        /// 같은 문단에서 표 앞뒤에 놓인 글줄은 표와 캡션을 피한다.
        func testTextAroundANestedTableAvoidsTheCaption() async throws {
            for direction in [Support.Direction.top, .bottom] {
                // 표와 캡션은 38pt다.
                var paragraph = try HwpSynthetic.columnCacheParagraph("앞\n\n뒤", segments: [
                    .init(textIndex: 0, location: 0, height: 1000, width: 40000),
                    .init(textIndex: 2, location: 1600, height: 3800, width: 40000),
                    .init(textIndex: 11, location: 6000, height: 1000, width: 40000),
                ])
                paragraph.paraText?.charArray.insert(
                    CoreHwp.HwpChar(type: .extended, value: 11), at: 2
                )
                paragraph.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(direction))
                ))]
                let cell = try await cell([paragraph], storedHeight: 2000)
                let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                let text = try XCTUnwrap(cell.paragraphs.first)
                let lines = HwpDrawnTextLayout.lines(
                    attributedString: text.attributedString,
                    origin: text.rect.origin, lineWidth: text.rect.width
                )
                expect(lines.count) == 3
                // 10pt 글자의 베이스라인은 줄 위에서 8.5pt다.
                expect(lines.first?.baselineOrigin.y)
                    .to(beLessThanOrEqualTo(box.minY - 1.49), description: "\(direction)")
                expect(lines.last?.baselineOrigin.y)
                    .to(beGreaterThanOrEqualTo(box.maxY + 8.49), description: "\(direction)")
            }
        }
    }
#endif
