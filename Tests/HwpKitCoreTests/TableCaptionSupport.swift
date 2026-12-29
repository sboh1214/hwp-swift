import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 표 캡션 테스트의 합성 재료와 조판 결과 읽기.
    enum TableCaptionSupport {
        typealias Direction = CoreHwp.HwpCaptionDirection

        // MARK: 재료

        /// `text` 뒤에 자동 번호(기본 표 번호)가 오는 문단. 저장된 번호는 실제와 다른 99다.
        static func numbered(_ text: String, kind: UInt32 = 4) -> CoreHwp.HwpParagraph {
            var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: text, suffix: "")
            paragraph.paraText?.charArray[text.utf16.count] = .init(type: .extended, value: 18)
            paragraph.ctrlHeaderArray = [HwpSynthetic.autoNumberControl(kind: kind, number: 99)]
            return paragraph
        }

        /// 폭·간격의 단위는 HWPUNIT.
        static func caption(
            _ direction: Direction,
            paragraphs: [CoreHwp.HwpParagraph] = [numbered("표 ")],
            width: UInt32 = 5000,
            gap: CoreHwp.HWPUNIT16 = 800,
            includesMargin: Bool = false,
            verticalAlignment: CoreHwp.HwpListHeaderVerticalAlignment = .top
        ) -> CoreHwp.HwpCaption {
            var info = CoreHwp.HwpListHeaderProperty()
            info.verticalAlignmentRawValue = verticalAlignment.rawValue
            info.verticalAlignment = verticalAlignment
            return CoreHwp.HwpCaption(
                header: CoreHwp.HwpCaptionHeader(
                    paragraphCount: Int32(paragraphs.count),
                    property: 0,
                    propertyInfo: info,
                    captionProperty: CoreHwp.HwpCaptionProperty(
                        direction: direction, includesMargin: includesMargin,
                        width: width, gap: gap, maximumTextWidth: width
                    )
                ),
                paragraphArray: paragraphs
            )
        }

        /// 한 칸짜리 행 `rows`개(20pt)인 200pt 폭 표. 번호 종류는 표다.
        static func table(
            rows: Int = 1,
            text: String = "칸",
            property: UInt32 = 2,
            instanceId: UInt32 = 0,
            category: CoreHwp.HwpCommonCtrlNumberingCategory = .table,
            cellSpacing: CoreHwp.HWPUNIT16 = 0,
            caption: CoreHwp.HwpCaption?,
            cell: [CoreHwp.HwpParagraph]? = nil
        ) throws -> CoreHwp.HwpTable {
            var table = HwpSynthetic.table(
                cellWidth: 20000,
                rowHeights: Array(repeating: 2000, count: rows),
                property: property,
                cellSpacing: cellSpacing,
                cellParagraphs: try (0 ..< rows).map {
                    [try cell ?? [HwpSynthetic.textParagraph("\(text) \($0)")]]
                }
            )
            table.commonCtrlProperty.instanceId = instanceId
            table.commonCtrlProperty.propertyInfo.numberingCategoryRawValue = category.rawValue
            table.commonCtrlProperty.propertyInfo.numberingCategory = category
            table.caption = caption
            return table
        }

        /// 표를 품은 문단.
        static func host(
            _ tables: CoreHwp.HwpTable..., suffix: String = "뒤"
        ) -> CoreHwp.HwpParagraph {
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: suffix)
            host.paraText?.charArray.insert(
                contentsOf: Array(
                    repeating: CoreHwp.HwpChar(type: .extended, value: 11), count: tables.count - 1
                ),
                at: 0
            )
            host.ctrlHeaderArray = tables.map { .table($0) }
            return host
        }

        /// 글과 같은 이름의 책갈피가 있는 문단.
        static func bookmarked(
            _ text: String, _ others: CoreHwp.HwpCtrlId...
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.textParagraph(text)
            paragraph.ctrlHeaderArray = [HwpSynthetic.bookmarkControl(text)] + others
            return paragraph
        }

        /// `text` 뒤에 각주나 미주가 달린 문단.
        static func noted(
            _ text: String, _ kind: CoreHwp.HwpOtherCtrlId = .footnote,
            note: [CoreHwp.HwpParagraph]
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: text, suffix: "")
            paragraph.ctrlHeaderArray = [
                try XCTUnwrap(HwpSynthetic.noteControl(kind, paragraphs: note)),
            ]
            return paragraph
        }

        /// `text` 뒤에 링크 글이 오는 문단.
        static func linked(
            _ text: String = "", link: String, url: String = "https://example.com/link"
        ) throws -> CoreHwp.HwpParagraph {
            var paragraph = try HwpSynthetic.textParagraph(text)
            func chars(_ text: String) -> [CoreHwp.HwpChar] {
                text.utf16.map { CoreHwp.HwpChar(type: .char, value: $0) }
            }
            paragraph.paraText?.charArray = chars(text)
                + [CoreHwp.HwpChar(type: .extended, value: 3)] + chars(link)
                + [CoreHwp.HwpChar(type: .inline, value: 4)]
            var control = CoreHwp.HwpHyperlink()
            control.url = url
            paragraph.ctrlHeaderArray = [.hyperLink(control)]
            return paragraph
        }

        /// 그려지는 링크의 자리.
        static func linkRects(
            on page: HwpPage, url: String = "https://example.com/link"
        ) -> [CGRect] {
            HwpPaintListBuilder(fontResolver: .testDeterministic).build(for: page).commands
                .compactMap { command in
                    guard case let .hyperlink(rect, drawn) = command, drawn == url
                    else { return nil }
                    return rect
                }
        }

        /// 표를 품은 문단들의 표를 한 문단에 모은다.
        static func joined(_ hosts: [CoreHwp.HwpParagraph]) -> CoreHwp.HwpParagraph {
            var joined = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            joined.paraText?.charArray.insert(
                contentsOf: Array(
                    repeating: CoreHwp.HwpChar(type: .extended, value: 11), count: hosts.count - 1
                ),
                at: 0
            )
            joined.ctrlHeaderArray = hosts.flatMap { $0.ctrlHeaderArray ?? [] }
            return joined
        }

        static func section(
            _ paragraphs: [CoreHwp.HwpParagraph],
            sectionDef: CoreHwp.HwpSectionDef = HwpSynthetic.sectionDef()
        ) -> CoreHwp.HwpSection {
            HwpSynthetic.section(
                firstParagraphControls: [.section(sectionDef)], bodyParagraphs: paragraphs
            )
        }

        // MARK: 결과

        static func pages(
            _ paragraphs: [CoreHwp.HwpParagraph],
            sectionDef: CoreHwp.HwpSectionDef = HwpSynthetic.sectionDef()
        ) async throws -> [HwpPage] {
            try await pages(in: [section(paragraphs, sectionDef: sectionDef)])
        }

        static func pages(
            in sections: [CoreHwp.HwpSection], index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())
        ) async throws -> [HwpPage] {
            let paginator = HwpPaginator(
                sections: sections,
                index: index,
                fontResolver: .testDeterministic
            )
            var pages: [HwpPage] = []
            while let page = try await paginator.page(at: pages.count) {
                pages.append(page)
            }
            return pages
        }

        /// 그려지는 글 (문단마다 하나).
        static func texts(on pages: [HwpPage]) -> [String] {
            var texts: [String] = []
            for block in pages.flatMap(\.blocks) {
                HwpBlockContentWalker.walkText(block: block) { attributed, _, _ in
                    texts.append(
                        attributed.string.replacingOccurrences(of: "\u{FFFC}", with: "")
                    )
                }
            }
            return texts
        }

        /// 표나 캡션 블록 하나.
        struct Placed {
            let kind: HwpBlockKind
            let frame: CGRect
            let text: String
            let rowCount: Int
        }

        static func placed(on page: HwpPage) -> [Placed] {
            page.blocks.compactMap { block in
                switch block.payload {
                case let .table(table):
                    Placed(
                        kind: .table, frame: block.frame,
                        text: table.rows.flatMap(\.cells).flatMap(\.paragraphs).map(text).joined(),
                        rowCount: table.rows.count
                    )
                case let .textbox(textbox):
                    Placed(
                        kind: .textbox, frame: block.frame,
                        text: textbox.paragraphs.map(text).joined(separator: "/"), rowCount: 0
                    )
                default: nil
                }
            }
        }

        static func text(of paragraph: HwpLaidOutParagraph) -> String {
            paragraph.attributedString.string.replacingOccurrences(of: "\u{FFFC}", with: "")
        }

        /// 표 하나와 캡션 하나가 있는 첫 쪽.
        static func single(
            _ paragraphs: [CoreHwp.HwpParagraph]
        ) async throws -> (table: Placed, caption: Placed) {
            let pages = try await pages(paragraphs)
            let placed = placed(on: try XCTUnwrap(pages.first))
            expect(placed.count) == 2
            return (
                try XCTUnwrap(placed.first { $0.kind == .table }),
                try XCTUnwrap(placed.first { $0.kind == .textbox })
            )
        }

        /// 탐색 목록에 오른 이름.
        static func bookmarks(
            _ paragraphs: [CoreHwp.HwpParagraph], absoluteCacheMode: Bool? = nil
        ) async throws -> [String] {
            try await bookmarks(in: [section(paragraphs)], absoluteCacheMode: absoluteCacheMode)
        }

        static func bookmarks(
            in sections: [CoreHwp.HwpSection], absoluteCacheMode: Bool? = nil
        ) async throws -> [String] {
            let paginator = HwpPaginator(
                sections: sections,
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic,
                imageStore: HwpImageStore(),
                shared: HwpPaginatorSharedInput(absoluteCacheMode: absoluteCacheMode)
            )
            _ = try await paginator.totalPages()
            return await paginator.outline().map(\.title)
        }

        /// 그려지지 않는다고 알린 개체의 수.
        static func unsupported(_ paragraphs: [CoreHwp.HwpParagraph]) async throws -> Int {
            let paginator = HwpPaginator(
                sections: [section(paragraphs)],
                index: HwpIndex(from: CoreHwp.HwpFile()), fontResolver: .testDeterministic
            )
            _ = try await paginator.totalPages()
            return await paginator.unsupportedElements().filter { $0.kind == .placeholder }.count
        }

        /// 문서 순서로 모은 캡션 글.
        static func captionTexts(_ paragraphs: [CoreHwp.HwpParagraph]) async throws -> [String] {
            try await pages(paragraphs).flatMap(placed).filter { $0.kind == .textbox }.map(\.text)
        }
    }
#endif
