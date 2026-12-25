import Foundation

/// DocInfo 스트림에 글자 모양·문단 모양을 더한다.
///
/// 모양은 payload를 복제해 바꿀 바이트만 고친다. 모델에서 되만들면 읽으며 버린 값을 잃는다 —
/// 예컨대 음영 색 "없음"(0xFFFFFFFF)이 흰색이 된다. 번호는 배열 순번이고 본문·스타일·번호
/// 매기기가 함께 참조하므로 뒤에만 더하고, 기존 레코드는 옮기거나 고치지 않는다.
struct Hwp5DocInfoEditor: Sendable {
    /// 압축을 푼 원본 DocInfo
    let source: Data
    let version: HwpVersion

    /// 원본 CHAR_SHAPE payload. 인덱스가 곧 모양 번호다.
    let charShapes: [Data]
    /// 원본 PARA_SHAPE payload.
    let paraShapes: [Data]

    /// 같은 정의를 다시 더하지 않기 위한 역참조. 중복된 정의는 앞 번호를 쓴다.
    private let charShapeIds: [Data: Int]
    private let paraShapeIds: [Data: Int]
    private let idMappingsPayload: Range<Int>
    private let charShapeInsertion: Int
    private let paraShapeInsertion: Int

    /// ID_MAPPINGS의 개수가 실제 레코드 수와 다르면 던진다 — 어느 쪽이 맞는지 모르는 채
    /// 번호를 이어 붙이면 이미 있는 참조가 다른 모양을 가리키게 된다.
    init(_ source: Data, version: HwpVersion, readLimits: HwpReadLimits = .default) throws {
        self.source = source
        self.version = version
        let frames: [HwpRecordFrame]
        do {
            frames = try HwpRecordScanner.scan(
                docInfoRecords(in: source), maxNestingDepth: readLimits.maxNestingDepth
            )
        } catch let error as HwpError {
            throw HwpEditError.unsupportedContent(String(describing: error))
        }
        guard let mappings = frames.firstIndex(where: {
            $0.level == 0 && $0.tag == HwpDocInfoTag.idMappings.rawValue
        }) else {
            throw HwpEditError.unsupportedContent("DocInfo has no ID_MAPPINGS")
        }
        let children = HwpRecordScanner.children(of: mappings, in: frames)
        idMappingsPayload = frames[mappings].payloadRange
        let counts = Hwp5Bytes.words(of: Hwp5Bytes.slice(source, idMappingsPayload))

        func payloads(of tag: HwpDocInfoTag, countAt index: Int) throws -> [Data] {
            let records = children.filter { frames[$0.lowerBound].tag == tag.rawValue }
            guard counts.indices.contains(index), Int(counts[index]) == records.count else {
                throw HwpEditError.unsupportedContent(
                    "ID_MAPPINGS count does not match \(records.count) \(tag) records"
                )
            }
            return records.map { Hwp5Bytes.slice(source, frames[$0.lowerBound].payloadRange) }
        }
        // 같은 종류의 마지막 레코드 뒤. 하나도 없으면 태그 순서상 앞선 종류의 마지막 뒤다.
        func insertionOffset(after tag: HwpDocInfoTag) -> Int {
            let preceding = children.last { subtree in
                let candidate = frames[subtree.lowerBound].tag
                return (HwpDocInfoTag.binData.rawValue ... tag.rawValue).contains(candidate)
            }
            let last = preceding.map { $0.upperBound - 1 } ?? mappings
            return frames[last].range.upperBound
        }

        charShapes = try payloads(of: .charShape, countAt: Self.charShapeCountIndex)
        paraShapes = try payloads(of: .paraShape, countAt: Self.paraShapeCountIndex)
        charShapeInsertion = insertionOffset(after: .charShape)
        paraShapeInsertion = insertionOffset(after: .paraShape)
        charShapeIds = Self.ids(of: charShapes)
        paraShapeIds = Self.ids(of: paraShapes)
    }

    /// ID_MAPPINGS payload의 Int32 순번
    private static let charShapeCountIndex = 9
    private static let paraShapeCountIndex = 13

