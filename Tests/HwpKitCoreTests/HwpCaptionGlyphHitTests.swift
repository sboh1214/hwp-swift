import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 글과 캡션이 겹친 자리를 눌렀을 때, 글자가 실제로 칠한 자리만 글자로 본다.
    final class HwpCaptionGlyphHitTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private let text = String(repeating: "본문", count: 200)

        private func lay(
            _ paragraphs: [CoreHwp.HwpParagraph], index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) async throws -> (laid: EditorFixture.Laid, page: HwpPage) {
            let laid = try await EditorFixture.lay(
                sections: [Support.section(paragraphs)], index: index
            )
            return (laid, try XCTUnwrap(laid.document.pages.first))
        }

        /// 첫 캡션과 그 자리 (쪽 좌표).
        static func caption(on page: HwpPage) throws -> (textbox: HwpTextboxFrame, rect: CGRect) {
            func caption(in table: HwpTableFrame, at origin: CGPoint) -> (HwpTextboxFrame, CGRect)? {
                table.rows.flatMap(\.cells).flatMap(\.nestedTables).lazy.compactMap { nested in
                    nested.caption.map { ($0.textbox, $0.rect.offsetBy(dx: origin.x, dy: origin.y)) }
                        ?? caption(in: nested.table, at: CGPoint(
                            x: origin.x + nested.rect.minX, y: origin.y + nested.rect.minY
                        ))
                }.first
            }
            return try XCTUnwrap(page.blocks.lazy.compactMap { block in
                switch block.payload {
                case let .textbox(textbox): (textbox, block.frame)
                case let .table(table): caption(in: table, at: block.frame.origin)
                default: nil
                }
            }.first)
        }

        private static func opensLink(_ point: CGPoint, on page: HwpPage) -> Bool {
            guard case .hyperlink = HwpHitTester().hit(page: page, point: point) else { return false }
            return true
        }

        /// 폭을 적지 않은 옆 캡션은 폭 1pt로 나뉘어 글자가 캡션 밖으로 나간다. 그 글자도 아래의 링크를 가린다 —
        /// 장평으로 넓힌 글자도 그렇다.
        func testGlyphWiderThanItsCaptionCoversTheTextUnderIt() async throws {
            for (direction, scale, points) in [
                (Support.Direction.left, UInt8(100), [(CGFloat(5), true), (14, false)]),
                (.right, 100, [(5, true), (14, false)]),
                (.left, 250, [(5, true), (18, true)]), (.right, 250, [(5, true), (20, true), (30, false)]),
            ] {
                var table = HwpSynthetic.placed(
                    try Support.table(rows: 3, caption: Support.caption(
                        direction, paragraphs: [HwpSynthetic.textParagraph("가나다")], width: 0, gap: 2000
                    )), treatAsChar: false, textWrap: .inFrontOfText
                )
                table.commonCtrlProperty.horizontalOffset = 3000
                let (laid, page) = try await lay([
                    Support.host(table, suffix: ""), Support.linked(link: text),
                ], index: Self.index(scaleX: scale))
                let rect = try Self.caption(on: page).rect
                expect(rect.width) == 1
                for (x, isCovered) in points {
                    let point = CGPoint(x: rect.minX + x, y: rect.minY + 24)
                    let name = "\(direction) \(scale) \(x)"
                    expect(Self.opensLink(point, on: page)).to(equal(!isCovered), description: name)
                    expect(laid.locator.caret(at: point, pageIndex: 0) == nil)
                        .to(equal(isCovered), description: name)
                }
            }
        }

        /// 들여 쓴 자리에서 남은 폭보다 넓은 글자도 캡션 밖으로 나간다.
        func testIndentedGlyphWiderThanItsLineCoversTheTextUnderIt() async throws {
            for (margin, points) in [
                (Int32(19), [(CGFloat(10), false), (22, true), (27, true), (34, false)]),
                (40, [(22, false), (42, true), (47, true), (54, false)]),
            ] {
                let shape = CoreHwp.HwpParaShape(
                    property1: 0, marginLeft: margin * 200, tabDefId: 0, lineSpacing2: 160
                )
                var paragraph = try HwpSynthetic.columnCacheParagraph(
                    "가나다", segments: [], paraShapeId: 1
                )
                paragraph.ctrlHeaderArray = nil
                let table = HwpSynthetic.placed(
                    try Support.table(rows: 3, caption: Support.caption(
                        .left, paragraphs: [paragraph], width: 2000, gap: 6000
                    )), treatAsChar: false, textWrap: .inFrontOfText
                )
                let (laid, page) = try await lay([
                    Support.host(table, suffix: ""), Support.linked(link: text),
                ], index: HwpNumberingHeadingRenderTests.index(paraShape: shape))
                let rect = try Self.caption(on: page).rect
                expect(rect.width) == 20
                for (x, isCovered) in points {
                    let point = CGPoint(x: rect.minX + x, y: rect.minY + 21)
                    let name = "\(margin) \(x)"
                    expect(Self.opensLink(point, on: page)).to(equal(!isCovered), description: name)
                    expect(laid.locator.caret(at: point, pageIndex: 0) == nil)
                        .to(equal(isCovered), description: name)
                }
            }
        }

        /// 캡션의 빈 자리로 비치는 표는, 문단의 빈 자리와 겹쳐도 눌린다.
        func testTableBehindABlankCaptionIsEditable() async throws {
            func floating(
                _ table: CoreHwp.HwpTable, _ wrap: CoreHwp.HwpCommonCtrlTextWrap
            ) -> CoreHwp.HwpParagraph {
                Support.host(HwpSynthetic.placed(table, treatAsChar: false, textWrap: wrap), suffix: "")
            }
            // 칸 안에서는 글 앞·뒤로 놓인 표끼리 겹치지 않으므로 자리 차지 표를 위에 놓는다.
            for (name, wrap) in [
                ("body", CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText), ("body", .behindText), ("cell", .topAndBottom),
            ] {
                let captioned = floating(try Support.table(caption: Support.caption(
                    .top, paragraphs: [HwpSynthetic.textParagraph("위")], gap: 2000
                )), wrap)
                let under = floating(try Support.table(rows: 4, text: "밑", caption: nil), .behindText)
                // 뒤에 있는 것부터 그린다.
                let body = [under, captioned] + (try (0 ..< 3).map { _ in
                    try HwpSynthetic.textParagraph("글")
                })
                let cell = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 40000, rowHeights: [9000], cellParagraphs: [[body]]
                ), treatAsChar: false))
                let (laid, page) = try await lay(name == "body" ? body : [cell])
                let rect = try Self.caption(on: page).rect
                let point = CGPoint(x: rect.minX + 100, y: rect.minY + 5)
                let caret = laid.locator.caret(at: point, pageIndex: 0)
                let path = caret.flatMap { laid.locator.editPosition(for: $0.position)?.path }
                expect(path?.steps.count).to(equal(name == "body" ? 1 : 2), description: "\(wrap) \(name)")
            }
        }

        /// 저장된 줄보다 우리 줄이 더 많거나 큰 개체가 든 줄이 마지막 줄보다 낮으면 글자가 캡션 아래로 나간다.
        /// 그 글자도 아래의 링크를 가린다.
        func testLinesBelowTheCaptionCoverTheTextUnderThem() async throws {
            let digits = String(repeating: "0123456789", count: 3)
            let saved = try HwpSynthetic.columnCacheParagraph(digits, segments: [
                .init(textIndex: 0, location: 0, height: 900, width: 3000),
                .init(textIndex: 10, location: 900, height: 900, width: 3000),
                .init(textIndex: 20, location: 1800, height: 900, width: 3000),
            ])
            // 셋째 줄부터 가려지면 스무 글자가 남는다.
            for (rows, count) in [(2, 30), (1, 20)] {
                let table = HwpSynthetic.placed(
                    try Support.table(rows: rows, caption: Support.caption(
                        .left, paragraphs: [saved], width: 2000, gap: 2000
                    )), treatAsChar: false, textWrap: .inFrontOfText
                )
                // 링크는 캡션보다 아래까지 이어진다.
                let body = [Support.host(table, suffix: ""), try Support.linked(link: text + text)]
                let cell = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[body]]
                ), treatAsChar: false))
                for paragraphs in [body, [cell]] {
                    let (laid, page) = try await lay(paragraphs)
                    let (textbox, rect) = try Self.caption(on: page)
                    let paragraph = try XCTUnwrap(textbox.paragraphs.first)
                    expect(paragraph.attributedString.length) == count
                    let lines = paragraph.frame.lines
                    expect(lines.count) >= 5
                    // 첫 줄들의 옆에는 링크가 없다.
                    for line in lines where line.origin.y >= 40 {
                        let y = rect.minY + line.origin.y + line.boxHeight / 2
                        for (x, isCovered) in [(rect.minX + 4, true), (rect.maxX + 10, false)] {
                            let point = CGPoint(x: x, y: y)
                            let name = "\(rows) \(paragraphs.count) \(line.origin.y) \(x)"
                            expect(Self.opensLink(point, on: page))
                                .to(equal(!isCovered), description: name)
                            expect(laid.locator.caret(at: point, pageIndex: 0) == nil)
                                .to(equal(isCovered), description: name)
                        }
                    }
                }
            }
        }

        /// 시간을 견주는 단언은 바쁜 기기에서 흔들리므로 `HWP_PERF=1`일 때만 돈다.
        static var measuresTime: Bool {
            ProcessInfo.processInfo.environment["HWP_PERF"] != nil
        }

        /// 누른 칸이 아닌 칸의 글은 조판하지 않는다 — 옆 칸의 긴 글 곁을 눌러도 느려지지 않는다. 그 칸의 글 뒤에
        /// 그림이 있어도 같다.
        func testHitBesideALongCellDoesNotLayItOut() async throws {
            var picture = HwpSynthetic.inlinePictureObject(width: 3000, height: 1000, binItemId: 1)
            picture.commonCtrlProperty.propertyInfo.treatAsChar = false
            picture.commonCtrlProperty.propertyInfo.textWrap = .behindText
            for hasPicture in [false, true] {
                var long = try HwpSynthetic.textParagraph(String(repeating: "긴 글 ", count: 250))
                if hasPicture {
                    long.paraText?.charArray.insert(.init(type: .extended, value: 11), at: 0)
                    long.ctrlHeaderArray = [.genShapeObject(picture)]
                }
                let table = HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 20000, rowHeights: [2000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("앞")], [long]]]
                ), treatAsChar: false)
                let (laid, page) = try await lay([Support.host(table)])
                let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
                guard case let .table(drawn) = block.payload else { return fail("no table") }
                expect(drawn.rows[0].cells[1].images.count) == (hasPicture ? 1 : 0)
                func click(at x: CGFloat) -> CGPoint {
                    let point = CGPoint(x: block.frame.minX + x, y: block.frame.minY + 5)
                    expect(laid.locator.caret(at: point, pageIndex: 0)).toNot(beNil())
                    return point
                }
                expect(laid.locator.geometry.lineCache.count).to(equal(0), description: "\(hasPicture)")
                _ = click(at: 199)
                expect(laid.locator.geometry.lineCache.count).to(equal(1), description: "\(hasPicture)")
                guard Self.measuresTime else { continue }
                func time(at x: CGFloat) -> Duration {
                    let point = click(at: x)
                    // 다른 일로 바쁜 컴퓨터에서 한 번 튀는 값은 버린다.
                    return (0 ..< 10).map { _ in
                        ContinuousClock().measure {
                            for _ in 0 ..< 10 {
                                _ = laid.locator.caret(at: point, pageIndex: 0)
                            }
                        }
                    }.min() ?? .zero
                }
                // 칸의 글까지 조판하면 120배가 걸린다.
                expect(time(at: 199)).to(beLessThan(time(at: 100) * 20), description: "\(hasPicture)")
            }
        }

        /// 캡션 링크의 줄 사이는 눌리는 자리지만 칠하지 않았으므로, 비치는 글자에 캐럿이 선다.
        func testCaretEntersTheTextUnderTheGapOfACaptionLink() async throws {
            var link = try Support.linked(link: "가나다라마바사")
            link.paraText?.charArray.append(contentsOf: "\n끝".utf16.map { .init(type: .char, value: $0) })
            link.paraHeader = try HwpSynthetic.outlineParaHeader(paraShapeId: 1, paraStyleId: 0)
            let table = HwpSynthetic.placed(
                try Support.table(rows: 3, caption: Support.caption(.top, paragraphs: [link])),
                treatAsChar: false, textWrap: .inFrontOfText
            )
            // 캡션의 줄만 벌어지고 본문의 줄은 촘촘하다.
            func shape(lineSpacing: Int32) -> CoreHwp.HwpParaShape {
                CoreHwp.HwpParaShape(
                    property1: 0, marginLeft: 0, lineSpacing: lineSpacing, tabDefId: 0,
                    lineSpacing2: UInt32(lineSpacing)
                )
            }
            let (laid, page) = try await lay(
                [Support.host(table, suffix: ""), HwpSynthetic.textParagraph(text)],
                index: HwpSynthetic.outlineIndex(
                    paraShapes: [0: shape(lineSpacing: 100), 1: shape(lineSpacing: 400)]
                )
            )
            let rect = try Self.caption(on: page).rect
            var carets = 0
            for y in stride(from: rect.minY + 14, to: rect.minY + 39, by: 1) {
                let point = CGPoint(x: rect.minX + 20, y: y)
                let shows = page.blocks.contains { block in
                    guard block.kind == .text, let string = block.attributedString else { return false }
                    return HwpHitTester().textPaints(string, in: block.frame, at: point)
                }
                expect(laid.locator.caret(at: point, pageIndex: 0) != nil)
                    .to(equal(shows), description: "\(y - rect.minY)")
                carets += shows ? 1 : 0
            }
            expect(carets) > 5
        }

        /// 캡션에 글자처럼 놓인 그림의 바깥 여백에는 아무것도 없어 아래의 글이 눌린다.
        func testMarginOfAnInlineObjectInACaptionIsBlank() async throws {
            var object = HwpSynthetic.inlinePictureObject(width: 3000, height: 3000, binItemId: 1)
            object.commonCtrlProperty.marginArray = [2000, 2000, 0, 0]
            var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            paragraph.ctrlHeaderArray = [.genShapeObject(object)]
            let table = HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top, paragraphs: [paragraph])),
                treatAsChar: false, textWrap: .inFrontOfText
            )
            let (laid, page) = try await lay([
                Support.host(table, suffix: ""), Support.linked(link: text),
            ])
            let caption = try Self.caption(on: page)
            let image = try XCTUnwrap(caption.textbox.images.first).rect
                .offsetBy(dx: caption.rect.minX, dy: caption.rect.minY)
            expect(image.minX - caption.rect.minX).to(beCloseTo(20, within: 0.01))
            for (x, isCovered) in [
                (image.minX - 10, false), (image.midX, true), (image.maxX + 10, false),
            ] {
                let point = CGPoint(x: x, y: caption.rect.minY + 24)
                expect(Self.opensLink(point, on: page)).to(equal(!isCovered), description: "\(x)")
                expect(laid.locator.caret(at: point, pageIndex: 0) == nil)
                    .to(equal(isCovered), description: "\(x)")
            }
        }

        /// 글자 위치를 올려 문단 밖에 그려진 글자도, 캡션의 빈 자리로 비치거나 캡션 위에 그려지면 눌린다.
        func testRaisedGlyphOverACaptionIsText() async throws {
            var picture = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            picture.ctrlHeaderArray = [.genShapeObject(
                HwpSynthetic.inlinePictureObject(width: 20000, height: 1600, binItemId: 1)
            )]
            for (wrap, content) in [
                (CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText, try HwpSynthetic.textParagraph("위")),
                (.behindText, picture),
            ] {
                let table = HwpSynthetic.placed(
                    try Support.table(caption: Support.caption(.top, paragraphs: [content])),
                    treatAsChar: false, textWrap: wrap
                )
                let body = [Support.host(table, suffix: ""), try HwpSynthetic.textParagraph(text)]
                let cell = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                    cellWidth: 40000, rowHeights: [2000], cellParagraphs: [[body]]
                ), treatAsChar: false))
                // 캡션의 위 끝에서 둘째 문단의 위 끝까지는 본문에서 16pt, 칸에서 6pt다.
                for (name, paragraphs, offset) in [("body", body, CGFloat(8)), ("cell", [cell], 3)] {
                    for (raise, isText) in [(Int8(-100), true), (0, false)] {
                        let (laid, page) = try await lay(paragraphs, index: Self.index(position: raise))
                        let rect = try Self.caption(on: page).rect
                        let point = CGPoint(x: rect.midX, y: rect.minY + offset)
                        expect(rect.contains(point)) == true
                        // 캐럿은 자리가 거기 있는 앞 문단이 아니라 글자를 그린 문단에 선다.
                        let clicked = try Self.clickedText(at: point, in: laid)
                        expect(clicked.map { $0.hasPrefix("본문") } == (isText ? true : nil))
                            .to(beTrue(), description: "\(wrap) \(name) \(raise)")
                    }
                }
            }
        }

        /// 글자 위치를 올린 줄의 글자가 윗줄 자리에 그려져도 캐럿은 그 줄에 선다.
        func testCaretEntersTheLineThatPaintedTheRaisedGlyph() async throws {
            let blank = try (0 ..< 5).map { _ in try HwpSynthetic.textParagraph("") }
            let table = HwpSynthetic.placed(
                try Support.table(caption: Support.caption(.top, paragraphs: blank)),
                treatAsChar: false, textWrap: .inFrontOfText
            )
            for (raise, line) in [(Int8(-100), 1), (0, 0)] {
                let (laid, page) = try await lay(
                    [Support.host(table, suffix: ""), HwpSynthetic.textParagraph(text)],
                    index: Self.index(position: raise)
                )
                let rect = try Self.caption(on: page).rect
                let geometry = laid.locator.geometry
                let units = geometry.units(forPage: 0)
                let ordinal = try XCTUnwrap(units.firstIndex { $0.attributedString.string.hasPrefix("본문") })
                let lines = geometry.drawnLines(pageIndex: 0, unitOrdinal: ordinal)
                // 올린 글자는 제 줄의 위 끝에서 10pt 위까지 그려진다.
                let point = CGPoint(x: rect.midX, y: lines[line].boxTop + (raise == 0 ? 5 : -5))
                expect(rect.contains(point)) == true
                let caret = try XCTUnwrap(laid.locator.caret(at: point, pageIndex: 0))
                let range = lines[line].stringRange
                expect(caret.position.characterOffset - range.location)
                    .to(beGreaterThan(0), description: "\(raise)")
                expect(caret.position.characterOffset).to(
                    beLessThan(range.location + range.length), description: "\(raise)"
                )
            }
        }

        /// 누른 자리에 캐럿이 선 문단의 글.
        static func clickedText(at point: CGPoint, in laid: EditorFixture.Laid) throws -> String? {
            guard let caret = laid.locator.caret(at: point, pageIndex: 0) else { return nil }
            let geometry = laid.locator.geometry
            let ordinal = try XCTUnwrap(geometry.unitOrdinal(of: caret.position))
            return geometry.units(forPage: 0)[ordinal].attributedString.string
        }

        /// 장평과 글자 위치(글자 크기에 대한 백분율, 아래가 양수)를 정한 10pt 글자 모양 하나를 담은 색인.
        static func index(
            scaleX: UInt8 = 100, position: Int8 = 0, size: Int32 = 1000
        ) throws -> HwpIndex {
            try index(shapes: [shape(scaleX: scaleX, position: position, size: size)])
        }

        /// 자리가 곧 번호인 글자 모양들을 담은 색인.
        static func index(shapes: [CoreHwp.HwpCharShape]) -> HwpIndex {
            HwpIndex(
                charShapes: Dictionary(uniqueKeysWithValues: shapes.enumerated().map { (UInt32($0), $1) }),
                paraShapes: [:], borderFills: [:], tabDefs: [:], styles: [:],
                bullets: [:], numberings: [:], binData: [:], faceNamesKorean: [:],
                faceNamesEnglish: [:], faceNamesChinese: [:], faceNamesJapanese: [:],
                faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
        }

        static func shape(
            scaleX: UInt8 = 100, position: Int8 = 0, size: Int32 = 1000
        ) throws -> CoreHwp.HwpCharShape {
            var data = Data(count: 14) // faceId
            for value in [scaleX, 0, 100, UInt8(bitPattern: position)] { // 장평, 자간, 상대 크기, 글자 위치
                data.append(contentsOf: [UInt8](repeating: value, count: 7))
            }
            withUnsafeBytes(of: size.littleEndian) { data.append(contentsOf: $0) }
            data.append(Data(count: 4 + 2 + 16)) // 속성, 그림자 간격, 색
            return try CoreHwp.HwpCharShape.load(data, CoreHwp.HwpVersion(5, 0, 1, 0))
        }
    }
#endif
