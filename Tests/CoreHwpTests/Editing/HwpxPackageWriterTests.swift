@testable import CoreHwp
import Foundation
import Nimble
import SWCompression
import XCTest

/// 다시 쓴 ZIP은 바꾼 항목 말고는 원본과 바이트까지 같아야 한다.
final class HwpxPackageWriterTests: XCTestCase {
    func testRewritingWithoutChangesReproducesEveryFixture() throws {
        let documents = try HwpxEditingSupport.documents()
        expect(documents.count) >= 42
        for (id, data) in documents {
            let output = try HwpxPackageWriter(data: data).data(replacing: [:])
            expect(output == data).to(beTrue(), description: id)
        }
    }

    func testReplacingOneEntryKeepsEveryOtherRecord() throws {
        let data = try HwpxEditingSupport.document("noori")
        let content = Data(String(repeating: "<새 내용/>", count: 500).utf8)
        let output = try HwpxPackageWriter(data: data)
            .data(replacing: ["Contents/section0.xml": content])

        let before = try RawZip(data)
        let after = try RawZip(output)
        expect(after.records.map(\.name)) == before.records.map(\.name)
        for (old, new) in zip(before.records, after.records) {
            guard old.name != "Contents/section0.xml" else {
                expect(new.method) == old.method
                expect(new.flags & 0x08) == 0
                expect(new.checksum) == ZipBuilder.crc32(of: content)
                expect(new.localChecksum) == new.checksum
                expect(new.localSizes) == new.sizes
                expect(new.sizes) == [UInt32(new.payload.count), UInt32(content.count)]
                expect(try Deflate.decompress(data: new.payload)) == content
                continue
            }
            expect(new.localRecord == old.localRecord).to(beTrue(), description: old.name)
            expect(new.directoryWithoutOffset).to(
                equal(old.directoryWithoutOffset), description: old.name
            )
        }
        expect(try HwpxEditingSupport.entries(of: output)["Contents/section0.xml"]) == content
    }

    func testStoredEntriesStayStored() throws {
        let data = HwpxEditingSupport.archive(
            section: HwpxArchiveFixture.sectionXML,
            extra: [ZipBuilder.Entry(name: "raw.bin", content: Data([1, 2, 3]), method: 0)]
        )
        let output = try HwpxPackageWriter(data: data).data(replacing: ["raw.bin": Data([9, 8])])
        let record = try XCTUnwrap(RawZip(output).records.last)
        expect(record.method) == 0
        expect(record.payload) == Data([9, 8])
        expect(record.checksum) == ZipBuilder.crc32(of: Data([9, 8]))
    }

    /// descriptor·extra·주석·채움 바이트가 있는 아카이브.
    private func decoratedArchive() -> RawZipBuilder {
        var builder = RawZipBuilder()
        builder.leading = Data("앞 바이트".utf8)
        builder.entries = [
            .init(name: "mimetype", content: Data("application/hwp+zip".utf8), method: 0),
            .init(
                name: "a.xml", content: Data("<a/>".utf8), method: 8,
                hasDescriptor: true, localExtra: Data([0x99, 0x99, 1, 0, 7]),
                directoryExtra: Data([0x98, 0x98, 0, 0]), comment: Data("항목 주석".utf8),
                padding: Data(repeating: 0xAB, count: 13)
            ),
            .init(name: "b.xml", content: Data("<b/>".utf8), method: 8, hasDescriptor: true),
            .init(name: "c.bin", content: Data([5, 6, 7]), method: 0),
        ]
        builder.betweenDirectoryAndEnd = Data()
        builder.comment = Data("보관 주석".utf8)
        return builder
    }

    func testDescriptorsExtrasCommentsAndPaddingSurvive() throws {
        let data = decoratedArchive().build()
        expect(try HwpxPackageWriter(data: data).data(replacing: [:]) == data).to(beTrue())

        let content = Data("<b>바꾼 내용</b>".utf8)
        var expected = decoratedArchive()
        expected.entries[2].content = content
        expected.entries[2].hasDescriptor = false
        // 앞에 바이트가 있으면 mimetype이 0번 자리가 아니라 편집할 때 바로잡는다.
        expected.leading = Data()
        expected.betweenFirstAndSecond = Data("앞 바이트".utf8)
        let output = try HwpxPackageWriter(data: data).data(replacing: ["b.xml": content])
        let records = try RawZip(output).records
        let expectedRecords = try RawZip(expected.build()).records
        expect(records.map(\.name)) == expectedRecords.map(\.name)
        for (record, reference) in zip(records, expectedRecords) where record.name != "b.xml" {
            expect(record.localRecord == reference.localRecord)
                .to(beTrue(), description: record.name)
            expect(record.directoryWithoutOffset) == reference.directoryWithoutOffset
        }
        expect(records[2].flags & 0x08) == 0
        expect(try Deflate.decompress(data: records[2].payload)) == content
        expect(output.suffix(Data("보관 주석".utf8).count)) == Data("보관 주석".utf8)
        expect(records[1].comment) == Data("항목 주석".utf8)
    }

