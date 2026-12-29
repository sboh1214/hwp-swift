import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 점선·물결 테두리는 조각마다 경로를 새로 만든다 (PR 리뷰) — 0.1mm 이중 물결은 쪽 높이 한 변에 점이 3만 개라, 칸 하나로만
    /// 세면 작은 표가 쪽마다 몇 MB씩 쓴다. 몫이 다하면 그 뒤의 조각은 무늬를 실선으로 긋고 글과 행은 그대로 그린다.
    final class HwpTableBorderPatternBudgetTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        private static let wraps: [CoreHwp.HwpCommonCtrlTextWrap] = [.topAndBottom, .inFrontOfText]

        /// 모든 칸의 네 변이 `shape` 0.1mm 선인 표를 놓은 쪽들
        private static func pages(
            _ host: CoreHwp.HwpParagraph, shape: CoreHwp.HwpBorderType, points: Int?
        ) async throws -> [HwpPage] {
            let paginator = HwpPaginator(
                sections: [HwpSynthetic.section(
                    firstParagraphControls: [.section(HwpSynthetic.sectionDef(pageHeight: 30000))],
                    bodyParagraphs: [host]
                )],
                index: index(shape: shape), fontResolver: .testDeterministic
            )
            if let points {
                await paginator.overrideTableBudget(.init(borderPoints: points))
            }
            var pages: [HwpPage] = []
            while pages.count < 50, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        /// 테두리 1번이 `shape` 0.1mm 선인 빈 문서의 색인
        private static func index(shape: CoreHwp.HwpBorderType) -> HwpIndex {
            let line = CoreHwp.HwpBorderLine(
                typeRawValue: UInt8(shape.rawValue), thickness: 0, color: CoreHwp.HwpColor()
            )
            let fill = CoreHwp.HwpBorderFill(
                hwpxBorders: Array(repeating: line, count: 4), diagonal: line, fillInfo: []
            )
            let base = HwpIndex(from: CoreHwp.HwpFile())
            return HwpIndex(
                charShapes: base.charShapes, paraShapes: base.paraShapes, borderFills: [0: fill],
                tabDefs: base.tabDefs, styles: base.styles, bullets: base.bullets,
                numberings: base.numberings, binData: base.binData,
                faceNamesKorean: base.faceNamesKorean, faceNamesEnglish: base.faceNamesEnglish,
                faceNamesChinese: base.faceNamesChinese, faceNamesJapanese: base.faceNamesJapanese,
                faceNamesEtc: base.faceNamesEtc, faceNamesSymbol: base.faceNamesSymbol,
                faceNamesUser: base.faceNamesUser
            )
        }

        private static func bordered(_ table: inout CoreHwp.HwpTable) {
            table.tableProperty = CoreHwp.HwpTableProperty(
                property: table.tableProperty.property, rowCount: table.tableProperty.rowCount,
                columnCount: table.tableProperty.columnCount,
                cellSpacing: table.tableProperty.cellSpacing,
                leftInnerMargin: 0, rightInnerMargin: 0, topInnerMargin: 0, bottomInnerMargin: 0,
                rowSize: table.tableProperty.rowSize, borderFillId: 1,
                validZoneInfoSize: nil, zonePropertyArray: nil,
                rawPayload: Data(), rawTrailing: Data()
            )
            for index in table.cellArray.indices {
                table.cellArray[index].header.cellProperty?.borderFillId = 1
            }
        }

        /// 표의 테두리 경로에 든 점 수
        private static func borderPoints(on page: HwpPage) -> Int {
            HwpPaintListBuilder().build(for: page).commands.reduce(0) { count, command in
                guard case let .drawPath(path, _, nil, _) = command else { return count }
                var points = 0
                path.applyWithBlock { element in
                    switch element.pointee.type {
                    case .closeSubpath: break
                    case .addCurveToPoint: points += 3
                    default: points += 1
                    }
                }
                return count + points
            }
        }

        /// 쪽마다 갈리는 큰 행 — 몫만큼만 무늬로 그리고 나머지는 실선이다.
        func testContinuedCellsShareTheBorderBudget() async throws {
            for wrap in Self.wraps {
                for shape in [.doubleWave, .circle, .dotLine] as [CoreHwp.HwpBorderType] {
                    let host = try Support.host(
                        rowHeights: [300_000], cells: [Support.lines("줄", 100)], textWrap: wrap,
                        edit: Self.bordered
                    )
                    let full = try await Self.pages(host, shape: shape, points: nil)
                    let counts = full.map(Self.borderPoints)
                    let label = "\(wrap), \(shape)"
                    expect(counts.count).to(beGreaterThan(8), description: label)
                    expect(counts.prefix(8).min()).to(beGreaterThan(500), description: label)
                    // 첫 조각은 몫과 상관없고, 이어진 조각은 둘까지 무늬다.
                    let limited = try await Self.pages(
                        host, shape: shape, points: counts[1] * 5 / 2
                    )
                    let drawn = limited.filter { !Support.tables(on: $0).isEmpty }
                        .map(Self.borderPoints)
                    expect(drawn.prefix(3)).to(equal(counts.prefix(3)), description: label)
                    expect(drawn.dropFirst(3).max()).to(beLessThan(100), description: label)
                    expect(drawn.dropFirst(3).min()).to(beGreaterThan(0), description: label)
                    expect(limited.map { Support.cellTexts(on: $0) })
                        .to(equal(full.map { Support.cellTexts(on: $0) }), description: label)
                }
            }
        }

        /// 되풀이하는 제목은 칸 안의 표까지 센다. 몫이 다해도 제목은 남는다.
        func testRepeatedHeadersShareTheBorderBudget() async throws {
            for wrap in Self.wraps {
                var title = HwpSynthetic.paragraphWithInlineControl(prefix: "제목", suffix: "")
                var nested = HwpSynthetic.placed(
                    HwpSynthetic.table(
                        cellWidth: 1000, rowHeights: [1500], property: 0, cellParagraphs: [
                            Array(repeating: [try HwpSynthetic.textParagraph("속")], count: 8),
                        ]
                    ), treatAsChar: true
                )
                Self.bordered(&nested)
                title.ctrlHeaderArray = [.table(nested)]
                let host = try Support.host(
                    rowHeights: Array(repeating: 3000, count: 60),
                    cells: [[title]] + Support.lines("행", 59).map { [$0] },
                    headerRowCount: 1, textWrap: wrap
                )
                let counts = try await Self.pages(host, shape: .doubleWave, points: nil)
                    .map(Self.borderPoints)
                expect(counts.count).to(beGreaterThan(5), description: "\(wrap)")
                let limited = try await Self.pages(
                    host, shape: .doubleWave, points: counts[1] * 5 / 2
                )
                let drawn = limited.map(Self.borderPoints)
                expect(drawn.prefix(3)).to(equal(counts.prefix(3)), description: "\(wrap)")
                expect(drawn.dropFirst(3).max()).to(beLessThan(400), description: "\(wrap)")
                expect(limited.allSatisfy { page in
                    Support.cellTexts(on: page).contains { $0.hasPrefix("제목") }
                }).to(beTrue(), description: "\(wrap)")
            }
        }

        /// 기본 몫으로도 작은 표 하나가 쓰는 점의 수가 쪽 수만큼 늘지 않는다.
        func testTheDefaultBudgetBoundsASmallTable() async throws {
            let host = try Support.host(
                rowHeights: [1_200_000], cells: [Support.lines("줄", 40)],
                edit: { table in
                    Self.bordered(&table)
                    let cell = table.cellArray[0]
                    table.cellArray = Array(repeating: cell, count: 40)
                }
            )
            let points = try await Self.pages(host, shape: .doubleWave, points: nil)
                .map(Self.borderPoints)
            expect(points.count).to(beGreaterThan(30))
            expect(points.reduce(0, +)).to(beLessThan(12_000_000))
        }

        /// 새로 나온 행의 테두리는 세지 않는다 — 행 사이에서 나뉜 긴 표는 몫이 없어도 무늬 그대로다.
        func testFreshRowsKeepTheirPatterns() async throws {
            for wrap in Self.wraps {
                let host = try Support.host(
                    rowHeights: Array(repeating: 3000, count: 40),
                    cells: Support.lines("행", 40).map { [$0] }, pageBreakProperty: 1,
                    textWrap: wrap, edit: Self.bordered
                )
                let full = try await Self.pages(host, shape: .dotLine, points: nil)
                let none = try await Self.pages(host, shape: .dotLine, points: 0)
                expect(none.count).to(beGreaterThan(4), description: "\(wrap)")
                expect(none.map(Self.borderPoints))
                    .to(equal(full.map(Self.borderPoints)), description: "\(wrap)")
            }
        }
    }
#endif
