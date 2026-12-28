import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 반복 제목 행의 사본만 골라 복사해도 문단 번호가 같은 칸과 캡션이 서로를 지우지 않는지.
    final class HwpCaptionCopyTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        func testCopyOfARepeatedHeaderKeepsCaptionsWithTheSameParagraphNumber() async throws {
            for direction in [Support.Direction.top, .bottom] {
                let hosts = try ["가", "나"].map { name in
                    var host = Support.host(HwpSynthetic.placed(try Support.table(
                        caption: Support.caption(
                            direction, paragraphs: [HwpSynthetic.textParagraph("제목 \(name)")]
                        ),
                        cell: name == "가" ? nil : []
                    )))
                    // 표를 품은 문단은 다른 번호다. 칸과 두 캡션의 번호는 모두 같다.
                    host.paraHeader.paraId = 7
                    return host
                }
                var table = HwpSynthetic.table(
                    cellWidth: 30000, rowHeights: [2000] + Array(repeating: 8000, count: 12),
                    property: 1 << 2 | 2, headerRowCount: 1,
                    cellParagraphs: try [[hosts]] + (0 ..< 12).map { [[try HwpSynthetic.textParagraph("행 \($0)")]] }
                )
                table.caption = nil
                let pages = try await Support.pages([Support.host(HwpSynthetic.placed(table, treatAsChar: false))])
                expect(pages.count) > 1
                let geometry = HwpSelectionGeometry(document: HwpDocument(
                    pages: pages, metadata: HwpDocumentMetadata(pageCount: pages.count), unsupportedElements: []
                ))
                func copied(from first: Int, to last: Int) throws -> [String] {
                    let end = try XCTUnwrap(geometry.units(forPage: last).last)
                    return geometry.plainText(for: HwpTextSelection(
                        anchor: HwpTextPosition(pageIndex: first, blockIndex: 0, unitIndex: 0, characterOffset: 0),
                        focus: HwpTextPosition(
                            pageIndex: last, blockIndex: end.blockIndex, unitIndex: end.unitIndex,
                            characterOffset: end.attributedString.length
                        )
                    )).components(separatedBy: "\n").filter { $0.contains("제목") || $0.contains("칸") }
                }
                let expected = direction == .top ? ["제목 가", "칸 0", "제목 나"] : ["칸 0", "제목 가", "제목 나"]
                let clones = try copied(from: 1, to: 1)
                expect(clones).to(equal(expected), description: "\(direction)")
                let whole = try copied(from: 0, to: pages.count - 1)
                expect(whole).to(equal(expected), description: "\(direction)")
            }
        }

        /// 겹침 순서가 문서 순서와 다른 두 표가 든 칸.
        private static func page(isFloating: Bool) async throws -> HwpPage {
            func host(_ texts: [String], order: Int32, caption: CoreHwp.HwpCaption?) throws -> CoreHwp.HwpParagraph {
                var table = HwpSynthetic.placed(
                    try Support.table(caption: caption, cell: texts.map { try HwpSynthetic.textParagraph($0) }),
                    treatAsChar: !isFloating, textWrap: .inFrontOfText
                )
                table.commonCtrlProperty.zOrder = order
                return Support.host(table, suffix: "")
            }
            let cell = try [
                host(["첫째", "아랫줄"], order: 5, caption: Support.caption(.bottom)),
                host(["둘째"], order: 3, caption: nil),
            ]
            let outer = HwpSynthetic.table(cellWidth: 30000, rowHeights: [9000], cellParagraphs: [[cell]])
            let pages = try await Support.pages([Support.host(HwpSynthetic.placed(outer, treatAsChar: false))])
            return try XCTUnwrap(pages.first)
        }

        /// 칸 안의 표는 겹침 순서로 그려도 문서 순서로 읽는다 — 복사와 검색, 낭독이 이 순서를 쓴다.
        func testTablesInACellAreReadInDocumentOrder() async throws {
            for isFloating in [false, true] {
                let page = try await Self.page(isFloating: isFloating)
                let texts = HwpSelectableText.units(in: page).map(\.attributedString.string)
                    .filter { ["첫째", "아랫줄", "둘째", "표 1"].contains($0) }
                expect(texts).to(equal(["첫째", "아랫줄", "표 1", "둘째"]), description: "\(isFloating)")
            }
        }

        /// 겹친 자리를 누르면 읽는 순서와 무관하게 위에 그린 글이다. 첫째 표의 캡션이 둘째 표를 덮는다.
        func testClickOnOverlappingTablesInACellPicksTheTopOne() async throws {
            let page = try await Self.page(isFloating: true)
            let units = HwpSelectableText.units(in: page)
            let caption = try XCTUnwrap(units.first { $0.attributedString.string == "표 1" })
            let covered = try XCTUnwrap(units.first { $0.attributedString.string == "둘째" })
            let overlap = caption.rect.intersection(covered.rect)
            expect(overlap.height) > 0
            let geometry = HwpSelectionGeometry(document: HwpDocument(
                pages: [page], metadata: HwpDocumentMetadata(pageCount: 1), unsupportedElements: []
            ))
            let position = geometry.position(
                nearest: CGPoint(x: overlap.minX + 2, y: overlap.midY), pageIndex: 0
            )
            expect(position?.unitIndex) == caption.unitIndex
        }
    }
#endif
