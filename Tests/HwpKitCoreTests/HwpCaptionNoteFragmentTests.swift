import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 여러 쪽이나 단에 나뉘는 문단의 줄에 놓인, 셀에 각주가 있는 캡션 표.
    final class HwpCaptionNoteFragmentTests: XCTestCase, HwpCaptionNoteFragments {
        private typealias Support = TableCaptionSupport

        /// 저장된 쪽 나눔의 앞 조각에 있는 개체는 안에 각주가 있어도 제 줄에 놓고, 각주도 그 쪽에 싣는다.
        func testNotedObjectsStayInTheirFragment() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                let caption = Support.caption(direction)
                for (numberingMode, second) in [(UInt32(0), 2), (2, 1)] {
                    for isTableFirst in [true, false] {
                        func pages(isNoted: Bool) async throws -> [HwpPage] {
                            let controls = try [table(caption, isNoted: isNoted), textbox(isNoted ? .footnote : nil)]
                            return try await self.pages(
                                isTableFirst ? controls : controls.reversed(), numberingMode: numberingMode
                            )
                        }
                        let (plain, noted) = try await (pages(isNoted: false), pages(isNoted: true))
                        let name = "\(direction) \(numberingMode) \(isTableFirst)"
                        expect(plain.map { Support.placed(on: $0).count })
                            .to(equal(isTableFirst ? [2, 1] : [1, 2]), description: name)
                        expect(noted.map { Support.placed(on: $0).map(\.frame) })
                            .to(equal(plain.map { Support.placed(on: $0).map(\.frame) }), description: name)
                        expect(noted.map(self.notes)).to(equal(
                            isTableFirst ? [["1) 칸 각주"], ["\(second)) 상자 각주"]]
                                : [["1) 상자 각주"], ["\(second)) 칸 각주"]]
                        ), description: name)
                    }
                }
            }
        }

        /// 앞 조각에 함께 있는 표와 글상자와 각주는 번호 차례로 싣는다.
        func testNotesOfOneEarlierFragmentKeepTheirOrder() async throws {
            let direct = try XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: note("직접 각주")))
            let table = try CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(Support.table(
                caption: Support.caption(.bottom), cell: [Support.noted("칸", note: note("칸 각주"))]
            )))
            let textbox = try textbox(.footnote)
            // 쪽마다 새로 매기면 본문의 참조와 같이 직접 각주부터 센다.
            for (numberingMode, orders) in [
                (UInt32(0), [["상자", "직접", "칸"], ["상자", "직접", "칸"], ["직접", "상자", "칸"], ["상자", "직접", "칸"]]),
                (2, [["직접", "칸", "상자"], ["직접", "상자", "칸"], ["직접", "칸", "상자"], ["직접", "상자", "칸"]]),
            ] {
                for (controls, expected) in zip([
                    [table, textbox, direct], [textbox, table, direct], [direct, table, textbox],
                    [textbox, direct, table],
                ], orders) {
                    var host = try HwpSynthetic.splitParagraphWithControlMarkers(
                        lines: [(5, true), (5, true), (5, true), (10, false)],
                        segments: [(50000, 4400, 0), (56000, 4400, 14), (62000, 4400, 28), (0, 1000, 42)],
                        markerCode: 11
                    )
                    host.ctrlHeaderArray = controls
                    let markers = host.paraText?.charArray.indices.filter {
                        host.paraText?.charArray[$0].type == .extended
                    } ?? []
                    for (marker, control) in zip(markers, controls) {
                        guard case .footnote = control else { continue }
                        host.paraText?.charArray[marker] = .init(type: .extended, value: 17)
                    }
                    let pages = try await pages(host: host, numberingMode: numberingMode)
                    expect(pages.map(self.notes)).to(equal([
                        expected.enumerated().map { "\($0.offset + 1)) \($0.element) 각주" }, [],
                    ]), description: "\(numberingMode) \(expected)")
                }
            }
        }

        /// 캡션 표가 없는 문단의 표는 종전대로 문단의 마지막 조각 뒤에 놓는다.
        func testTablesWithoutACaptionStillFollowTheParagraph() async throws {
            for caption in [nil, Support.caption(.bottom, paragraphs: [])] {
                let pages = try await pages([table(caption, isNoted: true), textbox(nil)])
                expect(pages.map { Support.placed(on: $0).count }) == [0, 2]
                expect(pages.map(self.notes)) == [[], ["1) 칸 각주"]]
            }
        }

        /// 표가 든 줄부터 문단 끝까지가 두 단 가운데 넓은 단에만 각주와 함께 들어가면 넓은 단에 놓는다.
        func testTableMovesToTheColumnWhereItsNotesFit() async throws {
            let count = Int(HwpFlowTableHorizontalPlacementTests.geometry.contentFrame.height / 16)
            for (widths, wide, length) in [
                ([UInt16(18000), 13000], 0, 800), ([13000, 18000], 1, 800), ([13000, 13000, 18000], 2, 560),
            ] {
                var host = Support.host(HwpSynthetic.placed(try Support.table(
                    caption: Support.caption(.bottom), cell: [Support.noted("칸", note: note("칸 각주"))]
                )), suffix: String(repeating: "가", count: length))
                host.paraLineSeg.paraLineSegInternalArray = []
                for leading in stride(from: 0, to: count * widths.count, by: 3) {
                    let pages = try await Support.pages(in: [HwpSynthetic.section(
                        firstParagraphControls: [
                            .section(HwpSynthetic.sectionDef()), .column(HwpSynthetic.column(
                                count: widths.count, widths: widths, gaps: widths.map { _ in 1000 }
                            )),
                        ], bodyParagraphs: (0 ..< leading).map { try HwpSynthetic.textParagraph("\($0)") } + [host]
                    )])
                    let name = "\(widths) \(leading)"
                    expect(pages.count).to(beLessThanOrEqualTo(2), description: name)
                    let page = try XCTUnwrap(pages.last { !Support.placed(on: $0).isEmpty }, name)
                    let columns = Set(pages.flatMap(\.blocks).filter { $0.kind == .text }.map(\.frame.minX)).sorted()
                    let text = try XCTUnwrap(page.blocks.last { $0.kind == .text }).frame
                    if columns.count == widths.count {
                        expect(text.minX).to(equal(columns[wide]), description: name)
                    }
                    let noteTop = try XCTUnwrap(page.blocks.first { $0.kind == .footnote }).frame.minY
                    expect(text.maxY).to(beLessThanOrEqualTo(noteTop + 6.01), description: name)
                    for block in Support.placed(on: page) {
                        expect(block.frame.minX).to(beCloseTo(text.minX, within: 0.01), description: name)
                        expect(block.frame.minY).to(beGreaterThanOrEqualTo(text.minY - 0.01), description: name)
                        expect(block.frame.maxY).to(beLessThanOrEqualTo(text.maxY + 0.01), description: name)
                    }
                }
            }
        }

        /// 넓은 단에서 너비의 비보다 훨씬 크게 줄어드는 글과 표도 넓은 단에 놓는다. 내어쓴 글은 좁은 단에서 한 줄에 한
        /// 글자씩 놓이고, 단 너비를 따르는 표는 늘어난 너비를 모두 첫 칸이 받는다.
        func testHeightsThatShrinkMoreThanTheWidthGrowsStillFitTheWideColumn() async throws {
            let hanging = HwpSynthetic.outlineIndex(paraShapes: [0: CoreHwp.HwpParaShape(
                hwpxProperty1: 0, marginLeft: 0, marginRight: 0, indent: -24000, paragraphSpacingTop: 0,
                paragraphSpacingBottom: 0, lineSpacing: 160, tabDefId: 0, numberingOrBulletId: 0,
                borderFillId: 0, borderSpacingLeft: 0, borderSpacingRight: 0, borderSpacingTop: 0,
                borderSpacingBottom: 0, property3: 0, lineSpacing2: 160
            )])
            let long = String(repeating: "가", count: 500)
            var table = HwpSynthetic.table(cellWidth: 12000, rowHeights: [2000], cellParagraphs: [[
                [try HwpSynthetic.textParagraph(String(repeating: "가", count: 750))],
                [try Support.noted("칸", note: note("칸 각주"))],
            ]])
            table.cellArray[0].header.cellProperty?.width = 1000
            table.commonCtrlProperty.width = 13000
            table.commonCtrlProperty.propertyInfo.widthRelativeToRawValue =
                CoreHwp.HwpCommonCtrlObjectWidthRelativeTo.column.rawValue
            table.commonCtrlProperty.propertyInfo.widthRelativeTo = .column
            table.caption = Support.caption(.bottom)
            let text = HwpSynthetic.placed(try Support.table(
                caption: Support.caption(.bottom), cell: [Support.noted("칸", note: note("칸 각주"))]
            ))
            for (name, host, index) in [
                ("내어쓰기", Support.host(text, suffix: long), hanging),
                ("단 너비 표", Support.host(HwpSynthetic.placed(table)), HwpIndex(from: CoreHwp.HwpFile())),
            ] {
                // 앞 글이 없거나, 좁은 단에 조금 있거나, 첫 쪽을 꼭 채워 새 쪽의 빈 단에서 시작한다.
                for leading in [0, 3, 91] {
                    var host = host
                    host.paraLineSeg.paraLineSegInternalArray = []
                    let pages = try await Support.pages(in: [HwpSynthetic.section(
                        firstParagraphControls: [
                            .section(HwpSynthetic.sectionDef()), .column(HwpSynthetic.column(
                                count: 2, widths: [13000, 27000], gaps: [1000, 0]
                            )),
                        ], bodyParagraphs: (0 ..< leading).map { try HwpSynthetic.textParagraph("\($0)") } + [host]
                    )], index: index)
                    let (page, name) = (try XCTUnwrap(pages.last), "\(name) \(leading)")
                    let text = try XCTUnwrap(page.blocks.last { $0.kind == .text }).frame
                    expect(text.minX).to(beCloseTo(230.23, within: 0.01), description: name)
                    let noteTop = try XCTUnwrap(page.blocks.first { $0.kind == .footnote }).frame.minY
                    expect(text.maxY).to(beLessThan(noteTop), description: name)
                    let placed = Support.placed(on: page).map(\.frame)
                    expect(placed.count).to(equal(2), description: name)
                    expect(placed.allSatisfy { $0.minX == text.minX && $0.minY >= text.minY && $0.maxY <= text.maxY })
                        .to(beTrue(), description: name)
                }
            }
        }

        /// 내어쓰기나 외톨이줄 보호(`protectsLines`)가 있는 문단 모양.
        private func index(indent: Int32 = 0, protectsLines: Bool = false) -> HwpIndex {
            HwpSynthetic.outlineIndex(paraShapes: [0: CoreHwp.HwpParaShape(
                hwpxProperty1: protectsLines ? 1 << 16 : 0, marginLeft: 0, marginRight: 0, indent: indent,
                paragraphSpacingTop: 0, paragraphSpacingBottom: 0, lineSpacing: 160, tabDefId: 0,
                numberingOrBulletId: 0, borderFillId: 0, borderSpacingLeft: 0, borderSpacingRight: 0,
                borderSpacingTop: 0, borderSpacingBottom: 0, property3: 0, lineSpacing2: 160
            )])
        }

        private func pages(
            _ host: CoreHwp.HwpParagraph, widths: [UInt16], index: HwpIndex, leading: Int = 0
        ) async throws -> [HwpPage] {
            var host = host
            host.paraLineSeg.paraLineSegInternalArray = []
            return try await Support.pages(in: [HwpSynthetic.section(firstParagraphControls: [
                .section(HwpSynthetic.sectionDef()), .column(HwpSynthetic.column(
                    count: widths.count, widths: widths, gaps: widths.map { _ in 1000 }
                )),
            ], bodyParagraphs: (0 ..< leading).map { try HwpSynthetic.textParagraph("\($0)") } + [host])], index: index)
        }

        /// 셀 각주의 글이 `text`인, 줄에 놓은 캡션 표.
        private func noted(width: UInt32 = 8000, _ text: String = "칸 각주") throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.table(cellWidth: width, rowHeights: [2000], cellParagraphs: [[[
                try Support.noted("칸", note: note(text)),
            ]]])
            table.caption = Support.caption(.bottom)
            return HwpSynthetic.placed(table)
        }

        /// 첫 줄만 넓은 내어쓴 문단은 뒤의 표부터 놓으면 안 들어가는 단에도 통째로는 들어갈 수 있다. 그러면 통째로 넘긴다.
        func testWholeHangingParagraphMovesWhereItsTailDoesNotFit() async throws {
            // 앞이나 뒤의 넓은 단에서 첫 줄에 표 둘과 열두 글자가, 다음 줄부터 세 글자씩 놓인다. 표 앞에 여섯 글자가 있으면
            // 좁은 단에서는 첫 표가 둘째 줄에 놓인다. 아홉 글자면 둘째 표부터만 넓은 단에 놓아도 들어가지만, 첫 표를 떼어
            // 놓느니 통째로 넘긴다.
            for (widths, minX, prefix, lengths) in [
                ([UInt16(13000), 27000], CGFloat(230.23), "", 120 ... 135), ([27000, 13000], 85.04, "", 134 ... 136),
                ([13000, 27000], 230.23, "나나나나나나", 114 ... 129),
                ([13000, 27000], 230.23, "나나나나나나나나나", 117 ... 123),
            ] {
                for length in lengths {
                    var host = try Support.host(noted(), noted(), suffix: String(repeating: "가", count: length))
                    host.paraText?.charArray.insert(
                        contentsOf: prefix.utf16.map { .init(type: .char, value: $0) }, at: 0
                    )
                    let pages = try await pages(host, widths: widths, index: index(indent: -50000))
                    let (name, page) = ("\(widths) \(prefix) \(length)", try XCTUnwrap(pages.last))
                    let text = try XCTUnwrap(page.blocks.last { $0.kind == .text }).frame
                    expect(text.minX).to(beCloseTo(minX, within: 0.01), description: name)
                    let noteTop = try XCTUnwrap(page.blocks.first { $0.kind == .footnote }, name).frame.minY
                    expect(text.maxY).to(beLessThan(noteTop), description: name)
                    let placed = Support.placed(on: page).map(\.frame)
                    expect(placed.count).to(equal(4), description: name)
                    expect(placed.allSatisfy { $0.minX >= text.minX && $0.maxY < text.minY + 44 })
                        .to(beTrue(), description: name)
                }
            }
        }

        /// 너비가 다른 단에서는 줄이 다시 나뉘어, 첫 표부터 놓는 것이 둘째 표부터 놓는 것보다 낮을 수 있다. 넓은 단에
        /// 첫 표부터 놓으면 높은 도형 둘이 한 줄에, 둘째 표부터 놓으면 두 줄에 놓인다.
        func testTablesMoveTogetherWhereOnlyTheLongerTailFits() async throws {
            func noted(_ width: UInt32) throws -> CoreHwp.HwpCtrlId {
                var table = HwpSynthetic.table(cellWidth: width, rowHeights: [2000], cellParagraphs: [[[
                    try Support.noted("칸", note: note("칸 각주")),
                ]]])
                table.caption = Support.caption(.bottom)
                return .table(HwpSynthetic.placed(table))
            }
            func shape(_ width: UInt32, _ height: UInt32) -> CoreHwp.HwpCtrlId {
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: width, height: height))
            }
            let controls = try [
                noted(14200), noted(7900), shape(6300, 1000), shape(9400, 40000), shape(9400, 40000),
            ]
            var host = Support.host(HwpSynthetic.placed(try Support.table(caption: nil)), suffix: "")
            host.paraText?.charArray = Array(repeating: .init(type: .char, value: 0xAC00), count: 540)
                + Array(repeating: .init(type: .extended, value: 11), count: controls.count)
            host.ctrlHeaderArray = controls
            let pages = try await pages(host, widths: [13000, 21000], index: index())
            let page = try XCTUnwrap(pages.last)
            let text = try XCTUnwrap(page.blocks.last { $0.kind == .text }).frame
            let placed = Support.placed(on: page).map(\.frame)
            expect(placed.count) == 4
            expect(placed.allSatisfy { $0.minX >= text.minX && $0.minY >= text.minY && $0.maxY <= text.maxY }) == true
            expect(text.maxY) < (try XCTUnwrap(page.blocks.first { $0.kind == .footnote }).frame.minY)
        }

        /// 외톨이줄 보호를 지키면 각주와 함께 들어가는 단이 없는 문단은 보호를 버리고 표의 앞에서 가른다. 넘겨 봐야
        /// 다음 단에서 다시 갈린다.
        func testProtectedParagraphSplitsWhenItFitsNoColumnWhole() async throws {
            for height in [UInt32(68500), 68900, 69200] {
                var table = HwpSynthetic.table(cellWidth: 12000, rowHeights: [height], cellParagraphs: [[[
                    try Support.noted("칸", note: note("칸 각주")),
                ]]])
                table.caption = Support.caption(.bottom)
                var host = Support.host(HwpSynthetic.placed(table), suffix: "")
                host.paraText?.charArray.insert(
                    contentsOf: [.init(type: .char, value: 0xAC00), .init(type: .char, value: 10)], at: 0
                )
                let pages = try await pages(host, widths: [13000, 18000], index: index(protectsLines: true))
                expect(pages.count).to(equal(1), description: "\(height)")
                let blocks = try XCTUnwrap(pages.last).blocks
                let texts = blocks.filter { $0.kind == .text }
                expect(texts.last { $0.attributedString?.string.contains("가") == true }?.frame.minX)
                    .to(beCloseTo(85.04, within: 0.01), description: "\(height)")
                expect(texts.last?.frame.minX).to(beCloseTo(271.07, within: 0.01), description: "\(height)")
                let bottom = try XCTUnwrap(Support.placed(on: pages[0]).last).frame.maxY
                let noteTop = try XCTUnwrap(blocks.first { $0.kind == .footnote }).frame.minY
                expect(bottom).to(beLessThan(noteTop), description: "\(height)")
            }
        }

        /// 저장된 단 배분이 표를 앞의 좁은 단에 두어도, 넓은 단에 각주와 함께 들어가면 배분을 버리고 거기 놓는다.
        func testSavedColumnsGiveWayToTheColumnWhereTheNotesFit() async throws {
            let (length, narrow) = (900, 19)
            func pages(isNoted: Bool) async throws -> [HwpPage] {
                var table = HwpSynthetic.table(cellWidth: 12000, rowHeights: [2000], cellParagraphs: [[[
                    isNoted ? try Support.noted("칸", note: note("칸 각주")) : try HwpSynthetic.textParagraph("칸"),
                ]]])
                table.caption = Support.caption(.bottom)
                var host = Support.host(
                    HwpSynthetic.placed(table), suffix: String(repeating: "가", count: length)
                )
                // 표의 줄과 스물아홉 줄은 좁은 첫 단에, 나머지는 넓은 둘째 단에 있다.
                var segments = [HwpSynthetic.ColumnCacheSegment(textIndex: 0, location: 0, height: 4400, width: 17000)]
                for line in 0 ..< 29 {
                    segments.append(.init(
                        textIndex: UInt32(16 + line * narrow), location: Int32(5000 + line * 1600), height: 1000,
                        width: 17000
                    ))
                }
                for line in 0 ..< 16 {
                    segments.append(.init(
                        textIndex: UInt32(16 + 29 * narrow + line * 26), location: Int32(line * 1600), height: 1000,
                        width: 23000
                    ))
                }
                let cached = try HwpSynthetic.columnCacheParagraph(
                    "", segments: segments, charCount: UInt32(16 + length)
                )
                (host.paraHeader, host.paraLineSeg) = (cached.paraHeader, cached.paraLineSeg)
                host.paraText?.charArray.insert(CoreHwp.HwpChar(type: .extended, value: 2), at: 0)
                host.ctrlHeaderArray?.insert(.column(HwpSynthetic.column(
                    count: 2, widths: [13000, 18000], gaps: [1000, 0]
                )), at: 0)
                return try await Support.pages([host])
            }
            let (plain, noted) = try await (pages(isNoted: false), pages(isNoted: true))
            // 각주가 없으면 저장된 대로 첫 단에서 시작한다.
            let columns = plain[0].blocks.filter { $0.kind == .text }.dropFirst().map(\.frame.minX)
            expect(columns.count) == 2
            expect(Support.placed(on: plain[0]).allSatisfy { $0.frame.minX == columns.first }) == true
            expect(noted.count) == 1
            let texts = noted[0].blocks.filter { $0.kind == .text }.dropFirst()
            let text = try XCTUnwrap(texts.first).frame
            expect(texts.count) == 1
            expect(text.minX) == columns.last
            let noteTop = try XCTUnwrap(noted[0].blocks.first { $0.kind == .footnote }).frame.minY
            expect(text.maxY) < noteTop
            let placed = Support.placed(on: noted[0]).map(\.frame)
            expect(placed.count) == 2
            expect(placed.allSatisfy { $0.minX == text.minX && $0.minY >= text.minY && $0.maxY <= text.maxY }) == true
        }

        /// 칸이 너무 많아 그리지 않는 표가 캡션 표와 같은 조각에 있어도 그 안의 각주는 걷지 않는다. 칸의 자리를 다 채워
        /// 보지도 않는다.
        func testFootnotesOfATableTooLargeToDrawAreNotCollected() async throws {
            var huge = try HwpSynthetic.placed(Support.table(
                caption: nil, cell: [Support.noted("큰", .footnote, note: note("큰 각주"))]
            ))
            (huge.tableProperty.rowCount, huge.tableProperty.columnCount) = (2000, 2000)
            huge.cellArray[0].header.cellProperty?.rowSpan = 2000
            huge.cellArray[0].header.cellProperty?.columnSpan = 2000
            var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                lines: [(5, [11]), (5, [11]), (5, [17])],
                segments: [(50000, 4400, 0), (56000, 4400, 14), (0, 1000, 28)]
            )
            host.ctrlHeaderArray = try [
                table(Support.caption(.bottom), isNoted: true), .table(huge),
                XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: note("직접 각주"))),
            ]
            let start = Date()
            let pages = try await pages(host: host, numberingMode: 0)
            expect(pages.prefix(2).map(self.notes)) == [["1) 칸 각주"], ["2) 직접 각주"]]
            expect(Date().timeIntervalSince(start)) < 1
        }

        /// 저장된 쪽 나눔은 글상자를 캡션 표와 같은 조각에 두는데 다음 조각에 그려지면, 글상자의 각주는 그 쪽에서 번호를
        /// 받는다. 앞 쪽의 셀 각주가 뒤 번호를 갖지 않는다.
        func testFootnotesOfAnObjectDrawnAfterItsSavedFragmentAreNumberedThere() async throws {
            for numberingMode in [UInt32(0), 1] {
                // 둘째 조각의 저장된 시작 글자. 글상자의 표식은 19번째다.
                for secondStart in [UInt32(14), 27] {
                    var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                        lines: [(5, [11]), (5, [11]), (5, [17])],
                        segments: [(60000, 4400, 0), (30000, 4400, secondStart), (0, 1000, 28)]
                    )
                    host.ctrlHeaderArray = try [
                        table(Support.caption(.bottom), isNoted: true), textbox(.footnote),
                        XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: note("직접 각주"))),
                    ]
                    let pages = try await pages(host: host, numberingMode: numberingMode)
                    let name = "\(numberingMode) \(secondStart)"
                    expect(pages.prefix(3).map(self.notes))
                        .to(equal([["1) 칸 각주"], ["2) 상자 각주"], ["3) 직접 각주"]]), description: name)
                    expect(Support.texts(on: [pages[2]]).first { $0.hasPrefix("가") })
                        .to(contain("3)"), description: name)
                }
            }
        }
    }

    extension HwpCaptionNoteFragmentTests {
        /// 앞 단에 내어쓴 문단의 첫 글줄만 들어가도, 표부터는 어느 단에도 안 들어가고 통째로는 들어가면 통째로 넘긴다.
        func testHangingTextDoesNotLeaveItsTablesBehind() async throws {
            for leading in [43, 44] {
                for length in stride(from: 115, through: 127, by: 4) {
                    var host = try Support.host(noted(), noted(), suffix: String(repeating: "가", count: length))
                    host.paraText?.charArray.insert(
                        contentsOf: Array(repeating: .init(type: .char, value: 0xB098), count: 9), at: 0
                    )
                    let pages = try await pages(
                        host, widths: [13000, 27000], index: index(indent: -50000), leading: leading
                    )
                    let name = "\(leading) \(length)"
                    expect(pages.count).to(equal(1), description: name)
                    let page = try XCTUnwrap(pages.first)
                    let texts = page.blocks.filter { $0.attributedString?.string.contains("가") == true }.map(\.frame)
                    expect(texts.count).to(equal(1), description: name)
                    let text = try XCTUnwrap(texts.first, name)
                    expect(text.minX).to(beCloseTo(230.23, within: 0.01), description: name)
                    let placed = Support.placed(on: page).map(\.frame)
                    expect(placed.count).to(equal(4), description: name)
                    expect(placed.allSatisfy { $0.minX >= text.minX && $0.maxY < text.minY + 44 })
                        .to(beTrue(), description: name)
                }
            }
        }

        /// 두 표 사이의 각주가 저장된 쪽 나눔에서 갈리면 그 뒤의 셀 각주는 또 다음 쪽으로 간다. 그래서 첫 표부터는 새 쪽에
        /// 들어가고 둘째 표부터는 안 들어갈 수 있다. 그러면 첫 표 앞에서 가른다.
        func testParagraphSplitsBeforeTheTableWhoseNotesArePushedOn() async throws {
            let split = try FootnoteContinuationSupport.note(lines: ["하나", "둘", "셋"], locations: [0, 1172, 0])
            func text(_ count: Int) -> [CoreHwp.HwpChar] {
                Array(repeating: .init(type: .char, value: 0xAC00), count: count)
            }
            let table = CoreHwp.HwpChar(type: .extended, value: 11)
            // 앞 글이 길면 문단은 새 쪽에 통째로도 안 들어간다.
            for (leading, before) in [(20, 42), (2, 42 * 26)] {
                var host = try Support.host(
                    noted(), noted(width: 12000, String(repeating: "주", count: 1300)), suffix: ""
                )
                host.paraText?.charArray = text(before) + [table] + text(5)
                    + [.init(type: .extended, value: 17)] + text(60) + [table] + text(1000)
                host.ctrlHeaderArray?.insert(
                    .footnote(HwpSynthetic.listControl(ctrlId: .footnote, paragraphs: [split])), at: 1
                )
                host.paraLineSeg.paraLineSegInternalArray = []
                let paginator = try HwpPaginator(
                    sections: [Support.section(
                        (0 ..< leading).map { try HwpSynthetic.textParagraph("\($0)") } + [host]
                    )],
                    index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic,
                    imageStore: HwpImageStore(), shared: HwpPaginatorSharedInput(absoluteCacheMode: true)
                )
                var pages: [HwpPage] = []
                while let page = try await paginator.page(at: pages.count) {
                    pages.append(page)
                }
                let texts = pages.prefix(2).map { page in
                    page.blocks.filter { $0.attributedString?.string.contains("가") == true }
                }
                let markers = texts.map { $0.map { $0.attributedString?.string.filter { $0 == "\u{FFFC}" }.count } }
                expect(markers).to(equal([[0], [2]]), description: "\(before)")
                let frame = try XCTUnwrap(texts.last?.first).frame
                let placed = Support.placed(on: pages[1]).map(\.frame)
                expect(placed.count).to(equal(4), description: "\(before)")
                expect(placed.first?.minY).to(beCloseTo(frame.minY, within: 0.01), description: "\(before)")
            }
        }

        /// 뒤의 줄이 늘 더 잘 들어가지는 않으면 차례로 찾되, 재 보는 줄 수에는 상한이 있다.
        func testLinesTriedInOrderAreBounded() {
            let lines = Array(0 ..< 10000)
            for (isOrdered, first, limit) in [(false, 9999, 80), (true, 9999, 14), (false, 10000, 80), (true, 0, 14)] {
                var tries = 0
                let found = HwpInlineNotedTables.firstFitting(lines, isOrdered: isOrdered) { line in
                    tries += 1
                    return line >= first
                }
                expect(found).to(equal(first), description: "\(isOrdered) \(first)")
                expect(tries).to(beLessThanOrEqualTo(limit), description: "\(isOrdered) \(first)")
            }
            // 앞의 한 줄만 들어가도 찾는다.
            expect(HwpInlineNotedTables.firstFitting(lines, isOrdered: false) { $0 == 40 }) == 40
        }
    }
#endif
