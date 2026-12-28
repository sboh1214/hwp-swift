import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션 안의 쪽 장식(쪽 번호 위치와 감추기)이 걸리는 쪽과, 다른 쪽 장식과의 차례.
    final class HwpCaptionPageControlTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 쪽 번호를 감추거나 `controls`를 담은 캡션. `isInTextbox`면 캡션 안의 글상자에 둔다.
        private func caption(
            _ direction: Support.Direction, isInTextbox: Bool = false,
            controls: [CoreHwp.HwpCtrlId] = [HwpSynthetic.pageHideControl(mask: 0x20)]
        ) throws -> CoreHwp.HwpCaption {
            var hiding = HwpSynthetic.paragraphWithInlineControl(prefix: "캡션", suffix: "")
            hiding.paraText?.charArray.append(
                contentsOf: Array(repeating: .init(type: .extended, value: 21), count: controls.count - 1)
            )
            hiding.ctrlHeaderArray = controls
            guard isInTextbox else { return Support.caption(direction, paragraphs: [hiding]) }
            var textbox = try HwpSynthetic.inlineTextboxObject(width: 5000, height: 2000, text: "상자")
            textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [hiding]
            var holder = HwpSynthetic.paragraphWithInlineControl(prefix: "캡션", suffix: "")
            holder.ctrlHeaderArray = [.genShapeObject(textbox)]
            return Support.caption(direction, paragraphs: [holder])
        }

        /// `mark`로 꾸민 쪽 번호의 위치.
        private func position(_ mark: Character) -> CoreHwp.HwpCtrlId {
            HwpSynthetic.pageNumberPositionControl(sideChar: mark)
        }

        /// 한 행이 70pt라 한 쪽에 두 행이 드는 표. 자리 차지로 놓는다.
        private func longTable(rows: Int = 5, caption: CoreHwp.HwpCaption) throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.table(
                cellWidth: 20000, rowHeights: Array(repeating: 7000, count: rows),
                cellParagraphs: try (0 ..< rows).map { [[try HwpSynthetic.textParagraph("칸 \($0)")]] }
            )
            table.caption = caption
            return HwpSynthetic.placed(table, treatAsChar: false)
        }

        /// 쪽마다 그려진 쪽 번호. 본문은 200.8pt다.
        private func numbers(
            _ paragraphs: [CoreHwp.HwpParagraph], segmentLimit: Int? = nil
        ) async throws -> [String] {
            let section = HwpSynthetic.section(
                firstParagraphControls: [
                    .section(HwpSynthetic.sectionDef(pageHeight: 30000)), HwpSynthetic.pageNumberPositionControl(),
                ],
                bodyParagraphs: paragraphs
            )
            let paginator = HwpPaginator(
                sections: [section], index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            if let segmentLimit {
                await paginator.overrideMaximumTableSegments(segmentLimit)
            }
            var numbers: [String] = []
            while let page = try await paginator.page(at: numbers.count) {
                numbers.append(
                    page.blocks.filter { $0.role != .body }.compactMap { $0.attributedString?.string }.joined()
                )
            }
            return numbers
        }

        /// 여러 쪽에 걸친 표의 캡션이 감추는 것은 캡션이 놓인 쪽이다.
        func testCaptionHidesTheNumberOfItsOwnPage() async throws {
            for isInTextbox in [false, true] {
                for direction in [Support.Direction.top, .bottom, .left] {
                    let table = try longTable(caption: caption(direction, isInTextbox: isInTextbox))
                    let numbers = try await numbers([Support.host(table)])
                    let hidden = direction == .bottom ? numbers.count - 1 : 0
                    expect(numbers.count).to(beGreaterThanOrEqualTo(3))
                    expect(numbers).to(
                        equal(numbers.indices.map { $0 == hidden ? "" : "- \($0 + 1) -" }),
                        description: "\(isInTextbox) \(direction)"
                    )
                }
            }
        }

        /// 두 쪽으로 나뉜 문단의 첫 조각에 놓인 표의 캡션은 그 쪽만 감춘다.
        func testCaptionInAnEarlierFragmentHidesThatPage() async throws {
            let table = HwpSynthetic.placed(try Support.table(caption: caption(.bottom)))
            var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                lines: [(5, [11])] + Array(repeating: (5, []), count: 15), segments: []
            )
            host.ctrlHeaderArray = [.table(table)]
            let numbers = try await numbers([host])
            expect(numbers) == ["", "- 2 -"]
        }

        /// 캡션에 든 표는 따로 놓으므로, 그 표의 캡션이 감추는 것도 그 표가 놓인 쪽뿐이다.
        func testCaptionOfATableInTheCaptionHidesItsOwnPage() async throws {
            for isInTextbox in [false, true] {
                let inner = HwpSynthetic.placed(try Support.table(caption: caption(.bottom)), treatAsChar: false)
                let table = try longTable(caption: caption(.top, isInTextbox: isInTextbox, controls: [.table(inner)]))
                let numbers = try await numbers([Support.host(table)])
                expect(numbers.count).to(beGreaterThanOrEqualTo(3))
                expect(numbers).to(
                    equal(numbers.indices.map { $0 == numbers.count - 1 ? "" : "- \($0 + 1) -" }),
                    description: "\(isInTextbox)"
                )
            }
        }

        /// 끝까지 못 놓아 그리지 않은 아래 캡션의 쪽 장식은 어디에도 걸지 않는다.
        func testMissingCaptionHidesNothing() async throws {
            for (limit, hidden) in [(1, [String]()), (99, [""])] {
                let numbers = try await numbers(
                    [Support.host(longTable(caption: caption(.bottom)))], segmentLimit: limit
                )
                expect(numbers.filter(\.isEmpty)).to(equal(hidden), description: "\(limit) \(numbers)")
            }
        }

        /// 행이 없거나 칸이 너무 많아 그리지 않는 표의 캡션은 아무 쪽도 감추지 않는다. 칸에 든 표도 같다.
        func testCaptionOfAnUndrawnTableHidesNothing() async throws {
            for (rows, columns) in [(0, 0), (2000, 2000), (1, 1)] {
                for isNested in [true, false] {
                    var table = HwpSynthetic.placed(try Support.table(caption: caption(.bottom)))
                    (table.tableProperty.rowCount, table.tableProperty.columnCount) = (UInt16(rows), UInt16(columns))
                    if rows == 0 { table.cellArray = [] }
                    let outer = HwpSynthetic.placed(try Support.table(caption: nil, cell: [Support.host(table)]))
                    let numbers = try await numbers([Support.host(isNested ? outer : table)])
                    expect(numbers).to(equal([rows == 1 ? "" : "- 1 -"]), description: "\(rows) \(isNested)")
                }
            }
        }

        /// 그리지 않는 칸에 든 표의 캡션은 그 표의 격자가 멀쩡해도 아무 쪽도 감추지 않는다.
        func testCaptionInAnUndrawnCellHidesNothing() async throws {
            let inner = Support.host(HwpSynthetic.placed(try Support.table(caption: caption(.bottom))))
            func outer(_ configure: (inout CoreHwp.HwpTable) -> Void) throws -> CoreHwp.HwpParagraph {
                var table = HwpSynthetic.placed(try Support.table(caption: nil, cell: [inner]))
                configure(&table)
                return Support.host(table)
            }
            let text = try HwpSynthetic.textParagraph("칸")
            let (tooLarge, outside, drawn) = try (
                outer { ($0.tableProperty.rowCount, $0.tableProperty.columnCount) = (2000, 2000) },
                // 격자 밖을 가리키는 칸은 빈 칸에 놓인다. 앞 칸이 다 차 있어야 못 놓는다.
                outer {
                    $0.cellArray.append($0.cellArray[0])
                    $0.cellArray[0].paragraphArray = [text]
                    $0.cellArray[1].header.cellProperty?.rowAddress = 1
                },
                outer { _ in }
            )
            for (host, expected) in [(tooLarge, "- 1 -"), (outside, "- 1 -"), (drawn, "")] {
                let numbers = try await numbers([host])
                expect(numbers) == [expected]
            }
            // 조각 상한에 걸려 놓지 않은 마지막 행.
            var long = try longTable(caption: caption(.bottom))
            long.caption = nil
            long.cellArray[4].paragraphArray = [inner]
            let whole = try await numbers([Support.host(long)])
            expect(whole.filter(\.isEmpty).count) == 1
            let cut = try await numbers([Support.host(long)], segmentLimit: 1)
            expect(cut.filter(\.isEmpty)).to(beEmpty())
        }

        /// 칸과 캡션과 문단에 모두 쪽 번호 위치가 있으면, 글줄 앞 표 때문에 문단의 것을 먼저 등록해도 문단의 것이 남는다.
        func testLatestControlWinsWhateverIsRegisteredBetween() async throws {
            var marked = HwpSynthetic.paragraphWithInlineControl(prefix: "칸", suffix: "")
            marked.ctrlHeaderArray = [position("+")]
            let celled = placed(try Support.table(caption: nil, cell: [marked]))
            let captioned = placed(try Support.table(caption: caption(.bottom, controls: [position("*")])))
            let preceding = placed(try Support.table(caption: nil), treatAsChar: false)
            var host = try HwpSynthetic.splitParagraphWithMixedMarkers(lines: [(5, [11, 11, 21, 11])], segments: [])
            host.ctrlHeaderArray = [celled, captioned, position("~"), preceding]
            let numbers = try await numbers([host])
            expect(numbers) == ["~ 1 ~"]
        }

        /// 캡션의 쪽 번호 위치는 등록하는 때와 상관없이 문단에서 뒤에 놓인 것에 진다. 문단이 나뉘어도 같다.
        func testLaterControlWinsOverTheCaption() async throws {
            for lineCount in [1, 16] {
                for isLater in [true, false] {
                    let table = placed(try Support.table(caption: caption(.bottom, controls: [position("*")])))
                    var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                        lines: [(5, isLater ? [11, 21] : [21, 11])]
                            + Array(repeating: (5, []), count: lineCount - 1),
                        segments: []
                    )
                    host.ctrlHeaderArray = isLater ? [table, position("~")] : [position("~"), table]
                    let numbers = try await numbers([host])
                    let mark = isLater ? "~" : "*"
                    expect(numbers).to(
                        equal(numbers.indices.map { "\(mark) \($0 + 1) \(mark)" }),
                        description: "\(lineCount) \(isLater)"
                    )
                    expect(numbers.count) == (lineCount == 1 ? 1 : 2)
                }
            }
        }

        /// 캡션 안에서도 따로 놓는 표의 캡션보다 뒤에 놓인 것이 남는다.
        func testLaterControlInTheCaptionWinsOverTheTableInIt() async throws {
            let inner = placed(
                try Support.table(caption: caption(.bottom, controls: [position("*")])), treatAsChar: false
            )
            let table = HwpSynthetic.placed(
                try Support.table(caption: caption(.top, controls: [inner, position("~")])), treatAsChar: false
            )
            let numbers = try await numbers([Support.host(table)])
            expect(numbers) == ["~ 1 ~"]
        }

        private func placed(_ table: CoreHwp.HwpTable, treatAsChar: Bool = true) -> CoreHwp.HwpCtrlId {
            .table(HwpSynthetic.placed(table, treatAsChar: treatAsChar))
        }
    }
#endif
