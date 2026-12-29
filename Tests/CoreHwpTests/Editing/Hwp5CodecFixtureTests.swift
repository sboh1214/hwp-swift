@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 실제 저장본 전수 — 풀었다가 되쓰면 원본과 바이트까지 같아야 편집이 손대지 않은 내용을 지킨다.
final class Hwp5CodecFixtureTests: XCTestCase {
    /// 나눈 조각을 이으면 원본이고, 최상위 문단 수는 로더가 읽은 것과 같다.
    func testSectionsSplitAndJoinWithoutLoss() throws {
        var sectionCount = 0
        for streams in try Hwp5FixtureStreams.all() {
            for section in streams.sections + streams.viewSections {
                let source = try HwpRecordScanner.section(of: section)
                expect(source.data == section).to(beTrue(), description: streams.id)
                expect(source.prefix.isEmpty && source.suffix.isEmpty).to(beTrue())
                expect(source.paragraphs.isEmpty) == false
                sectionCount += 1
            }
        }
        expect(sectionCount) >= 114
    }

    /// 본문·셀·각주·글상자·메모 어디에 있든 모든 문단이 왕복한다. 거부된 문단이 하나라도 있으면
    /// 여기서 이름이 나온다.
    func testEveryParagraphRoundTripsByteForByte() throws {
        var paragraphCount = 0
        for streams in try Hwp5FixtureStreams.all() {
            let codec = Hwp5ParagraphCodec(version: streams.version)
            for (index, section) in (streams.sections + streams.viewSections).enumerated() {
                let frames = try HwpRecordScanner.scan(section)
                for frame in frames.indices where frames[frame].tag == 66 {
                    let next = frames[(frame + 1)...].first { $0.level <= frames[frame].level }
                    let end = next?.range.lowerBound ?? section.count
                    let source = Hwp5Bytes.slice(
                        section, frames[frame].range.lowerBound ..< end
                    )
                    let place = "\(streams.id) section \(index) record \(frame)"
                    do {
                        // `content(of:)`가 스스로 검사하지만, 그 검사가 빠져도 드러나게 다시 본다.
                        let content = try codec.content(of: source)
                        let isSame = try codec.source(of: content) == source
                        expect(isSame).to(beTrue(), description: place)
                    } catch {
                        fail("\(place): \(error)")
                    }
                    paragraphCount += 1
                }
            }
        }
        expect(paragraphCount) >= 15780
    }

    func testEveryFixtureSatisfiesTheIntegrityRules() throws {
        for streams in try Hwp5FixtureStreams.all() {
            for sections in [streams.sections, streams.viewSections] where !sections.isEmpty {
                let violations = HwpDocumentIntegrity.violations(
                    docInfo: streams.docInfo, sections: sections, version: streams.version
                )
                expect(violations).to(beEmpty(), description: streams.id)
            }
        }
    }

    /// 문단 바이트만으로 만든 모델이 구역을 통째로 읽은 모델과 같아야, 화면에 그린 것과 저장한
    /// 파일을 다시 연 것이 같다. 셀 문단은 level이 0이 아니어서 따로 읽는 길을 탄다.
    func testParagraphModelsEqualTheLoadedSection() throws {
        var cellParagraphCount = 0
        for streams in try Hwp5FixtureStreams.all(includingSlow: false) {
            let codec = Hwp5ParagraphCodec(version: streams.version)
            for section in streams.sections + streams.viewSections {
                let source = try HwpRecordScanner.section(of: section)
                // 앱이 저장한 파일을 다시 열 때 쓰는 옵션으로 읽은 모델과 비교한다.
                let model = try HwpSection.load(section, streams.version, options: .viewer)
                expect(source.paragraphs.count) == model.paragraph.count
                for (index, bytes) in source.paragraphs.enumerated() {
                    let isLast = index == source.paragraphs.count - 1
                    let paragraph = try codec.model(of: bytes, isLast: isLast)
                    expect(paragraph == model.paragraph[index])
                        .to(beTrue(), description: "\(streams.id) paragraph \(index)")
                    cellParagraphCount += try compareCells(
                        in: bytes, model.paragraph[index], codec, streams.id
                    )
                }
            }
        }
        expect(cellParagraphCount) >= 200
    }

    /// 표마다 셀 번호가 `HwpTable.cellArray`와 맞는지 보고, 셀 문단 안의 표까지 내려간다.
    private func compareCells(
        in host: Data, _ model: HwpParagraph, _ codec: Hwp5ParagraphCodec, _ id: String
    ) throws -> Int {
        var count = 0
        for (control, ctrl) in (model.ctrlHeaderArray ?? []).enumerated() {
            guard case let .table(table) = ctrl else {
                continue
            }
            for (index, cell) in table.cellArray.enumerated() {
                let paragraphs = try codec.cellParagraphs(in: host, control: control, cell: index)
                expect(paragraphs.count) == cell.paragraphArray.count
                for (offset, bytes) in paragraphs.enumerated() {
                    let paragraph = try codec.model(
                        of: bytes, isLast: offset == paragraphs.count - 1
                    )
                    expect(paragraph == cell.paragraphArray[offset])
                        .to(beTrue(), description: "\(id) control \(control) cell \(index)")
                    count += try 1 + compareCells(in: bytes, paragraph, codec, id)
                }
                // 같은 문단을 도로 넣으면 바이트가 그대로다.
                let same = try codec.replacingCellParagraphs(
                    in: host, control: control, cell: index, with: paragraphs
                )
                expect(same == host).to(beTrue(), description: "\(id) cell \(index)")
            }
        }
        return count
    }

    /// 한글이 저장한 캡션 있는 표. 캡션은 셀 번호에 들지 않는다.
    func testCellNumbersSkipTheTableCaption() throws {
        let streams = try Hwp5FixtureStreams.load(Hwp5FixtureStreams.slowFixture)
        let codec = Hwp5ParagraphCodec(version: streams.version)
        let source = try HwpRecordScanner.section(of: streams.sections[22])
        let captioned = try source.paragraphs.compactMap { bytes -> (Data, Int, HwpTable)? in
            guard bytes.count > 2000 else {
                return nil
            }
            let model = try codec.model(of: bytes, isLast: false)
            for (index, ctrl) in (model.ctrlHeaderArray ?? []).enumerated() {
                if case let .table(table) = ctrl, table.caption != nil {
                    return (bytes, index, table)
                }
            }
            return nil
        }
        expect(captioned.count) == 1
        let (host, control, table) = try XCTUnwrap(captioned.first)
        expect(table.cellArray.map(\.header.cellProperty)).toNot(contain(nil))

        for (index, cell) in table.cellArray.enumerated() {
            let paragraphs = try codec.cellParagraphs(in: host, control: control, cell: index)
            expect(try paragraphs.map { try codec.content(of: $0).plainText })
                == cell.paragraphArray.map(\.plainText)
        }
        let count = table.cellArray.count
        expect { try codec.cellParagraphs(in: host, control: control, cell: count) }
            .to(throwError(HwpEditError.invalidPosition("cell \(count) of \(count)")))
    }
}
