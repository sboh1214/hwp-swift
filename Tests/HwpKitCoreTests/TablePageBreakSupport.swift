import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore

#if canImport(CoreText)
    /// 쪽 끝에 걸린 표 합성 테스트의 공용 빌더 — `HwpTablePageEndCutTests`·
    /// `HwpFloatingTableCarryTests`·`HwpCachedTablePageEndTests`가 함께 쓴다.
    enum TablePageBreakSupport {
        /// 30pt 행 `rowCount`개짜리 표 하나를 품은 "앵커" 문단. 행마다 글 한 줄이다.
        static func host(
            _ text: String = "앵커",
            rowCount: Int,
            pageBreakProperty: UInt32 = 2,
            headerRowCount: Int = 0,
            textWrap: CoreHwp.HwpCommonCtrlTextWrap = .inFrontOfText,
            verticalRelativeTo: CoreHwp.HwpCommonCtrlVerticalRelativeTo = .paragraph,
            verticalOffset: Int32 = 0,
            restrictsToPage: Bool = true,
            margins: [CoreHwp.HWPUNIT16] = [283, 283, 283, 283]
        ) throws -> CoreHwp.HwpParagraph {
            var table = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 10000,
                    rowHeights: Array(repeating: 3000, count: rowCount),
                    property: pageBreakProperty | (headerRowCount > 0 ? 4 : 0),
                    headerRowCount: headerRowCount,
                    cellParagraphs: try (0 ..< rowCount).map {
                        [[try HwpSynthetic.textParagraph("행 \($0)")]]
                    }
                ),
                treatAsChar: false,
                verticalRelativeTo: verticalRelativeTo,
                verticalOffset: verticalOffset,
                textWrap: textWrap,
                margins: margins
            )
            table.commonCtrlProperty.propertyInfo.restrictInPage = restrictsToPage
            var host = try HwpSynthetic.textParagraph(text)
            host.ctrlHeaderArray = [.table(table)]
            return host
        }

        /// 행마다 문단들을 직접 준 표 하나를 품은 문단 — 자리 차지면 표가 글줄 앞에 놓인다. `edit`로 표
        /// 모델을 고친다 (병합 칸 등).
        static func host(
            _ text: String = "앵커",
            rowHeights: [CoreHwp.HWPUNIT],
            cells: [[CoreHwp.HwpParagraph]],
            pageBreakProperty: UInt32 = 2,
            headerRowCount: Int = 0,
            textWrap: CoreHwp.HwpCommonCtrlTextWrap = .topAndBottom,
            verticalRelativeTo: CoreHwp.HwpCommonCtrlVerticalRelativeTo = .paragraph,
            horizontalRelativeTo: CoreHwp.HwpCommonCtrlHorizontalRelativeTo = .paragraph,
            verticalOffset: Int32 = 0,
            edit: (inout CoreHwp.HwpTable) -> Void = { _ in }
        ) throws -> CoreHwp.HwpParagraph {
            var table = HwpSynthetic.placed(
                HwpSynthetic.table(
                    cellWidth: 10000,
                    rowHeights: rowHeights,
                    property: pageBreakProperty | (headerRowCount > 0 ? 4 : 0),
                    headerRowCount: headerRowCount,
                    cellParagraphs: cells.map { [$0] }
                ),
                treatAsChar: false,
                verticalRelativeTo: verticalRelativeTo,
                verticalOffset: verticalOffset,
                textWrap: textWrap,
                margins: [283, 283, 283, 283],
                horizontalRelativeTo: horizontalRelativeTo
            )
            table.commonCtrlProperty.propertyInfo.restrictInPage = true
            edit(&table)
            var host = try HwpSynthetic.textParagraph(text)
            host.ctrlHeaderArray = [.table(table)]
            return host
        }

        /// `prefix 0`부터 번호를 붙인 한 줄짜리 문단들.
        static func lines(_ prefix: String, _ count: Int) throws -> [CoreHwp.HwpParagraph] {
            try (0 ..< count).map { try HwpSynthetic.textParagraph("\(prefix) \($0)") }
        }

        /// 문단 끝에 각주 하나를 단다 — 각주 본문은 `lineCount`개의 한 줄 문단이다.
        static func noted(
            _ paragraph: CoreHwp.HwpParagraph, _ note: String = "각주", lineCount: Int = 1
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = paragraph
            paragraph.ctrlHeaderArray = [.footnote(HwpSynthetic.listControl(
                ctrlId: .footnote, paragraphs: try lines(note, lineCount)
            ))]
            return paragraph
        }

        static func notes(on page: HwpPage) -> [AnyHwpBlock] {
            page.blocks.filter { $0.kind == .footnote }
        }

        static func pages(
            columns: Int = 1,
            pageHeight: UInt32 = 30000,
            bodyParagraphs: [CoreHwp.HwpParagraph]
        ) async throws -> [HwpPage] {
            let paginator = FloatingTablePrecedesTextSupport.paginator(
                columns: columns, pageHeight: pageHeight, bodyParagraphs: bodyParagraphs
            )
            var pages: [HwpPage] = []
            while pages.count < 50, let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        static func tables(on page: HwpPage) -> [(frame: CGRect, table: HwpTableFrame)] {
            page.blocks.compactMap { block in
                guard case let .table(table)? = block.payload else { return nil }
                return (block.frame, table)
            }
        }

        /// 이 쪽 표 조각들의 칸 글 (행 순서)
        static func cellTexts(on page: HwpPage) -> [String] {
            tables(on: page).flatMap { $0.table.rows.flatMap(\.cells) }
                .flatMap(\.paragraphs).map(\.attributedString.string)
        }

        static func cellLineCount(on page: HwpPage) -> Int {
            tables(on: page).flatMap { $0.table.rows.flatMap(\.cells) }
                .flatMap(\.paragraphs).reduce(0) { $0 + $1.frame.lines.count }
        }

        /// 본문 글 블록의 문자열 (개체 표식·문단 끝 제외, 빈 줄 제외)
        static func texts(on page: HwpPage) -> [String] {
            page.blocks.filter { $0.role == .body && $0.kind == .text }
                .map { block in
                    (block.attributedString?.string ?? "")
                        .filter { $0 != "\r" && $0 != "\u{FFFC}" }
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .filter { !$0.isEmpty }
        }

        static func bodyTop(of page: HwpPage) -> CGFloat {
            page.margins.top
        }

        static func bodyBottom(of page: HwpPage) -> CGFloat {
            page.size.height - page.margins.bottom
        }
    }
#endif
