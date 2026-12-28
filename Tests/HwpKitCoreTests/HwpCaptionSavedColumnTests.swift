import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 저장된 단 배분에 캡션과 셀 각주가 있는 글자처럼 취급 표가 든 문단.
    final class HwpCaptionSavedColumnTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 첫 단에 17줄, 둘째 단에 3줄과 표의 줄과 그 뒤 `after`줄이 있는 문단. 마지막 줄의 줄 간격은 `spacing`이다.
        private func blocks(after: Int, spacing: Int32) async throws -> [String] {
            let (before, line) = (20, String(repeating: "가", count: 20))
            let table = HwpSynthetic.placed(try Support.table(caption: Support.caption(.bottom), cell: [
                Support.noted("칸", note: (0 ..< 4).map { try HwpSynthetic.textParagraph("각주 \($0)") }),
            ]))
            var segments: [HwpSynthetic.ColumnCacheSegment] = []
            for index in 0 ... before + after {
                let top = segments.last.map { $0.location + $0.height + 600 } ?? 0
                segments.append(.init(
                    textIndex: UInt32(index == 0 ? 0 : 8 + index * 20 - (index > before ? 12 : 0)),
                    location: index == 17 ? 0 : top, height: index == before ? 4400 : 1000,
                    width: 20000, spacing: index == before + after ? spacing : 600
                ))
            }
            let (prefix, suffix) = (String(repeating: line, count: before), String(repeating: line, count: after))
            var host = Support.host(table, suffix: suffix)
            host.paraText?.charArray.insert(
                contentsOf: [CoreHwp.HwpChar(type: .extended, value: 2)]
                    + prefix.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }, at: 0
            )
            host.ctrlHeaderArray = [.column(HwpSynthetic.column(count: 2, spacing: 1000)), .table(table)]
            let cached = try HwpSynthetic.columnCacheParagraph(
                prefix + suffix, segments: segments, charCount: UInt32(16 + (before + after) * 20)
            )
            (host.paraHeader, host.paraLineSeg) = (cached.paraHeader, cached.paraLineSeg)
            let pages = try await Support.pages([host])
            return pages.enumerated().flatMap { index, page in
                page.blocks.filter { [.text, .footnote].contains($0.kind) }.map {
                    "\($0.kind) \(index) \(Int($0.frame.minX)) \($0.attributedString?.length ?? 0)"
                }
            }
        }

        /// 줄 상자와 각주가 들어가면, 마지막 줄 아래의 줄 간격이 안 들어가도 저장된 배분을 쓴다.
        func testLineSpacingBelowTheLastLineDoesNotDiscardTheSavedColumns() async throws {
            var kept = 0
            for after in 28 ... 40 {
                let (plain, spaced) = try await (blocks(after: after, spacing: 0), blocks(after: after, spacing: 1600))
                expect(spaced).to(equal(plain), description: "\(after)")
                kept += plain.contains { $0.hasSuffix(" 337") } ? 1 : 0
            }
            // 줄이 더 많으면 각주가 안 들어가 저장된 배분을 버린다.
            expect(kept) >= 3
            expect(kept) < 13
        }
    }
#endif
