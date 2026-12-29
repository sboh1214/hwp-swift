import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 있는 표를 담은 행을 여러 쪽에 나눌 때 옆 칸과 뒤 조각이 지키는 것.
    final class HwpNestedCaptionRowTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private struct Fragment {
            let frame: CGRect
            let cells: [HwpTableCellFrame]

            var texts: [String] {
                cells.flatMap(\.paragraphs).map(Support.text(of:))
            }

            var nested: [HwpNestedTableFrame] {
                cells.flatMap(\.nestedTables)
            }
        }

        /// 폭 50pt, 높이 `height`pt인 안쪽 표가 줄에 놓인 문단. 캡션 자리는 18pt다.
        private func host(
            _ height: UInt32, isCaptioned: Bool = true, prefix: String = "", suffix: String = ""
        ) throws -> CoreHwp.HwpParagraph {
            var table = HwpSynthetic.table(
                cellWidth: 5000, rowHeights: [height * 100],
                cellParagraphs: [[[try HwpSynthetic.textParagraph("안쪽")]]]
            )
            table.caption = isCaptioned
                ? Support.caption(.bottom, paragraphs: [try HwpSynthetic.textParagraph("캡션")]) : nil
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: prefix, suffix: suffix)
            host.ctrlHeaderArray = [.table(HwpSynthetic.placed(table))]
            return host
        }

        private func lines(_ count: Int, _ text: String) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try HwpSynthetic.textParagraph("\(text)\($0)") }
        }

        /// 칸들을 한 행에 담은 캡션 없는 표의 조각들. 본문은 700pt다.
        private func fragments(
            _ cells: [[CoreHwp.HwpParagraph]], rowHeight: UInt32 = 1000,
            configure: (inout CoreHwp.HwpTable) -> Void = { _ in }
        ) async throws -> [Fragment] {
            var table = HwpSynthetic.table(cellWidth: 20000, rowHeights: [rowHeight], cellParagraphs: [cells])
            configure(&table)
            let pages = try await Support.pages(
                [Support.host(HwpSynthetic.placed(table, treatAsChar: false))],
                sectionDef: HwpSynthetic.sectionDef(pageHeight: 79920)
            )
            return pages.flatMap(\.blocks).compactMap { block in
                guard case let .table(table) = block.payload else { return nil }
                return Fragment(frame: block.frame, cells: table.rows.flatMap(\.cells))
            }
        }

        /// 문단이 없는 옆 칸은 어떻게 정렬하든 행의 저작 높이를 줄이지 않는다.
        func testEmptyCellDoesNotEndTheRow() async throws {
            for alignment in [CoreHwp.HwpListHeaderVerticalAlignment.top, .center, .bottom] {
                let fragments = try await fragments([[host(100)], []], rowHeight: 100_000) {
                    $0.cellArray[1].header.propertyInfo.verticalAlignment = alignment
                }
                expect(fragments.map(\.frame.height).reduce(0, +))
                    .to(beCloseTo(1000, within: 0.5), description: "\(alignment)")
            }
        }

        /// 남은 자리는 칸마다 제 내용과 제 안쪽 여백으로 잰다. 한 칸의 내용 아래에서 다른 칸의 여백을 빼지 않는다.
        func testRemainingHeightIsMeasuredInEachCell() async throws {
            // 700pt인 단에 놓은 750pt 행. 첫 칸의 표는 720pt에서 여백 없이, 둘째 칸의 표는 690pt에서 여백 40pt로 끝난다.
            for isReversed in [false, true] {
                let cells = [[try host(702)], [try host(672)]]
                let fragments = try await fragments(isReversed ? cells.reversed() : cells, rowHeight: 75000) {
                    for index in $0.cellArray.indices {
                        let margin: CoreHwp.HWPUNIT16 = (index == 1) == isReversed ? 0 : 4000
                        $0.cellArray[index].header.cellPropertyInfo.appliesInnerMargin = true
                        $0.cellArray[index].header.cellProperty?.marginArray = [0, 0, 0, margin]
                    }
                }
                expect(fragments.map(\.frame.height).reduce(0, +))
                    .to(beCloseTo(750, within: 0.5), description: "\(isReversed)")
            }
        }

        /// 옆 칸의 문단이 빈 줄로 시작하면 그 줄은 남는 것으로 치지 않는다 — 다음 쪽에도 안 들어가는 표를 보내려고 빈 줄만
        /// 있는 조각을 남기지 않는다.
        func testBlankFirstLineBesideTheTableDoesNotKeepAnEmptyFragment() async throws {
            for text in ["\n글\n글", " \n\n글"] {
                let fragments = try await fragments([
                    [try HwpSynthetic.textParagraph(""), try host(750)], [try HwpSynthetic.textParagraph(text)],
                ])
                let first = try XCTUnwrap(fragments.first)
                expect(first.nested.count).to(equal(1), description: "\(text.debugDescription) \(first.frame)")
            }
        }

        /// 빈 줄로 시작하는 문단의 아래에 쌓은 표도 다음 쪽에 들어가면 통째로 보낸다. 표는 마지막 줄의 줄 간격을 비우지
        /// 않고 줄 상자 바로 아래에 놓인다.
        func testTableStackedBelowABlankFirstLineMovesWhole() async throws {
            for (text, bottom) in [("글", CGFloat(10)), ("글\n글", 26), ("\n글", 26), ("\n\n글", 42)] {
                var table = HwpSynthetic.table(
                    cellWidth: 5000, rowHeights: [67500],
                    cellParagraphs: [[[try HwpSynthetic.textParagraph("안쪽")]]]
                )
                table.caption = Support.caption(.bottom, paragraphs: [try HwpSynthetic.textParagraph("캡션")])
                var host = HwpSynthetic.paragraphWithInlineControl(prefix: text, suffix: "")
                host.ctrlHeaderArray = [.table(HwpSynthetic.placed(table, treatAsChar: false))]
                let fragments = try await fragments([[host]])
                let name = text.debugDescription
                expect(fragments.map(\.nested.count)).to(equal([0, 1]), description: name)
                // 줄 상자는 10pt, 줄과 줄 사이는 16pt다. 표와 캡션은 693pt다.
                expect(fragments.first?.frame.height).to(beCloseTo(bottom, within: 0.01), description: name)
                for fragment in fragments {
                    expect(fragment.nested.map(\.boxRect.maxY).max() ?? 0)
                        .to(beLessThanOrEqualTo(fragment.frame.height + 0.5), description: name)
                }
            }
        }

        /// 캡션 있는 표가 앞 쪽에 실린 뒤에도 그 행은 한 줄짜리 문단과 안쪽 표를 가르지 않는다.
        func testLaterFragmentsOfTheRowStillKeepTablesWhole() async throws {
            let (first, plain) = try (host(80), host(80, isCaptioned: false, prefix: "줄머리", suffix: "줄꼬리"))
            for isBeside in [false, true] {
                for count in 74 ... 88 {
                    let body = try lines(count, "앞") + [plain] + lines(3, "뒤")
                    let fragments = try await fragments(isBeside ? [[first], body] : [[first] + body])
                    let name = "\(isBeside) \(count)"
                    expect(fragments.count).to(beGreaterThanOrEqualTo(2), description: name)
                    for fragment in fragments {
                        expect(fragment.nested.map(\.boxRect.maxY).max() ?? 0)
                            .to(beLessThanOrEqualTo(fragment.frame.height + 0.5), description: name)
                    }
                    // 캡션 표가 없는 칸은 표를 줄이 아니라 문단 아래에 쌓는다.
                    guard !isBeside else { continue }
                    let holder = try XCTUnwrap(fragments.last { !$0.nested.isEmpty })
                    expect(holder.texts.contains { $0.contains("줄머리") }).to(beTrue(), description: name)
                }
            }
        }
    }
#endif
