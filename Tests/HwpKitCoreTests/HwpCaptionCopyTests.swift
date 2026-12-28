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
    }
#endif
