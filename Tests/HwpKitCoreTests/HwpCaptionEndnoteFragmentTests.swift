import CoreGraphics
@testable import CoreHwp
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 줄에 캡션 표가 있는, 여러 조각으로 나뉘는 문단을 만들고 놓는다.
    protocol HwpCaptionNoteFragments {}

    extension HwpCaptionNoteFragments {
        /// 번호로 시작하는 각주 문단.
        func note(_ text: String) -> [CoreHwp.HwpParagraph] {
            [HwpSynthetic.noteParagraph(
                " \(text)", autoNumber: HwpSynthetic.autoNumberControl(kind: 1, decorationTail: ")")
            )]
        }

        func table(_ caption: CoreHwp.HwpCaption?, isNoted: Bool) throws -> CoreHwp.HwpCtrlId {
            .table(HwpSynthetic.placed(try TableCaptionSupport.table(caption: caption, cell: [
                isNoted ? TableCaptionSupport.noted("칸", note: note("칸 각주"))
                    : HwpSynthetic.textParagraph("칸"),
            ])))
        }

        func textbox(_ kind: CoreHwp.HwpOtherCtrlId?) throws -> CoreHwp.HwpCtrlId {
            var textbox = try HwpSynthetic.inlineTextboxObject(width: 5000, height: 2000, text: "상자")
            if let kind {
                textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray[0] = try TableCaptionSupport.noted(
                    "상자", kind, note: note("상자 각주")
                )
            }
            return .genShapeObject(textbox)
        }

        /// 저장된 쪽 나눔대로 둘째 줄 뒤에서 나뉘는 넉 줄 문단. 개체는 둘째와 셋째 줄에 있다.
        func pages(_ controls: [CoreHwp.HwpCtrlId], numberingMode: UInt32 = 0) async throws -> [HwpPage] {
            var host = try HwpSynthetic.splitParagraphWithControlMarkers(
                lines: [(10, false), (5, true), (5, controls.count > 1), (10, false)],
                segments: [(60000, 1000, 0), (61600, 4400, 11), (0, 4400, 25), (5000, 1000, 39)], markerCode: 11
            )
            host.ctrlHeaderArray = controls
            return try await pages(host: host, numberingMode: numberingMode)
        }

        /// 저장된 쪽 나눔대로 놓은 `host`와 그 뒤 문단.
        func pages(host: CoreHwp.HwpParagraph, numberingMode: UInt32) async throws -> [HwpPage] {
            let tail = try HwpSynthetic.lineSegParagraph("뒤", segments: [(location: 9000, height: 1000)])
            let paginator = HwpPaginator(
                sections: [TableCaptionSupport.section(
                    [host, tail], sectionDef: HwpSynthetic.sectionDef(footnoteNumberingMode: numberingMode)
                )],
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic,
                imageStore: HwpImageStore(), shared: HwpPaginatorSharedInput(absoluteCacheMode: true)
            )
            var pages: [HwpPage] = []
            while let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        func notes(on page: HwpPage) -> [String] {
            page.blocks.filter { $0.kind == .footnote }.compactMap { $0.attributedString?.string }
        }
    }

    /// 여러 조각으로 나뉘는 문단의 줄에 캡션 표가 있을 때 미주를 싣는 차례와 본문의 참조.
    final class HwpCaptionEndnoteFragmentTests: XCTestCase, HwpCaptionNoteFragments {
        private typealias Support = TableCaptionSupport

        /// 앞 조각에 놓은 개체의 미주는 각주의 번호 방식과 상관없이 문단에 놓인 차례로 싣는다.
        func testEndnotesDoNotFollowTheNumberingOfFootnotes() async throws {
            let direct = try XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note("직접 미주")))
            let table = try CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(Support.table(
                caption: Support.caption(.bottom), cell: [Support.noted("칸", .endnote, note: note("칸 미주"))]
            )))
            let textbox = try textbox(.endnote)
            for (controls, markers, expected) in [
                ([table, textbox, direct], [11, 11, 17], ["칸 미주", "상자 각주", "직접 미주"]),
                ([textbox, direct, table], [11, 17, 11], ["상자 각주", "직접 미주", "칸 미주"]),
                ([direct, table, textbox], [17, 11, 11], ["직접 미주", "칸 미주", "상자 각주"]),
            ] {
                for numberingMode in [UInt32(0), 1, 2] {
                    var host = try HwpSynthetic.splitParagraphWithControlMarkers(
                        lines: [(5, true), (5, true), (5, true), (10, false)],
                        segments: [(50000, 4400, 0), (56000, 4400, 14), (62000, 4400, 28), (0, 1000, 42)],
                        markerCode: 11
                    )
                    host.ctrlHeaderArray = controls
                    let indices = host.paraText?.charArray.indices.filter {
                        host.paraText?.charArray[$0].type == .extended
                    } ?? []
                    for (index, marker) in zip(indices, markers) {
                        host.paraText?.charArray[index] = .init(type: .extended, value: CoreHwp.WCHAR(marker))
                    }
                    let pages = try await pages(host: host, numberingMode: numberingMode)
                    let texts = Support.texts(on: pages)
                    let notes = texts.filter { $0.contains("각주") || $0.contains("미주") }
                    let name = "\(numberingMode) \(expected)"
                    expect(notes).to(equal(expected.enumerated().map { "\($0.offset + 1)) \($0.element)" }),
                                     description: name)
                    // 본문의 참조도 직접 미주와 같은 번호다.
                    let number = try XCTUnwrap(expected.firstIndex(of: "직접 미주")) + 1
                    expect(texts.first { $0.hasPrefix("가") }).to(contain("\(number))"), description: name)
                }
            }
        }

        /// 앞 조각에 놓은 글상자의 미주는 한 번만 싣는다.
        func testEndnotesInAnEarlierFragmentAreCollectedOnce() async throws {
            for numberingMode in [UInt32(0), 2] {
                let pages = try await pages(
                    [textbox(.endnote), table(Support.caption(.bottom), isNoted: true)], numberingMode: numberingMode
                )
                expect(pages.prefix(2).map { Support.placed(on: $0).count })
                    .to(equal([1, 2]), description: "\(numberingMode)")
                expect(Support.texts(on: pages).filter { $0.contains("상자 각주") }.count) == 1
            }
        }

        /// 저장된 쪽 나눔은 글상자를 앞 조각에 두는데 그려진 줄은 다음 조각이라도 미주를 한 번 싣고, 뒤의 번호도 잇는다.
        func testEndnotesOfAnObjectDrawnAfterItsSavedFragmentAreKept() async throws {
            for numberingMode in [UInt32(0), 1, 2] {
                // 둘째 조각의 저장된 시작 글자. 글상자의 표식은 11번째다.
                for secondStart in [UInt32(6), 19] {
                    var host = try HwpSynthetic.splitParagraphWithControlMarkers(
                        lines: [(5, false), (5, true), (5, true)],
                        segments: [(60000, 1000, 0), (30000, 4400, secondStart), (0, 4400, 20)], markerCode: 11
                    )
                    host.ctrlHeaderArray = try [
                        textbox(.endnote), .table(HwpSynthetic.placed(Support.table(
                            caption: Support.caption(.bottom),
                            cell: [Support.noted("칸", .endnote, note: note("칸 미주"))]
                        ))),
                    ]
                    let pages = try await pages(host: host, numberingMode: numberingMode)
                    let name = "\(numberingMode) \(secondStart)"
                    expect(pages.prefix(3).map { Support.placed(on: $0).count })
                        .to(equal([0, 1, 2]), description: name)
                    expect(Support.texts(on: pages).filter { $0.contains("각주") || $0.contains("미주") })
                        .to(equal(["1) 상자 각주", "2) 칸 미주"]), description: name)
                }
            }
        }

        /// 저장된 쪽 나눔이 캡션 표를 그려진 자리와 다른 조각에 두어도 셀 미주는 문단에 놓인 차례로 싣는다.
        func testCellEndnotesDoNotFollowTheFragments() async throws {
            for numberingMode in [UInt32(0), 1, 2] {
                // 둘째 조각의 저장된 시작 글자. 표의 표식은 11번째다.
                for secondStart in [UInt32(6), 19] {
                    var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                        lines: [(5, []), (5, [11, 17]), (5, [])],
                        segments: [(60000, 1000, 0), (30000, 4400, secondStart), (0, 1000, 28)]
                    )
                    host.ctrlHeaderArray = try [
                        .table(HwpSynthetic.placed(Support.table(
                            caption: Support.caption(.bottom),
                            cell: [Support.noted("칸", .endnote, note: note("칸 미주"))]
                        ))),
                        XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note("직접 미주"))),
                    ]
                    let pages = try await pages(host: host, numberingMode: numberingMode)
                    let name = "\(numberingMode) \(secondStart)"
                    expect(pages.prefix(3).map { Support.placed(on: $0).count })
                        .to(equal([0, 2, 0]), description: name)
                    let texts = Support.texts(on: pages)
                    expect(texts.filter { $0.contains("미주") })
                        .to(equal(["1) 칸 미주", "2) 직접 미주"]), description: name)
                    expect(texts.filter { $0.hasPrefix("가") }.joined()).to(contain("2)"), description: name)
                }
            }
        }

        /// 캡션 표가 저장된 자리보다 앞 조각에 그려져도 셀 미주는 문단에 놓인 차례로 싣는다.
        func testCellEndnotesOfATableDrawnBeforeItsSavedFragment() async throws {
            for numberingMode in [UInt32(0), 1, 2] {
                var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                    lines: [(5, []), (5, [11, 17]), (5, [])],
                    segments: [(56000, 1000, 0), (57600, 4400, 6), (0, 4400, 28)]
                )
                host.ctrlHeaderArray = try [
                    .table(HwpSynthetic.placed(Support.table(
                        caption: Support.caption(.bottom), cell: [Support.noted("칸", .endnote, note: note("칸 미주"))]
                    ))),
                    XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note("직접 미주"))),
                ]
                let texts = try await Support.texts(on: pages(host: host, numberingMode: numberingMode))
                expect(texts.filter { $0.contains("미주") })
                    .to(equal(["1) 칸 미주", "2) 직접 미주"]), description: "\(numberingMode)")
                expect(texts.filter { $0.hasPrefix("가") }.joined())
                    .to(contain("2)"), description: "\(numberingMode)")
            }
        }

        /// 저장된 줄이 없는 문단이 각주가 있는 캡션 표 앞에서 나뉘어도, 앞 조각에 있는 글상자의 미주는 한 번만 싣고 본문의
        /// 참조도 같은 번호를 쓴다.
        func testEndnotesBeforeTheSplitAreCollectedOnce() async throws {
            for numberingMode in [UInt32(0), 1, 2] {
                var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                    lines: [(5, [11]), (5, [17])] + Array(repeating: (5, []), count: 10) + [(5, [11])],
                    segments: []
                )
                host.ctrlHeaderArray = try [
                    textbox(.endnote),
                    XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note("직접 미주"))),
                    table(Support.caption(.bottom), isNoted: true),
                ]
                let pages = try await Support.pages(
                    [host], sectionDef: HwpSynthetic.sectionDef(pageHeight: 33920, footnoteNumberingMode: numberingMode)
                )
                let texts = pages.map { Support.texts(on: [$0]) }, name = "\(numberingMode)"
                let body = texts.map { $0.filter { $0.hasPrefix("가") }.joined() }
                expect(body.prefix(2)).to(allPass { !$0.isEmpty }, description: name)
                expect(body.first).to(contain("2)"), description: name)
                expect(texts.joined().filter { $0.contains("상자 각주") || $0.contains("미주") })
                    .to(equal(["1) 상자 각주", "2) 직접 미주"]), description: name)
            }
        }

        /// 글상자 `count`겹 안에 놓은 `control`.
        private func boxed(_ control: CoreHwp.HwpCtrlId, _ count: Int) throws -> CoreHwp.HwpCtrlId {
            try (0 ..< count).reduce(control) { control, _ in
                var textbox = try HwpSynthetic.inlineTextboxObject(width: 20000, height: 5000, text: "상자")
                var inner = HwpSynthetic.paragraphWithInlineControl(prefix: "안", suffix: "")
                inner.ctrlHeaderArray = [control]
                textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [inner]
                return .genShapeObject(textbox)
            }
        }

        /// 글상자 안의 표는 흐름이 따로 놓는다. 본문에서든 캡션 표의 칸에서든, 흐름이 내려오는 데까지의 글상자에 든 표의
        /// 미주를 빠뜨리지 않는다. 그리지 않는 표의 것은 싣지 않는다.
        func testEndnotesOfTablesInNestedTextboxesFollowTheTables() async throws {
            let noted = try CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(Support.table(
                caption: nil, cell: [Support.noted("속", .endnote, note: note("안쪽 미주"))]
            )))
            let direct = try XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note("직접 미주")))
            for isInCell in [false, true] {
                for depth in 0 ... 4 {
                    var cell = HwpSynthetic.paragraphWithInlineControl(prefix: "칸", suffix: "")
                    cell.ctrlHeaderArray = try [boxed(noted, depth)]
                    let captioned = try CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(Support.table(
                        caption: Support.caption(.bottom), cell: [isInCell ? cell : HwpSynthetic.textParagraph("칸")]
                    )))
                    var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                        lines: isInCell ? [(5, [11]), (5, [17])] : [(5, [11]), (5, [11]), (5, [17])], segments: []
                    )
                    host.ctrlHeaderArray = try [captioned] + (isInCell ? [] : [boxed(noted, depth)]) + [direct]
                    let texts = try await Support.texts(on: Support.pages([host]))
                    let isDrawn = depth <= (isInCell ? 2 : 3), name = "\(isInCell) \(depth)"
                    expect(texts.contains { $0.hasPrefix("속") }).to(equal(isDrawn), description: name)
                    expect(texts.filter { $0.contains("미주") }).to(
                        equal(isDrawn ? ["1) 안쪽 미주", "2) 직접 미주"] : ["1) 직접 미주"]), description: name
                    )
                }
            }
        }

        /// 칸이 너무 많아 그리지 않는 표의 미주는 줄에 있든, 칸이나 각주 안에 있든 싣지 않는다.
        func testEndnotesOfATableTooLargeToDrawAreNotCollected() async throws {
            var huge = try HwpSynthetic.placed(Support.table(
                caption: nil, cell: [Support.noted("큰", .endnote, note: note("큰 표의 미주"))]
            ))
            (huge.tableProperty.rowCount, huge.tableProperty.columnCount) = (2000, 2000)
            let direct = try XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note("직접 미주")))
            for place in 0 ..< 3 {
                var holder = HwpSynthetic.paragraphWithInlineControl(prefix: "칸", suffix: "")
                holder.ctrlHeaderArray = [.table(huge)]
                let captioned = try CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(Support.table(
                    caption: Support.caption(.bottom), cell: [place == 1 ? holder : HwpSynthetic.textParagraph("칸")]
                )))
                let noted = try XCTUnwrap(HwpSynthetic.noteControl(.footnote, paragraphs: [holder]))
                var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                    lines: [(5, [11]), (5, [place == 2 ? 17 : 11]), (5, [17])], segments: []
                )
                host.ctrlHeaderArray = [captioned, place == 2 ? noted : .table(huge), direct]
                let texts = try await Support.texts(on: Support.pages([host]))
                expect(texts.filter { $0.contains("미주") }).to(equal(["1) 직접 미주"]), description: "\(place)")
            }
        }

        /// 머리말과 꼬리말의 표는 그리지 않으므로, 그 안의 미주는 싣지도 번호를 매기지도 않는다. 글은 그리므로 거기 달린
        /// 것은 종전대로 싣는다.
        func testEndnotesOfTablesInPageChromeAreNotCollected() async throws {
            let noted = try CoreHwp.HwpCtrlId.table(HwpSynthetic.placed(Support.table(
                caption: nil, cell: [Support.noted("속", .endnote, note: note("표의 미주"))]
            )))
            var holder = HwpSynthetic.paragraphWithInlineControl(prefix: "머리", suffix: "")
            for isHeader in [true, false] {
                for (inner, expected) in try [
                    (noted, ["1) 직접 미주"]), (boxed(noted, 1), ["1) 직접 미주"]),
                    (XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note("글의 미주"))), [
                        "1) 글의 미주", "2) 직접 미주",
                    ]),
                ] {
                    holder.ctrlHeaderArray = [inner]
                    let list = HwpSynthetic.listControl(ctrlId: isHeader ? .header : .footer, paragraphs: [holder])
                    var host = try HwpSynthetic.splitParagraphWithMixedMarkers(
                        lines: [(5, [16]), (5, [11]), (5, [17])], segments: []
                    )
                    host.ctrlHeaderArray = try [
                        isHeader ? .header(list) : .footer(list), table(Support.caption(.bottom), isNoted: false),
                        XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note("직접 미주"))),
                    ]
                    let texts = try await Support.texts(on: Support.pages([host]))
                    expect(texts.filter { $0.contains("미주") }).to(equal(expected), description: "\(isHeader)")
                }
            }
        }

        /// 직접 각주를 걷을 범위와 그려진 범위가 떨어져 있으면 사이의 컨트롤은 훑지 않는다. 조각마다 훑으면 조각과
        /// 컨트롤이 많은 문서가 멈춘다.
        func testFragmentsSkipTheControlsBetweenTheirRanges() {
            typealias Coordinator = HwpFootnoteCoordinator
            expect(Coordinator.ordinals(in: 90 ..< 92, or: 3 ..< 5)) == [3 ..< 5, 90 ..< 92]
            expect(Coordinator.ordinals(in: 3 ..< 5, or: 100 ..< 100).joined().map { $0 }) == [3, 4]
            expect(Coordinator.ordinals(in: 3 ..< 8, or: 5 ..< 10)) == [3 ..< 10]
            expect(Coordinator.ordinals(in: 5 ..< 10, or: 6 ..< 7)) == [5 ..< 10]
            expect(Coordinator.ordinals(in: 5 ..< 7, or: 3 ..< 5).joined().map { $0 }) == [3, 4, 5, 6]
        }

        /// 조각의 참조 번호는 그 조각의 서수만 꺼낸다. 조각마다 문단의 미주를 다 옮기면 조각과 미주가 많은 문서가 멈춘다.
        func testFragmentNumbersHoldOnlyTheirOwnOrdinals() throws {
            var host = try HwpSynthetic.textParagraph("가")
            host.ctrlHeaderArray = try [table(Support.caption(.bottom), isNoted: false), textbox(.endnote)]
                + (0 ..< 40).map { ordinal in
                    try XCTUnwrap(HwpSynthetic.noteControl(
                        ordinal.isMultiple(of: 2) ? .endnote : .footnote, paragraphs: note("노트 \(ordinal)")
                    ))
                }
            var coordinator = HwpFootnoteCoordinator(
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            (coordinator.footnoteCounter, coordinator.endnoteCounter) = (1, 1)
            let environment = HwpFootnoteCoordinator.Environment(
                contentWidth: 400, footnoteShape: nil, sizeResolver: nil, continuesAtCacheBreaks: true
            )
            func numbers(_ ordinals: Range<Int>?) -> [Int: Int] {
                coordinator.directNoteNumbers(
                    from: host, ordinals: ordinals, collectsNested: false, environment: environment,
                    childParagraphs: HwpPaginator.noteParagraphs(of:)
                )
            }
            expect(numbers(nil)).to(beEmpty())
            coordinator.holdEndnotes(of: host, childParagraphs: HwpPaginator.noteParagraphs(of:))
            // 글상자의 미주가 1번이다. 각주는 앞 조각이 걷은 뒤의 번호부터다.
            expect(numbers(2 ..< 5)) == [2: 2, 3: 1, 4: 3]
            expect(numbers(6 ..< 7)) == [6: 4]
            expect(numbers(0 ..< 0)).to(beEmpty())
            expect(numbers(nil).count) == 40
        }

        /// 저장된 줄이 없는 문단이 캡션 표의 앞이나 뒤에서 나뉘어도 미주는 문단에 놓인 차례로 한 번씩 싣고, 본문의 참조도
        /// 같은 번호를 쓴다.
        func testEndnotesOfAFlowParagraphFollowTheText() async throws {
            for numberingMode in [UInt32(0), 1, 2] {
                for (leading, trailing) in [(10, 0), (0, 14), (4, 14), (0, 0)] {
                    let plain: (Int, [CoreHwp.WCHAR]) = (5, []), object: (Int, [CoreHwp.WCHAR]) = (5, [11])
                    var lines = [object] + Array(repeating: plain, count: leading)
                    lines += [object] + Array(repeating: plain, count: trailing) + [(5, [17])]
                    var host = try HwpSynthetic.splitParagraphWithMixedMarkers(lines: lines, segments: [])
                    host.ctrlHeaderArray = try [
                        textbox(.endnote),
                        .table(HwpSynthetic.placed(Support.table(
                            caption: Support.caption(.bottom),
                            cell: [Support.noted("칸", .endnote, note: note("칸 미주"))]
                        ))),
                        XCTUnwrap(HwpSynthetic.noteControl(.endnote, paragraphs: note("직접 미주"))),
                    ]
                    let pages = try await Support.pages([host], sectionDef: HwpSynthetic.sectionDef(
                        pageHeight: 33920, footnoteNumberingMode: numberingMode
                    ))
                    let texts = pages.map { Support.texts(on: [$0]) }
                    let name = "\(numberingMode) \(leading) \(trailing)"
                    let body = texts.map { $0.filter { $0.hasPrefix("가") }.joined() }.filter { !$0.isEmpty }
                    expect(body.count).to(equal(leading + trailing > 0 ? 2 : 1), description: name)
                    expect(body.last).to(contain("3)"), description: name)
                    expect(texts.joined().filter { $0.contains("상자 각주") || $0.contains("미주") })
                        .to(equal(["1) 상자 각주", "2) 칸 미주", "3) 직접 미주"]), description: name)
                }
            }
        }
    }
#endif
