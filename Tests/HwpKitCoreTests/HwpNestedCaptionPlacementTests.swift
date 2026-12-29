import CoreGraphics
@testable import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 있는 표를 담은 행이 쪽 끝에서 갈리는 자리와, 그런 표가 줄에서 쓰는 폭과 링크.
    final class HwpNestedCaptionPlacementTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private struct Fragment {
            let page: Int
            let frame: CGRect
            let cells: [HwpTableCellFrame]

            var texts: [String] {
                cells.flatMap(\.paragraphs).map(Support.text(of:))
            }

            var nested: [HwpNestedTableFrame] {
                cells.flatMap(\.nestedTables)
            }
        }

        /// 폭 50pt, 높이 `height`pt인 캡션 있는 안쪽 표. 캡션 자리는 18pt다.
        private func inner(
            height: UInt32, treatAsChar: Bool = true, margin: CoreHwp.HWPUNIT16 = 0
        ) throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.table(
                cellWidth: 5000, rowHeights: [height * 100],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("안쪽")]]]
            )
            table.caption = Support.caption(
                .bottom, paragraphs: [try HwpSynthetic.textParagraph("캡션")]
            )
            return HwpSynthetic.placed(
                table, treatAsChar: treatAsChar, margins: [margin, margin, margin, margin]
            )
        }

        private func lines(_ count: Int, _ text: String) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try HwpSynthetic.textParagraph("\(text)\($0)") }
        }

        /// 칸들을 한 행에 담은 캡션 없는 표의 조각들. 본문은 700pt다.
        private func fragments(
            _ cells: [[CoreHwp.HwpParagraph]], innerMargin: CoreHwp.HWPUNIT16 = 0,
            rowHeight: UInt32 = 1000, alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top
        ) async throws -> [Fragment] {
            var table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [rowHeight], cellParagraphs: [cells]
            )
            for index in table.cellArray.indices {
                table.cellArray[index].header.propertyInfo.verticalAlignment = alignment
            }
            table.tableProperty.topInnerMargin = innerMargin
            table.tableProperty.bottomInnerMargin = innerMargin
            let pages = try await Support.pages(
                [Support.host(HwpSynthetic.placed(table, treatAsChar: false))],
                sectionDef: HwpSynthetic.sectionDef(pageHeight: 79920)
            )
            return pages.enumerated().flatMap { index, page in
                page.blocks.compactMap { block in
                    guard case let .table(table) = block.payload else { return nil }
                    return Fragment(
                        page: index, frame: block.frame, cells: table.rows.flatMap(\.cells)
                    )
                }
            }
        }

        /// 글과 한 줄에 놓인 표가 쪽 끝에 걸리면 그 줄의 글도 함께 넘어간다. 표에 바깥 여백이 있어도 그렇다.
        func testTextMovesToTheNextPageWithTheTableOnItsLine() async throws {
            for margin in [CoreHwp.HWPUNIT16(0), 283] {
                var host = HwpSynthetic.paragraphWithInlineControl(prefix: "줄머리", suffix: "줄꼬리")
                host.ctrlHeaderArray = [.table(try inner(height: 80, margin: margin))]
                let fragments = try await fragments([lines(40, "앞") + [host] + lines(3, "뒤")])
                expect(fragments.count) == 2
                let first = try XCTUnwrap(fragments.first)
                let last = try XCTUnwrap(fragments.last)
                expect(first.nested).to(beEmpty())
                expect(first.texts.last) == "앞39"
                expect(first.frame.height).to(beCloseTo(640, within: 0.01))
                expect(last.nested.count) == 1
                expect(last.texts.first).to(contain("줄머리"))
            }
        }

        /// 표를 마지막 줄 바로 아래에 쌓은 문단은 줄 간격이 절단선을 넘어도 그 줄을 다음 쪽으로 보내지 않는다.
        func testLastLineAboveAStackedTableStaysOnThePage() async throws {
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "첫\n둘", suffix: "")
            host.ctrlHeaderArray = [.table(try inner(height: 80, treatAsChar: false))]
            let index = try XCTUnwrap(host.paraText?.charArray.firstIndex { $0.value == 10 })
            host.paraText?.charArray[index] = CoreHwp.HwpChar(type: .char, value: 10)
            let fragments = try await fragments([lines(38, "앞") + [host] + lines(3, "뒤")])
            expect(fragments.count) == 2
            let first = try XCTUnwrap(fragments.first)
            expect(first.texts.last).to(contain("둘"))
            expect(first.nested).to(beEmpty())
            expect(first.frame.height).to(beCloseTo(634, within: 0.01))
            expect(fragments.last?.nested.count) == 1
            expect(fragments.last?.texts.first) == "뒤0"
        }

        /// 각주 때문에 자리가 모자란 칸의 첫머리에 있는 표는 더 보낼 곳이 없다. 안쪽 여백뿐인 띠를 앞이나 뒤 쪽에
        /// 따로 남기지 않는다.
        func testTableAtTheTopOfARowDoesNotLeaveAnEmptyStrip() async throws {
            for margin in [CoreHwp.HWPUNIT16(0), 141] {
                var host = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
                host.ctrlHeaderArray = [.table(try inner(height: 627))]
                let fragments = try await fragments(
                    [[host], [Support.noted("각주", note: lines(3, "주"))]], innerMargin: margin
                )
                expect(fragments.count) == 1
                expect(fragments.first?.nested.count) == 1
                expect(fragments.first?.texts).to(contain("각주"))
            }
        }

        /// 칸의 내용이 다 실렸으면 아래 안쪽 여백 때문에 다음 쪽에 빈 띠를 놓지 않는다. 저작 높이가 큰 행은 마저 싣는다.
        func testBottomPaddingAloneDoesNotTakeAnotherPage() async throws {
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            // 700pt인 단에 높이 675pt(캡션까지 693pt)나 660pt인 표를 담는다. 저작 높이 720pt에서 넘치는 20pt는 여백이다.
            for (height, margin, rowHeight, count) in [
                (UInt32(675), CoreHwp.HWPUNIT16(500), UInt32(1000), 1), (675, 500, 80000, 2),
                (660, 2000, 1000, 1), (660, 2000, 80000, 2), (660, 2000, 72000, 1), (660, 2000, 72500, 2),
                (660, 2000, 72025, 2), (660, 2000, 72002, 2), (675, 0, 70500, 2), (675, 0, 70002, 2),
            ] {
                host.ctrlHeaderArray = [.table(try inner(height: height))]
                let fragments = try await fragments(
                    [[host]], innerMargin: margin, rowHeight: rowHeight
                )
                expect(fragments.count).to(equal(count), description: "\(height) \(margin) \(rowHeight)")
                expect(fragments.first?.nested.count).to(equal(1), description: "\(height) \(margin) \(rowHeight)")
            }
        }

        /// 앞 쪽에 다 그린 그림이 있어도 안쪽 여백만으로 쪽을 늘리지 않는다.
        func testImageDrawnOnTheFirstPageDoesNotTakeAnotherPage() async throws {
            var picture = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            picture.ctrlHeaderArray = [.genShapeObject(
                HwpSynthetic.inlinePictureObject(width: 3000, height: 3000, binItemId: 1)
            )]
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            host.ctrlHeaderArray = [.table(try inner(height: 640))]
            let fragments = try await fragments([[picture, host]], innerMargin: 500)
            expect(fragments.count) == 1
            expect(fragments.first?.nested.count) == 1
            expect(fragments.first?.cells.first?.images.count) == 1
        }

        /// 글 앞에 놓여 행보다 아래로 나간 표가 저작 높이로 남은 행을 없애지 않는다. 그 표 때문에 내용을 아래로 정렬하지
        /// 못한 칸도 그렇다.
        func testFloatingTableDoesNotEndTheRow() async throws {
            var saved = try HwpSynthetic.lineSegParagraph("", segments: [(0, 1000)])
            for (direction, hasSavedLines) in [(Support.Direction.bottom, false), (.bottom, true), (.right, true)] {
                for height in [UInt32(500), 690, 1000] {
                    var floating = HwpSynthetic.placed(
                        try inner(height: height), treatAsChar: false, textWrap: .inFrontOfText
                    )
                    floating.caption = Support.caption(
                        direction, paragraphs: [try HwpSynthetic.textParagraph("캡션")]
                    )
                    var host = Support.host(floating, suffix: "")
                    if hasSavedLines {
                        saved.paraText = host.paraText
                        saved.ctrlHeaderArray = host.ctrlHeaderArray
                        host = saved
                    }
                    for alignment in [CoreHwp.HwpListHeaderVerticalAlignment.top, .center, .bottom] {
                        let fragments = try await fragments([[host]], rowHeight: 100_000, alignment: alignment)
                        expect(fragments.map(\.frame.height).reduce(0, +)).to(
                            beCloseTo(1000, within: 0.5),
                            description: "\(direction) \(hasSavedLines) \(height) \(alignment)"
                        )
                    }
                }
            }
        }

        /// 안쪽 여백을 더하면 단을 조금 넘는 표도 빈 띠를 앞세우지 않는다.
        func testTableAsTallAsAColumnDoesNotFollowAnEmptyStrip() async throws {
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            host.ctrlHeaderArray = [.table(try inner(height: 680))]
            let fragments = try await fragments([[host]], innerMargin: 500)
            expect(fragments.count) == 1
            expect(fragments.first?.nested.count) == 1
        }

        /// 단보다 긴 표도 빈 띠를 앞세우지 않는다. 옆에 빈 칸이 있어도 그렇다.
        func testTableTallerThanAColumnDoesNotFollowAnEmptyStrip() async throws {
            for (treatAsChar, sibling) in [(true, nil), (false, nil), (true, ""), (false, ""), (true, " ")] {
                for saved in [false, true] {
                    var host = saved
                        ? try HwpSynthetic.cachedInlineControlParagraph(segments: [(location: 0, height: 1000)])
                        : HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
                    host.ctrlHeaderArray = [.table(try inner(height: 720, treatAsChar: treatAsChar))]
                    let blank = try sibling.map { [try HwpSynthetic.textParagraph($0)] }
                    let fragments = try await fragments(
                        [[host] + lines(2, "뒤")] + (blank.map { [$0] } ?? []), innerMargin: 141
                    )
                    let name = "\(treatAsChar) \(saved) \(sibling ?? "없음")"
                    expect(fragments.first?.nested.count).to(equal(1), description: name)
                    expect(fragments.count).to(equal(2), description: name)
                    expect(fragments.last?.texts).to(equal(["뒤0", "뒤1"]), description: name)
                }
            }
        }

        /// 단에 꼭 맞는 캡션과 표를 소수점 오차 때문에 넘기거나 떼지 않는다.
        func testCaptionAndTableThatExactlyFitStayTogether() async throws {
            for step in 0 ..< 30 {
                let heights = [2882 + UInt32(step) * 7, 2000 + UInt32(step) * 3, 2882, 2882 + UInt32(step)]
                for property in [UInt32(0), 2] {
                    var table = HwpSynthetic.table(
                        cellWidth: 10000, rowHeights: heights, property: property,
                        cellParagraphs: try lines(4, "행").map { [[$0]] }
                    )
                    let gap = CoreHwp.HWPUNIT16(850 + step)
                    table.caption = Support.caption(
                        .top, paragraphs: [try HwpSynthetic.textParagraph("캡션")], gap: gap
                    )
                    // 앞 문단 한 줄 16pt, 캡션 한 줄 10pt, 위·아래 바깥 여백 1pt씩.
                    let total = heights.reduce(0, +) + 1600 + 1000 + UInt32(gap) + 200
                    let pages = try await Support.pages(
                        [Support.host(HwpSynthetic.placed(
                            table, treatAsChar: false, margins: [0, 0, 100, 100]
                        ), suffix: "")],
                        sectionDef: HwpSynthetic.sectionDef(pageHeight: total + 9920)
                    )
                    let name = "\(step) \(property)"
                    expect(pages.first?.blocks.filter { $0.kind == .table }.count)
                        .to(equal(1), description: name)
                    expect(pages.flatMap(\.blocks).filter { $0.kind == .table }.count)
                        .to(equal(1), description: name)
                }
            }
        }

        /// 폭을 적지 않은 표도 줄에 제 폭을 비워 앞뒤 글과 겹치지 않는다.
        func testTableWithoutAnAuthoredWidthTakesItsRoomOnTheLine() async throws {
            var table = try inner(height: 40)
            table.commonCtrlProperty.width = 0
            table.cellArray[0].header.cellProperty?.width = 0
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "앞글", suffix: "뒷글")
            host.ctrlHeaderArray = [.table(table)]
            let fragment = try await XCTUnwrapAsync(
                await fragments([[host] + lines(1, "다음")]).first
            )
            let box = try XCTUnwrap(fragment.nested.first).boxRect
            let paragraphs = fragment.cells.flatMap(\.paragraphs)
            expect(box.height).to(beCloseTo(58, within: 0.01))
            for line in paragraphs[0].frame.lines
                where line.inlineAnchors.allSatisfy({ $0.ascent == 0 })
            {
                let top = paragraphs[0].rect.minY + line.origin.y
                expect(top + line.boxHeight <= box.minY + 0.01 || top >= box.maxY - 0.01) == true
            }
            expect(paragraphs[1].rect.minY).to(beGreaterThanOrEqualTo(box.maxY - 0.01))
        }

        /// 글자가 그려진 자리 (`rect`와 같은 좌표).
        private static func textRects(_ text: NSAttributedString, in rect: CGRect) -> [CGRect] {
            HwpDrawnTextLayout.lines(
                attributedString: text, origin: rect.origin, lineWidth: rect.width
            ).flatMap { line -> [CGRect] in
                let characters = text.string as NSString
                return (CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []).compactMap { run in
                    let range = CTRunGetStringRange(run)
                    guard !characters.substring(with: NSRange(
                        location: range.location, length: range.length
                    )).contains("\u{FFFC}") else { return nil }
                    let left = CTLineGetOffsetForStringIndex(line.line, range.location, nil)
                    let right = CTLineGetOffsetForStringIndex(
                        line.line, range.location + range.length, nil
                    )
                    return CGRect(
                        x: line.baselineOrigin.x + left, y: line.baselineOrigin.y - 8,
                        width: right - left, height: 9
                    )
                }
            }
        }

        /// 본문과 각주의 줄도 폭을 적지 않은 캡션 표의 자리를 비운다.
        func testUnsizedTableTakesItsRoomInTheBodyAndNotes() async throws {
            for direction in [Support.Direction.top, .bottom, .left, .right] {
                var table = try inner(height: 40)
                table.caption = Support.caption(
                    direction, paragraphs: [try HwpSynthetic.textParagraph("캡션")]
                )
                table.commonCtrlProperty.width = 0
                table.cellArray[0].header.cellProperty?.width = 0
                var host = HwpSynthetic.paragraphWithInlineControl(prefix: "앞글", suffix: "뒷글")
                host.ctrlHeaderArray = [.table(table)]

                let body = try await XCTUnwrapAsync(await Support.pages([host]).first).blocks
                let boxes = body.filter { $0.kind == .table || $0.kind == .textbox }.map(\.frame)
                expect(boxes.count).to(equal(2), description: "\(direction)")
                let texts = body.compactMap { block in
                    HwpBlockContentWalker.plainText(of: block).map { Self.textRects($0, in: block.frame) }
                }.flatMap { $0 }
                expect(texts.count).to(beGreaterThanOrEqualTo(2), description: "\(direction)")
                expect(texts.contains { text in boxes.contains { $0.intersects(text) } })
                    .to(beFalse(), description: "body \(direction)")

                let noted = try Support.noted("본문", note: [host])
                let blocks = try await XCTUnwrapAsync(await Support.pages([noted]).first).blocks
                let note = try XCTUnwrap(blocks.lazy.compactMap { block -> HwpFootnoteBlock? in
                    guard case let .footnote(note) = block.payload else { return nil }
                    return note
                }.first)
                let box = try XCTUnwrap(note.nestedTables.first).boxRect
                let noteTexts = note.paragraphs.flatMap {
                    Self.textRects($0.attributedString, in: $0.rect)
                }
                expect(noteTexts.count).to(beGreaterThanOrEqualTo(2), description: "\(direction)")
                expect(noteTexts.contains(where: box.intersects))
                    .to(beFalse(), description: "note \(direction)")
            }
        }

        /// 문단이 없는 캡션은 그리지 않으므로, 폭을 적지 않은 표의 줄도 캡션이 없는 표와 같다.
        func testEmptyCaptionDoesNotChangeTheLineOfAnUnsizedTable() async throws {
            var frames: [[CGRect]] = []
            for caption in [nil, Support.caption(.top, paragraphs: [])] {
                var table = try inner(height: 40)
                table.caption = caption
                table.commonCtrlProperty.width = 0
                table.cellArray[0].header.cellProperty?.width = 0
                var host = HwpSynthetic.paragraphWithInlineControl(prefix: "앞글", suffix: "뒷글")
                host.ctrlHeaderArray = [.table(table)]
                let blocks = try await XCTUnwrapAsync(await Support.pages([host]).first).blocks
                frames.append(blocks.map(\.frame) + blocks.flatMap { block in
                    HwpBlockContentWalker.plainText(of: block)
                        .map { Self.textRects($0, in: block.frame) } ?? []
                })
            }
            expect(frames[1]) == frames[0]
        }

        /// 격자가 없어 그리지 않는 표는 캡션도 그리지 않으므로 줄에 캡션의 자리를 비우지 않는다.
        func testTableWithoutAGridReservesNothingForItsCaption() async throws {
            for (direction, width) in [
                (Support.Direction.top, UInt32(0)), (.left, 0), (.right, 0), (.left, 5000), (.right, 5000),
            ] {
                var frames: [[CGRect]] = []
                for caption in [nil, Support.caption(direction)] {
                    var table = try inner(height: 40)
                    table.caption = caption
                    table.commonCtrlProperty.width = width
                    table.commonCtrlProperty.marginArray = [0, 0, 500, 500]
                    table.tableProperty.columnCount = 0
                    var host = HwpSynthetic.paragraphWithInlineControl(prefix: "앞글", suffix: "뒷글")
                    host.ctrlHeaderArray = [.table(table)]
                    let blocks = try await XCTUnwrapAsync(await Support.pages([host]).first).blocks
                    frames.append(blocks.flatMap { block in
                        HwpBlockContentWalker.plainText(of: block)
                            .map { Self.textRects($0, in: block.frame) } ?? []
                    })
                }
                expect(frames[0]).toNot(beEmpty())
                expect(frames[1]).to(equal(frames[0]), description: "\(direction) \(width)")
            }
        }

        /// 문단에 제 글자가 없는 표는 줄에 자리가 없으므로 문단 아래에 쌓는다.
        func testTableWithoutItsCharacterIsStackedBelowTheParagraph() async throws {
            var host = try HwpSynthetic.textParagraph("글자 없음")
            host.ctrlHeaderArray = [.table(try inner(height: 40))]
            let fragment = try await XCTUnwrapAsync(
                await fragments([[host] + lines(1, "다음")]).first
            )
            let box = try XCTUnwrap(fragment.nested.first).boxRect
            let paragraphs = fragment.cells.flatMap(\.paragraphs)
            expect(box.minY).to(beGreaterThanOrEqualTo(10))
            expect(paragraphs[1].rect.minY).to(beGreaterThanOrEqualTo(box.maxY - 0.01))
        }

        /// 제 칸이 없는 행이 있는 표는 우리 높이가 한글보다 커도 저장된 줄에 놓는다 — 줄이 이미 자리를 비웠다.
        func testTableWithMergedAwayRowsStaysOnItsSavedLine() async throws {
            var table = HwpSynthetic.table(
                cellWidth: 5000, rowHeights: Array(repeating: 2000, count: 6),
                cellParagraphs: try lines(6, "행").map { [[$0]] }
            )
            table.tableProperty.topInnerMargin = 141
            table.tableProperty.bottomInnerMargin = 141
            table.cellArray = [table.cellArray[0]]
            table.cellArray[0].header.cellProperty?.rowSpan = 6
            table.caption = Support.caption(
                .bottom, paragraphs: [try HwpSynthetic.textParagraph("캡션")], gap: 850
            )
            var host = try HwpSynthetic.cachedInlineControlParagraph(
                segments: [(location: 0, height: 3850)]
            )
            host.ctrlHeaderArray = [.table(HwpSynthetic.placed(table))]
            let fragment = try await XCTUnwrapAsync(await fragments([[host]]).first)
            let box = try XCTUnwrap(fragment.nested.first).boxRect
            // 저장된 줄 38.5pt보다 크지만 줄과 표를 따로 세지 않는다.
            expect(box.height).to(beGreaterThan(44.5))
            expect(fragment.frame.height).to(beCloseTo(box.height, within: 0.01))
        }
    }

    extension HwpNestedCaptionPlacementTests {
        /// 표를 감싼 링크는 그 표의 캡션에서만 열린다. 문단 번호가 같은 다른 문단의 표에는 번지지 않는다.
        func testWrapperLinkDoesNotReachATableInAnotherParagraph() async throws {
            func host(_ first: CoreHwp.HwpCtrlId, _ codes: [CoreHwp.HwpChar]) throws
                -> CoreHwp.HwpParagraph
            {
                var host = try HwpSynthetic.textParagraph("")
                host.paraText?.charArray = codes
                host.ctrlHeaderArray = [first, .table(try inner(height: 40))]
                return host
            }
            let marker = CoreHwp.HwpChar(type: .extended, value: 11)
            var link = CoreHwp.HwpHyperlink()
            link.url = "https://example.com/table"
            let hosts = [
                try host(.hyperLink(link), [
                    .init(type: .extended, value: 3), marker, .init(type: .inline, value: 4),
                ]),
                try host(HwpSynthetic.bookmarkControl("표"), [.init(type: .extended, value: 22), marker]),
            ]
            expect(Set(hosts.map(\.paraHeader.paraId)).count) == 1
            let table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: [1000], cellParagraphs: [[hosts]]
            )
            let page = try await XCTUnwrapAsync(await Support.pages(
                [Support.host(HwpSynthetic.placed(table, treatAsChar: false))]
            ).first { $0.blocks.contains { $0.kind == .table } })
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
            guard case let .table(frame) = block.payload else { return fail("표가 없다") }
            let nested = frame.rows.flatMap(\.cells).flatMap(\.nestedTables)
            expect(nested.map(\.wrapperURL)) == ["https://example.com/table", nil]
            // 링크가 없는 표도 제 컨트롤의 서수를 지닌다.
            expect(nested.map(\.controlIndex)) == [1, 1]
            var captions: [HwpCellTextbox] = []
            HwpBlockContentWalker.walkTable(
                frame, origin: .zero, onParagraphText: { _, _, _ in }, onCellTextbox: { textbox, _ in
                    captions.append(textbox)
                }
            )
            expect(captions.map(\.controlIndex)) == [1, 1]
            let opened = try nested.map { nested -> String? in
                let rect = try XCTUnwrap(nested.caption).rect
                    .offsetBy(dx: block.frame.minX, dy: block.frame.minY)
                let hit = HwpHitTester().hit(page: page, point: CGPoint(x: rect.midX, y: rect.midY))
                guard case let .hyperlink(url, _) = hit else { return nil }
                return url
            }
            expect(opened) == ["https://example.com/table", nil]
            let painted = HwpPaintListBuilder(fontResolver: .testDeterministic)
                .build(for: page).commands.compactMap { command -> String? in
                    guard case let .hyperlink(_, url) = command else { return nil }
                    return url
                }
            expect(painted.allSatisfy { $0 == "https://example.com/table" }) == true
        }

        private func XCTUnwrapAsync<T>(_ value: @autoclosure () async throws -> T?) async throws -> T {
            let value = try await value()
            return try XCTUnwrap(value)
        }
    }

    extension HwpNestedCaptionPlacementTests {
        /// 폭을 적지 않은 표의 캡션이 그 칸에 든 표의 것뿐이어도 본문과 각주의 줄은 자리를 비운다.
        func testUnsizedTableAroundACaptionedTableTakesItsRoom() async throws {
            for isCaptioned in [true, false] {
                var nested = try inner(height: 40)
                nested.caption = isCaptioned ? nested.caption : nil
                var table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 8000, rowHeights: [6000], cellParagraphs: [[[Support.host(nested, suffix: "")]]]
                ))
                table.commonCtrlProperty.width = 0
                table.cellArray[0].header.cellProperty?.width = 0
                var host = HwpSynthetic.paragraphWithInlineControl(prefix: "앞글", suffix: "뒷글")
                host.ctrlHeaderArray = [.table(table)]

                let body = try await XCTUnwrapAsync(await Support.pages([host]).first).blocks
                let box = try XCTUnwrap(body.first { $0.kind == .table }).frame
                let texts = body.compactMap { block in
                    HwpBlockContentWalker.plainText(of: block).map { Self.textRects($0, in: block.frame) }
                }.flatMap { $0 }
                expect(texts.count).to(beGreaterThanOrEqualTo(2))
                // 캡션이 없는 표는 종전대로 자리를 비우지 않는다.
                expect(texts.contains(where: box.intersects)) == !isCaptioned

                let noted = try Support.noted("본문", note: [host])
                let blocks = try await XCTUnwrapAsync(await Support.pages([noted]).first).blocks
                let note = try XCTUnwrap(blocks.lazy.compactMap { block -> HwpFootnoteBlock? in
                    guard case let .footnote(note) = block.payload else { return nil }
                    return note
                }.first)
                let noteBox = try XCTUnwrap(note.nestedTables.first).boxRect
                let noteTexts = note.paragraphs.flatMap { Self.textRects($0.attributedString, in: $0.rect) }
                expect(noteTexts.count).to(beGreaterThanOrEqualTo(2))
                expect(noteTexts.contains(where: noteBox.intersects)) == !isCaptioned
            }
        }
    }
#endif
