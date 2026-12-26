import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸에 든 캡션 있는 표가 다른 개체나 옆 칸의 표와 겹칠 때 그리고 누르는 순서.
    final class HwpCaptionPaintOrderTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private struct Placed {
            let page: HwpPage
            let block: AnyHwpBlock
            let cells: [HwpTableCellFrame]
        }

        private func block(
            _ cells: [[CoreHwp.HwpParagraph]], index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) async throws -> Placed {
            let table = HwpSynthetic.placed(HwpSynthetic.table(
                cellWidth: 15000, rowHeights: [2000], cellParagraphs: [cells]
            ), treatAsChar: false)
            let pages = try await Support.pages(in: [Support.section([Support.host(table)])], index: index)
            let page = try XCTUnwrap(pages.first)
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .table })
            guard case let .table(frame) = block.payload else { throw XCTSkip("no table") }
            return Placed(page: page, block: block, cells: frame.rows[0].cells)
        }

        /// 줄에 놓인 표도 그 줄에 겹쳐 놓인 그림과 z 순서대로 그린다.
        func testTableInALineIsOrderedWithTheObjectsOverIt() async throws {
            for (tableOrder, pictureOrder) in [(Int32(0), Int32(1)), (1, 0)] {
                for direction in [Support.Direction.top, .right] {
                    var captioned = HwpSynthetic.placed(try Support.table(caption: Support.caption(direction)))
                    captioned.commonCtrlProperty.zOrder = tableOrder
                    var picture = HwpSynthetic.floatingShapeObject(width: 5000, height: 3000, verticalOffset: 0)
                    picture.commonCtrlProperty.zOrder = pictureOrder
                    var host = Support.host(captioned, suffix: "")
                    host.paraText?.charArray.append(CoreHwp.HwpChar(type: .extended, value: 11))
                    host.ctrlHeaderArray?.append(.genShapeObject(picture))
                    let cell = try await block([[host]]).cells[0]
                    let layers = HwpBlockContentWalker.cellLayersInPaintOrder(cell).inFrontOfText
                    let name = "\(direction) \(tableOrder) \(layers.count)"
                    expect(layers.count).to(equal(3), description: name)
                    guard let last = layers.last else { continue }
                    var isPicture = false
                    if case .shape = last { isPicture = true }
                    if case .image = last { isPicture = true }
                    expect(isPicture).to(equal(pictureOrder > tableOrder), description: name)
                }
            }
        }

        /// 바깥 표 밖에서 앞 칸의 표를 덮은 뒤 칸의 캡션을 누르면 뒤 칸이 답이다. 그 반대도 나중에 그린 쪽이다.
        func testCaptionOverTheTableOfTheOtherCellBelongsToItsCell() async throws {
            let index = HwpIndex(
                charShapes: [:], paraShapes: [:], borderFills: [7: CoreHwp.HwpBorderFill(
                    fillInfo: [1, 0, 0, 0, 0, 255, 0, 0, 0, 0, 0, 0, 255, 255, 255, 255, 0, 0, 0, 0]
                )], tabDefs: [:], styles: [:], bullets: [:], numberings: [:], binData: [:],
                faceNamesKorean: [:], faceNamesEnglish: [:], faceNamesChinese: [:], faceNamesJapanese: [:],
                faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
            // 표마다 뒤 칸을 다 지나 바깥 표의 오른쪽으로 나간다.
            func floating(
                column: Int, columnCount: Int, height: UInt32, isCaptioned: Bool
            ) throws -> [CoreHwp.HwpParagraph] {
                let width = UInt32(columnCount - column) * 15000 + 5000
                var table = HwpSynthetic.table(
                    cellWidth: width, rowHeights: [height], cellParagraphs: [[[try HwpSynthetic.textParagraph("")]]]
                )
                table.cellArray[0].header.cellProperty?.borderFillId = 7
                if isCaptioned {
                    var picture = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
                    picture.ctrlHeaderArray = [.genShapeObject(
                        HwpSynthetic.inlinePictureObject(width: width, height: 5000, binItemId: 1)
                    )]
                    table.caption = Support.caption(.bottom, paragraphs: [picture], gap: 0)
                }
                return [Support.host(HwpSynthetic.placed(
                    table, treatAsChar: false, textWrap: .inFrontOfText
                ), suffix: "")]
            }
            for (columnCount, captionedColumn) in [(2, 1), (2, 0), (3, 0), (3, 1), (3, 2)] {
                let placed = try await block((0 ..< columnCount).map { column in
                    try floating(
                        column: column, columnCount: columnCount,
                        height: column == captionedColumn ? 3000 : 12000, isCaptioned: column == captionedColumn
                    )
                }, index: index)
                let block = placed.block
                let boxes = placed.cells.compactMap(\.nestedTables.first)
                let caption = try XCTUnwrap(boxes.compactMap(\.caption).first).rect
                let others = boxes.filter { $0.caption == nil }.map(\.rect)
                let point = CGPoint(x: block.frame.maxX + 20, y: block.frame.minY + caption.midY)
                let local = CGPoint(x: point.x - block.frame.minX, y: caption.midY)
                expect(caption.contains(local) && others.allSatisfy { $0.contains(local) })
                    .to(beTrue(), description: "\(caption) \(others) \(block.frame)")
                guard case let .table(_, _, column) = HwpHitTester().hit(page: placed.page, point: point) else {
                    fail("\(columnCount) \(captionedColumn)")
                    continue
                }
                expect(column).to(equal(columnCount - 1), description: "\(columnCount) \(captionedColumn)")
            }
        }

        /// 옆 칸의 빈 자리까지 나간 캡션을 누르면 그 캡션이 든 칸이다. 옆 칸의 글이 나중에 그려진 자리는 옆 칸이다.
        func testCaptionOverABlankPartOfTheNextCellBelongsToItsCell() async throws {
            for (text, expected) in [("", 0), ("옆 칸의 글", 1)] {
                var table = HwpSynthetic.table(
                    cellWidth: 14000, rowHeights: [2000], cellParagraphs: [[[try HwpSynthetic.textParagraph("안")]]]
                )
                table.caption = Support.caption(
                    .right, paragraphs: [try HwpSynthetic.textParagraph("넓은 캡션의 글")], width: 10000, gap: 0
                )
                let placed = try await block([
                    [Support.host(HwpSynthetic.placed(table), suffix: "")], [try HwpSynthetic.textParagraph(text)],
                ])
                let caption = try XCTUnwrap(placed.cells[0].nestedTables.first?.caption).rect
                let boundary = placed.cells[1].cellFrame.minX
                let point = CGPoint(
                    x: placed.block.frame.minX + boundary + 15, y: placed.block.frame.minY + caption.minY + 5
                )
                guard case let .table(_, _, column) = HwpHitTester().hit(page: placed.page, point: point) else {
                    fail(text)
                    continue
                }
                expect(column).to(equal(expected), description: "\(text) \(caption) \(boundary)")
            }
        }
    }
#endif
