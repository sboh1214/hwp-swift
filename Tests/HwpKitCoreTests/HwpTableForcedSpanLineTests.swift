import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 병합 칸을 쪽 끝에서 강제로 가를 때(`HwpTableCellPieces`) 쪽보다 큰 줄의 글과 개체가 실리는 조각 (PR 리뷰).
    final class HwpTableForcedSpanLineTests: XCTestCase {
        private static let pageHeight: CGFloat = 200
        private static let long = "가나다라마바사아자차카타파하"

        /// 쪽보다 큰 개체 옆의 글은 개체의 끝을 따라간다 — 개체가 시작한 조각에 두면 쪽 밖에 그려진다.
        func testTextBesideAnObjectTallerThanThePageFollowsItsBaseline() throws {
            for kind in ObjectKind.allCases {
                for height in [25000, 45000, 70000] as [CoreHwp.HWPUNIT] {
                    for suffix in ["가", Self.long] {
                        for alignment in [.top, .center, .bottom]
                            as [CoreHwp.HwpListHeaderVerticalAlignment]
                        {
                            let label = "\(kind) \(height), 글 \(suffix.count)자, \(alignment)"
                            let pieces = try Self.pieces(
                                span: ["앞"], object: kind.object(height: height), suffix: suffix,
                                alignment: alignment
                            )
                            try HwpTableForcedSplitLineTests.expectLinesInside(
                                pieces, text: "앞\(suffix)뒤", label: label
                            )
                            Self.expectObjectShown(
                                pieces, height: CGFloat(height) / 100, label: label
                            )
                        }
                    }
                }
            }
        }

        /// 위 여백 때문에 절단선 아래에 놓인 줄 안 개체도 절단선과의 거리를 지킨 채 다음 조각에 온다.
        func testObjectsBelowTheCutAreCarried() throws {
            for kind in ObjectKind.allCases {
                for margin in [21000, 32000] as [CoreHwp.HWPUNIT16] {
                    for suffix in ["", "가"] {
                        var object = try kind.object(height: 1000)
                        object.commonCtrlProperty.marginArray = [0, 0, margin, 0]
                        let label = "\(kind), 여백 \(margin), 글 \(suffix.count)자"
                        let pieces = try Self.pieces(span: ["앞"], object: object, suffix: suffix)
                        try HwpTableForcedSplitLineTests.expectLinesInside(
                            pieces, text: "앞\(suffix)뒤", label: label
                        )
                        Self.expectObjectShown(pieces, height: 10, label: label)
                    }
                }
            }
        }

        /// 문단 위 간격이 쪽보다 큰 문단의 첫 줄도 들어가는 조각에 온다.
        func testLinesBelowASpacingTallerThanThePageAreCarried() throws {
            let index = try HwpTablePageEndPieceTests.index(shapes: [
                0: LineBoxFixtures.paraShape(rule: .init(kind: .percent, value: 160)),
                1: LineBoxFixtures.paraShape(
                    rule: .init(kind: .percent, value: 160), spacing: .init(before: 450)
                ),
            ])
            for text in ["가", Self.long] {
                let pieces = try Self.pieces(span: [
                    HwpSynthetic.textParagraph("앞"),
                    HwpSynthetic.styledParagraph(text, paraShapeId: 1),
                    HwpSynthetic.textParagraph("뒤"),
                ], index: index)
                try HwpTableForcedSplitLineTests.expectLinesInside(
                    pieces, text: "앞\(text)뒤", label: "\(text.count)자"
                )
            }
        }

        // MARK: 도우미

        private enum ObjectKind: CaseIterable {
            case picture
            case shape
            case textbox

            func object(height: CoreHwp.HWPUNIT) throws -> CoreHwp.HwpGenShapeObject {
                switch self {
                case .picture:
                    HwpSynthetic.inlinePictureObject(width: 1000, height: height, binItemId: 1)
                case .shape:
                    HwpSynthetic.inlineShapeObject(width: 1000, height: height)
                case .textbox:
                    try HwpSynthetic.inlineTextboxObject(width: 1000, height: height, text: "상")
                }
            }
        }

        /// 개체가 한 번 그려지고 — 그림은 조각마다 나눠 — 저마다 제 조각 안에서 시작한다.
        private static func expectObjectShown(
            _ pieces: [HwpTableCellFrame], height: CGFloat, label: String
        ) {
            var shown: CGFloat = 0
            for piece in pieces {
                let rects = piece.images.map(\.visibleRect) + piece.shapes.map(\.rect)
                    + piece.textboxes.map(\.rect)
                for rect in rects {
                    expect(rect.minY)
                        .to(beGreaterThan(piece.cellFrame.minY - 0.5), description: label)
                    expect(rect.minY).to(beLessThan(piece.cellFrame.maxY), description: label)
                    if height <= pageHeight || !piece.images.isEmpty {
                        expect(rect.maxY)
                            .to(beLessThan(piece.cellFrame.maxY + 0.5), description: label)
                    }
                }
                shown += rects.map(\.height).reduce(0, +)
            }
            expect(shown).to(beCloseTo(height, within: 0.5), description: label)
        }

        private static func pieces(
            span: [String], object: CoreHwp.HwpGenShapeObject, suffix: String,
            alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top
        ) throws -> [HwpTableCellFrame] {
            var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: suffix)
            paragraph.ctrlHeaderArray = [.genShapeObject(object)]
            return try pieces(
                span: span.map(HwpSynthetic.textParagraph)
                    + [paragraph, HwpSynthetic.textParagraph("뒤")],
                alignment: alignment, index: HwpTablePageEndPieceTests.index(lineSpacing: 160)
            )
        }

        /// 첫 열이 네 행을 병합한 표를 쪽마다 강제로 가른, 그 칸의 조각들
        private static func pieces(
            span: [CoreHwp.HwpParagraph],
            alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top, index: HwpIndex
        ) throws -> [HwpTableCellFrame] {
            let heights: [UInt32] = [8000, 20000, 20000, 20000]
            let line = [try HwpSynthetic.textParagraph("줄")]
            var table = HwpSynthetic.table(
                cellWidth: 5000, rowHeights: heights, cellParagraphs: heights.indices.map {
                    [$0 == 0 ? span : line, line]
                }
            )
            table.cellArray[0].header.cellProperty = CoreHwp.HwpTableCellProperty(
                columnAddress: 0, rowAddress: 0, rowSpan: UInt16(heights.count),
                width: 5000, height: heights.reduce(0, +)
            )
            table.cellArray[0].header.propertyInfo.verticalAlignment = alignment
            for row in heights.indices.dropFirst().reversed() {
                table.cellArray.remove(at: row * 2)
            }
            var rows = try HwpTableRows(HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: index
            ).get().rows)
            var pieces: [HwpTableCellFrame] = []
            while !rows.isEmpty, pieces.count < 20 {
                let fill = HwpTableSplitter.forcedPageEndFill(rows: rows, remaining: pageHeight)
                pieces += fill.segment.flatMap(\.cells).filter { $0.column == 0 }
                fill.advance(&rows)
            }
            return pieces
        }
    }
#endif
