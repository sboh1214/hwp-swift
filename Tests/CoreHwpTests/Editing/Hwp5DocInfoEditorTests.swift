@testable import CoreHwp
import Foundation
import Nimble
import XCTest

final class Hwp5DocInfoEditorTests: XCTestCase {
    // MARK: 더하기

    /// 전 픽스처에 글자 모양과 문단 모양을 하나씩 더한다. 새 레코드와 개수 두 곳 말고는 원본
    /// 바이트 그대로여야 하고, 다시 읽으면 새 번호에 그 모양이 있어야 한다.
    func testAppendedShapesLoadAndLeaveTheRestUntouched() throws {
        for streams in try Hwp5FixtureStreams.all() {
            let editor = try Hwp5DocInfoEditor(streams.docInfo, version: streams.version)
            let original = try HwpDocInfo.load(streams.docInfo, streams.version).idMappings
            var shapes = HwpAppendedShapes()
            let charShape = try editor.charShape(
                applying: HwpCharShapeChange(isBold: true, baseSize: 12345), to: 0,
                model: original.charShapeArray[0], shapes: &shapes
            )
            let paraShape = try editor.paraShape(
                applying: .distributeSpace, to: 0, model: original.paraShapeArray[0],
                shapes: &shapes
            )
            expect(charShape.id) == original.charShapeArray.count
            expect(paraShape.id) == original.paraShapeArray.count

            let data = try editor.data(appending: shapes)
            let loaded = try HwpDocInfo.load(data, streams.version).idMappings
            expect(loaded.charShapeArray == original.charShapeArray + [charShape.model])
                .to(beTrue(), description: streams.id)
            expect(loaded.paraShapeArray == original.paraShapeArray + [paraShape.model])
                .to(beTrue(), description: streams.id)
            expect(charShape.model.baseSize) == 12345
            expect(charShape.model.property.isBold) == true
            expect(paraShape.model.property1 >> 2 & 7) == 5
            expect(loaded.styleArray == original.styleArray).to(beTrue())
            expect(loaded.unknownChildren.count) == original.unknownChildren.count
            expect(HwpDocumentIntegrity.violations(
                docInfo: data, version: streams.version, sectionCount: streams.sections.count
            )).to(beEmpty(), description: streams.id)

            try expectOnlyInsertions(streams.docInfo, data, shapes, streams.id)
        }
    }

    /// 새 레코드를 빼고 개수를 되돌리면 원본 바이트다.
    private func expectOnlyInsertions(
        _ original: Data, _ edited: Data, _ shapes: HwpAppendedShapes, _ id: String
    ) throws {
        var restored = Data()
        var inserted: [Data] = []
        let known = try Set(HwpRecordScanner.scan(original).map {
            Hwp5Bytes.slice(original, $0.range)
        })
        for frame in try HwpRecordScanner.scan(edited) {
            var record = Hwp5Bytes.slice(edited, frame.range)
            if frame.tag == 17 {
                for (offset, count) in [
                    (36, shapes.charShapes.count), (52, shapes.paraShapes.count),
                ] {
                    let place = frame.headerRange.count + offset
                    let value = try record.readLittleEndianUInt32(at: place)
                    try Hwp5Bytes.patch(value - UInt32(count), at: place, in: &record)
                }
            } else if !known.contains(record) {
                inserted.append(Hwp5Bytes.slice(edited, frame.payloadRange))
                continue
            }
            restored.append(record)
        }
        expect(restored == original).to(beTrue(), description: id)
        expect(inserted) == shapes.charShapes + shapes.paraShapes
    }

