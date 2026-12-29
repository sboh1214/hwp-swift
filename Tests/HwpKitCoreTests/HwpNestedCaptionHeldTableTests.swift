import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 표가 다른 표와 한 칸에 있을 때 칸의 높이.
    final class HwpNestedCaptionHeldTableTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 앞 문단에 캡션이 없는 표를 쌓고, 뒤 문단의 저장된 줄에 캡션 표를 놓은 칸.
        private func cell(
            _ caption: CoreHwp.HwpCaption?, above wrap: CoreHwp.HwpCommonCtrlTextWrap
        ) async throws -> HwpTableCellFrame {
            var first = try HwpSynthetic.cachedInlineControlParagraph(segments: [(location: 0, height: 1000)])
            first.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                try Support.table(caption: nil), treatAsChar: false, textWrap: wrap
            ))]
            var second = try HwpSynthetic.cachedInlineControlParagraph(
                segments: [(location: 1600, height: 4000)]
            )
            second.ctrlHeaderArray = [.table(HwpSynthetic.placed(try Support.table(caption: caption)))]
            return try await Self.cell([first, second])
        }

        /// 문단들을 담은 한 칸짜리 표의 칸. 저장된 높이는 1pt다.
        private static func cell(
            _ paragraphs: [CoreHwp.HwpParagraph], index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) async throws -> HwpTableCellFrame {
            var table = HwpSynthetic.placed(
                try Support.table(caption: nil, cell: paragraphs), treatAsChar: false
            )
            table.cellArray[0].header.cellProperty?.height = 100
            let pages = try await Support.pages(in: [Support.section([Support.host(table)])], index: index)
            return try XCTUnwrap(pages.flatMap(\.blocks).lazy.compactMap { block -> HwpTableCellFrame? in
                guard case let .table(frame) = block.payload else { return nil }
                return frame.rows.first?.cells.first
            }.first)
        }

        /// 캡션이 있는 표가 든 칸은 그 표가 글 뒤로 놓였어도 다른 문단에 쌓은 캡션 없는 표까지 담는다. 캡션이 있는
        /// 표가 없는 칸은 종전대로 저장된 높이다.
        func testPlainTableStackedBesideAnOverlaidCaptionedTableStaysInTheCell() async throws {
            for (caption, isFirst) in [
                (Support.caption(.top), true), (Support.caption(.top), false),
                (Support.caption(.right), true), (nil, true),
            ] {
                func host(
                    _ caption: CoreHwp.HwpCaption?, _ wrap: CoreHwp.HwpCommonCtrlTextWrap, at location: Int32
                ) throws -> CoreHwp.HwpParagraph {
                    var paragraph = try HwpSynthetic.lineSegParagraph(
                        "글", segments: [(location: location, height: 1000)]
                    )
                    paragraph.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
                    paragraph.ctrlHeaderArray = [.table(HwpSynthetic.placed(
                        try Support.table(caption: caption), treatAsChar: false, textWrap: wrap
                    ))]
                    return paragraph
                }
                let cell = try await Self.cell([
                    host(isFirst ? caption : nil, isFirst ? .behindText : .topAndBottom, at: 0),
                    host(isFirst ? nil : caption, isFirst ? .topAndBottom : .behindText, at: 1600),
                ])
                let plain = try XCTUnwrap(isFirst ? cell.nestedTables.last : cell.nestedTables.first)
                let name = "\(caption == nil) \(isFirst)"
                expect(plain.caption == nil).to(beTrue(), description: name)
                expect(plain.boxRect.maxY <= cell.cellFrame.maxY + 0.01)
                    .to(equal(caption != nil), description: "\(name) \(plain.boxRect) \(cell.cellFrame)")
                for paragraph in cell.paragraphs where caption != nil {
                    expect(paragraph.rect.minY + 10)
                        .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: name)
                }
            }
        }

        /// 앞에 쌓은 표가 줄을 밀어내린 만큼 칸도 커진다. 글 앞으로 놓인 표는 줄을 밀지 않는다.
        func testCellHoldsATablePushedDownByAStackedTable() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                for wrap in [CoreHwp.HwpCommonCtrlTextWrap.topAndBottom, .inFrontOfText] {
                    let cell = try await cell(Support.caption(direction), above: wrap)
                    let name = "\(direction) \(wrap)"
                    let boxes = cell.nestedTables
                    expect(boxes.count).to(equal(2), description: name)
                    let held = try XCTUnwrap(boxes.first { $0.caption != nil }).boxRect
                    expect(held.maxY)
                        .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: name)
                    // 줄 16pt와 40pt, 쌓은 표 20pt.
                    expect(cell.cellFrame.height)
                        .to(beCloseTo(wrap == .topAndBottom ? 76 : 56, within: 0.01), description: name)
                }
            }
        }

        /// 캡션이 없는 표를 한 겹 거쳐 든 캡션 표도 칸이 담는다. 저장된 줄에 들어가는 표는 그 줄에 놓인다.
        func testCellHoldsATableWhoseCellHoldsACaptionedTable() async throws {
            func host(
                _ table: CoreHwp.HwpTable, isInline: Bool, height: Int32
            ) throws -> CoreHwp.HwpParagraph {
                var host = try HwpSynthetic.cachedInlineControlParagraph(segments: [(location: 0, height: height)])
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(table, treatAsChar: isInline))]
                return host
            }
            func shrunk(_ table: CoreHwp.HwpTable) -> CoreHwp.HwpTable {
                var table = table
                table.cellArray[0].header.cellProperty?.height = 100
                return table
            }
            for direction in [Support.Direction.top, .bottom] {
                for (isInline, height) in [(true, Int32(6000)), (true, 1000), (false, 1000)] {
                    let name = "\(direction) \(isInline) \(height)"
                    let inner = try host(
                        Support.table(caption: Support.caption(direction)), isInline: false, height: 1000
                    )
                    let middle = try host(
                        shrunk(Support.table(caption: nil, cell: [inner])), isInline: isInline, height: height
                    )
                    let after = try HwpSynthetic.lineSegParagraph(
                        "다음", segments: [(location: height + 600, height: 1000)]
                    )
                    let outer = HwpSynthetic.placed(
                        shrunk(try Support.table(caption: nil, cell: [middle, after])), treatAsChar: false
                    )
                    let pages = try await Support.pages([Support.host(outer)])
                    let cell = try XCTUnwrap(pages.flatMap(\.blocks).lazy.compactMap { block -> HwpTableCellFrame? in
                        guard case let .table(frame) = block.payload else { return nil }
                        return frame.rows.first?.cells.first
                    }.first)
                    let table = try XCTUnwrap(cell.nestedTables.first)
                    // 줄 상자 10pt와 표 20pt, 캡션 18pt.
                    expect(table.rect.height).to(beCloseTo(48, within: 0.01), description: name)
                    let next = try XCTUnwrap(cell.paragraphs.last).rect
                    expect(next.minY).to(beGreaterThanOrEqualTo(table.rect.maxY - 0.01), description: name)
                    expect(cell.cellFrame.maxY).to(beGreaterThanOrEqualTo(next.minY + 10 - 0.01), description: name)
                    // 줄에 놓이면 줄 66pt와 다음 줄 10pt, 아래에 쌓으면 줄 16pt와 표 48pt, 다음 줄 10pt다.
                    expect(cell.cellFrame.height)
                        .to(beCloseTo(height == 6000 ? 76 : 74, within: 0.01), description: name)
                }
            }
        }

        /// 캡션이 없는 표도, 캡션 표가 든 칸에서는 저장된 줄이 담은 자리에 놓는다 — 아래에 쌓으면 줄이 이미 담은 높이를
        /// 칸이 한 번 더 센다.
        func testPlainTableHeldByItsLineIsNotCountedTwice() async throws {
            func inline(
                _ tables: [CoreHwp.HwpTable], at location: Int32, height: Int32
            ) throws -> CoreHwp.HwpParagraph {
                let host = Support.host(tables[0], suffix: "")
                var paragraph = try HwpSynthetic.lineSegParagraph("", segments: [(location: location, height: height)])
                paragraph.paraText = host.paraText
                paragraph.paraText?.charArray.insert(
                    contentsOf: Array(repeating: .init(type: .extended, value: 11), count: tables.count - 1), at: 0
                )
                paragraph.ctrlHeaderArray = tables.map { .table($0) }
                return paragraph
            }
            func cell(_ paragraphs: [CoreHwp.HwpParagraph]) async throws -> HwpTableCellFrame {
                var table = HwpSynthetic.placed(try Support.table(caption: nil, cell: paragraphs), treatAsChar: false)
                table.cellArray[0].header.cellProperty?.height = 100
                let pages = try await Support.pages([Support.host(table)])
                return try XCTUnwrap(pages.flatMap(\.blocks).lazy.compactMap { block -> HwpTableCellFrame? in
                    guard case let .table(frame) = block.payload else { return nil }
                    return frame.rows.first?.cells.first
                }.first)
            }
            // 한 줄에 둘이 들어가는 40pt 폭의 표.
            func narrow(rows: Int, _ caption: CoreHwp.HwpCaption?) throws -> CoreHwp.HwpTable {
                var table = HwpSynthetic.placed(try Support.table(rows: rows, text: "", caption: caption))
                for index in table.cellArray.indices {
                    table.cellArray[index].header.cellProperty?.width = 4000
                }
                return table
            }
            func plain() throws -> CoreHwp.HwpTable {
                try narrow(rows: 2, nil)
            }
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                let captioned = try narrow(rows: 1, Support.caption(direction, gap: 0))
                let stacked = HwpSynthetic.placed(captioned, treatAsChar: false)
                // 떠 있는 표와 위·아래 캡션은 글줄 16pt 아래에서 끝난다.
                let below: Int32 = [.top, .bottom].contains(direction) ? 4600 : 3600
                // 캡션 표의 줄 30pt와 줄 간격 6pt, 캡션 없는 표의 줄 40pt.
                for (name, paragraphs, height) in [
                    ("two lines", try [
                        inline([captioned], at: 0, height: 3000), inline([plain()], at: 3600, height: 4000),
                    ], CGFloat(76)),
                    ("one line", try [inline([captioned, plain()], at: 0, height: 4000)], 40),
                    ("plain first", try [
                        inline([plain()], at: 0, height: 4000), inline([captioned], at: 4600, height: 3000),
                    ], 76),
                    ("below a stacked table", try [
                        inline([stacked], at: 0, height: 1000), inline([plain()], at: below, height: 4000),
                    ], CGFloat(below) / 100 + 40),
                ] {
                    let cell = try await cell(paragraphs)
                    let name = "\(direction) \(name)"
                    expect(cell.cellFrame.height).to(beCloseTo(height, within: 0.01), description: name)
                    for table in cell.nestedTables {
                        expect(table.boxRect.maxY)
                            .to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: name)
                    }
                }
            }
            // 캡션 표가 없는 칸은 종전대로 문단 아래에 쌓아 칸 밖으로 나간다.
            let cell = try await cell([inline([plain()], at: 0, height: 4000)])
            expect(cell.cellFrame.height).to(beCloseTo(40, within: 0.01))
            expect(cell.nestedTables.map(\.rect.minY)).to(equal([46]))
        }

        /// 빈칸을 벌려 그리는 줄에 놓인 캡션 표는 벌어진 제 자리를 따라간다 (0 양쪽, 3 가운데, 4 배분, 5 나눔 정렬).
        func testInlineTableFollowsTheLineSpreadWhenDrawn() async throws {
            for alignment in [UInt32(0), 3, 4, 5] {
                let index = HwpSynthetic.outlineIndex(paraShapes: [0: CoreHwp.HwpParaShape(
                    property1: alignment << 2, marginLeft: 0, tabDefId: 0, lineSpacing2: 160
                )])
                for (prefix, suffix) in [("A B ", ""), ("앞 글 ", String(repeating: " word", count: 30))] {
                    var table = HwpSynthetic.table(
                        cellWidth: 5000, rowHeights: [2000],
                        cellParagraphs: [[[try HwpSynthetic.textParagraph("칸")]]]
                    )
                    table.caption = Support.caption(.top)
                    var host = Support.host(HwpSynthetic.placed(table), suffix: suffix)
                    host.paraText?.charArray.insert(
                        contentsOf: prefix.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }, at: 0
                    )
                    let cell = try await Self.cell([host], index: index)
                    let text = cell.paragraphs[0]
                    let marker = try XCTUnwrap(HwpDrawnTextLayout.lines(
                        attributedString: text.attributedString, origin: text.rect.origin,
                        lineWidth: text.rect.width
                    ).lazy.compactMap { line in
                        HwpParagraphLayout().inlineAnchors(in: line.line).first
                            .map { line.baselineOrigin.x + $0.xOffset }
                    }.first)
                    let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                    expect(marker).to(beGreaterThan(10), description: "\(alignment) \(prefix)")
                    expect(box.minX).to(
                        beCloseTo(marker, within: 0.01), description: "\(alignment) \(prefix)"
                    )
                }
            }
        }

        /// 저장한 뒤에 캡션이 한 줄 늘어 제 줄에 안 들어가는 표도 그 줄에 놓는다 — 아래에 쌓으면 그 표를 담으려고 비운
        /// 줄이 빈 채로 남아 칸이 표 하나만큼 더 커진다.
        func testTableThatOutgrewTheLineSavedForItStaysOnThatLine() async throws {
            func host(_ table: CoreHwp.HwpTable, height: Int32, isInline: Bool = true) throws -> CoreHwp.HwpParagraph {
                var host = try HwpSynthetic.cachedInlineControlParagraph(segments: [(location: 0, height: height)])
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(table, treatAsChar: isInline))]
                return host
            }
            for direction in [Support.Direction.top, .bottom] {
                for (length, growth) in [(2, CGFloat(0)), (25, 16)] {
                    // 전각 25자는 200pt 폭에서 두 줄이다.
                    let caption = Support.caption(
                        direction, paragraphs: [Support.numbered(String(repeating: "가", count: length))]
                    )
                    // 표 20pt와 간격 8pt, 캡션 한 줄 10pt를 담은 줄.
                    let captioned = try host(Support.table(caption: caption), height: 3800)
                    // 캡션 표가 든 표도 캡션만큼 커진다. 줄 상자 10pt와 줄 간격 6pt를 더해 저장된 높이는 54pt다.
                    var outer = try Support.table(
                        caption: nil, cell: [host(Support.table(caption: caption), height: 1000, isInline: false)]
                    )
                    outer.cellArray[0].header.cellProperty?.height = 100
                    outer.commonCtrlProperty.height = 4800
                    outer.commonCtrlProperty.propertyInfo.heightRelativeTo = .absolute
                    for (paragraph, saved) in [(captioned, CGFloat(38)), (try host(outer, height: 4800), 48)] {
                        let after = try HwpSynthetic.lineSegParagraph(
                            "다음", segments: [(location: Int32(saved * 100) + 600, height: 1000)]
                        )
                        let name = "\(direction) \(length) \(saved)"
                        // 뒤 문단이 있으면 줄 간격 6pt와 10pt 줄이 더해진다.
                        for (paragraphs, rest) in [([paragraph], CGFloat(0)), ([paragraph, after], 16)] {
                            let cell = try await Self.cell(paragraphs)
                            let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                            expect(box.minY).to(beCloseTo(0, within: 0.01), description: name)
                            expect(box.height).to(beCloseTo(saved + growth, within: 0.01), description: name)
                            expect(cell.cellFrame.height)
                                .to(beCloseTo(saved + growth + rest, within: 0.01), description: name)
                        }
                    }
                }
            }
        }

        /// 표의 저장된 높이는 쪽이나 종이에 대한 비율일 수도 있다. 표보다 낮은 줄은 표를 담으려던 줄이 아니므로 표를 그
        /// 아래에 쌓는다.
        func testRelativeTableHeightIsResolvedBeforeComparingItWithTheLine() async throws {
            for (basis, height, isReserved) in [
                (CoreHwp.HwpCommonCtrlObjectHeightRelativeTo.absolute, UInt32(1000), true), (.absolute, 4000, false),
                // 700pt 본문의 1%와 10%.
                (.page, 100, true), (.page, 1000, false), (.paper, 1000, false),
            ] {
                var table = HwpSynthetic.placed(try Support.table(caption: Support.caption(.bottom)))
                table.commonCtrlProperty.height = height
                table.commonCtrlProperty.propertyInfo.heightRelativeTo = basis
                var host = try HwpSynthetic.cachedInlineControlParagraph(segments: [(location: 0, height: 1600)])
                host.ctrlHeaderArray = [.table(table)]
                let cell = try await Self.cell([host])
                let box = try XCTUnwrap(cell.nestedTables.first).boxRect
                expect(box.minY).to(beCloseTo(isReserved ? 0 : 16, within: 0.01), description: "\(basis) \(height)")
            }
        }

        /// 저장된 줄을 버리고 다시 재면, 그 줄이 담지 못하던 캡션 없는 표도 제 줄에 놓는다. 제 글자가 없는 표는 문단
        /// 아래에 쌓는다.
        func testTableItsSavedLineDidNotHoldJoinsTheRemeasuredLine() async throws {
            for isAnchored in [true, false] {
                // 60pt로 그려지지만 저장된 높이는 20pt다.
                var plain = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 12000, rowHeights: [6000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("앞")]]]
                ))
                plain.commonCtrlProperty.height = 2000
                var captioned = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 12000, rowHeights: [2200],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("뒤")]]]
                ))
                captioned.caption = Support.caption(.top)
                // 120pt 표 뒤의 글 열네 자는 200pt 칸에서 한 줄이 더 든다.
                var host = try HwpSynthetic.columnCacheParagraph(
                    String(repeating: "가", count: 14), segments: [
                        .init(textIndex: 0, location: 0, height: 2000, width: 20000),
                        .init(textIndex: 8, location: 2600, height: 4000, width: 20000),
                    ]
                )
                host.paraText?.charArray.insert(
                    contentsOf: Array(repeating: .init(type: .extended, value: 11), count: 2), at: 0
                )
                host.ctrlHeaderArray = [.table(plain), .table(captioned)]
                if !isAnchored {
                    host.paraText?.charArray.remove(at: 1)
                    host.ctrlHeaderArray = [.table(captioned), .table(plain)]
                }
                let cell = try await Self.cell([host])
                let first = try XCTUnwrap(cell.nestedTables.first { $0.caption == nil }).boxRect
                let second = try XCTUnwrap(cell.nestedTables.first { $0.caption != nil }).boxRect
                expect(first.maxY).to(beLessThanOrEqualTo(cell.cellFrame.maxY + 0.01), description: "\(isAnchored)")
                if isAnchored {
                    expect(first.minY).to(beCloseTo(cell.paragraphs[0].rect.minY, within: 0.01))
                    expect(second.minY).to(beGreaterThanOrEqualTo(first.maxY - 0.01))
                    expect(cell.cellFrame.height).to(beCloseTo(122, within: 0.01))
                } else {
                    expect(first.minY).to(beGreaterThanOrEqualTo(second.maxY - 0.01))
                }
            }
        }
    }
#endif
