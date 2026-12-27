import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 문서의 마지막 쪽에서 묶음을 통째로 넘길지 행 경계에서 가를지는 둘을 견주어 더 멀리 가는 쪽으로 정하고, 칸 각주는 거기서도
    /// 조각마다 싣는다 (PR 리뷰).
    final class HwpTablePageEndFinalPageComparisonTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        private typealias Page = HwpTablePageEndFinalPageTests

        private static let wraps = [Page.Wrap.topAndBottom, .inFrontOfText]

        /// 묶음을 넘기면 뒤 단에 끝 행이 안 들어가고, 가르면 다 들어간다.
        func testAGroupIsCutWhereMovingItLosesRows() async throws {
            for wrap in Self.wraps {
                for (label, host) in try [
                    ("병합 칸", Page.host(
                        [(100, 0), (40, 0), (100, 0), (90, 0)], spans: [(1, 2)], wrap: wrap
                    )),
                    ("제목 묶음", Page.host(
                        [(140, 0), (100, 0), (90, 0)], headerRowCount: 2, wrap: wrap
                    )),
                    ("'나눔' 표의 제목 묶음", Page.host(
                        [(140, 0), (100, 0), (90, 0)], mode: 2, headerRowCount: 2, wrap: wrap
                    )),
                ] {
                    let pages = try await Page.pages(columns: 2, maximumPages: 1, [host])
                    let count = label == "병합 칸" ? 4 : 3
                    expect(Set(Page.rows(pages).flatMap { $0 }))
                        .to(equal(Set(0 ..< count)), description: "\(label), \(wrap)")
                    expect(Page.rows(pages).count).to(equal(2), description: "\(label), \(wrap)")
                    expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: label)
                }
            }
        }

        /// 어느 쪽이든 같은 행까지 그리면 묶음을 지킨다.
        func testAGroupIsKeptWhereCuttingItDrawsNoMore() async throws {
            for wrap in Self.wraps {
                let pages = try await Page.pages(columns: 2, maximumPages: 1, [Page.host(
                    [(100, 0), (40, 0), (100, 0), (30, 0)], spans: [(1, 2)], wrap: wrap
                )])
                expect(Page.rows(pages)).to(equal([[0], [1, 2, 3]]), description: "\(wrap)")
            }
        }

        /// 앞 단의 행이 먼저 번호를 받는다 — 뒤 단에 놓일 행의 칸이 먼저 저장돼 있어도 그렇다.
        func testNotesOfTheFinalPageAreNumberedPieceByPiece() async throws {
            for maximumPages in [1, 2] {
                var host = try Page.host(Array(repeating: (30, 1), count: 8))
                guard case var .table(table)? = host.ctrlHeaderArray?.first else { return fail("표가 없다") }
                for (index, cell) in table.cellArray.enumerated() {
                    var paragraph = cell.paragraphArray[0]
                    paragraph.ctrlHeaderArray = [.footnote(HwpSynthetic.listControl(
                        ctrlId: .footnote, paragraphs: [HwpSynthetic.noteParagraph(
                            "\(index)행",
                            autoNumber: HwpSynthetic.autoNumberControl(kind: 1, decorationTail: ")")
                        )]
                    ))]
                    table.cellArray[index].paragraphArray = [paragraph]
                }
                table.cellArray.reverse()
                host.ctrlHeaderArray = [.table(table)]
                let pages = try await Page.pages(columns: 2, maximumPages: maximumPages, [host])
                let page = try XCTUnwrap(pages.first)
                let pieces = Page.rows([page]).map { $0.sorted() }
                expect(pieces.count) == 2
                expect(Page.overlap(pages)).to(beLessThanOrEqualTo(0.5))
                let notes = page.blocks.flatMap { block -> [String] in
                    guard case let .footnote(note)? = block.payload else { return [] }
                    return note.paragraphs.map(\.attributedString.string)
                }
                // 한 조각 안에서는 칸이 저장된 차례다.
                let expected = pieces.flatMap { $0.reversed() }.enumerated().map { number, row in
                    "\(number + 1))\(row)행"
                }
                expect(notes).to(equal(expected), description: "\(maximumPages)쪽: \(pieces)")
            }
        }
    }
#endif