    func testMisplacedMimetypeMovesOnlyWhenSomethingChanges() throws {
        var builder = ZipBuilder()
        builder.entries = [
            ZipBuilder.Entry(name: "a.xml", content: Data("<a/>".utf8)),
            ZipBuilder.Entry(name: "mimetype", content: Data("application/hwp+zip".utf8)),
            ZipBuilder.Entry(name: "b.xml", content: Data("<b/>".utf8)),
        ]
        let data = builder.build()
        let writer = try HwpxPackageWriter(data: data)
        expect(try writer.data(replacing: [:]) == data).to(beTrue())

        let output = try writer.data(replacing: ["b.xml": Data("<c/>".utf8)])
        let records = try RawZip(output).records
        expect(records.map(\.name)) == ["mimetype", "a.xml", "b.xml"]
        expect(records[0].offset) == 0
        expect(records[0].method) == 0
        expect(records[0].payload) == Data("application/hwp+zip".utf8)
        // OCF가 정한 자리: 이름은 30바이트, 내용은 38바이트에서 시작한다.
        expect(output[30 ..< 57]) == Data("mimetypeapplication/hwp+zip".utf8)
        expect(try HwpxEditingSupport.entries(of: output)["a.xml"]) == Data("<a/>".utf8)
        expect(try HwpxEditingSupport.entries(of: output)["b.xml"]) == Data("<c/>".utf8)
    }

    func testCompressedLeadingMimetypeIsStoredOnEdit() throws {
        var builder = ZipBuilder()
        builder.entries = [
            ZipBuilder.Entry(name: "mimetype", content: Data("application/hwp+zip".utf8)),
            ZipBuilder.Entry(name: "a.xml", content: Data("<a/>".utf8)),
        ]
        let output = try HwpxPackageWriter(data: builder.build())
            .data(replacing: ["a.xml": Data("<b/>".utf8)])
        let first = try XCTUnwrap(RawZip(output).records.first)
        expect(first.method) == 0
        expect(first.payload) == Data("application/hwp+zip".utf8)
    }

    /// 이름 뒤에 extra가 있으면 내용이 38바이트에서 시작하지 않는다.
    func testLeadingMimetypeLosesItsExtraFieldOnEdit() throws {
        var builder = RawZipBuilder()
        builder.entries = [
            .init(
                name: "mimetype", content: Data("application/hwp+zip".utf8), method: 0,
                localExtra: Data([0x99, 0x99, 1, 0, 7])
            ),
            .init(name: "a.xml", content: Data("<a/>".utf8), method: 8),
        ]
        let data = builder.build()
        let writer = try HwpxPackageWriter(data: data)
        expect(try writer.data(replacing: [:]) == data).to(beTrue())
        let output = try writer.data(replacing: ["a.xml": Data("<b/>".utf8)])
        expect(output[30 ..< 57]) == Data("mimetypeapplication/hwp+zip".utf8)
        expect(try HwpxEditingSupport.entries(of: output)["a.xml"]) == Data("<b/>".utf8)
    }

    func testUnknownEntryAndUnsupportedMethodThrow() throws {
        var builder = ZipBuilder()
        builder.entries = [
            ZipBuilder.Entry(name: "a.xml", content: Data([1]), method: 12, storedPayload: Data([1])),
        ]
        let writer = try HwpxPackageWriter(data: builder.build())
        expect { try writer.data(replacing: ["none": Data()]) }
            .to(throwError(errorType: HwpEditError.self))
        expect { try writer.data(replacing: ["a.xml": Data()]) }
            .to(throwError(errorType: HwpEditError.self))
    }

    func testOutputAtTheLimitIsRefused() throws {
        let data = try HwpxEditingSupport.document("plain-text-minimal")
        let writer = try HwpxPackageWriter(data: data)
        expect(try writer.data(replacing: [:], maximumByteCount: UInt64(data.count + 1)).count)
            == data.count
        expect { try writer.data(replacing: [:], maximumByteCount: UInt64(data.count)) }
            .to(throwError(HwpEditError.outputLimitExceeded("\(data.count) bytes")))
    }

