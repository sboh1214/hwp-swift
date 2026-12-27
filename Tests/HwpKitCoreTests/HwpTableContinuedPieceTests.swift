import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽보다 큰 행을 제자리에서 잘라 이은 칸(`HwpTableCellForcedCut`)을 다시 자를 때, 쪽을 비우는 띠 조각을 남기거나 내용을
    /// 조각 밖에 두지 않는다 (PR 리뷰).
    final class HwpTableContinuedPieceTests: XCTestCase {
        /// 단보다 큰 그림이나 엇갈린 줄을 피하려고 이어진 조각을 한 줄도 안 되는 띠로 끝내지 않는다.
        func testLinesBesideALargePictureDoNotLeaveStrips() async throws {
            for (margin, height) in [(0, 420), (1, 190), (1, 420), (3, 420), (5, 190), (5, 420)] {
                let table = try Self.table(rows: [20], margin: margin, columns: [
                    Self.lines("가", 10) + [Self.object("그림", Self.picture(height: height))],
                    (0 ..< 8).map { try Self.text("나\($0)", spaced: true) },
                ])
                let heights = try await Self.pieces(table).map(\.cellFrame.height)
                expect(heights.dropLast().min() ?? 0).to(
                    beGreaterThanOrEqualTo(15.5), description: "여백 \(margin)pt, 그림 \(height)pt: \(heights)"
                )
            }
        }

        /// 글 옆에 걸쳐 놓인 도형의 나머지는 문단보다 앞에 놓인 내용이 아니다 — 앞에 놓인 것으로 치면 맨 위 문단을 다시 넘겨 빈
        /// 조각을 남긴다.
        func testAShapeHangingBesideTheFirstLineLeavesNoBlankPiece() async throws {
            for (height, offset) in [(16, 8), (24, 4), (40, 0)] {
                let shape = HwpSynthetic.floatingShapeObject(
                    width: 1000, height: UInt32(height * 100), verticalOffset: Int32(offset * 100),
                    textWrap: .square
                )
                let table = try Self.table(rows: [20], margin: 10, columns: [
                    Self.lines("가", 11) + [
                        Self.object("도형", shape), Self.object("그림", Self.picture(height: 420)),
                    ],
                ])
                let pieces = try await Self.pieces(table)
                expect(pieces.map(\.cellFrame.height).dropLast().min() ?? 0).to(
                    beGreaterThan(100), description: "도형 \(height)pt, \(offset)pt 아래"
                )
            }
        }

        /// 행 경계에서 끝나는 짧은 조각에 안 들어가는 첫 줄은, 단에 들어가면 통째로 다음 조각에 온다 — 개체와 그 줄의 글이 갈리지
        /// 않고 어느 것도 조각 밖에 그려지지 않는다.
        func testTheFirstLineOfAShortRowRemainderMovesWhole() async throws {
            let contents: [(String, () throws -> CoreHwp.HwpParagraph)] = [
                ("도형", { try Self.object("큰", HwpSynthetic.inlineShapeObject(width: 1000, height: 12000)) }),
                ("글상자", {
                    try Self.object("큰", HwpSynthetic.inlineTextboxObject(
                        width: 1000, height: 12000, text: "속"
                    ))
                }),
                ("글 없는 도형", {
                    try Self.object("", HwpSynthetic.inlineShapeObject(width: 1000, height: 12000))
                }),
                ("큰 글", { try Self.text("큰 글 여러 줄 큰 글 여러 줄", size: 1) }),
            ]
            for over in [3, 6, 9, 15, 25] {
                for (label, content) in contents {
                    let label = "\(label), 나머지 \(over)pt"
                    let table = try Self.table(rows: [201 + over, 150], margin: 0, columns: [
                        [Self.object("그림", Self.picture(height: 500))],
                        Self.lines("줄", 12) + [content()] + Self.lines("뒤", 2),
                    ])
                    let pieces = try await Self.pieces(table, column: 1)
                    let holders = pieces.filter { !$0.shapes.isEmpty || !$0.textboxes.isEmpty }
                    for piece in holders {
                        let bottom = (piece.shapes.map(\.rect) + piece.textboxes.map(\.rect)).map(\.maxY).max()
                        expect(bottom ?? 0)
                            .to(beLessThanOrEqualTo(piece.cellFrame.maxY + 0.5), description: label)
                    }
                    let written = pieces.filter { $0.paragraphs.contains { $0.attributedString.string.contains("큰") } }
                    expect(holders.count).to(equal(label.hasPrefix("큰 글") ? 0 : 1), description: label)
                    if label.hasPrefix("도형") || label.hasPrefix("글상자") {
                        expect(written.map(\.cellFrame)).to(equal(holders.map(\.cellFrame)), description: label)
                    }
                    for piece in written {
                        for paragraph in piece.paragraphs {
                            expect(paragraph.rect.minY)
                                .to(beGreaterThanOrEqualTo(piece.cellFrame.minY - 0.5), description: label)
                        }
                    }
                    let text = pieces.flatMap(\.paragraphs).map(\.attributedString.string).joined()
                    expect(text.components(separatedBy: "뒤").count).to(equal(3), description: label)
                }
            }
        }

        // MARK: 도우미

        /// 첫 행부터 끝 행까지 덮는 칸들과, 행마다 한 줄이 든 마지막 열로 된 '셀 단위로 나눔' 표
        private static func table(
            rows: [Int], margin: Int, columns: [[CoreHwp.HwpParagraph]]
        ) throws -> CoreHwp.HwpTable {
            let width: CoreHwp.HWPUNIT = 8000
            var table = try HwpSynthetic.table(
                cellWidth: width, rowHeights: rows.map { UInt32($0 * 100) }, property: 1,
                cellParagraphs: rows.indices.map { [[try text("행\($0)")]] }
            )
            for index in table.cellArray.indices {
                table.cellArray[index].header.cellProperty?.columnAddress = UInt16(columns.count)
            }
            table.cellArray.insert(contentsOf: columns.enumerated().map { column, paragraphs in
                var cell = HwpSynthetic.tableCell(
                    row: 0, column: column, width: width,
                    height: UInt32(rows.reduce(0, +) * 100), paragraphs: paragraphs
                )
                cell.header.cellProperty?.rowSpan = UInt16(rows.count)
                return cell
            }, at: 0)
            for index in table.cellArray.indices {
                table.cellArray[index].header.cellPropertyInfo.appliesInnerMargin = true
                table.cellArray[index].header.cellProperty?.marginArray = [
                    0, 0, CoreHwp.HWPUNIT16(margin * 100), CoreHwp.HWPUNIT16(margin * 100),
                ]
            }
            table.tableProperty.columnCount = UInt16(columns.count + 1)
            table.commonCtrlProperty.width = width * UInt32(columns.count + 1)
            return HwpSynthetic.placed(table, treatAsChar: false, textWrap: .topAndBottom)
        }

        /// 본문 높이가 200.8pt인 쪽들에 놓인 표에서, `column`번째 열의 칸 조각들
        private static func pieces(
            _ table: CoreHwp.HwpTable, column: Int = 0
        ) async throws -> [HwpTableCellFrame] {
            var host = try HwpSynthetic.textParagraph("앵커")
            host.ctrlHeaderArray = [.table(table)]
            let paginator = HwpPaginator(
                sections: [HwpSynthetic.section(
                    firstParagraphControls: [.section(HwpSynthetic.sectionDef(pageHeight: 30000))],
                    bodyParagraphs: [host]
                )],
                index: try index(), fontResolver: .testDeterministic
            )
            var pages: [HwpPage] = []
            while pages.count < 20, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages.flatMap { TablePageBreakSupport.tables(on: $0) }
                .flatMap { $0.table.rows.flatMap(\.cells) }
                .filter { $0.column == column }
        }

        /// 글자 모양 0은 10pt, 1은 40pt. 문단 모양 1은 문단 위 간격이 8pt다.
        private static func index() throws -> HwpIndex {
            func shape(before: CGFloat) -> CoreHwp.HwpParaShape {
                LineBoxFixtures.paraShape(
                    rule: .init(kind: .percent, value: 160), spacing: .init(before: before)
                )
            }
            return HwpIndex(
                charShapes: [
                    0: try HwpNumberingHeadingRenderTests.charShape(baseSize: 1000),
                    1: try HwpNumberingHeadingRenderTests.charShape(baseSize: 4000),
                ],
                paraShapes: [0: shape(before: 0), 1: shape(before: 8)],
                borderFills: [:], tabDefs: [:], styles: [:], bullets: [:], numberings: [:],
                binData: [:], faceNamesKorean: [:], faceNamesEnglish: [:], faceNamesChinese: [:],
                faceNamesJapanese: [:], faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
        }

        private static func text(
            _ text: String, size: UInt32 = 0, spaced: Bool = false
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.styledParagraph(text, paraShapeId: spaced ? 1 : 0)
            var shape = CoreHwp.HwpParaCharShape()
            shape.startingIndex = [0]
            shape.shapeId = [size]
            paragraph.paraCharShape = shape
            return paragraph
        }

        private static func lines(_ prefix: String, _ count: Int) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try text("\(prefix)\($0)") }
        }

        /// `object` 뒤에 `text`가 이어지는 문단
        private static func object(
            _ text: String, _ object: CoreHwp.HwpGenShapeObject
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = try self.text("")
            paragraph.paraText = CoreHwp.HwpParaText()
            paragraph.paraText?.charArray = [CoreHwp.HwpChar(type: .extended, value: 11)]
                + text.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
            paragraph.ctrlHeaderArray = [.genShapeObject(object)]
            return paragraph
        }

        private static func picture(height: Int) -> CoreHwp.HwpGenShapeObject {
            HwpSynthetic.inlinePictureObject(width: 1000, height: UInt32(height * 100), binItemId: 1)
        }
    }
#endif
