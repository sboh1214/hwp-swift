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
            _ tables: [[String]], textWrap: CoreHwp.HwpCommonCtrlTextWrap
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
            _ tables: [String]..., textWrap: CoreHwp.HwpCommonCtrlTextWrap
        ) async throws -> [String] {
            let letters = tables.flatMap { $0 }
            let geometry = try await geometry(tables, textWrap: textWrap)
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

        func testSplitCellsAreNotGluedToTheNeighbouringCell() async throws {
            for wrap in [CoreHwp.HwpCommonCtrlTextWrap.inFrontOfText, .topAndBottom] {
                let lines = try await copiedLines(["가", "나"], textWrap: wrap)
                // 첫 쪽의 두 칸, 다음 쪽의 두 칸
                expect(lines.count).to(equal(4), description: "\(wrap)")
                expect(lines.map { Set($0).count }).to(equal([1, 1, 1, 1]), description: "\(wrap)")
                expect(lines.map { $0.prefix(1) }) == ["가", "나", "가", "나"]
                for letter in ["가", "나"] {
                    expect(lines.filter { $0.hasPrefix(letter) }.joined().count) == 100
                }
            }
        }
    }
#endif
