@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 되풀이하는 제목의 링크는 쪽마다 영역을, 도형은 쪽마다 경로를 새로 만든다 (PR 리뷰) — 문단이나 도형 하나로만 세면
    /// 링크 수백 개나 점 수만 개를 품은 제목 한 칸이 쪽마다 한 칸이다.
    final class HwpTableRepeatedLinkBudgetTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 링크 `count`개를 띄어 놓은 문단
        private static func linked(_ prefix: String, count: Int) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.textParagraph(prefix)
            paragraph.ctrlHeaderArray = (0 ..< count).map { index in
                var link = CoreHwp.HwpHyperlink()
                link.url = "http://example.com/\(index)"
                return .hyperLink(link)
            }
            for _ in 0 ..< count {
                paragraph.paraText?.charArray += [
                    .init(type: .extended, value: 3), .init(type: .char, value: 0x61),
                    .init(type: .inline, value: 4), .init(type: .char, value: 0x20),
                ]
            }
            return paragraph
        }

        func testRepeatedHeadersCountTheirLinks() async throws {
            for wrap in [.topAndBottom, .inFrontOfText] as [CoreHwp.HwpCommonCtrlTextWrap] {
                let host = try Support.host(
                    rowHeights: Array(repeating: 3000, count: 40),
                    cells: [[Self.linked("제목", count: 8)]] + Support.lines("행", 39).map { [$0] },
                    headerRowCount: 1, textWrap: wrap
                )
                let paginator = FloatingTablePrecedesTextSupport.paginator(
                    columns: 1, pageHeight: 30000, bodyParagraphs: [host]
                )
                await paginator.overrideTableBudget(.init(headerCells: 20))
                var pages: [HwpPage] = []
                while pages.count < 50, let page = try await paginator.page(at: pages.count) {
                    pages.append(page)
                }
                let headers = pages.map { page in
                    Support.cellTexts(on: page).filter { $0.hasPrefix("제목") }.count
                }
                let links = pages.map { page in
                    HwpPaintListBuilder().build(for: page).commands.filter {
                        guard case .hyperlink = $0 else { return false }
                        return true
                    }.count
                }
                // 되풀이마다 문단 하나와 링크 여덟 — 20칸이면 두 번이다.
                expect(headers.reduce(0, +)).to(equal(3), description: "\(wrap)")
                expect(links).to(equal(headers.map { $0 * 8 }), description: "\(wrap)")
                expect(pages.flatMap { Support.cellTexts(on: $0) })
                    .to(contain("행 38"), description: "\(wrap)")
            }
        }

        /// 점 `count`개짜리 다각형을 글자처럼 품은 문단
        private static func polygon(points count: Int) throws -> CoreHwp.HwpParagraph {
            var object = HwpSynthetic.inlineShapeObject(width: 4000, height: 1000)
            let points = (0 ..< Int32(count)).flatMap { index -> [Int32] in
                [index % 40 * 100, index % 7 * 100]
            }
            object.shapeComponentArray[0].polygonArray = [CoreHwp.HwpShapeComponentPolygon(
                rawPayload: ([Int32(count)] + points).withUnsafeBytes { Data($0) },
                unknownChildren: []
            )]
            var paragraph = try HwpSynthetic.textParagraph("제목")
            paragraph.paraText?.charArray.append(.init(type: .extended, value: 11))
            paragraph.ctrlHeaderArray = [.genShapeObject(object)]
            return paragraph
        }

        private static func pointCount(of path: CGPath) -> Int {
            var count = 0
            path.applyWithBlock { count += $0.pointee.type == .closeSubpath ? 0 : 1 }
            return count
        }

        /// 도형은 점이 많을수록 여러 칸이다 — 점이 몇 개뿐인 도형은 종전처럼 하나다.
        func testRepeatedHeadersCountTheirShapePaths() async throws {
            for wrap in [.topAndBottom, .inFrontOfText] as [CoreHwp.HwpCommonCtrlTextWrap] {
                for (points, repeats) in [(8, 10), (320, 0), (152, 1)] {
                    let label = "\(wrap), 점 \(points)개"
                    let host = try Support.host(
                        rowHeights: Array(repeating: 3000, count: 40),
                        cells: [[Self.polygon(points: points)]] + Support.lines("행", 39).map { [$0] },
                        headerRowCount: 1, textWrap: wrap
                    )
                    let paginator = FloatingTablePrecedesTextSupport.paginator(
                        columns: 1, pageHeight: 30000, bodyParagraphs: [host]
                    )
                    await paginator.overrideTableBudget(.init(headerCells: 20))
                    var paths: [Int] = []
                    while paths.count < 50, let page = try await paginator.page(at: paths.count) {
                        paths.append(HwpPaintListBuilder().build(for: page).commands.filter {
                            guard case let .drawPath(path, _, _, _) = $0 else { return false }
                            return Self.pointCount(of: path) == points
                        }.count)
                    }
                    expect(paths.count).to(beGreaterThan(5), description: label)
                    expect(paths.reduce(0, +))
                        .to(equal(1 + min(repeats, paths.count - 1)), description: label)
                }
            }
        }
    }
#endif
