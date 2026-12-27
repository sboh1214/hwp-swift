import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 넘겨도 나아지지 않는 자리의 표 조각 — 문서의 마지막 쪽(`maximumPages`)과 조각 상한, 제 각주까지는 빈 쪽에도 안
    /// 들어가는 병합 묶음 (PR 리뷰).
    final class HwpTablePageEndFinalPageTests: XCTestCase {
        private typealias Support = TablePageBreakSupport
        typealias Wrap = CoreHwp.HwpCommonCtrlTextWrap

        /// 행 하나 — 높이(pt)와 각주의 줄 수
        typealias Row = (height: Int, note: Int)
        /// 병합 칸 하나 — 시작 행과 행 수
        typealias Span = (start: Int, count: Int)

        static func host(
            _ rows: [Row], spans: [Span] = [], mode: UInt32 = 1, headerRowCount: Int = 0,
            wrap: Wrap = .topAndBottom, margin: CoreHwp.HWPUNIT16 = 0
        ) throws -> CoreHwp.HwpParagraph {
            let cells = try rows.enumerated().map { index, row in
                let cell = try HwpSynthetic.textParagraph("행 \(index)")
                return try [row.note > 0 ? Support.noted(cell, lineCount: row.note) : cell]
            }
            return try Support.host(
                rowHeights: rows.map { CoreHwp.HWPUNIT($0.height * 100) }, cells: cells,
                pageBreakProperty: mode, headerRowCount: headerRowCount, textWrap: wrap
            ) { table in
                table.commonCtrlProperty.marginArray = [283, 283, margin, margin]
                table.tableProperty.columnCount = UInt16(1 + spans.count)
                for (column, span) in spans.enumerated() {
                    var cell = table.cellArray[span.start]
                    let height = rows[span.start ..< span.start + span.count].reduce(0) { $0 + $1.height }
                    cell.header.cellProperty = CoreHwp.HwpTableCellProperty(
                        columnAddress: UInt16(1 + column), rowAddress: UInt16(span.start),
                        rowSpan: UInt16(span.count), width: 3000, height: CoreHwp.HWPUNIT(height * 100)
                    )
                    cell.paragraphArray = (try? Support.lines("병합 \(column)", 1)) ?? []
                    table.cellArray.append(cell)
                }
            }
        }

        static func pages(
            columns: Int = 1, maximumPages: Int? = nil, segments: Int? = nil,
            _ paragraphs: [CoreHwp.HwpParagraph]
        ) async throws -> [HwpPage] {
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: columns, pageHeight: 30000, bodyParagraphs: paragraphs
            )
            if let maximumPages { await paginator.overrideMaximumPages(maximumPages) }
            if let segments { await paginator.overrideMaximumTableSegments(segments) }
            var pages: [HwpPage] = []
            while pages.count < 30, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        /// 조각마다 그린 행 번호
        static func rows(_ pages: [HwpPage]) -> [[Int]] {
            pages.flatMap { Support.tables(on: $0) }.map { piece in
                piece.table.rows.flatMap(\.cells).flatMap(\.paragraphs).compactMap { paragraph in
                    let text = paragraph.attributedString.string
                    return text.hasPrefix("행 ") ? Int(text.dropFirst(2).filter(\.isNumber)) : nil
                }
            }
        }

        /// 표 조각이 각주 영역(구분선부터)을 덮은 가장 큰 높이
        static func overlap(_ pages: [HwpPage]) -> CGFloat {
            pages.map { page in
                let top = page.blocks.compactMap { block -> CGFloat? in
                    guard case let .footnote(note)? = block.payload else { return nil }
                    return min(block.frame.minY, note.separatorLine.minY)
                }.min() ?? Support.bodyBottom(of: page)
                return Support.tables(on: page).map { $0.frame.maxY - top }.max() ?? 0
            }.max() ?? 0
        }

        /// 마지막 쪽의 앞 단에 온 묶음이 제 각주까지는 어느 단에도 안 들어가면, 각주를 덮지도 행을 잃지도 않고 행 경계에서
        /// 갈린다.
        func testAGroupOnTheFinalPageKeepsRoomForItsNotes() async throws {
            for columns in [2, 3] {
                for height in [30, 34] {
                    let pages = try await Self.pages(columns: columns, maximumPages: 2, [
                        Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 8),
                        Self.host(Array(repeating: (height, 1), count: 4), spans: [(0, 4)]),
                    ])
                    let label = "\(columns)단, \(height)pt"
                    expect(Self.rows(pages).flatMap { $0 }).to(equal([0, 1, 2, 3]), description: label)
                    expect(Self.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: label)
                }
            }
        }

        /// 마지막 쪽의 남은 단 어디에도 통째로 안 들어가는 묶음은 넘기지 않고 이 단부터 가른다 — 넘기면 이 단이 비고 끝 행들이
        /// 사라진다.
        func testAGroupThatFitsNoColumnOfTheFinalPageIsCutHere() async throws {
            for wrap in [Wrap.topAndBottom, .inFrontOfText] {
                for lead in 0 ... 1 {
                    let pages = try await Self.pages(columns: 2, maximumPages: 1, [
                        Support.noted(HwpSynthetic.textParagraph("앞"), lineCount: 4),
                    ] + Support.lines("글", 2) + [Self.host(
                        Array(repeating: (20, 0), count: lead) + Array(repeating: (30, 0), count: 5),
                        spans: [(lead, 5)], wrap: wrap
                    )])
                    let rows = Self.rows(pages)
                    let label = "\(wrap), 앞 \(lead)행: \(rows)"
                    expect(rows.flatMap { $0 }).to(equal(Array(0 ..< lead + 5)), description: label)
                    expect(rows.count).to(equal(2), description: label)
                }
                // 단보다 큰 묶음도 앞 단의 남은 자리부터 쓴다.
                let pages = try await Self.pages(columns: 2, maximumPages: 1, Support.lines("글", 3) + [
                    Self.host(Array(repeating: (30, 0), count: 14), spans: [(0, 14)], wrap: wrap, margin: 283),
                ])
                expect(Self.rows(pages)).to(
                    equal([Array(0 ... 3), Array(4 ... 9)]), description: "\(wrap)"
                )
            }
        }

        /// 이 단에 높이는 들어가는데 제 각주까지는 빈 쪽에도 안 들어가는 묶음은 넘겨도 갈리므로 이 단에서 가른다 — 병합 칸
        /// 하나로 묶였든, 엇갈려 이어진 칸들로 묶였든 같다.
        func testAGroupCutByItsNotesAnywayStartsHere() async throws {
            let rows: [Row] = [(20, 0), (20, 0), (30, 0), (40, 3), (42, 1)]
            for columns in [1, 2] {
                for spans in [[(1, 4)], [(1, 2), (2, 2), (3, 2)]] as [[Span]] {
                    let pages = try await Self.pages(columns: columns, [Self.host(rows, spans: spans)])
                    let label = "\(columns)단, 병합 \(spans)"
                    expect(Self.rows(pages)).to(equal([[0, 1, 2, 3], [4]]), description: label)
                    expect(pages.count).to(equal(columns == 1 ? 2 : 1), description: label)
                    expect(Self.overlap(pages)).to(beLessThanOrEqualTo(0.5), description: label)
                }
            }
        }

        /// '나눔' 표의 반복 제목 행들이 마지막 쪽 끝에 다 안 들어가도, 들어가는 행은 거기 그린다 — '셀 단위로 나눔'과 같다.
        func testHeaderRowsThatDoNotAllFitTheFinalPageAreCutThere() async throws {
            for wrap in [Wrap.topAndBottom, .inFrontOfText] {
                for mode in [1, 2] as [UInt32] {
                    let pages = try await Self.pages(maximumPages: 1, Support.lines("글", 8) + [Self.host(
                        Array(repeating: (30, 0), count: 4), mode: mode, headerRowCount: 2, wrap: wrap,
                        margin: 283
                    )])
                    expect(Self.rows(pages).flatMap { $0 }.first)
                        .to(equal(0), description: "\(wrap), 나눔 \(mode)")
                }
            }
        }

        /// 쪽보다 큰 행을 강제로 가른 조각에서 제목 아래에 첫 줄이 안 들어가면 그 조각은 제목을 되풀이하지 않는다 — 줄 간격은
        /// 글이 아니므로 들어가는지 볼 때 세지 않는다.
        func testAForcedPieceKeepsItsTextInside() async throws {
            for lineCount in 6 ... 12 {
                for header in stride(from: 60, through: 100, by: 4) {
                    let pages = try await Self.pages([
                        Support.host(
                            rowHeights: [CoreHwp.HWPUNIT(header * 100), 22000],
                            cells: [Support.lines("제목", 1), Support.lines("글", 12)],
                            pageBreakProperty: 1, headerRowCount: 1, textWrap: .inFrontOfText
                        ),
                        Support.noted(HwpSynthetic.textParagraph("뒤"), lineCount: lineCount),
                    ])
                    for piece in pages.flatMap({ Support.tables(on: $0) }) {
                        for cell in piece.table.rows.flatMap(\.cells) {
                            for paragraph in cell.paragraphs {
                                // 글줄 하나의 글자 상자는 10pt다.
                                expect(paragraph.rect.minY + 10).to(
                                    beLessThanOrEqualTo(piece.frame.height + 0.5),
                                    description: "각주 \(lineCount)줄, 제목 \(header)pt"
                                )
                            }
                        }
                    }
                }
            }
        }

        /// 이월한 쪽에서 각주에 겹쳐야 놓이는 조각에는 뒤 행도 각주가 없을 때처럼 담는다 — 한글 12.30 실측 2026-12-28.
        /// 쪽보다 큰 묶음을 갈라 첫 행부터 겹쳐 놓을 때도 같다 (PR 리뷰).
        func testAPieceOverTheNotesIsFilledAsWithoutThem() async throws {
            for (heights, spans, margin) in [
                ([(150, 0), (15, 0), (15, 0)], [], 0), ([(150, 0), (15, 0), (15, 0)], [], 800),
                ([(150, 0), (15, 0), (15, 0), (60, 0)], [(0, 4)], 0),
            ] as [([Row], [Span], CoreHwp.HWPUNIT16)] {
                for noteLines in [0, 3] {
                    let host = try Self.host(
                        heights, spans: spans, wrap: .inFrontOfText, margin: margin
                    )
                    // 앵커 쪽을 글로 채워 표와 각주가 함께 다음 쪽에 온다.
                    let notes = noteLines == 0 ? [] : [try Support.noted(
                        HwpSynthetic.textParagraph("참조"), lineCount: noteLines
                    )]
                    let pages = try await Self.pages(
                        Support.lines("글", 9) + [host] + Support.lines("뒤", 3) + notes
                    )
                    let label = "\(heights.count)행, 여백 \(margin), 각주 \(noteLines)줄"
                    expect(Support.notes(on: pages[1]).isEmpty)
                        .to(equal(noteLines == 0), description: label)
                    expect(Self.rows([pages[1]])).to(equal([[0, 1, 2]]), description: label)
                }
            }
        }

        /// 쪽보다 큰 묶음의 첫 행이 여백을 버려야 들어가는 자리에서도, 뒤 행이 더 들어가면 함께 담는다 — 자리 차지 표와 같다.
        func testAPieceThatDropsItsMarginsFillsTheRoom() async throws {
            for segments in [1, nil] as [Int?] {
                for wrap in [Wrap.topAndBottom, .inFrontOfText] {
                    let pages = try await Self.pages(segments: segments, Support.lines("글", 9) + [Self.host(
                        [(170, 0), (30, 0), (30, 0)], spans: [(0, 3)], wrap: wrap, margin: 2000
                    )])
                    expect(Self.rows(pages).first)
                        .to(equal([0, 1]), description: "\(wrap), 상한 \(String(describing: segments))")
                }
            }
        }
    }
#endif
