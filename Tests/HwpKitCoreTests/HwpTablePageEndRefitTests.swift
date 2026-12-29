import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 빈 단에 놓을 조각의 바깥 여백과 제목 행 반복 — **안 들어가는 것만** 뺀다 (PR 리뷰).
    final class HwpTablePageEndRefitTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        private typealias Group = HwpTablePageEndGroupCutTests

        private static func top(of piece: (frame: CGRect, table: HwpTableFrame), on page: HwpPage) -> CGFloat {
            piece.frame.minY - Support.bodyTop(of: page)
        }

        /// 제목이 첫 행과 함께 안 들어가 되풀이하지 않으면, 여백은 제목 없이 견준다.
        func testMarginsAreKeptWhenTheHeaderIsNotRepeated() async throws {
            for headers in [0, 1] {
                let pages = try await Group.pages([Group.host(
                    [(60, 0), (60, 0), (215, 0)], mode: 2, headerRowCount: headers, margin: 800
                )])
                let piece = try XCTUnwrap(Support.tables(on: pages[1]).first)
                expect(piece.table.rows.count).to(equal(1), description: "제목 \(headers)")
                expect(Self.top(of: piece, on: pages[1]))
                    .to(beCloseTo(8, within: 0.1), description: "제목 \(headers)")
            }
        }

        /// 제 각주 때문에 어차피 행 경계에서 갈리는 병합 묶음의 높이에 맞춰 제목과 여백을 버리지 않는다.
        func testHeaderAndMarginsAreKeptForAGroupThatIsCutAnyway() async throws {
            for margin in [283, 2000] as [CoreHwp.HWPUNIT16] {
                let pages = try await Group.pages([Group.host(
                    [(40, 0), (100, 0), (50, 0), (50, 0), (70, 4)], spans: [(2, 3)],
                    headerRowCount: 1, margin: margin
                )])
                expect(Group.rows([pages[1]])).to(equal([[0, 2, 3]]), description: "여백 \(margin)")
                let piece = try XCTUnwrap(Support.tables(on: pages[1]).first)
                expect(Self.top(of: piece, on: pages[1]))
                    .to(beCloseTo(CGFloat(margin) / 100, within: 0.1), description: "여백 \(margin)")
                expect(Group.overlap(pages)) <= 0.5
            }
        }

        /// 이 조각에 담지 않을 행의 각주 때문에 뒤 단을 비우지 않는다.
        func testAColumnIsNotSkippedForNotesOfRowsThatAreNotPlaced() async throws {
            for (isInline, height) in [(false, 0), (false, 190), (true, 190)] as [(Bool, UInt32)] {
                var host = try Group.host([(157, 0), (42, 0), (90, 6), (60, 0)], spans: [(1, 3)])
                if height > 0, case var .table(table)? = host.ctrlHeaderArray?.first {
                    var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: "병", suffix: "")
                    paragraph.ctrlHeaderArray = [.genShapeObject(isInline
                            ? HwpSynthetic.inlineShapeObject(width: 1000, height: height * 100)
                            : HwpSynthetic.floatingShapeObject(width: 1000, height: height * 100))]
                    table.cellArray[4].paragraphArray = [paragraph]
                    host.ctrlHeaderArray = [.table(table)]
                }
                let pages = try await Group.pages(columns: 2, [host])
                expect(Group.rows([pages[0]]))
                    .to(equal([[0], [1]]), description: "줄 안 \(isInline), 개체 \(height)")
                expect(Group.overlap(pages)) <= 0.5
            }
        }
    }
#endif