    func testIdenticalShapesAreReused() throws {
        let streams = try Hwp5FixtureStreams.load("plain-text-minimal")
        let editor = try Hwp5DocInfoEditor(streams.docInfo, version: streams.version)
        let model = try HwpCharShape.load(editor.charShapes[0], streams.version)
        var shapes = HwpAppendedShapes()
        let bold = try editor.charShape(
            applying: HwpCharShapeChange(isBold: true), to: 0, model: model, shapes: &shapes
        )
        let again = try editor.charShape(
            applying: HwpCharShapeChange(isBold: true), to: 0, model: model, shapes: &shapes
        )
        expect(again.id) == bold.id
        expect(shapes.charShapes.count) == 1
        // 더한 모양 위에서 되돌리면 원본 번호로 돌아간다.
        let plain = try editor.charShape(
            applying: HwpCharShapeChange(isBold: false), to: bold.id, model: bold.model,
            shapes: &shapes
        )
        expect(plain.id) == 0
        expect(plain.model == model).to(beTrue())
        // 바뀌는 것이 없으면 번호도 표도 그대로다.
        let same = try editor.charShape(
            applying: HwpCharShapeChange(
                isBold: false, isItalic: false, baseSize: model.baseSize, textColor: model.faceColor
            ), to: 0, model: model, shapes: &shapes
        )
        expect(same.id) == 0
        expect(shapes.charShapes.count) == 1
        expect(try editor.data(appending: HwpAppendedShapes()) == streams.docInfo).to(beTrue())
    }

    /// 음영 색 "없음"(0xFFFFFFFF)은 모델을 거치면 흰색이 된다. 바꾼 바이트 말고는 남아야 한다.
    func testOnlyTheTargetBytesChange() throws {
        let streams = try Hwp5FixtureStreams.load("noori")
        let editor = try Hwp5DocInfoEditor(streams.docInfo, version: streams.version)
        for (id, original) in editor.charShapes.enumerated() {
            var shapes = HwpAppendedShapes()
            let model = try HwpCharShape.load(original, streams.version)
            let result = try editor.charShape(
                applying: HwpCharShapeChange(
                    isItalic: !model.property.isItalic, baseSize: 4321,
                    textColor: HwpColor(1, 2, 3)
                ), to: id, model: model, shapes: &shapes
            )
            let payload = try XCTUnwrap(shapes.charShapes.first)
            let changed = original.indices.filter { original[$0] != payload[$0] }
            expect(changed).to(allPass { (42 ..< 47).contains($0) || (52 ..< 55).contains($0) })
            expect(payload.subdata(in: 52 ..< 56)) == Data([1, 2, 3, 0])
            expect(result.model.faceColor) == HwpColor(1, 2, 3)
        }
    }

    /// 모델의 색은 COLORREF 최상위 바이트를 버린 값이다. 같은 색을 다시 고르면 바이트도 그대로여야
    /// 쓸데없는 모양이 늘지 않는다.
    func testChoosingTheSameColorChangesNothing() throws {
        var payload = Data(count: 74)
        try Hwp5Bytes.patch(UInt32(0x7F03_0201), at: 52, in: &payload)
        let shape = try Hwp5CharShapePayload(payload)
        expect(try shape.applying(HwpCharShapeChange(textColor: HwpColor(1, 2, 3)))) == payload
        let changed = try shape.applying(HwpCharShapeChange(textColor: HwpColor(1, 2, 4)))
        expect(changed.subdata(in: 52 ..< 56)) == Data([1, 2, 4, 0])
    }

    func testInvalidRequestsThrow() throws {
        let streams = try Hwp5FixtureStreams.load("plain-text-minimal")
        let editor = try Hwp5DocInfoEditor(streams.docInfo, version: streams.version)
        let model = HwpCharShape()
        var shapes = HwpAppendedShapes()
        for id in [Int.min, -1, editor.charShapes.count, Int.max] {
            expect {
                try editor.charShape(
                    applying: HwpCharShapeChange(isBold: true), to: id, model: model,
                    shapes: &shapes
                )
            }.to(throwError(errorType: HwpEditError.self))
        }
        for size in [Int32.min, 0, 409_601] {
            expect {
                try editor.charShape(
                    applying: HwpCharShapeChange(baseSize: size), to: 0, model: model,
                    shapes: &shapes
                )
            }.to(throwError(errorType: HwpEditError.self))
        }
        expect(shapes.isEmpty) == true

        // 모양 번호는 u16이다. 65,535까지는 되고 그다음은 거부한다.
        shapes.charShapes = Array(repeating: Data(), count: 0xFFFF - editor.charShapes.count)
        expect(try editor.charShape(
            applying: HwpCharShapeChange(baseSize: 777), to: 0, model: model, shapes: &shapes
        ).id) == 0xFFFF
        expect {
            try editor.charShape(
                applying: HwpCharShapeChange(baseSize: 778), to: 0, model: model, shapes: &shapes
            )
        }.to(throwError { error in
            guard case HwpEditError.outputLimitExceeded = error else {
                return fail("\(error)")
            }
        })

        // 개수가 이미 틀린 표에는 번호를 이어 붙일 수 없다.
        var broken = streams.docInfo
        let mappings = try XCTUnwrap(HwpRecordScanner.scan(broken).first { $0.tag == 17 })
        broken[mappings.payloadRange.lowerBound + 36] += 1
        expect { try Hwp5DocInfoEditor(broken, version: streams.version) }
            .to(throwError(errorType: HwpEditError.self))
        for junk in [Data(), Data([1]), Data(streams.docInfo.dropLast(3))] {
            expect { try Hwp5DocInfoEditor(junk, version: streams.version) }
                .to(throwError(errorType: HwpEditError.self))
        }
    }

