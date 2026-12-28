@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 각주와 글상자와 표를 깊이 겹쳐도, 그려진 글의 책갈피는 탐색 목록에 오른다.
    final class HwpOutlineNoteDepthTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        /// `path`대로 겹친 문단 — B는 글상자, T는 표, K는 표의 캡션, N은 각주다. 맨 안에 "속"이 있다.
        private func nested(_ path: String) throws -> CoreHwp.HwpParagraph {
            try path.reversed().reduce(Support.bookmarked("속")) { inner, container in
                switch container {
                case "B":
                    var textbox = try HwpSynthetic.inlineTextboxObject(width: 2000, height: 1000, text: "")
                    textbox.shapeComponentArray[0].textBoxListArray[0].paragraphArray = [inner]
                    var host = try HwpSynthetic.textParagraph("밖")
                    host.ctrlHeaderArray = [.genShapeObject(textbox)]
                    return host
                case "N":
                    return try Support.noted("밖", note: [inner])
                default:
                    return Support.host(HwpSynthetic.placed(try Support.table(
                        caption: container == "K" ? Support.caption(.bottom, paragraphs: [inner]) : nil,
                        cell: container == "K" ? nil : [inner]
                    ), treatAsChar: false))
                }
            }
        }

        func testBookmarksInDeeplyNestedNotesAreListed() async throws {
            for (path, isDrawn) in [
                // 흐름에 놓인 표는 각주의 깊이를 처음부터 센다.
                ("BBBTNN", true), ("BBBTNNK", true), ("BBBTNNN", true), ("BBBTNNNN", false),
                // 각주에 든 글상자는 각주가 그린다.
                ("NNNN", true), ("NNNNB", true), ("NNNNN", false), ("BNNNB", true), ("BNNNT", true), ("BNNNK", true),
                // 흐름은 글상자를 네 겹까지 그린다.
                ("BBBB", true), ("BBBBB", false), ("BBBTB", true), ("BBBTBB", false),
            ] {
                let host = try nested(path)
                let drawn = try await Support.texts(on: Support.pages([host])).contains("속")
                expect(drawn).to(equal(isDrawn), description: path)
                let listed = try await Support.bookmarks([host])
                expect(listed).to(equal(isDrawn ? ["속"] : []), description: path)
            }
        }
    }
#endif