    func testTooManyEntriesAreRefused() {
        var builder = ZipBuilder()
        builder.entries = (0 ..< 0xFFFF).map {
            ZipBuilder.Entry(name: String($0), content: Data(), method: 0)
        }
        let data = builder.build()
        // 읽기 경로가 이미 Zip64 표식으로 거부하는 개수다.
        expect { try HwpxPackageWriter(data: data) }.to(throwError())
    }

    /// 항목마다 경계를 처음부터 찾던 때는 이 크기에 10초가 넘게 걸렸다.
    func testOpeningManyEntriesTakesLinearTime() throws {
        var builder = ZipBuilder()
        builder.entries = (0 ..< 16000).map {
            ZipBuilder.Entry(name: String($0), content: Data(), method: 0)
        }
        let data = builder.build()
        let start = Date()
        let writer = try HwpxPackageWriter(data: data)
        expect(Date().timeIntervalSince(start)) < 3
        expect(try writer.data(replacing: [:]) == data).to(beTrue())
    }

    func testEntriesSharingOneLocalRecordCannotBeEdited() throws {
        var builder = RawZipBuilder()
        builder.entries = [
            .init(name: "a.xml", content: Data("<a/>".utf8), method: 0),
            .init(name: "a.xml", content: Data("<a/>".utf8), method: 0, sharesPreviousRecord: true),
        ]
        let data = builder.build()
        let writer = try HwpxPackageWriter(data: data)
        expect(try writer.data(replacing: [:]) == data).to(beTrue())
        expect { try writer.data(replacing: ["a.xml": Data()]) }
            .to(throwError(errorType: HwpEditError.self))
    }

    /// 다음 항목까지 걸친 항목을 받으면 다음 항목을 고칠 때 이 항목이 깨진다.
    func testOverlappingEntriesAreRefused() throws {
        var builder = ZipBuilder()
        builder.entries = [
            ZipBuilder.Entry(name: "a.xml", content: Data("<a/>".utf8), method: 0),
            ZipBuilder.Entry(name: "b.xml", content: Data("<b/>".utf8), method: 0),
        ]
        var data = builder.build()
        let directory = try XCTUnwrap(RawZip(data).records.first).directoryOffset
        expect { try HwpxPackageWriter(data: data) }.notTo(throwError())
        data[directory + 20] += 1
        expect { try HwpxPackageWriter(data: data) }
            .to(throwError(errorType: HwpEditError.self))
    }

    func testDamagedArchivesThrow() throws {
        let data = try HwpxEditingSupport.document("plain-text-minimal")
        for length in stride(from: 0, to: data.count, by: 211) {
            expect { try HwpxPackageWriter(data: data.prefix(length)) }.to(throwError())
        }
        // 어느 자리의 바이트가 깨져도 트랩하지 않는다.
        let directory = try XCTUnwrap(RawZip(data).records.first).directoryOffset
        for offset in directory ..< data.count {
            var damaged = data
            damaged[offset] ^= 0xFF
            do {
                _ = try HwpxPackageWriter(data: damaged).data(replacing: ["version.xml": Data()])
            } catch {
                expect(error is HwpError || error is HwpEditError).to(beTrue())
            }
        }
    }

    func testSlicedDataIsAccepted() throws {
        let data = try HwpxEditingSupport.document("plain-text-minimal")
        let slice = (Data([1, 2, 3]) + data).dropFirst(3)
        expect(try HwpxPackageWriter(data: slice).data(replacing: [:]) == data).to(beTrue())
    }
}

/// 프로덕션 코드를 쓰지 않는 ZIP 판독기 — 다시 쓴 결과를 독립적으로 확인한다.
struct RawZip {
    struct Record {
        var name: String
        var offset: Int
        var directoryOffset: Int
        var flags: UInt16
        var method: UInt16
        var checksum: UInt32
        var sizes: [UInt32]
        var localChecksum: UInt32
        var localSizes: [UInt32]
        var payload: Data
        /// local header부터 다음 항목 앞까지
        var localRecord: Data
        var directoryWithoutOffset: Data
        var comment: Data
    }