    /// 정의가 하나도 없는 종류는 태그 순서상 앞선 종류 뒤에 넣어야 로더가 읽는다.
    func testAppendingToAnEmptyFamilyFollowsTheTagOrder() throws {
        var mappings = Data()
        for index in 0 ..< 18 {
            mappings.append(SectionRecordBuilder.littleEndian(UInt32(index == 1 ? 1 : 0)))
        }
        var stream = SectionRecordBuilder.record(tagId: 16, level: 0, payload: Data(count: 26))
        stream.append(SectionRecordBuilder.record(tagId: 17, level: 0, payload: mappings))
        stream.append(SectionRecordBuilder.record(tagId: 19, level: 1, payload: Data([0, 0, 0])))
        // 앞선 종류의 자손까지 지나야 한다. 사이에 끼우면 자손의 부모가 바뀐다.
        stream.append(SectionRecordBuilder.record(tagId: 200, level: 2, payload: Data()))
        stream.append(SectionRecordBuilder.record(tagId: 94, level: 1, payload: Data(count: 16)))
        let version = HwpVersion(5, 1, 1, 0)
        let editor = try Hwp5DocInfoEditor(stream, version: version)
        let data = try editor.data(appending: HwpAppendedShapes(
            charShapes: [Data(count: 74)], paraShapes: [Data(count: 58)]
        ))
        expect(try HwpRecordScanner.scan(data).map(\.tag)) == [16, 17, 19, 200, 21, 25, 94]
        expect(HwpDocumentIntegrity.violations(
            docInfo: data, version: version, sectionCount: 0
        )).to(beEmpty())
    }

    func testResettingTheCaret() throws {
        let streams = try Hwp5FixtureStreams.load("noori")
        // 단 정의가 없는 문서는 첫 문단이 9글자(구역 정의 8 + 문단 끝)일 수 있다.
        for (length, expected) in [(40, UInt32(16)), (17, 16), (9, 8), (1, 0), (0, 0)] {
            let data = try Hwp5DocInfoEditor.resettingCaret(
                in: streams.docInfo, firstParagraphLength: length
            )
            let caret = try HwpDocInfo.load(data, streams.version).documentProperties.caratLocation
            expect([caret.listId, caret.paragraphId, caret.charIndex]) == [0, 0, expected]
            expect(data.count) == streams.docInfo.count
        }
    }

    // MARK: 밑줄·취소선

    private struct Lines: Equatable, CustomStringConvertible {
        var strike: UInt32
        var strikeShape: UInt32
        var strikeColor: UInt32
        var type: UInt32
        var shape: UInt32
        var color: UInt32

        init(
            _ strike: UInt32, _ strikeShape: UInt32, _ strikeColor: UInt32, under type: UInt32,
            _ shape: UInt32, _ color: UInt32
        ) {
            self.strike = strike
            self.strikeShape = strikeShape
            self.strikeColor = strikeColor
            self.type = type
            self.shape = shape
            self.color = color
        }

        var description: String {
            "strike \(strike)/\(strikeShape)/\(strikeColor) underline \(type)/\(shape)/\(color)"
        }

        /// 74바이트 CHAR_SHAPE. 다른 비트가 섞이지 않는지 보려고 나머지는 1로 채운다.
        var payload: Data {
            get throws {
                var data = Data(repeating: 1, count: 74)
                var property: UInt32 = 0b11
                property |= type << 2 | shape << 4 | strike << 18 | strikeShape << 26
                try Hwp5Bytes.patch(property, at: 46, in: &data)
                try Hwp5Bytes.patch(color, at: 56, in: &data)
                try Hwp5Bytes.patch(strikeColor, at: 70, in: &data)
                return data
            }
        }
    }

