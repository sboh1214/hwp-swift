@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 낡은 줄 캐시가 남으면 한글이 옛 자리에 글자를 겹쳐 그린다. 고친 문단부터 구역 끝까지, 셀이면
/// 셀 끝까지와 표를 품은 문단부터 구역 끝까지 지운다. 그 앞과 다른 셀은 건드리지 않는다.
final class HwpEditableDocumentLineCacheTests: XCTestCase {
    private typealias Support = EditableDocumentSupport

    /// 줄 캐시가 있는 문단의 자리.
    private func cached(in document: HwpEditableDocument) -> Set<HwpEditPath> {
        Set(Support.paths(in: document).filter {
            document.paragraph(at: $0)?.paraLineSeg.paraLineSegInternalArray.isEmpty == false
        })
    }

    private func samples() throws -> [Support.Sample] {
        try Support.samples().filter { $0.id == "noori" }
    }

    private func saved(_ document: HwpEditableDocument) throws -> HwpEditableDocument {
        try HwpEditableDocument(data: document.verifiedFileData())
    }

    func testOpeningAndSavingKeepsTheCache() throws {
        for sample in try samples() {
            let document = try HwpEditableDocument(data: sample.data)
            let original = cached(in: document)
            expect(original.count).to(beGreaterThan(50), description: sample.name)
            expect(try self.cached(in: self.saved(document))) == original
        }
    }

    func testBodyEditClearsToTheEndOfTheSection() throws {
        for sample in try samples() {
            var document = try HwpEditableDocument(data: sample.data)
            let original = cached(in: document)
            let count = document.file.sectionArray[0].paragraph.count
            let path = HwpEditPath(section: 0, paragraph: count / 2)
            let start = HwpEditPosition(path: path, offset: document.startOffset(of: path))
            _ = try document.replace(HwpEditRange(caret: start), with: "가")
            // 표 안 글자의 캐시는 셀 안의 상대 좌표라, 표가 밀려나도 그대로 맞다.
            let expected = original.filter { $0.paragraph < count / 2 || !$0.steps.isEmpty }
            expect(self.cached(in: document)).to(equal(expected), description: sample.name)
            expect(try self.cached(in: self.saved(document)))
                .to(equal(expected), description: "\(sample.name) 저장본")

            _ = document.undo()
            expect(self.cached(in: document)).to(equal(original), description: "\(sample.name) 취소")
            expect(try self.cached(in: self.saved(document))) == original
        }
    }

    func testCellEditClearsTheCellAndTheBodyFromItsTable() throws {
        for sample in try samples() {
            var document = try HwpEditableDocument(data: sample.data)
            let original = cached(in: document)
            // 문단이 둘 이상인 셀의 둘째 문단
            let path = try Support.unwrapped(Support.paths(in: document).first {
                $0.steps.count == 1 && $0.indexInList == 1
            })
            let start = HwpEditPosition(path: path, offset: document.startOffset(of: path))
            _ = try document.replace(HwpEditRange(caret: start), with: "가")
            let expected = original.filter { other in
                if other.steps.isEmpty {
                    return other.paragraph < path.paragraph
                }
                return !(other.isInSameList(as: path) && other.indexInList >= path.indexInList)
            }
            expect(expected.count) < original.count
            expect(self.cached(in: document)).to(equal(expected), description: sample.name)
            expect(try self.cached(in: self.saved(document)))
                .to(equal(expected), description: "\(sample.name) 저장본")
        }
    }
}
