import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 첫 문단의 위 간격이 쪽보다 큰 칸을 그 간격 안에서 가를 때 간격에 놓인 표와 글자 없는 줄의 장식이 실리는 조각
    /// (PR 리뷰).
    final class HwpTableForcedCutSpacingTests: XCTestCase {
        /// 겹쳐 그리는 표는 앵커 문단의 위 간격을 두기 전에 놓인다. 앵커가 칸의 맨 위 문단이면 절단선이 그 위로 올라가지
        /// 못하므로 표만 그려진 자리의 조각에 둔다 — 글을 따라 보내면 다음 조각의 상단 위에 그려진다.
        func testOverlayTablesInTheSpacingOfTheFirstParagraphStayWhereTheyAreDrawn() throws {
            for spacing in [250, 450] as [CGFloat] {
                let index = try Self.index(spacing: spacing)
                for (offset, height) in [
                    (0, 3000), (0, 15000), (10000, 3000), (18500, 3000), (21000, 2000),
                ] as [(Int32, UInt32)] {
                    for lead in [[], ["앞"]] {
                        var anchor = try HwpSynthetic.styledParagraph("앵커", paraShapeId: 1)
                        anchor.ctrlHeaderArray = [Self.table(offset: offset, height: height)]
                        let paragraphs = try lead.map(HwpSynthetic.textParagraph)
                            + [anchor, HwpSynthetic.textParagraph("뒤")]
                        for (name, pieces) in try Self.pieces(paragraphs, index: index) {
                            let label = "\(name), 간격 \(spacing), 표 \(offset) \(height), 앞 \(lead)"
                            let places = pieces.flatMap { piece in
                                piece.nestedTables.map { (piece: piece.cellFrame, table: $0.rect) }
                            }
                            expect(places.count).to(equal(1), description: label)
                            for (piece, table) in places {
                                expect(table.minY)
                                    .to(beGreaterThan(piece.minY - 0.01), description: label)
                                expect(table.minY).to(beLessThan(piece.maxY), description: label)
                            }
                            try HwpTableForcedSplitLineTests.expectLinesInside(
                                pieces, text: (lead + ["앵커", "뒤"]).joined(), label: label
                            )
                        }
                    }
                }
            }
        }

        /// 글자가 없어도 빈칸의 음영·밑줄과 탭의 점선은 그려지므로 글처럼 들어가는 조각에 온다.
        func testDecoratedBlanksBelowTheSpacingAreCarried() throws {
            var underlined = Self.plain
            underlined.underlineType = .under
            let yellow = CoreHwp.HwpColor(255, 255, 0)
            let tab = CoreHwp.HwpChar(type: .inline, value: 9)
            let blanks = Array(repeating: CoreHwp.HwpChar(type: .char, value: 32), count: 3)
            for (name, characters, shape) in [
                ("음영", blanks, Self.charShape(shade: yellow)),
                ("밑줄", blanks, Self.charShape(property: underlined)),
                ("점선", [tab], Self.charShape()),
            ] {
                for spacing in [450, 398, 385] as [CGFloat] {
                    let index = try Self.index(spacing: spacing, charShape: shape)
                    var paragraph = try HwpSynthetic.styledParagraph("", paraShapeId: 1)
                    paragraph.paraText?.charArray = characters
                    for (kind, pieces) in try Self.pieces(
                        [paragraph, HwpSynthetic.textParagraph("뒤")], index: index
                    ) {
                        try HwpTableForcedSplitLineTests.expectLinesInside(
                            pieces, text: characters.count == 1 ? "\t뒤" : "   뒤",
                            label: "\(name), 간격 \(spacing), \(kind)"
                        )
                    }
                }
            }
        }

        // MARK: 도우미

        /// 한 행짜리 칸과 네 행을 병합한 칸을 200pt마다 강제로 가른 조각들
        private static func pieces(
            _ paragraphs: [CoreHwp.HwpParagraph], index: HwpIndex
        ) throws -> [(String, [HwpTableCellFrame])] {
            [
                ("한 행", try HwpTableForcedSplitLineTests.pieces(of: [paragraphs], index: index)
                    .flatMap(\.cells)),
                ("병합", try HwpTableForcedSpanLineTests.pieces(span: paragraphs, index: index)),
            ]
        }

        /// 문단 모양 1의 위 간격이 `spacing`이고 10pt 자리에 점선 탭이 있는 문서
        private static func index(
            spacing: CGFloat, charShape: CoreHwp.HwpCharShape = charShape()
        ) throws -> HwpIndex {
            let place = UInt32(2000)
            var reader = DataReader(Data(
                [0, 0, 0, 0, 1, 0, 0, 0, UInt8(place & 0xFF), UInt8(place >> 8 & 0xFF), 0, 0, 0, 3, 0, 0]
            ))
            return HwpIndex(
                charShapes: [0: charShape], paraShapes: [
                    0: LineBoxFixtures.paraShape(rule: .init(kind: .percent, value: 160)),
                    1: LineBoxFixtures.paraShape(
                        rule: .init(kind: .percent, value: 160), spacing: .init(before: spacing)
                    ),
                ],
                borderFills: [:], tabDefs: [0: try CoreHwp.HwpTabDef(&reader)], styles: [:],
                bullets: [:], numberings: [:], binData: [:], faceNamesKorean: [:],
                faceNamesEnglish: [:], faceNamesChinese: [:], faceNamesJapanese: [:],
                faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
        }

        private static var plain: CoreHwp.HwpCharShapeProperty {
            var property = CoreHwp.HwpCharShapeProperty()
            property.strikethrough = 0
            return property
        }

        private static func charShape(
            property: CoreHwp.HwpCharShapeProperty = plain,
            shade: CoreHwp.HwpColor = CoreHwp.HwpColor(255, 255, 255)
        ) -> CoreHwp.HwpCharShape {
            CoreHwp.HwpCharShape(
                hwpxFaceId: Array(repeating: 0, count: 7),
                faceScaleX: Array(repeating: 100, count: 7),
                faceSpacing: Array(repeating: 0, count: 7),
                faceRelativeSize: Array(repeating: 100, count: 7),
                faceLocation: Array(repeating: 0, count: 7),
                baseSize: 1000, property: property, shadowIntervalX: 0, shadowIntervalY: 0,
                faceColor: CoreHwp.HwpColor(), underlineColor: CoreHwp.HwpColor(),
                shadeColor: shade, shadowColor: CoreHwp.HwpColor(),
                borderFillId: nil, strikethroughColor: nil
            )
        }

        /// 글 앞으로 겹쳐 그리는, 쪽 영역 안으로 제한한 중첩 표
        private static func table(offset: Int32, height: UInt32) -> CoreHwp.HwpCtrlId {
            var table = HwpSynthetic.placed(
                HwpSynthetic.table(cellWidth: 5000, rowHeights: [height], cellParagraphs: [[[]]]),
                treatAsChar: false, verticalOffset: offset, textWrap: .inFrontOfText
            )
            table.commonCtrlProperty.propertyInfo.restrictInPage = true
            return .table(table)
        }
    }
#endif