    private func lines(
        _ from: Lines, underline: Bool? = nil, strike: Bool? = nil
    ) throws -> Lines {
        let data = try Hwp5CharShapePayload(from.payload).applying(
            HwpCharShapeChange(isUnderlined: underline, isStruckThrough: strike)
        )
        let property = try data.readLittleEndianUInt32(at: 46)
        expect(property & 0b11) == 0b11
        return try Lines(
            property >> 18 & 7, property >> 26 & 15, data.readLittleEndianUInt32(at: 70),
            under: property >> 2 & 3, property >> 4 & 15, data.readLittleEndianUInt32(at: 56)
        )
    }

    func testStrikethroughBorrowsTheUnderlineFields() throws {
        let plain = Lines(0, 0, 9, under: 0, 0, 0)
        let struck = Lines(1, 0, 9, under: 2, 0, 9)
        let underlined = Lines(0, 0, 9, under: 1, 0, 0)
        let both = Lines(1, 0, 9, under: 1, 0, 0)

        expect(try self.lines(plain, strike: true)) == struck
        expect(try self.lines(struck, strike: false)) == plain
        expect(try self.lines(plain, underline: true)) == underlined
        expect(try self.lines(underlined, underline: false)) == plain
        // 취소선만 있는 꼴에서 밑줄을 켜면 밑줄 필드의 취소선 값을 비운다.
        expect(try self.lines(struck, underline: true)) == both
        // 밑줄을 끄면 종류 0이 아니라 취소선만 있는 꼴로 돌아간다.
        expect(try self.lines(both, underline: false)) == struck
        expect(try self.lines(both, strike: false)) == underlined
        expect(try self.lines(both, underline: false, strike: false)) == plain
        expect(try self.lines(plain, underline: true, strike: true)) == both
        for state in [plain, struck, underlined, both] {
            expect(try self.lines(state)) == state
        }
    }

    func testLineLooksArePreservedAcrossChanges() throws {
        // 모양과 색을 따로 가진 밑줄 '위쪽' + 취소선
        let above = Lines(0, 0, 9, under: 3, 7, 5)
        let aboveStruck = Lines(1, 0, 9, under: 3, 7, 5)
        expect(try self.lines(above, strike: true)) == aboveStruck
        expect(try self.lines(aboveStruck, underline: true)) == aboveStruck
        expect(try self.lines(Lines(1, 4, 9, under: 1, 7, 5), underline: false))
            == Lines(1, 4, 9, under: 2, 4, 9)
        expect(try self.lines(Lines(1, 4, 9, under: 1, 7, 5), strike: false))
            == Lines(0, 0, 9, under: 1, 7, 5)
        // 취소선 비트 없이 가운데 밑줄로만 적힌 취소선은 제 필드로 옮겨 남긴다.
        expect(try self.lines(Lines(0, 0, 0, under: 2, 3, 6), underline: true))
            == Lines(1, 3, 6, under: 1, 0, 0)
        expect(try self.lines(Lines(0, 0, 0, under: 2, 3, 6), strike: false))
            == Lines(0, 0, 0, under: 0, 0, 0)
    }

    /// 5.0.3.0 미만에는 취소선 색이 없다. 취소선은 글자 색으로 그려지므로 그 색을 옮긴다.
    func testOldShapesUseTheTextColorForStrikethrough() throws {
        let payload = Data(count: 70)
        let red = try Hwp5CharShapePayload(payload).applying(
            HwpCharShapeChange(textColor: HwpColor(255, 0, 0))
        )
        let struck = try Hwp5CharShapePayload(red).applying(
            HwpCharShapeChange(isStruckThrough: true)
        )
        expect(struck.count) == 70
        expect(try struck.readLittleEndianUInt32(at: 56)) == 0xFF
        expect(try Hwp5CharShapePayload(struck).applying(
            HwpCharShapeChange(isStruckThrough: false)
        )) == red
        expect { try Hwp5CharShapePayload(Data(count: 40)) }.to(throwError())
    }
}
