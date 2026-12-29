import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 절대 캐시로 놓인 **빈** 문단의 자리 차지 표가 글줄 뒤에서는 쪽을 넘을 때 — 한글 12.30은 문단
    /// 상단부터 놓고 쪽 끝에서 나눈다 (2026-12-25 실측: 공개 문서 `issue_157.hwpx`와 헌법주석 구역
    /// 22 문단 201·구역 25 문단 45의 발췌본). 종전에는 표가 빈 줄 뒤로 밀려 다음 쪽에서 시작했다.
    final class HwpCachedTablePageEndTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 캐시가 절대 y인 문서 — 본문 742.68pt, 앵커는 16pt 자리의 한 줄, 뒤 문단은 `follower` 자리.
        /// 절대 캐시 판정은 첫 줄 위치가 0보다 큰 문단이 다수일 때라 꼬리 문단 셋을 붙인다.
        private static func pages(
            anchorText: String = "",
            anchorControls: [CoreHwp.HwpCtrlId] = [],
            rowCount: Int,
            pageBreakProperty: UInt32 = 2,
            verticalOffset: Int32 = 0,
            cellSpacing: CoreHwp.HWPUNIT16 = 0,
            follower: Int32 = 0
        ) async throws -> [HwpPage] {
            var host = try Support.host(
                rowCount: rowCount, pageBreakProperty: pageBreakProperty,
                textWrap: .topAndBottom, verticalOffset: verticalOffset
            )
            if case var .table(table)? = host.ctrlHeaderArray?.first {
                table.tableProperty.cellSpacing = cellSpacing
                host.ctrlHeaderArray = [.table(table)]
            }
            host.ctrlHeaderArray = anchorControls + (host.ctrlHeaderArray ?? [])
            return try await pages(host: host, anchorText: anchorText, follower: follower)
        }

        /// `source`의 컨트롤을 품은 앵커 문단의 문서.
        private static func pages(
            host source: CoreHwp.HwpParagraph, anchorText: String = "", follower: Int32 = 0
        ) async throws -> [HwpPage] {
            var host = try HwpSynthetic.lineSegParagraph(
                anchorText, segments: [(location: 1600, height: 1000)]
            )
            host.ctrlHeaderArray = source.ctrlHeaderArray
            let tail = try (1 ... 3).map {
                try HwpSynthetic.lineSegParagraph(
                    "꼬리 \($0)", segments: [(location: follower + 1600 * Int32($0), height: 1000)]
                )
            }
            return try await Support.pages(pageHeight: 84188, bodyParagraphs: [
                host,
                try HwpSynthetic.lineSegParagraph(
                    "뒤 문단", segments: [(location: follower, height: 1000)]
                ),
            ] + tail)
        }

        /// 표(24행 720pt + 여백 5.66)는 빈 앵커 줄(16pt) 뒤에는 안 들어가고 앵커 상단부터면 들어간다
        /// — 쪽을 넘기지 않는다.
        func testTableStartsAtTheEmptyAnchorLineInsteadOfTheNextPage() async throws {
            let pages = try await Self.pages(rowCount: 24)
            let table = try XCTUnwrap(Support.tables(on: pages[0]).first)
            expect(table.frame.minY)
                .to(beCloseTo(Support.bodyTop(of: pages[0]) + 16 + 2.83, within: 0.01))
            expect(table.table.rows.count) == 24
            expect(pages.count) == 2
            expect(pages.dropFirst().flatMap { Support.tables(on: $0) }).to(beEmpty())
        }

        /// 문단 상단부터도 다 안 들어가면 쪽 끝에서 나누고, 뒤 문단은 캐시가 비워 둔 자리에 놓인다 —
        /// 이어진 조각과 겹치지 않는다.
        func testTableIsSplitAndTheFollowerKeepsItsCachedPlace() async throws {
            // 첫 쪽 726.68 − 5.66 = 721.02pt → 24행(720pt). 남은 4행 120pt + 여백 5.66 = 125.66.
            let pages = try await Self.pages(rowCount: 28, follower: 12566)
            expect(pages.count) == 2
            guard pages.count == 2 else { return }
            expect(pages.map { Support.tables(on: $0).first?.table.rows.count }).to(equal([24, 4]))
            let rest = try XCTUnwrap(Support.tables(on: pages[1]).first)
            let follower = try XCTUnwrap(pages[1].blocks.first {
                $0.attributedString?.string.contains("뒤 문단") == true
            })
            expect(follower.frame.minY).to(beCloseTo(rest.frame.maxY + 2.83, within: 0.02))
        }

        /// 보이는 것이 없는 컨트롤만 든 앵커도 빈 문단이다 — 한글 12.30 실측 (2026-12-25): 책갈피·찾아보기
        /// 표시·새 번호.
        func testInvisibleControlsLeaveTheAnchorEmpty() async throws {
            guard case let .bookmark(mark) = HwpSynthetic.bookmarkControl(nil) else {
                return fail("책갈피 컨트롤이 아니다")
            }
            for (label, control) in [
                ("책갈피", CoreHwp.HwpCtrlId.bookmark(mark)), ("찾아보기", .indexmark(mark)),
                ("새 번호", .newNumber(mark)),
            ] {
                let pages = try await Self.pages(anchorControls: [control], rowCount: 24)
                let table = try XCTUnwrap(Support.tables(on: pages[0]).first)
                expect(table.frame.minY).to(
                    beCloseTo(Support.bodyTop(of: pages[0]) + 16 + 2.83, within: 0.01),
                    description: label
                )
            }
        }

        /// 그리지 않는 글자만 든 앵커도 빈 문단이다 — 하이픈(24)·묶음 빈칸(30)·고정폭 빈칸(31).
        func testBlankCharactersLeaveTheAnchorEmpty() async throws {
            for blank in ["\u{18}", "\u{1E}", "\u{1F}", " \u{1E}\u{3000}"] {
                let pages = try await Self.pages(anchorText: blank, rowCount: 24)
                let table = try XCTUnwrap(Support.tables(on: pages[0]).first)
                expect(table.frame.minY).to(
                    beCloseTo(Support.bodyTop(of: pages[0]) + 16 + 2.83, within: 0.01),
                    description: blank.unicodeScalars.map { String($0.value) }.joined(separator: ",")
                )
            }
        }

        // MARK: 대상이 아닌 것

        /// 글줄 뒤에 들어가는 표는 종전 자리다.
        func testTableThatFitsBelowTheLineIsNotMoved() async throws {
            let pages = try await Self.pages(rowCount: 5, follower: 20000)
            let table = try XCTUnwrap(Support.tables(on: pages[0]).first)
            expect(table.frame.minY) >= Support.bodyTop(of: pages[0]) + 32
        }

        /// 들어가는지는 실제로 낼 표 높이로 본다 — 셀 간격이 있는 표의 첫 행 앞 간격은 내지 않는다.
        func testFitIgnoresTheSpacingAboveTheFirstRow() async throws {
            // 앵커 줄 뒤에 남는 자리는 710.68pt. 23행 690pt + 행 사이 간격 22칸(20.46pt)은 들어가지만 첫 행
            // 앞 한 칸(0.93pt)까지 세면 안 들어간다.
            let pages = try await Self.pages(rowCount: 23, cellSpacing: 93, follower: 72000)
            let table = try XCTUnwrap(Support.tables(on: pages[0]).first)
            expect(table.table.rows.count) == 23
            expect(table.frame.height).to(beCloseTo(710.46, within: 0.1))
            expect(table.frame.minY) >= Support.bodyTop(of: pages[0]) + 32
        }

        /// 앵커 줄 뒤의 자리에 꼭 맞는 표도 옮기지 않는다 (PR 리뷰) — 행 자리를 더하며 생긴 소수 오차로 안 들어간다고
        /// 보면 앵커 줄로 되감는다. 23행 690pt + 행 사이 간격 22칸(20.68pt)은 남는 자리 710.68pt와 같다.
        func testTableThatExactlyFitsStaysBehindTheAnchorLine() async throws {
            let pages = try await Self.pages(rowCount: 23, cellSpacing: 94, follower: 72000)
            let table = try XCTUnwrap(Support.tables(on: pages[0]).first)
            expect(table.table.rows.count) == 23
            expect(table.frame.minY) >= Support.bodyTop(of: pages[0]) + 32
        }

        /// 표만은 빈 줄 뒤에 들어가도 제 칸 각주까지는 안 들어가면 문단 상단에서 시작한다 (PR 리뷰) — 배치는 각주
        /// 자리를 비우므로, 표 높이로만 보면 한 줄 때문에 표가 통째로 다음 쪽으로 밀린다. 각주까지 들어가면 줄 뒤
        /// 그대로다.
        func testFitCountsTheNotesOfTheCells() async throws {
            for pageBreak in [UInt32(1), 2] {
                for (rowHeight, noteCount, startsAtTop) in [
                    (CoreHwp.HWPUNIT(69000), 1, true), (69000, 0, false), (60000, 1, false),
                ] {
                    var cell = try HwpSynthetic.textParagraph("칸")
                    if noteCount > 0 {
                        cell = try Support.noted(cell, lineCount: noteCount)
                    }
                    let pages = try await Self.pages(
                        host: Support.host(
                            rowHeights: [rowHeight], cells: [[cell]], pageBreakProperty: pageBreak
                        )
                    )
                    let label = "나눔 \(pageBreak), 행 \(rowHeight), 각주 \(noteCount)"
                    let table = try XCTUnwrap(Support.tables(on: pages[0]).first, label)
                    expect(table.frame.minY < Support.bodyTop(of: pages[0]) + 32)
                        .to(equal(startsAtTop), description: label)
                    expect(table.frame.height)
                        .to(beCloseTo(CGFloat(rowHeight) / 100, within: 0.1), description: label)
                    expect(Support.notes(on: pages[0]).isEmpty)
                        .to(equal(noteCount == 0), description: label)
                    for note in Support.notes(on: pages[0]) {
                        expect(note.frame.minY).to(
                            beGreaterThanOrEqualTo(table.frame.maxY - 0.01), description: label
                        )
                    }
                }
            }
        }

        /// 앵커 줄에 글이 보이면 그 줄을 덮지 않는다.
        func testVisibleAnchorTextIsNotCovered() async throws {
            let pages = try await Self.pages(anchorText: "앵커", rowCount: 24)
            let table = try XCTUnwrap(pages.lazy.compactMap { Support.tables(on: $0).first }.first)
            expect(table.frame.minY) >= Support.bodyTop(of: pages[0]) + 32
        }

        /// 글이 없어도 번호·글머리표가 보이는 앵커 줄은 덮지 않는다 — 번호 줄은 이미 캐시 자리에
        /// 그려졌다.
        func testGeneratedLabelOfTheAnchorLineIsNotCovered() async throws {
            var host = try HwpSynthetic.lineSegParagraph(
                "", segments: [(location: 1600, height: 1000)]
            )
            host.paraHeader = try HwpSynthetic.outlineParaHeader(paraShapeId: 11, paraStyleId: 0)
            host.ctrlHeaderArray = try Support.host(rowCount: 24, textWrap: .topAndBottom)
                .ctrlHeaderArray
            let tail = try (1 ... 4).map {
                try HwpSynthetic.lineSegParagraph(
                    "꼬리 \($0)", segments: [(location: 1600 * Int32($0), height: 1000)]
                )
            }
            let paginator = HwpSynthetic.outlinePaginator(
                bodyParagraphs: [host] + tail,
                index: HwpSynthetic.numberingIndex(
                    numberings: [0: HwpSynthetic.numberingDefinition()]
                ),
                pageHeight: 84188
            )
            let rendered = try await paginator.page(at: 0)
            let page = try XCTUnwrap(rendered)
            let label = try XCTUnwrap(page.blocks.first {
                $0.attributedString?.string.contains("1.") == true
            })
            for table in Support.tables(on: page) {
                expect(table.frame.minY) >= label.frame.minY + 10
            }
        }

        /// 글이 없어도 탭의 점선이 그려지는 앵커 줄은 덮지 않는다. 채움이 없는 탭만 든 줄은 빈 줄이다 — 탭 자리마다
        /// 채움이 달라, 렌더러처럼 탭이 실제로 닿은 자리의 것을 본다 (PR 리뷰). 점선은 글자 위치를 옮겨도 그려진다.
        func testTabLeaderOfTheAnchorLineIsNotCovered() async throws {
            for (fills, tabCount, covers) in [
                ([UInt8(3)], 1, false), ([0], 1, true), ([0, 3], 1, true), ([0, 3], 2, false),
                ([3, 0], 1, false), ([0, 3, 0], 1, true),
            ] {
                // 탭 자리는 100pt마다다 (저장값은 두 배).
                var reader = DataReader(Data(
                    [0, 0, 0, 0, UInt8(fills.count), 0, 0, 0] + fills.enumerated().flatMap {
                        let place = UInt32($0.offset + 1) * 20000
                        return [UInt8(place & 0xFF), UInt8(place >> 8 & 0xFF), 0, 0, 0, $0.element, 0, 0]
                    }
                ))
                let tabs = Array(
                    repeating: CoreHwp.HwpChar(type: .inline, value: 9), count: tabCount
                )
                let tabDef = try CoreHwp.HwpTabDef(&reader)
                for location in [Int8(0), 30, -30] {
                    let isCovered = try await Self.coversAnchorLine(
                        of: tabs, tabDef: tabDef, charShape: Self.charShape(location: location)
                    )
                    expect(isCovered).to(
                        equal(covers), description: "채움 \(fills), 탭 \(tabCount)개, 글자 위치 \(location)"
                    )
                }
            }
        }

        /// 점 하나 들어갈 폭도 없는 탭의 점선은 그려지지 않는다 (PR 리뷰) — 점의 간격은 글자 크기를 따라 넓어진다.
        func testTabTooNarrowForOneLeaderDotIsBlank() async throws {
            for (size, covers) in [(Int32(1000), false), (3000, true)] {
                // 탭 자리는 5pt다.
                var reader = DataReader(Data(
                    [0, 0, 0, 0, 1, 0, 0, 0, UInt8(1000 & 0xFF), UInt8(1000 >> 8), 0, 0, 0, 3, 0, 0]
                ))
                let isCovered = try await Self.coversAnchorLine(
                    of: [CoreHwp.HwpChar(type: .inline, value: 9)], tabDef: CoreHwp.HwpTabDef(&reader),
                    charShape: Self.charShape(baseSize: size)
                )
                expect(isCovered).to(equal(covers), description: "\(size / 100)pt")
            }
        }

        /// 빈칸에 씌운 음영·밑줄·취소선도 그려지므로 그 줄을 덮지 않는다. 장식 없는 빈칸과, 장식이 있어도 폭이 없는
        /// 줄은 빈 줄이다.
        func testDecoratedBlanksOfTheAnchorLineAreNotCovered() async throws {
            var plain = CoreHwp.HwpCharShapeProperty()
            plain.strikethrough = 0
            var below = plain, above = plain, through = plain
            below.underlineType = .under
            above.underlineType = .above
            through.strikethrough = 1
            let white = CoreHwp.HwpColor(255, 255, 255)
            let shades: [(CoreHwp.HwpCharShapeProperty, CoreHwp.HwpColor, Bool)] = [
                (plain, white, true), (plain, CoreHwp.HwpColor(255, 255, 0), false),
                (below, white, false), (above, white, false), (through, white, false),
            ]
            for (index, (property, shade, covers)) in shades.enumerated() {
                let shape = Self.charShape(property: property, shade: shade)
                for text in ["   ", "\u{3000}", ""] {
                    let isCovered = try await Self.coversAnchorLine(
                        of: text.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }, charShape: shape
                    )
                    expect(isCovered).to(
                        equal(covers || text.isEmpty), description: "\(index)번 장식, \(text.utf16.count)자"
                    )
                }
            }
        }

        /// 따로 주지 않으면 장식이 없는 글자 모양
        private static func charShape(
            baseSize: Int32 = 1000, location: Int8 = 0,
            property: CoreHwp.HwpCharShapeProperty? = nil,
            shade: CoreHwp.HwpColor = CoreHwp.HwpColor(255, 255, 255)
        ) -> CoreHwp.HwpCharShape {
            var plain = CoreHwp.HwpCharShapeProperty()
            plain.strikethrough = 0
            return CoreHwp.HwpCharShape(
                hwpxFaceId: Array(repeating: 0, count: 7),
                faceScaleX: Array(repeating: 100, count: 7),
                faceSpacing: Array(repeating: 0, count: 7),
                faceRelativeSize: Array(repeating: 100, count: 7),
                faceLocation: Array(repeating: location, count: 7),
                baseSize: baseSize, property: property ?? plain,
                shadowIntervalX: 0, shadowIntervalY: 0,
                faceColor: CoreHwp.HwpColor(), underlineColor: CoreHwp.HwpColor(),
                shadeColor: shade, shadowColor: CoreHwp.HwpColor(),
                borderFillId: nil, strikethroughColor: nil
            )
        }

        /// 글자 대신 `characters`가 든 앵커 줄에 자리 차지 표가 겹쳐 놓이는가.
        private static func coversAnchorLine(
            of characters: [CoreHwp.HwpChar], tabDef: CoreHwp.HwpTabDef? = nil,
            charShape: CoreHwp.HwpCharShape? = nil
        ) async throws -> Bool {
            let index = HwpIndex(
                charShapes: charShape.map { [0: $0] } ?? [:], paraShapes: [0: CoreHwp.HwpParaShape(
                    property1: 0, marginLeft: 0, tabDefId: 1
                )],
                borderFills: [:], tabDefs: tabDef.map { [1: $0] } ?? [:], styles: [:], bullets: [:],
                numberings: [:], binData: [:], faceNamesKorean: [:], faceNamesEnglish: [:],
                faceNamesChinese: [:], faceNamesJapanese: [:], faceNamesEtc: [:],
                faceNamesSymbol: [:], faceNamesUser: [:]
            )
            var host = try HwpSynthetic.lineSegParagraph(
                "", segments: [(location: 1600, height: 1000)]
            )
            host.paraText?.charArray.insert(contentsOf: characters, at: 0)
            host.ctrlHeaderArray = try Support.host(rowCount: 24, textWrap: .topAndBottom)
                .ctrlHeaderArray
            let tail = try (1 ... 4).map {
                try HwpSynthetic.lineSegParagraph(
                    "꼬리 \($0)", segments: [(location: 1600 * Int32($0), height: 1000)]
                )
            }
            let paginator = HwpSynthetic.outlinePaginator(
                bodyParagraphs: [host] + tail, index: index, pageHeight: 84188
            )
            let rendered = try await paginator.page(at: 0)
            let page = try XCTUnwrap(rendered)
            let top = Support.tables(on: page).first?.frame.minY ?? .infinity
            // 앵커 줄 위에는 구역 정의를 실은 같은 높이의 빈 줄이 하나 있다.
            return try top < Support.bodyTop(of: page)
                + 2 * XCTUnwrap(page.blocks.first).frame.height
        }

        /// 나누지 않는 표와 위로 올린 표는 종전대로 둔다.
        func testUnsplittableAndRaisedTablesAreNotMoved() async throws {
            for (mode, offset) in [(UInt32(0), Int32(0)), (UInt32(2), Int32(-500))] {
                let pages = try await Self.pages(
                    rowCount: 24, pageBreakProperty: mode, verticalOffset: offset
                )
                let table = Support.tables(on: pages[0]).first
                expect(table.map { $0.frame.minY >= Support.bodyTop(of: pages[0]) + 32 } ?? true)
                    .to(beTrue(), description: "나눔 \(mode), 오프셋 \(offset)")
            }
        }
    }
#endif
