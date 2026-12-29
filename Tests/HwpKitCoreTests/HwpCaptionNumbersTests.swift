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

        /// 우리가 그리지 않는 도형도 한글은 센다 — 세지 않으면 저장된 번호보다 작아진다.
        func testUninterpretedObjectsAreCounted() throws {
            var header = CoreHwp.HwpCtrlHeader(
                ctrlId: CoreHwp.HwpCommonCtrlId.rectangle.rawValue, rawPayload: Data()
            )
            header.numberingSteps = [.object(.figure), .object(.table), .object(.table)]
            var shape = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            shape.ctrlHeaderArray = [.notImplemented(header)]
            let figure = try captioned("그림 ", category: .figure, kind: 3)
            var paragraphs = [Support.host(try captioned()), shape, Support.host(try captioned())]
            expect(self.numbers([Support.section(paragraphs + [Support.host(figure)])]))
                == [1, 4, 2]

            header.numberingSteps = [.newNumber(.table, 30), .newNumber(.page, 5)]
            shape.ctrlHeaderArray = [.notImplemented(header)]
            paragraphs[1] = shape
            expect(self.numbers([Support.section(paragraphs)])) == [1, 30]
        }

        /// `.hwp`의 묶음 개체는 하나로 세고, 묶인 글상자에 든 표와 새 번호는 따로 센다.
        func testTablesInAGroupAreCounted() throws {
            typealias Record = CoreHwp.HwpUnknownRecord
            func record(_ tag: CoreHwp.HwpSectionTag, _ words: [UInt32] = [], _ children: [Record] = []) -> Record {
                Record(
                    tagId: tag.rawValue, level: 0,
                    payload: words.reduce(into: Data()) { data, word in
                        withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
                    },
                    children: children
                )
            }
            func object(
                _ id: CoreHwp.HwpCommonCtrlId, _ category: UInt32, _ children: [Record] = []
            ) -> Record {
                record(.ctrlHeader, [id.rawValue, category << 26], children)
            }
            func paragraph(_ controls: [Record]) -> Record {
                record(.paraHeader, [], controls)
            }
            func renumbering(_ number: UInt32) -> Record {
                record(.ctrlHeader, [CoreHwp.HwpOtherCtrlId.newNumber.rawValue, 4, number])
            }
            // 앞의 표, 묶음, 뒤의 표, 뒤의 그림.
            func numbers(_ controls: [Record], isBroken: Bool = false) throws -> [Int] {
                var group = HwpSynthetic.inlineShapeObject(width: 1000, height: 1000)
                group.commonCtrlProperty.propertyInfo.numberingCategoryRawValue = 1
                group.shapeComponentArray[0].unknownChildren = [
                    record(.shapeComponent, [], [record(.shapeComponent, [], [
                        record(.listHeader), paragraph(controls),
                    ])]),
                ]
                var shape = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
                shape.ctrlHeaderArray = [.genShapeObject(group)]
                if isBroken {
                    // 공통 속성이 잘린 묶음.
                    shape.ctrlHeaderArray = [.container(CoreHwp.HwpShapeControl(
                        ctrlId: .container, commonCtrlProperty: nil, rawPayload: Data(), rawTrailing: Data(),
                        shapeComponentArray: group.shapeComponentArray, eqEditArray: [], eqEditRecords: [],
                        ctrlDataRecords: [], unknownChildren: []
                    ))]
                }
                return self.numbers([Support.section([
                    Support.host(try captioned()), shape, Support.host(try captioned()),
                    Support.host(try captioned("그림 ", category: .figure, kind: 3)),
                ])])
            }
            expect(try numbers([])) == [1, 2, 2]
            expect(try numbers([object(.table, 2)])) == [1, 3, 2]
            expect(try numbers([object(.table, 2)], isBroken: true)) == [1, 3, 1]
            // 셋째 비트는 읽지 않는다.
            expect(try numbers([object(.table, 6), object(.genShapeObject, 1)])) == [1, 3, 3]
            // 칸에 든 것을 세고 캡션에 든 것을 센다. 저장본에는 캡션이 앞에 있다.
            expect(try numbers([object(.table, 2, [
                record(.listHeader), paragraph([renumbering(30)]),
                record(.table), record(.listHeader), paragraph([renumbering(20)]),
            ])])) == [1, 30, 2]
            // 안쪽의 묶음도 하나로 세고 그 글상자로 내려간다.
            expect(try numbers([object(.genShapeObject, 1, [
                record(.shapeComponent, [], [record(.shapeComponent, [], [
                    record(.listHeader), paragraph([object(.table, 2), object(.table, 2)]),
                ])]),
            ])])) == [1, 4, 3]
            expect(try numbers([record(.ctrlHeader), record(.ctrlHeader, [CoreHwp.HwpCommonCtrlId.table.rawValue])]))
                == [1, 2, 2]
        }

        /// 번호를 찾느라 훑는 캡션도 걸음 상한에 든다.
        func testLookingForTheNumberIsBounded() throws {
            var paragraph = try HwpSynthetic.textParagraph("캡션")
            paragraph.ctrlHeaderArray = Array(
                repeating: HwpSynthetic.bookmarkControl("자리"), count: 1000
            )
            let table = try Support.table(
                caption: Support.caption(.bottom, paragraphs: [paragraph]), cell: []
            )
            let sections = [Support.section([Support.host(table)])]
            func isTruncated(limit: Int) -> Bool {
                HwpParagraphNumbering.generate(
                    sections: sections, index: HwpIndex(from: CoreHwp.HwpFile()),
                    maximumEntries: 100, maximumVisitedNodes: limit
                ).isTruncated
            }
            // 캡션은 번호를 찾을 때와 문단을 방문할 때 한 번씩 지난다.
            expect(isTruncated(limit: 1500)) == true
            expect(isTruncated(limit: 2100)) == false
        }

        /// 묶음에서 훑는 레코드도, 번호에 미치는 몫이 없어도 걸음 상한에 든다.
        func testLookingIntoAGroupIsBounded() {
            typealias Record = CoreHwp.HwpUnknownRecord
            func record(_ tag: CoreHwp.HwpSectionTag, _ children: [Record] = []) -> Record {
                Record(tagId: tag.rawValue, level: 0, payload: Data(), children: children)
            }
            let paragraph = record(.paraHeader, Array(repeating: record(.ctrlHeader), count: 500))
            for textbox in [
                [paragraph, paragraph], Array(repeating: record(.paraHeader), count: 1000),
                Array(repeating: record(.listHeader), count: 1000),
            ] {
                var group = HwpSynthetic.inlineShapeObject(width: 1000, height: 1000)
                group.shapeComponentArray[0].unknownChildren = [record(.shapeComponent, textbox)]
                var host = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
                host.ctrlHeaderArray = [.genShapeObject(group)]
                func isTruncated(limit: Int) -> Bool {
                    HwpParagraphNumbering.generate(
                        sections: [Support.section([host])], index: HwpIndex(from: CoreHwp.HwpFile()),
                        maximumEntries: 100, maximumVisitedNodes: limit
                    ).isTruncated
                }
                expect(isTruncated(limit: 900)) == true
                expect(isTruncated(limit: 1100)) == false
            }
        }

        /// 묶인 도형이 없는 개체 요소도 걸음 상한에 든다.
        func testLookingIntoComponentsIsBounded() {
            var shape = HwpSynthetic.inlineShapeObject(width: 1000, height: 1000)
            shape.shapeComponentArray = Array(repeating: shape.shapeComponentArray[0], count: 1000)
            var host = HwpSynthetic.paragraphWithInlineControl(prefix: "", suffix: "")
            host.ctrlHeaderArray = [.genShapeObject(shape)]
            func isTruncated(limit: Int) -> Bool {
                HwpParagraphNumbering.generate(
                    sections: [Support.section([host])], index: HwpIndex(from: CoreHwp.HwpFile()),
                    maximumEntries: 100, maximumVisitedNodes: limit
                ).isTruncated
            }
            expect(isTruncated(limit: 900)) == true
            expect(isTruncated(limit: 1100)) == false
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
