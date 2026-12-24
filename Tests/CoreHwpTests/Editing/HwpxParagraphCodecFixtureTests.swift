@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 한글이 저장한 문단을 모두 풀었다가 되쓴다.
final class HwpxParagraphCodecFixtureTests: XCTestCase {
    private struct Tally {
        var editable = 0
        var refused: [String] = []
    }

    func testEveryFixtureParagraphRewritesToTheSameBytes() throws {
        var tally = Tally()
        var topLevelCount = 0
        for (id, data) in try HwpxEditingSupport.documents() {
            let file = try HwpFile(fromData: data, options: .viewer)
            let source = try HwpxEditingSupport.source(data)
            expect(try source.readOnlyReason(for: file)).to(beNil(), description: id)
            expect(source.sectionCount) == file.sectionArray.count
            let codec = source.paragraphCodec(for: .init())
            for index in 0 ..< source.sectionCount {
                let section = try source.section(at: index)
                let models = file.sectionArray[index].paragraph
                expect(section.paragraphs.count) == models.count
                topLevelCount += models.count
                for (offset, bytes) in section.paragraphs.enumerated() {
                    let isLast = offset == models.count - 1
                    // 다시 읽은 모델은 파일에서 연 모델과 같아야 한다.
                    expect(try codec.model(of: bytes, isLast: isLast) == models[offset])
                        .to(beTrue(), description: "\(id) section \(index) paragraph \(offset)")
                    try check(
                        bytes, model: models[offset], codec: codec, name: "\(id) \(index)/\(offset)",
                        depth: 0, tally: &tally
                    )
                }
            }
        }
        expect(tally.refused).to(beEmpty())
        expect(topLevelCount) >= 662
        expect(tally.editable) >= 1059
    }

    private func check(
        _ bytes: Data, model: HwpParagraph, codec: HwpxParagraphCodec,
        name: String, depth: Int, tally: inout Tally
    ) throws {
        do {
            let content = try codec.content(of: bytes)
            expect(try codec.source(of: content) == bytes).to(beTrue(), description: name)
            expect(content.length + 1) == Int(model.paraHeader.charCount)
            tally.editable += 1
        } catch {
            tally.refused.append("\(name): \(error)")
        }
        guard depth < 8 else {
            return
        }
        for (slot, control) in (model.ctrlHeaderArray ?? []).enumerated() {
            guard case let .table(table) = control else {
                continue
            }
            for (index, cell) in table.cellArray.enumerated() {
                let paragraphs = try codec.cellParagraphs(in: bytes, control: slot, cell: index)
                let path = "\(name) > \(slot)[\(index)]"
                expect(paragraphs.count).to(equal(cell.paragraphArray.count), description: path)
                expect(try codec.replacingCellParagraphs(
                    in: bytes, control: slot, cell: index, with: paragraphs
                ) == bytes).to(beTrue(), description: path)
                for (offset, pair) in zip(paragraphs, cell.paragraphArray).enumerated() {
                    try check(
                        pair.0, model: pair.1, codec: codec, name: "\(path)/\(offset)",
                        depth: depth + 1, tally: &tally
                    )
                }
            }
        }
    }

    /// 원본 보존 필드까지 같은 모델은 문서를 연 옵션을 그대로 주면 나온다.
    func testModelsMatchTheOptionsTheDocumentWasOpenedWith() throws {
        let data = try HwpxEditingSupport.document("noori")
        let file = try HwpFile(fromData: data, options: .default)
        let source = try HwpxDocumentSource(data: data, options: .default)
        let codec = source.paragraphCodec(for: .init())
        let paragraphs = try source.section(at: 0).paragraphs
        for (index, bytes) in paragraphs.enumerated() {
            let model = try codec.model(of: bytes, isLast: index == paragraphs.count - 1)
            expect(model == file.sectionArray[0].paragraph[index])
                .to(beTrue(), description: "paragraph \(index)")
        }
    }

    /// 줄 캐시만 지운 문단은 나머지 바이트가 같고 모델에서도 캐시만 빠진다.
    func testRemovingLineCacheTouchesNothingElse() throws {
        var removed = 0
        for (id, data) in try HwpxEditingSupport.documents() {
            let source = try HwpxEditingSupport.source(data)
            let codec = source.paragraphCodec(for: .init())
            for bytes in try source.section(at: 0).paragraphs {
                let stripped = try codec.removingLineCache(from: bytes)
                var content = try codec.content(of: bytes)
                removed += content.lineCache == nil ? 0 : 1
                content.lineCache = nil
                expect(try codec.source(of: content) == stripped).to(beTrue(), description: id)
                expect(try codec.removingLineCache(from: stripped)) == stripped
                expect(try codec.model(of: stripped, isLast: false).paraLineSeg
                    .paraLineSegInternalArray).to(beEmpty(), description: id)
            }
        }
        expect(removed) >= 500
    }
}
