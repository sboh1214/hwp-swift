@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 캡션의 "표 1" 번호. 기대값은 한글 12.30으로 합성 문서를 그려 읽은 것이다
    /// (`HwpObjectNumberCounter`).
    final class HwpCaptionNumbersTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private func captioned(
            _ text: String = "표 ", category: CoreHwp.HwpCommonCtrlNumberingCategory = .table,
            kind: UInt32 = 4, cell: [CoreHwp.HwpParagraph]? = nil
        ) throws -> CoreHwp.HwpTable {
            HwpSynthetic.placed(try Support.table(
                category: category,
                caption: Support.caption(.bottom, paragraphs: [Support.numbered(text, kind: kind)]),
                cell: cell
            ), treatAsChar: false)
        }

        private func newNumber(_ number: UInt16, kind: UInt32 = 4) -> CoreHwp.HwpParagraph {
            var paragraph = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "새 번호")
            paragraph.ctrlHeaderArray = [HwpSynthetic.newNumberControl(kind: kind, number: number)]
            return paragraph
        }

        /// 문서 순서로 매긴 캡션 번호.
        private func numbers(
            _ sections: [CoreHwp.HwpSection], firstTableNumber: UInt16 = 1
        ) -> [Int] {
            let start = CoreHwp.HwpStartingIndex(
                hwpxPage: 1, footnote: 1, endnote: 1, picture: 1, table: firstTableNumber,
                equation: 1
            )
            let index = HwpIndex(
                charShapes: [:], paraShapes: [:], borderFills: [:], tabDefs: [:], styles: [:],
                bullets: [:], numberings: [:], binData: [:], faceNamesKorean: [:],
                faceNamesEnglish: [:], faceNamesChinese: [:], faceNamesJapanese: [:],
                faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:],
                objectStartNumbers: HwpObjectStartNumbers(start)
            )
            let captions = HwpParagraphNumbering.generate(
                sections: sections, index: index
            ).captions
            return captions.owners.compactMap { captions.numbers[$0] }
        }

        func testEveryTableCountsWhetherItHasACaptionOrNot() async throws {
            let plain = HwpSynthetic.placed(try Support.table(caption: nil), treatAsChar: false)
            let texts = try await Support.captionTexts([
                Support.host(try captioned()), Support.host(plain), Support.host(try captioned()),
                Support.host(try captioned(), try captioned()),
            ])
            expect(texts) == ["표 1", "표 3", "표 4", "표 5"]
        }

        /// 번호를 매기지 않는 표는 세지 않고, 그 캡션은 늘 1을 보인다.
        func testTablesWithoutACategoryAreNotCounted() async throws {
            let texts = try await Support.captionTexts([
                Support.host(try captioned()), Support.host(try captioned(category: .none)),
                Support.host(try captioned()),
            ])
            expect(texts) == ["표 1", "표 1", "표 2"]
        }

        /// 번호는 자동 번호의 종류가 아니라 캡션을 지닌 개체의 것이고, 종류마다 따로 센다.
        func testTheNumberBelongsToTheOwner() async throws {
            let texts = try await Support.captionTexts([
                Support.host(try captioned("그림 ", category: .figure, kind: 3)),
                Support.host(try captioned()), Support.host(try captioned("표 ", kind: 3)),
                Support.host(try captioned("그림 ", category: .figure, kind: 3)),
            ])
            expect(texts) == ["그림 1", "표 1", "표 2", "그림 2"]
        }

        /// 바깥 표가 먼저이고, 새 번호는 다음 표의 번호를 정한다. 캡션 안에 있어도 그 캡션의
        /// 번호는 그대로다.
        func testOuterTableComesFirstAndNewNumberSetsTheNextOne() throws {
            let nested = try captioned(cell: [Support.host(captioned())])
            expect(self.numbers([Support.section([Support.host(nested)])])) == [1, 2]

            var renumbering = nested
            renumbering.caption?.paragraphArray.append(newNumber(50))
            let section = Support.section([
                Support.host(renumbering), Support.host(try captioned()), newNumber(7, kind: 3),
                newNumber(9), Support.host(try captioned()),
            ])
            expect(self.numbers([section])) == [1, 2, 50, 9]
        }

        func testSectionAndDocumentStartNumbers() throws {
            func section(start: UInt16) throws -> CoreHwp.HwpSection {
                var definition = HwpSynthetic.sectionDef()
                definition.tableStartNumber = start
                return Support.section(
                    [Support.host(try captioned()), Support.host(try captioned())],
                    sectionDef: definition
                )
            }
            let sections = [try section(start: 0), try section(start: 0), try section(start: 20)]
            expect(self.numbers(sections)) == [1, 2, 3, 4, 20, 21]
            expect(self.numbers(sections, firstTableNumber: 5)) == [5, 6, 7, 8, 20, 21]
        }

        /// 모양과 꾸밈은 자동 번호 자신의 것이다 (모양 2 = 로마 대문자).
        func testNumberKeepsItsShapeAndDecoration() async throws {
            var paragraph = Support.numbered("표 ")
            paragraph.ctrlHeaderArray = [HwpSynthetic.autoNumberControl(
                kind: 4, number: 99, numberShape: 2, decorationTail: ")"
            )]
            let table = try Support.table(
                caption: Support.caption(.bottom, paragraphs: [paragraph])
            )
            let texts = try await Support.captionTexts([Support.host(table), Support.host(table)])
            expect(texts) == ["표 I)", "표 II)"]
        }
    }
#endif
