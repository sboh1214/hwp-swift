@testable import CoreHwp
import Foundation
import Nimble
import XCTest

final class HwpBlankDocumentTests: XCTestCase {
    /// 새 문서는 한글이 저장한 빈 문서와 본문·모양이 같다.
    func testBlankDocumentsMatchHancomBlankDocuments() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let references: [HwpDocumentFormat: String] = [
            .hwp: "Fixtures/blank-win2020/document.hwp",
            .hwpx: "HwpxFixtures/blank-win2020/document.hwpx",
        ]
        for format in HwpDocumentFormat.allCases {
            let blank = try HwpFile(fromData: HwpBlankDocument.data(for: format))
            let path = try XCTUnwrap(references[format])
            let reference = try HwpFile(fromPath: root.appendingPathComponent(path).path)
            expect(blank.sectionArray) == reference.sectionArray
            expect(blank.docInfo) == reference.docInfo
            expect(blank.parseDiagnostics()) == reference.parseDiagnostics()
            // 원본을 만든 사람의 이름이 새 문서에 따라가지 않는다.
            let summary = String(decoding: blank.summary.rawPayload, as: UTF8.self)
            expect(summary.filter { $0 != "\0" }).toNot(contain("sboh"))
        }
    }
}
