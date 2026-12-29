@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 표 캡션에 든 것을 알리는 진단의 쪽.
    final class HwpCaptionDiagnosticTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// 번호 정의가 없어 진단에 오르는 개요 문단과 그 문단 모양.
        private func heading() throws -> (CoreHwp.HwpParagraph, HwpIndex) {
            var heading = try HwpSynthetic.textParagraph("개요")
            heading.paraHeader = try HwpSynthetic.outlineParaHeader(paraShapeId: 1, paraStyleId: 0)
            return (heading, HwpSynthetic.outlineIndex(
                paraShapes: [1: HwpSynthetic.outlineParaShape(levelRawValue: 0)]
            ))
        }

        /// 쪽을 넘는 표의 캡션에 든 문단은 표의 첫 조각이나 문단의 끝이 아니라 캡션이 그려진 쪽으로 알린다.
        func testProblemInACaptionIsReportedOnThePageHoldingTheCaption() async throws {
            let (heading, index) = try heading()
            for direction in [Support.Direction.top, .bottom, .left] {
                for (captionLines, trailing) in [(1, 0), (1, 90), (60, 0), (60, 90)] {
                    for precedesText in [true, false] {
                        var table = HwpSynthetic.placed(try Support.table(
                            rows: 80, caption: Support.caption(direction, paragraphs: [heading]
                                + (1 ..< captionLines).map { try HwpSynthetic.textParagraph("줄 \($0)") })
                        ), treatAsChar: false)
                        if !precedesText {
                            table.commonCtrlProperty.verticalOffset = 1000
                        }
                        // 표 뒤에 이어지는 같은 문단의 글.
                        let host = Support.host(table, suffix: String(repeating: "뒤에 오는 글 ", count: trailing * 6))
                        let paginator = HwpPaginator(
                            sections: [Support.section([host])], index: index, fontResolver: .testDeterministic
                        )
                        var holding: [Int] = []
                        var pageCount = 0
                        while let page = try await paginator.page(at: pageCount) {
                            pageCount += 1
                            if Support.placed(on: page).contains(where: { $0.kind == .textbox }) {
                                holding.append(pageCount)
                            }
                        }
                        let name = "\(direction) \(captionLines) \(trailing) \(precedesText)"
                        expect(pageCount).to(beGreaterThan(1), description: name)
                        expect(holding.count).to(equal(1), description: name)
                        let reported = await paginator.unsupportedElements()
                        expect(reported.map(\.page)).to(equal(holding), description: name)
                    }
                }
            }
        }

        /// 손상되어 대신 넣은 메모 문단도 캡션이 있는 쪽으로 알린다.
        func testRecoveredMemoInACaptionIsReportedOnThePageHoldingTheCaption() async throws {
            var damaged = try HwpSynthetic.textParagraph("캡션")
            damaged.memoParagraphGroups = [[CoreHwp.HwpParagraph.parseFailurePlaceholder(
                record: HwpRecord(tagId: 66, level: 1, payload: Data()), error: .invalidRecordTree(reason: "손상")
            )]]
            for (direction, isLast) in [(Support.Direction.top, false), (.bottom, true)] {
                let table = HwpSynthetic.placed(try Support.table(
                    rows: 80, caption: Support.caption(direction, paragraphs: [damaged])
                ), treatAsChar: false)
                let paginator = HwpPaginator(
                    sections: [Support.section([Support.host(table)])], index: HwpIndex(from: CoreHwp.HwpFile()),
                    fontResolver: .testDeterministic
                )
                var pageCount = 0
                while try await paginator.page(at: pageCount) != nil {
                    pageCount += 1
                }
                expect(pageCount).to(beGreaterThan(1), description: "\(direction)")
                let reported = await paginator.unsupportedElements()
                expect(reported.map(\.page)).to(equal([isLast ? pageCount : 1]), description: "\(direction)")
            }
        }

        /// 칸에 든 표의 캡션에 있는 메모 문단은 바깥 표가 놓인 쪽으로 알린다. 칸에 있는 것은 종전대로 문단을 놓기
        /// 시작한 쪽이다.
        func testRecoveredMemoInANestedCaptionIsReportedOnThePageOfTheOuterTable() async throws {
            var damaged = try HwpSynthetic.textParagraph("손상")
            damaged.memoParagraphGroups = [[CoreHwp.HwpParagraph.parseFailurePlaceholder(
                record: HwpRecord(tagId: 66, level: 1, payload: Data()), error: .invalidRecordTree(reason: "손상")
            )]]
            let caption = try HwpSynthetic.textParagraph("캡션")
            for isInCaption in [true, false] {
                let nested = HwpSynthetic.placed(try Support.table(
                    caption: Support.caption(.bottom, paragraphs: isInCaption ? [damaged] : [caption]),
                    cell: isInCaption ? nil : [damaged]
                ))
                var table = HwpSynthetic.placed(try Support.table(
                    property: 0, caption: nil, cell: [Support.host(nested, suffix: "")]
                ), treatAsChar: false)
                // 앞 글 아래에는 안 들어가 다음 쪽에 놓인다.
                table.cellArray[0].header.cellProperty?.height = 65000
                let leading = try (0 ..< 20).map { try HwpSynthetic.textParagraph("앞 \($0)") }
                let paginator = HwpPaginator(
                    sections: [Support.section(leading + [Support.host(table)])],
                    index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
                )
                let first = try await paginator.page(at: 0)
                expect(Support.placed(on: try XCTUnwrap(first)).isEmpty) == true
                let pageCount = await paginator.totalPages()
                expect(pageCount) == 2
                let reported = await paginator.unsupportedElements()
                expect(reported.map(\.page)).to(equal([isInCaption ? 2 : 1]), description: "\(isInCaption)")
            }
        }

        /// 캡션에 든 글상자는 흐름이 따로 놓으므로 그 안의 메모 문단은 글상자가 놓인 쪽으로 알린다.
        func testRecoveredMemoInAnObjectOfACaptionIsReportedWhereTheObjectIs() async throws {
            var damaged = try HwpSynthetic.textParagraph("안쪽")
            damaged.memoParagraphGroups = [[CoreHwp.HwpParagraph.parseFailurePlaceholder(
                record: HwpRecord(tagId: 66, level: 1, payload: Data()), error: .invalidRecordTree(reason: "손상")
            )]]
            var textbox = try HwpSynthetic.inlineTextboxObject(width: 5000, height: 2000, text: "")
            textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [damaged]
            var caption = HwpSynthetic.paragraphWithInlineControl(prefix: "표", suffix: "")
            caption.ctrlHeaderArray = [.genShapeObject(textbox)]
            let table = HwpSynthetic.placed(try Support.table(
                rows: 80, caption: Support.caption(.top, paragraphs: [caption])
            ), treatAsChar: false)
            let paginator = HwpPaginator(
                sections: [Support.section([Support.host(table, suffix: "")])],
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            let pageCount = await paginator.totalPages()
            expect(pageCount).to(beGreaterThan(1))
            let reported = await paginator.unsupportedElements()
            expect(reported.map(\.page)) == [pageCount]
        }

        /// 그리지 못하는 개체도 캡션이 있는 쪽으로 알린다. 흐름이 따로 놓는 표와 글상자는 그것이 놓인 쪽이다.
        func testObjectInACaptionIsReportedWhereItWouldBe() async throws {
            var caption = HwpSynthetic.paragraphWithInlineControl(prefix: "표", suffix: "")
            let undrawn = CoreHwp.HwpCtrlId.notImplemented(CoreHwp.HwpCtrlHeader(
                ctrlId: CoreHwp.HwpCommonCtrlId.rectangle.rawValue, rawPayload: Data()
            ))
            var nested = HwpSynthetic.paragraphWithInlineControl(prefix: "안쪽", suffix: "")
            nested.ctrlHeaderArray = [undrawn]
            // 각주에는 흐름이 없어 수식도 그려지지 않는다.
            var equation = nested
            equation.ctrlHeaderArray = [.equation(CoreHwp.HwpShapeControl(
                ctrlId: .equation, commonCtrlProperty: CoreHwp.HwpCommonCtrlProperty(),
                rawPayload: Data(), rawTrailing: Data(), shapeComponentArray: [], eqEditArray: [],
                eqEditRecords: [], ctrlDataRecords: [], unknownChildren: []
            ))]
            var textbox = try HwpSynthetic.inlineTextboxObject(width: 5000, height: 2000, text: "")
            textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [nested]
            for (control, page) in [
                (undrawn, 1),
                (try XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: [nested])), 1),
                (try XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: [equation])), 1),
                (.genShapeObject(textbox), 3),
                (.table(try Support.table(caption: nil, cell: [heading().0])), 3),
            ] {
                caption.ctrlHeaderArray = [control]
                var table = HwpSynthetic.placed(try Support.table(
                    rows: 80, caption: Support.caption(.top, paragraphs: [caption])
                ), treatAsChar: false)
                table.commonCtrlProperty.verticalOffset = 1000
                let paginator = HwpPaginator(
                    sections: [Support.section([Support.host(table, suffix: "")])],
                    index: try heading().1, fontResolver: .testDeterministic
                )
                let pageCount = await paginator.totalPages()
                expect(pageCount) == 3
                let reported = await paginator.unsupportedElements()
                expect(Set(reported.map(\.page))) == [page]
            }
        }

        /// 표가 쪽을 채워 글이 다음 쪽으로 간 문단에서 이어 조판해도 캡션의 쪽을 잊지 않는다.
        func testPageOfTheCaptionSurvivesACheckpoint() async throws {
            let (heading, index) = try heading()
            var checked = 0
            for rows in 60 ..< 80 {
                let table = HwpSynthetic.placed(try Support.table(
                    rows: rows, caption: Support.caption(.bottom, paragraphs: [heading])
                ), treatAsChar: false)
                let sections = [Support.section([Support.host(table, suffix: "뒤에 오는 글")])]
                func paginator() -> HwpPaginator {
                    HwpPaginator(
                        sections: sections, index: index, fontResolver: .testDeterministic,
                        imageStore: HwpImageStore(), shared: HwpPaginatorSharedInput(absoluteCacheMode: false)
                    )
                }
                let first = try await paginator().advancePage(stop: HwpLayoutStopToken())
                // 표는 두 쪽에 걸치고 글만 셋째 쪽으로 가는 행 수를 고른다.
                guard first.end == .page, first.pages.count == 2, first.unsupported.isEmpty,
                      let checkpoint = first.checkpoints.last
                else { continue }
                expect(checkpoint.state.tablesPlacedBeforeText) == [0: 1]
                let resumed = paginator()
                await resumed.resume(from: checkpoint, pages: first.pages)
                let second = try await resumed.advancePage(stop: HwpLayoutStopToken())
                expect(second.unsupported.map(\.page)).to(equal([2]), description: "\(rows)")
                checked += 1
            }
            expect(checked) > 0
        }
    }
#endif
