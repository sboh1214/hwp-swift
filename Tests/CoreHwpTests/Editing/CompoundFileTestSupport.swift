@testable import CoreHwp
import Foundation
import Nimble
import OLEKit

/// 저장 컨테이너 시험이 함께 쓰는 입력과 대조.
enum CompoundFileSamples {
    /// 스트림이 전부 mini stream에 들어가는 작은 문서
    static let small = "plain-text-minimal"

    static func data(_ fixture: String) throws -> Data {
        try Data(contentsOf: hwpURL(#file, fixture))
    }

    /// 압축되지 않는 재현 가능한 바이트. 섹터가 뒤바뀌면 내용 비교에서 드러난다.
    static func noise(_ count: Int, seed: UInt32 = 1) -> Data {
        var state = seed
        var words = [UInt32]()
        words.reserveCapacity(count / 4 + 1)
        for _ in 0 ... count / 4 {
            state = state &* 1_664_525 &+ 1_013_904_223
            words.append(state)
        }
        return words.withUnsafeBytes { Data($0) }.prefix(count)
    }

    /// OLEKit이 읽은 전체 스트림. 우리 리더와 독립된 대조군이다.
    static func streamsByOLEKit(_ data: Data) throws -> [[String]: Data] {
        let file = try coreHwpOLEFile(fromData: data)
        var streams = [[String]: Data]()
        func visit(_ entry: DirectoryEntry, _ parent: [String]) throws {
            let path = parent + [entry.name]
            if entry.type == .stream {
                streams[path] = entry.streamSize == 0 ? Data() : try file.stream(entry).readDataToEnd()
            }
            for child in entry.children {
                try visit(child, path)
            }
        }
        for child in file.root.children {
            try visit(child, [])
        }
        return streams
    }

    /// `original`에서 `changes`만 바꿔 저장하고, 구조와 전체 스트림을 검사한 결과를 돌려준다.
    @discardableResult
    static func rebuild(
        _ original: Data, changing changes: [[String]: Data] = [:],
        file: FileString = #filePath, line: UInt = #line
    ) throws -> Data {
        let source = try HwpCompoundFile(data: original)
        let rebuilt = try source.replacing(changes)
        expect(file: file, line: line, CompoundFileValidator.violations(
            in: rebuilt, original: original
        )).to(beEmpty())

        let expected = try streamsByOLEKit(original).merging(changes) { $1 }
        // 실패할 때 Nimble이 수 MB를 문자열로 만들지 않도록 비교 결과만 넘긴다.
        let sameByOLEKit = try streamsByOLEKit(rebuilt) == expected
        expect(file: file, line: line, sameByOLEKit).to(beTrue(), description: "OLEKit")
        let reopened = try HwpCompoundFile(data: rebuilt)
        let sameByReader = try expected.allSatisfy { path, content in
            try reopened.streamData(at: path) == content
        }
        expect(file: file, line: line, sameByReader).to(beTrue(), description: "HwpCompoundFile")
        expect(file: file, line: line, reopened.streamPaths) == source.streamPaths
        expect(file: file, line: line, reopened.storagePaths) == source.storagePaths
        return rebuilt
    }
}

extension Data {
    /// `offset`의 4바이트를 LE로 바꾼 사본
    func settingWord(_ value: UInt32, at offset: Int) -> Data {
        settingBytes((0 ..< 4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }, at: offset)
    }

    func settingBytes(_ bytes: [UInt8], at offset: Int) -> Data {
        var copy = self
        copy.replaceSubrange(offset ..< offset + bytes.count, with: bytes)
        return copy
    }
}
