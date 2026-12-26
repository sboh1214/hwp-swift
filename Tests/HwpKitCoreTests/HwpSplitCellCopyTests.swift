@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에서 갈린 칸의 복사 — 갈린 문단은 다음 쪽 표의 **같은 칸**에만 이어지고, 연달아 오는 옆 칸의 글과는
    /// 붙지 않는다 (PR 리뷰). 칸 문단의 paraId는 저장본에서 모두 같을 때가 많다 (여기서도 0이다).
    final class HwpSplitCellCopyTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 본문 200.8pt 쪽에서 갈리는 한 행 표들 — 칸마다 한 문단이고 그 글자는 `tables`의 하나뿐이다.
        private func geometry(
            _ tables: [[String]], textWrap: CoreHwp.HwpCommonCtrlTextWrap,
            sharesAddress: Bool = false
        ) async throws -> HwpSelectionGeometry {
            var host = try HwpSynthetic.textParagraph("앵커")
            host.ctrlHeaderArray = try tables.map { letters in
                var table = HwpSynthetic.placed(
                    HwpSynthetic.table(
                        cellWidth: 6000, rowHeights: [3000], property: 1,
                        cellParagraphs: [try letters.map {
                            [try HwpSynthetic.textParagraph(String(repeating: $0, count: 100))]
                        }]
                    ),
                    treatAsChar: false, textWrap: textWrap, margins: [283, 283, 283, 283]
                )
                table.commonCtrlProperty.propertyInfo.restrictInPage = true
                if sharesAddress {
                    for index in table.cellArray.indices {
                        table.cellArray[index].header.cellProperty?.columnAddress = 0
                    }
                }
                return .table(table)
            }
            let pages = try await Support.pages(bodyParagraphs: [host])
            return HwpSelectionGeometry(document: HwpDocument(
                pages: pages, metadata: HwpDocumentMetadata(pageCount: pages.count),
                unsupportedElements: []
            ))
        }

        /// 문서 전체를 복사한 줄 가운데 `tables`의 글자가 든 줄 — 평문과 서식 복사가 같다.
        private func copiedLines(
            _ tables: [String]..., textWrap: CoreHwp.HwpCommonCtrlTextWrap,
            sharesAddress: Bool = false
        ) async throws -> [String] {
            let letters = tables.flatMap { $0 }
            let geometry = try await geometry(
                tables, textWrap: textWrap, sharesAddress: sharesAddress
            )
            let selection = try XCTUnwrap(geometry.documentSelection())
            let text = geometry.plainText(for: selection)
            expect(geometry.attributedText(for: selection).string) == text
            return text.split(separator: "\n").map(String.init)
                .filter { line in letters.contains { line.contains($0) } }
        }

        /// 갈린 본문 문단 뒤에 온 각주처럼 한쪽만 위치 열쇠가 있으면 표식이 있어도 다른 문단이다.
        func testSplitBodyParagraphIsNotGluedToAContainerParagraph() throws {
            func block(_ text: NSAttributedString, y: CGFloat, paragraphIndex: Int?) -> AnyHwpBlock {
                AnyHwpBlock(
                    frame: CGRect(x: 50, y: y, width: 200, height: 20), kind: .text,
                    attributedString: text,
                    source: HwpBlockSource(
                        paragraphId: 0, sectionIndex: paragraphIndex.map { _ in 0 },
                        paragraphIndex: paragraphIndex
                    )
                )
            }
            let body = HwpTableSplitter.markedAsContinuedFragment(NSAttributedString(string: "본문"))
            let page = HwpPage(
                size: CGSize(width: 300, height: 400),
                margins: HwpPageMargins(top: 0, left: 0, bottom: 0, right: 0),
                blocks: [
                    block(body, y: 100, paragraphIndex: 1),
                    block(NSAttributedString(string: "각주"), y: 130, paragraphIndex: nil),
                ],
                pageNumber: 1
            )
            let geometry = HwpSelectionGeometry(document: HwpDocument(
                pages: [page], metadata: HwpDocumentMetadata(pageCount: 1), unsupportedElements: []
            ))
            let selection = try XCTUnwrap(geometry.documentSelection())
            expect(geometry.plainText(for: selection)) == "본문\n각주"
        }

        func testSplitCellParagraphIsCopiedInOneLine() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText, .topAndBottom] {
                let lines = try await copiedLines(["가"], textWrap: wrap)
                expect(lines).to(equal([String(repeating: "가", count: 100)]), description: "\(wrap)")
            }
        }

        /// 한 문단에 나란한 다른 표의 칸과도 붙지 않는다 (PR 리뷰) — 표의 인스턴스 id는 둘 다 0이고 칸 자리와 문단의
        /// paraId도 같다.
        func testSplitCellsAreNotGluedToAnotherTable() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText, .topAndBottom] {
                let lines = try await copiedLines(["가"], ["나"], textWrap: wrap)
                expect(lines.map { Set($0).count })
                    .to(equal(lines.map { _ in 1 }), description: "\(wrap)")
                for letter in ["가", "나"] {
                    expect(lines.filter { $0.hasPrefix(letter) }.joined().count) == 100
                }
            }
            // 글 앞으로 표는 두 조각이 같은 쪽에 잇달아 온다.
            let lines = try await copiedLines(["가"], ["나"], textWrap: .inFrontOfText)
            expect(lines.map { $0.prefix(1) }) == ["가", "나", "가", "나"]
        }

        /// 음수 문단 간격으로 겹쳐 놓인 두 문단이 한 칸에서 함께 갈리면 앞 조각 둘 뒤에 나머지 둘이 온다 (PR 리뷰) — 뒤
        /// 문단의 앞 조각에 앞 문단의 나머지가 붙지 않는다.
        func testOverlappingParagraphsSplitTogetherAreNotGluedToEachOther() throws {
            // 저장값은 두 배다 — 뒤 문단이 48pt 위로 올라가 앞 문단의 아래 줄들과 겹친다.
            let index = try HwpTablePageEndPieceTests.index(shapes: [0, 1].reduce(into: [:]) {
                $0[$1] = CoreHwp.HwpParaShape(
                    property1: 0, marginLeft: 0, paragraphSpacingTop: Int32($1) * -9600,
                    tabDefId: 0, lineSpacing2: 160
                )
            })
            let letters = ["가", "나"]
            for alignment in [CoreHwp.HwpListHeaderVerticalAlignment.top, .center, .bottom] {
                var model = HwpSynthetic.table(
                    cellWidth: 6000, rowHeights: [40000], cellParagraphs: [[
                        try letters.enumerated().map { index, letter in
                            var paragraph = try HwpSynthetic.textParagraph(
                                String(repeating: letter, count: 60)
                            )
                            paragraph.paraHeader = try HwpSynthetic.outlineParaHeader(
                                paraShapeId: UInt16(index), paraStyleId: 0
                            )
                            return paragraph
                        },
                    ]]
                )
                model.cellArray[0].header.propertyInfo.verticalAlignment = alignment
                let table = try HwpTableLayout(fontResolver: .testDeterministic)
                    .layout(table: model, availableWidth: 400, index: index).get()
                let cell = try XCTUnwrap(table.rows.first?.cells.first)
                expect(cell.paragraphs.map(\.paragraphId)) == [0, 0]
                expect(cell.paragraphs[1].rect.minY)
                    .to(beCloseTo(cell.paragraphs[0].rect.maxY - 48, within: 0.1))
                // 둘 다 줄이 남는 자리
                let cut = cell.paragraphs[1].rect.minY + 30
                var rows = HwpTableRows(table.rows)
                var pages: [HwpPage] = []
                while !rows.isEmpty, pages.count < 10 {
                    let fill = HwpTableSplitter.fillSegment(
                        rows: rows, remaining: pages.isEmpty ? cut : 1000
                    )
                    let segment = try XCTUnwrap(HwpTableSplitter.segmentFrame(
                        rows: fill.segment, original: table
                    ))
                    pages.append(HwpPage(
                        size: CGSize(width: 500, height: 1200),
                        margins: HwpPageMargins(top: 0, left: 0, bottom: 0, right: 0),
                        blocks: [AnyHwpBlock(
                            frame: segment.outerFrame, kind: .table, payload: .table(segment)
                        )],
                        pageNumber: pages.count + 1
                    ))
                    fill.advance(&rows)
                }
                expect(pages.count) == 2
                let geometry = HwpSelectionGeometry(document: HwpDocument(
                    pages: pages, metadata: HwpDocumentMetadata(pageCount: pages.count),
                    unsupportedElements: []
                ))
                let selection = try XCTUnwrap(geometry.documentSelection())
                let text = geometry.plainText(for: selection)
                expect(geometry.attributedText(for: selection).string) == text
                let lines = text.split(separator: "\n")
                expect(lines.map { Set($0).map(String.init) })
                    .to(equal([["가"], ["나"], ["가"], ["나"]]), description: "\(alignment)")
            }
        }

        /// 저장본의 두 칸이 같은 행·열 주소를 써서 겹쳐 놓여도 같다 (PR 리뷰).
        func testSplitCellsAreNotGluedToTheNeighbouringCell() async throws {
            for (wrap, sharesAddress) in [
                (.inFrontOfText, false), (.topAndBottom, false),
                (.inFrontOfText, true), (.topAndBottom, true),
            ] as [(CoreHwp.HwpCommonCtrlTextWrap, Bool)] {
                let lines = try await copiedLines(
                    ["가", "나"], textWrap: wrap, sharesAddress: sharesAddress
                )
                let label = "\(wrap) \(sharesAddress)"
                // 첫 쪽의 두 칸, 다음 쪽의 두 칸
                expect(lines.count).to(equal(4), description: label)
                expect(lines.map { Set($0).count }).to(equal([1, 1, 1, 1]), description: label)
                expect(lines.map { $0.prefix(1) }) == ["가", "나", "가", "나"]
                for letter in ["가", "나"] {
                    expect(lines.filter { $0.hasPrefix(letter) }.joined().count) == 100
                }
            }
        }
    }
#endif
