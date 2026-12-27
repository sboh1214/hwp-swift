import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 각주로 짧아진 뒤 단에 바깥 여백까지는 안 들어가는 글 앞·뒤로 표 (PR 리뷰).
    final class HwpFloatingTableCarryMarginTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 여백이 그 단을 거의 다 차지해도, 다음 쪽에는 여백까지 들어가는 행이면 여백을 버리고 여기 놓지 않는다. 여백이 조금 작아
        /// 자투리가 남는 표와 같다: 한글은 여백까지 안 들어가는 단을 비우고 다음 단에 놓는다 (12.30 실측).
        func testMarginsAreKeptWhenTheNextPageHoldsThem() async throws {
            for pageBreakProperty in [0, 1, 2] as [UInt32] {
                var exhausted = 0
                for noteLines in 5 ... 8 {
                    for margin in stride(from: CoreHwp.HWPUNIT16(3000), through: 6000, by: 200) {
                        for height in [7000, 7600] as [CoreHwp.HWPUNIT] {
                            let label = "나눔 \(pageBreakProperty), 각주 \(noteLines)줄, 여백 \(margin), \(height)"
                            let pages = try await Self.pages(
                                height, margin: margin, pageBreakProperty: pageBreakProperty,
                                noteLines: noteLines
                            )
                            let total = CGFloat(margin) / 50 + CGFloat(height) / 100
                            let inside = Self.room(on: pages[0]) - CGFloat(margin) / 50
                            // 긴 각주는 다음 쪽까지 이어져 그 쪽도 좁다 — 거기에 여백까지 들어가는 표만 본다.
                            guard let next = pages.dropFirst().first,
                                  total <= Self.room(on: next) - Self.separatorGap,
                                  total > Self.room(on: pages[0]),
                                  pageBreakProperty != 2 || inside < 12
                            else { continue }
                            exhausted += inside < 12 ? 1 : 0
                            expect(Support.tables(on: pages[0]).count).to(equal(0), description: label)
                            let placed = try XCTUnwrap(Support.tables(on: next).first, label)
                            expect(placed.frame.minY - Support.bodyTop(of: next))
                                .to(beCloseTo(CGFloat(margin) / 100, within: 0.01), description: label)
                            expect(placed.frame.height)
                                .to(beCloseTo(CGFloat(height) / 100, within: 0.01), description: label)
                        }
                    }
                }
                expect(exhausted).to(beGreaterThan(0), description: "나눔 \(pageBreakProperty)")
            }
        }

        /// 다음 쪽에서도 여백까지는 안 들어가면 기다릴 까닭이 없다 — 여백을 버리고 이 단에 놓는다.
        func testMarginsAreDroppedWhenTheNextPageDoesNotHoldThemEither() async throws {
            let pages = try await Self.pages(
                7000, margin: 9700, pageBreakProperty: 1, noteLines: 5
            )
            let placed = try XCTUnwrap(Support.tables(on: pages[0]).first)
            expect(placed.frame.minX).to(beGreaterThan(200))
            expect(placed.frame.minY).to(beCloseTo(Support.bodyTop(of: pages[0]), within: 0.01))
        }

        // MARK: 도우미

        /// 각주 구분선 위의 간격보다 조금 큰 값
        private static let separatorGap: CGFloat = 10

        /// 두 단 문서 — `noteLines`줄의 각주를 단 글과 그 뒤의 글이 첫 단을 채우고, 표의 앵커는 첫 단의 끝에 있다.
        private static func pages(
            _ height: CoreHwp.HWPUNIT, margin: CoreHwp.HWPUNIT16, pageBreakProperty: UInt32,
            noteLines: Int
        ) async throws -> [HwpPage] {
            let table = try Support.host(
                rowHeights: [height], cells: [Support.lines("칸", 1)],
                pageBreakProperty: pageBreakProperty, textWrap: .inFrontOfText
            ) { $0.commonCtrlProperty.marginArray = [0, 0, margin, margin] }
            let noted = try Support.noted(
                HwpSynthetic.textParagraph("앞"), "앞", lineCount: noteLines
            )
            return try await Support.pages(
                columns: 2, bodyParagraphs: [noted] + Support.lines("글", 2) + [table]
            )
        }

        /// 본문 상단부터 각주 구분선까지의 높이
        private static func room(on page: HwpPage) -> CGFloat {
            let top = page.blocks.compactMap { block -> CGFloat? in
                guard case let .footnote(note)? = block.payload else { return nil }
                return note.separatorLine.minY
            }.min() ?? Support.bodyBottom(of: page)
            return top - Support.bodyTop(of: page)
        }
    }
#endif
