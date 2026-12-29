import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 각주의 자리 밖으로 나간 표와 캡션을 눌러도 그 밑에 깔린 본문의 표에 캐럿이 서지 않는다.
    final class HwpFootnoteCaptionHitTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 각주에 든 표들과 그 원점, 각주와 본문의 표의 자리.
        private struct Placed {
            let nested: [HwpNestedTableFrame]
            let origin: CGPoint
            let note: CGRect
            let body: CGRect
        }

        /// 본문 폭보다 넓은 한 칸짜리 떠 있는 표.
        private func floating(
            _ wrap: CoreHwp.HwpCommonCtrlTextWrap, height: UInt32, text: String,
            caption: CoreHwp.HwpCaption? = nil
        ) throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.table(
                cellWidth: 60000, rowHeights: [height],
                cellParagraphs: [[[try HwpSynthetic.textParagraph(text)]]]
            )
            table.caption = caption
            return HwpSynthetic.placed(table, treatAsChar: false, textWrap: wrap)
        }

        /// 넓은 표를 각주 밑에 깐 본문에 `note`를 각주로 단다. `front`는 각주 위에 놓을 본문의 표다.
        private func lay(
            _ note: CoreHwp.HwpParagraph, front: CoreHwp.HwpTable? = nil,
            index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) async throws -> EditorFixture.Laid {
            var body = try floating(.behindText, height: 15000, text: String(repeating: "본문", count: 400))
            body.commonCtrlProperty.verticalOffset = 58000
            return try await EditorFixture.lay(
                sections: [Support.section([
                    Support.host(body, suffix: ""), try Support.noted("본문", note: [note]),
                ] + (front.map { [Support.host($0, suffix: "")] } ?? []))],
                index: index
            )
        }

        /// `isNested`면 바깥 표의 칸에 든 표들을 찾는다.
        private func tables(in laid: EditorFixture.Laid, isNested: Bool = false) throws -> Placed {
            let blocks = laid.document.pages[0].blocks
            let body = try XCTUnwrap(blocks.first { $0.kind == .table }).frame
            let block = try XCTUnwrap(blocks.first { $0.kind == .footnote })
            var nested: [HwpNestedTableFrame] = []
            if case let .footnote(note) = block.payload {
                nested = note.nestedTables
            }
            var origin = block.frame.origin
            if isNested {
                let outer = try XCTUnwrap(nested.first)
                nested = outer.table.rows[0].cells[0].nestedTables
                origin.x += outer.rect.minX
                origin.y += outer.rect.minY
            }
            return Placed(nested: nested, origin: origin, note: block.frame, body: body)
        }

        /// 캡션의 빈 자리로 비치는 칸. 한 칸에 든 두 표와 각주에 나란히 든 두 표다.
        func testCellSeenThroughACaptionIsNotEditable() async throws {
            func tables(_ wrap: CoreHwp.HwpCommonCtrlTextWrap) throws -> [CoreHwp.HwpParagraph] {
                [
                    Support.host(try floating(
                        .behindText, height: 9000, text: String(repeating: "밑글", count: 200)
                    ), suffix: ""),
                    Support.host(try floating(wrap, height: 2000, text: "칸", caption: Support.caption(
                        .top, paragraphs: [HwpSynthetic.textParagraph("위")], gap: 2000
                    )), suffix: ""),
                ]
            }
            // 칸 안에서는 글 앞·뒤로 놓인 표끼리 겹치지 않는다.
            let outer = Support.host(HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 60000, rowHeights: [12000], cellParagraphs: [[try tables(.topAndBottom)]]
            ), treatAsChar: false), suffix: "")
            let floats = try tables(.inFrontOfText)
            for (name, note) in [
                ("cell", outer), ("note", Support.joined(floats)), ("reversed", Support.joined(floats.reversed())),
            ] {
                let laid = try await lay(note)
                let placed = try self.tables(in: laid, isNested: name == "cell")
                let caption = try XCTUnwrap(placed.nested.compactMap(\.caption).first).rect
                    .offsetBy(dx: placed.origin.x, dy: placed.origin.y)
                let text = try XCTUnwrap(placed.nested.first { $0.caption == nil }).rect
                    .offsetBy(dx: placed.origin.x, dy: placed.origin.y)
                expect(placed.body.contains(caption)).to(beTrue(), description: "\(name) \(caption) \(placed.body)")
                // 캡션은 각주의 오른쪽 끝을 넘고, 그 빈 자리로 밑의 칸이 비친다.
                let points = stride(from: caption.minY + 1, to: caption.maxY, by: 2).map {
                    CGPoint(x: placed.note.maxX + 40, y: $0)
                }.filter { caption.contains($0) && text.contains($0) }
                expect(points.count).to(beGreaterThanOrEqualTo(5), description: "\(name) \(caption) \(text)")
                let carets = points.compactMap { laid.locator.caret(at: $0, pageIndex: 0) }
                expect(carets).to(beEmpty(), description: name)
            }
        }

        /// 본문에 놓인 캡션의 빈 자리로 비치거나 그 캡션 위에 놓인, 각주 밖으로 나간 칸의 글.
        func testNoteTextOverOrUnderABodyCaptionIsNotEditable() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText, .behindText] {
                var table = try floating(wrap, height: 1000, text: "앞", caption: Support.caption(
                    .top, paragraphs: (0 ..< 8).map { _ in try HwpSynthetic.textParagraph("위") }, gap: 0
                ))
                table.commonCtrlProperty.verticalOffset = 60000
                let note = try floating(.topAndBottom, height: 9000, text: String(repeating: "밑글", count: 200))
                let laid = try await lay(Support.host(note, suffix: ""), front: table)
                let placed = try tables(in: laid)
                let caption = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .textbox }).frame
                let cell = try XCTUnwrap(placed.nested.first).rect
                    .offsetBy(dx: placed.origin.x, dy: placed.origin.y)
                expect(placed.body.contains(cell)).to(beTrue(), description: "\(cell) \(placed.body)")
                func caret(atY y: CGFloat) -> HwpEditorCaret? {
                    laid.locator.caret(at: CGPoint(x: placed.note.maxX + 40, y: y), pageIndex: 0)
                }
                let ys = Array(stride(from: cell.minY + 1, to: min(cell.maxY, caption.maxY), by: 2))
                expect(ys.count).to(beGreaterThanOrEqualTo(5), description: "\(caption) \(cell)")
                expect(ys.compactMap(caret)).to(beEmpty(), description: "\(wrap)")
                // 칸 위에서는 본문의 표가 비친다.
                expect(caption.minY) < cell.minY - 2
                expect(caret(atY: cell.minY - 2) == nil).to(beFalse(), description: "\(wrap)")
            }
        }

        /// 칸 밖으로 옮겨져 제 표의 캡션 자리에 그려진 글자.
        func testRaisedGlyphOverItsCaptionIsNotEditable() async throws {
            let table = try floating(
                .inFrontOfText, height: 2000, text: String(repeating: "칸", count: 58), caption: Support.caption(
                    .top, paragraphs: [HwpSynthetic.textParagraph("위")], gap: 0
                )
            )
            for raise in [Int8(-100), 0] {
                let laid = try await lay(
                    Support.host(table, suffix: ""), index: HwpCaptionGlyphHitTests.index(position: raise)
                )
                let placed = try tables(in: laid)
                let caption = try XCTUnwrap(placed.nested.compactMap(\.caption).first).rect
                    .offsetBy(dx: placed.origin.x, dy: placed.origin.y)
                expect(placed.body.contains(caption)).to(beTrue(), description: "\(caption) \(placed.body)")
                let point = CGPoint(x: placed.note.maxX + 40, y: caption.maxY - 3)
                // 글자가 없으면 캡션의 빈 자리로 본문의 표가 비친다.
                expect(laid.locator.caret(at: point, pageIndex: 0) == nil)
                    .to(equal(raise != 0), description: "\(raise)")
            }
        }
    }
#endif
