@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// `.hwp` 저장 직전의 검사가 실제로 저장을 막는가. 검사기가 위반을 찾아내는 것과, 그 결과로 저장을
/// 거절하는 것은 다른 일이다.
final class Hwp5SaveGateTests: XCTestCase {
    private typealias Records = [Hwp5TestRecord]

    private func source(_ data: Data) throws -> Hwp5DocumentSource {
        try Hwp5DocumentSource(data: data, file: HwpFile(fromData: data), limits: .default)
    }

    private func damaged(
        _ source: Hwp5DocumentSource, _ damage: (inout Records) throws -> Void
    ) throws -> HwpSectionSource {
        var records = try Hwp5TestRecord.records(of: source.section(at: 0).data)
        try damage(&records)
        return HwpSectionSource(
            prefix: Data(), paragraphs: [Hwp5TestRecord.stream(records)], suffix: Data()
        )
    }

    private let damages: [(String, (inout Records) throws -> Void)] = [
        ("글자 수", { $0[0].set($0[0].uint32(at: 0) + 1, at: 0) }),
        ("마지막 문단", { $0[0].set($0[0].uint32(at: 0) ^ 0x8000_0000, at: 0) }),
        ("컨트롤 마스크", { $0[0].set($0[0].uint32(at: 4) ^ 1 << 9, at: 4) }),
        ("글자 모양 수", { $0[0].set($0[0].uint16(at: 12) + 1, at: 12) }),
        ("줄 수", { $0[0].set($0[0].uint16(at: 16) + 1, at: 16) }),
        ("자식 순서", { records in
            let shape = try XCTUnwrap(records.firstIndex { $0.tag == .paraCharShape })
            records.swapAt(shape, shape + 1)
        }),
    ]

    func testNewlyBrokenSectionsAreNotSaved() throws {
        let source = try source(CompoundFileSamples.data("CharShape"))
        for (name, damage) in damages {
            let section = try damaged(source, damage)
            expect { try source.fileData(sections: [0: section], shapes: HwpAppendedShapes()) }
                .to(throwError { (error: HwpEditError) in
                    guard case .integrityViolation = error else {
                        return fail("\(name): \(error)")
                    }
                }, description: name)
        }
    }

    /// 원본이 이미 어기던 규칙은 저장을 막지 않지만, 거기에 새로 더한 것은 막는다.
    func testViolationsOfTheOriginalDoNotBlockSaving() throws {
        let original = try CompoundFileSamples.data("CharShape")
        let mask = damages[2].1
        let broken = try HwpCompoundFile(data: original).replacing([
            ["BodyText", "Section0"]: HwpCompressedStream.encode(
                damaged(source(original), mask).data
            ),
        ])
        var document = try HwpEditableDocument(data: broken)
        let last = try XCTUnwrap(document.file.sectionArray.first).paragraph.count - 1
        let path = HwpEditPath(section: 0, paragraph: last)
        _ = try document.replace(
            HwpEditRange(caret: .init(path: path, offset: document.endOffset(of: path))), with: "끝"
        )
        expect { try document.verifiedFileData() }.toNot(throwError())

        let source = try source(broken)
        let section = try damaged(source, damages[4].1)
        expect { try source.fileData(sections: [0: section], shapes: HwpAppendedShapes()) }
            .to(throwError(errorType: HwpEditError.self))
    }

    /// 돌려주기 전에 다시 열어 견준다. 저장한 바이트가 화면의 모델과 다르면 돌려주지 않는다.
    func testBytesThatReopenDifferentlyAreNotReturned() throws {
        for sample in try EditableDocumentSupport.samples() where sample.id == "noori" {
            var document = try HwpEditableDocument(data: sample.data)
            expect { try document.verifiedFileData() }.toNot(throwError())
            document.file.sectionArray[0].paragraph.swapAt(4, 5)
            expect { try document.verifiedFileData() }
                .to(throwError(errorType: HwpEditError.self), description: sample.name)
        }
    }

    /// 편집하지 않은 저장도 컨테이너를 다시 쓴다. 입력을 그대로 돌려주는 지름길이면 푼 스트림
    /// 비교로는 드러나지 않으므로, 쓰기 경로의 결과와 바이트로 견준다.
    func testSavingWithoutEditsRewritesTheContainer() throws {
        var rewrittenCount = 0
        for sample in try EditableDocumentSupport.samples() where sample.format == .hwp {
            let saved = try HwpEditableDocument(data: sample.data).fileData()
            let rebuilt = try HwpCompoundFile(data: sample.data).replacing([:])
            expect(saved == rebuilt).to(beTrue(), description: sample.name)
            rewrittenCount += saved == sample.data ? 0 : 1
        }
        // 다시 쓴 결과가 입력과 같기만 하면 이 시험은 아무것도 보지 못한다.
        expect(rewrittenCount) >= 50
    }
}