    private(set) var records: [Record] = []

    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        func read16(_ offset: Int) -> Int {
            Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
        }
        func read32(_ offset: Int) -> Int {
            read16(offset) | read16(offset + 2) << 16
        }
        let end = try XCTUnwrap((0 ... bytes.count - 22).last { read32($0) == 0x0605_4B50 })
        let start = read32(end + 16)
        var offset = start
        for _ in 0 ..< read16(end + 10) {
            let nameEnd = offset + 46 + read16(offset + 28)
            let extraEnd = nameEnd + read16(offset + 30)
            let next = extraEnd + read16(offset + 32)
            let local = read32(offset + 42)
            let payload = local + 30 + read16(local + 26) + read16(local + 28)
            var directory = Data(bytes[offset ..< next])
            directory.replaceSubrange(42 ..< 46, with: [0, 0, 0, 0])
            records.append(Record(
                name: String(decoding: bytes[(offset + 46) ..< nameEnd], as: UTF8.self),
                offset: local, directoryOffset: offset,
                flags: UInt16(read16(offset + 8)), method: UInt16(read16(offset + 10)),
                checksum: UInt32(read32(offset + 16)),
                sizes: [UInt32(read32(offset + 20)), UInt32(read32(offset + 24))],
                localChecksum: UInt32(read32(local + 14)),
                localSizes: [UInt32(read32(local + 18)), UInt32(read32(local + 22))],
                payload: Data(bytes[payload ..< payload + read32(offset + 20)]),
                localRecord: Data(), directoryWithoutOffset: directory,
                comment: Data(bytes[extraEnd ..< next])
            ))
            offset = next
        }
        expect(offset - start) == read32(end + 12)
        let boundaries = records.map(\.offset).sorted() + [start]
        for index in records.indices {
            let local = records[index].offset
            let next = boundaries.first { $0 > local } ?? start
            records[index].localRecord = Data(bytes[local ..< next])
        }
    }
}

/// `ZipBuilder`가 만들지 못하는 extra·주석·채움 바이트까지 쓰는 합성기.
struct RawZipBuilder {
    struct Entry {
        var name: String
        var content: Data
        var method: UInt16
        var hasDescriptor = false
        var localExtra = Data()
        var directoryExtra = Data()
        var comment = Data()
        var padding = Data()
        var sharesPreviousRecord = false
    }

    var leading = Data()
    var entries: [Entry] = []
    var betweenFirstAndSecond = Data()
    var betweenDirectoryAndEnd = Data()
    var comment = Data()

    func build() -> Data {
        var archive = leading
        var directory = Data()
        var offset = 0
        for (index, entry) in entries.enumerated() {
            let payload = entry.method == 8 ? Deflate.compress(data: entry.content) : entry.content
            let flags: UInt16 = entry.hasDescriptor ? 0x0C : entry.method == 0 ? 0 : 0x04
            let sizes = [ZipBuilder.crc32(of: entry.content), UInt32(payload.count),
                         UInt32(entry.content.count)]
            if !entry.sharesPreviousRecord {
                offset = archive.count
                archive.appendLittleEndian(UInt32(0x0403_4B50))
                [20, flags, entry.method, 0x1234, 0x5678].forEach { archive.appendLittleEndian($0) }
                sizes.forEach { archive.appendLittleEndian(entry.hasDescriptor ? 0 : $0) }
                archive.appendLittleEndian(UInt16(entry.name.utf8.count))
                archive.appendLittleEndian(UInt16(entry.localExtra.count))
                archive.append(Data(entry.name.utf8) + entry.localExtra + payload)
                if entry.hasDescriptor {
                    archive.appendLittleEndian(UInt32(0x0807_4B50))
                    sizes.forEach { archive.appendLittleEndian($0) }
                }
                archive.append(entry.padding)
            }
            directory.appendLittleEndian(UInt32(0x0201_4B50))
            [20, 20, flags, entry.method, 0x1234, 0x5678]
                .forEach { directory.appendLittleEndian($0) }
            sizes.forEach { directory.appendLittleEndian($0) }
            [entry.name.utf8.count, entry.directoryExtra.count, entry.comment.count, 0, 1]
                .forEach { directory.appendLittleEndian(UInt16($0)) }
            directory.appendLittleEndian(UInt32(0x20))
            directory.appendLittleEndian(UInt32(offset))
            directory.append(Data(entry.name.utf8) + entry.directoryExtra + entry.comment)
            if index == 0 {
                archive.append(betweenFirstAndSecond)
            }
        }
        let start = archive.count
        archive.append(directory + betweenDirectoryAndEnd)
        archive.appendLittleEndian(UInt32(0x0605_4B50))
        [0, 0, entries.count, entries.count].forEach { archive.appendLittleEndian(UInt16($0)) }
        archive.appendLittleEndian(UInt32(directory.count))
        archive.appendLittleEndian(UInt32(start))
        archive.appendLittleEndian(UInt16(comment.count))
        archive.append(comment)
        return archive
    }
}
