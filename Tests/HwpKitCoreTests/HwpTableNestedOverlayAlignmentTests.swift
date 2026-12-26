import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 칸 안에 겹쳐 놓은 표의 가로 자리 — 한글 12.30 미리보기 실측(2026-12-26): 바깥 여백까지의 상자를 가로 기준에 정렬한다.
    /// 기준은 단·쪽이면 칸 안쪽, 문단이면 거기서 문단 여백을 뺀 폭, 종이면 칸 여백까지 든 칸 전체다. 오프셋은 오른쪽·바깥쪽
    /// 정렬에서만 왼쪽으로 간다.
    final class HwpTableNestedOverlayAlignmentTests: XCTestCase {
        /// 폭 300pt, 좌우 여백 5·15pt인 칸에서 바깥 여백이 왼쪽 3·오른쪽 9pt이고 오프셋이 7pt인 100pt 표의 왼쪽 자리
        private static func originX(
            _ relativeTo: CoreHwp.HwpCommonCtrlHorizontalRelativeTo,
            _ alignment: CoreHwp.HwpCommonCtrlRelativeAlignment,
            textWrap: CoreHwp.HwpCommonCtrlTextWrap = .inFrontOfText
        ) throws -> CGFloat {
            var nested = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 10000, rowHeights: [2000],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("안")]]]
                ),
                treatAsChar: false, textWrap: textWrap, margins: [300, 900, 0, 0],
                horizontalRelativeTo: relativeTo, horizontalAlignment: alignment,
                horizontalOffset: 700
            )
            nested.commonCtrlProperty.propertyInfo.restrictInPage = true
            var anchor = try HwpSynthetic.textParagraph("앵커")
            anchor.ctrlHeaderArray = [.table(nested)]
            var table = HwpSynthetic.table(
                cellWidth: 30000, rowHeights: [5000], cellParagraphs: [[[anchor]]]
            )
            table.cellArray[0].header.cellPropertyInfo.appliesInnerMargin = true
            table.cellArray[0].header.cellProperty?.marginArray = [500, 1500, 0, 0]
            let base = HwpIndex(from: CoreHwp.HwpFile())
            // 문단 여백은 두 배로 저장된다 — 왼쪽 20·오른쪽 40pt다.
            let shape = CoreHwp.HwpParaShape(
                hwpxProperty1: 0, marginLeft: 4000, marginRight: 8000, indent: 0,
                paragraphSpacingTop: 0, paragraphSpacingBottom: 0, lineSpacing: 160, tabDefId: 0,
                numberingOrBulletId: 0, borderFillId: 0, borderSpacingLeft: 0,
                borderSpacingRight: 0, borderSpacingTop: 0, borderSpacingBottom: 0,
                property3: 0, lineSpacing2: 160
            )
            let index = HwpIndex(
                charShapes: base.charShapes,
                paraShapes: base.paraShapes.mapValues { _ in shape },
                borderFills: base.borderFills, tabDefs: base.tabDefs, styles: base.styles,
                bullets: base.bullets, numberings: base.numberings, binData: base.binData,
                faceNamesKorean: base.faceNamesKorean, faceNamesEnglish: base.faceNamesEnglish,
                faceNamesChinese: base.faceNamesChinese, faceNamesJapanese: base.faceNamesJapanese,
                faceNamesEtc: base.faceNamesEtc, faceNamesSymbol: base.faceNamesSymbol,
                faceNamesUser: base.faceNamesUser
            )
            let frame = try HwpTableLayout(fontResolver: .testDeterministic).layout(
                table: table, availableWidth: 400, index: index
            ).get()
            return try XCTUnwrap(frame.rows.first?.cells.first?.nestedTables.first).rect.minX
        }

        func testOverlayTablesAreAlignedInsideTheirCell() throws {
            // 기준의 왼쪽 끝과 폭
            for (relativeTo, base, extent) in [
                (.column, 5, 280), (.page, 5, 280), (.paragraph, 25, 220), (.paper, 0, 300),
            ] as [(CoreHwp.HwpCommonCtrlHorizontalRelativeTo, CGFloat, CGFloat)] {
                for (alignment, expected) in [
                    (.topOrLeft, base + 3 + 7), (.inside, base + 3 + 7),
                    (.center, base + (extent - 112) / 2 + 3 + 7),
                    (.bottomOrRight, base + extent - 112 + 3 - 7),
                    (.outside, base + extent - 112 + 3 - 7),
                ] as [(CoreHwp.HwpCommonCtrlRelativeAlignment, CGFloat)] {
                    for wrap in [.inFrontOfText, .behindText] as [CoreHwp.HwpCommonCtrlTextWrap] {
                        expect(try Self.originX(relativeTo, alignment, textWrap: wrap)).to(
                            beCloseTo(expected, within: 0.01),
                            description: "\(relativeTo) \(alignment) \(wrap)"
                        )
                    }
                }
            }
        }
    }
#endif