    private static func ids(of payloads: [Data]) -> [Data: Int] {
        Dictionary(
            payloads.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    // MARK: 모양

    /// `HwpDocumentSource.charShape(applying:to:model:shapes:)`의 HWP 구현.
    func charShape(
        applying change: HwpCharShapeChange, to id: Int, model: HwpCharShape,
        shapes: inout HwpAppendedShapes
    ) throws -> (id: Int, model: HwpCharShape) {
        let original = try Self.payload(id, in: charShapes, appended: shapes.charShapes)
        let changed = try Hwp5CharShapePayload(original).applying(change)
        guard changed != original else {
            return (id, model)
        }
        let newId = try Self.register(
            changed, originals: charShapeIds, count: charShapes.count, to: &shapes.charShapes
        )
        return try (newId, HwpCharShape.load(changed, version, options: Self.modelOptions))
    }

    /// `HwpDocumentSource.paraShape(applying:to:model:shapes:)`의 HWP 구현.
    func paraShape(
        applying alignment: HwpParagraphAlignment, to id: Int, model: HwpParaShape,
        shapes: inout HwpAppendedShapes
    ) throws -> (id: Int, model: HwpParaShape) {
        let original = try Self.payload(id, in: paraShapes, appended: shapes.paraShapes)
        var changed = original
        let property = try original.readLittleEndianUInt32(at: 0)
        let cleared = property & ~(Self.alignmentMask << Self.alignmentShift)
        try Hwp5Bytes.patch(
            cleared | alignment.rawValue << Self.alignmentShift, at: 0, in: &changed
        )
        guard changed != original else {
            return (id, model)
        }
        let newId = try Self.register(
            changed, originals: paraShapeIds, count: paraShapes.count, to: &shapes.paraShapes
        )
        return try (newId, HwpParaShape.load(changed, version, options: Self.modelOptions))
    }

    /// PARA_SHAPE 속성1의 정렬 bit 2-4
    private static let alignmentShift: UInt32 = 2
    private static let alignmentMask: UInt32 = 0b111

    /// 저장한 파일을 앱이 여는 옵션(`.viewer`)과 같은 모델이 나오게 한다.
    private static let modelOptions = HwpLoadOptions.viewer

    private static func payload(
        _ id: Int, in originals: [Data], appended: [Data]
    ) throws -> Data {
        if originals.indices.contains(id) {
            return originals[id]
        }
        guard id >= originals.count, id - originals.count < appended.count else {
            throw HwpEditError.unsupportedContent("shape \(id) does not exist")
        }
        return appended[id - originals.count]
    }

    private static func register(
        _ payload: Data, originals: [Data: Int], count: Int, to appended: inout [Data]
    ) throws -> Int {
        if let existing = originals[payload] {
            return existing
        }
        if let existing = appended.firstIndex(of: payload) {
            return count + existing
        }
        // 문단 모양 번호(PARA_HEADER)와 스타일이 참조하는 글자 모양 번호가 u16이다.
        let id = count + appended.count
        guard id <= Int(UInt16.max) else {
            throw HwpEditError.outputLimitExceeded("document has \(id) shapes")
        }
        appended.append(payload)
        return id
    }

    // MARK: 저장

    /// 더한 모양을 넣은 DocInfo. 새 레코드 자리와 ID_MAPPINGS 개수 두 곳 말고는 원본 그대로다.
    func data(appending shapes: HwpAppendedShapes) throws -> Data {
        guard !shapes.isEmpty else {
            return source
        }
        var charRecords = Data()
        for payload in shapes.charShapes {
            try HwpRecordScanner.append(
                tag: HwpDocInfoTag.charShape.rawValue, level: 1, payload: payload,
                to: &charRecords
            )
        }
        var paraRecords = Data()
        for payload in shapes.paraShapes {
            try HwpRecordScanner.append(
                tag: HwpDocInfoTag.paraShape.rawValue, level: 1, payload: payload,
                to: &paraRecords
            )
        }

        var output = Data(capacity: source.count + charRecords.count + paraRecords.count)
        output.append(Hwp5Bytes.slice(source, 0 ..< charShapeInsertion))
        output.append(charRecords)
        output.append(Hwp5Bytes.slice(source, charShapeInsertion ..< paraShapeInsertion))
        output.append(paraRecords)
        output.append(Hwp5Bytes.slice(source, paraShapeInsertion ..< source.count))
        // ID_MAPPINGS는 자식보다 앞이라 끼워 넣은 뒤에도 자리가 그대로다.
        for (index, count) in [
            (Self.charShapeCountIndex, charShapes.count + shapes.charShapes.count),
            (Self.paraShapeCountIndex, paraShapes.count + shapes.paraShapes.count),
        ] {
            guard let value = Int32(exactly: count) else {
                throw HwpEditError.outputLimitExceeded("document has \(count) shapes")
            }
            try Hwp5Bytes.patch(
                value, at: idMappingsPayload.lowerBound + index * 4, in: &output
            )
        }
        return output
    }
}

extension Hwp5DocInfoEditor {
    /// 저장된 캐럿(DOCUMENT_PROPERTIES)을 문서 처음으로 되돌린 DocInfo.
    ///
    /// 캐럿은 전체 본문 문단 순번과 WCHAR 위치라 문단을 지우면 문서 밖을 가리킬 수 있다. 그런
    /// 값을 한글이 어떻게 다루는지 확인하지 못했으므로, 빈 문서가 쓰는 값 — 첫 문단의 구역·단
    /// 정의(16 WCHAR) 바로 뒤 — 으로 바꾼다.
    ///
    /// - Parameter firstParagraphLength: 문단 끝까지 센 첫 문단의 글자 수. 단 정의가 없는 문서는
    ///   첫 문단이 그보다 짧을 수 있어, 그때는 문단 끝 바로 앞을 가리킨다.
    static func resettingCaret(in docInfo: Data, firstParagraphLength: Int) throws -> Data {
        let frames = try HwpRecordScanner.scan(docInfoRecords(in: docInfo))
        guard let properties = frames.first(where: {
            $0.level == 0 && $0.tag == HwpDocInfoTag.documentProperties.rawValue
        }), properties.payloadRange.count >= 26 else {
            throw HwpEditError.unsupportedContent("DocInfo has no DOCUMENT_PROPERTIES")
        }
        var output = Data(docInfo)
        let caret = properties.payloadRange.lowerBound + 14
        let character = UInt32(max(0, min(16, firstParagraphLength - 1)))
        for (index, value) in [UInt32(0), 0, character].enumerated() {
            try Hwp5Bytes.patch(value, at: caret + index * 4, in: &output)
        }
        return output
    }
}
