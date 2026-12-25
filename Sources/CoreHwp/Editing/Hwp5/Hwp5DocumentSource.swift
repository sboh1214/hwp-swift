import Foundation

/// 편집 중인 HWP 5.0 문서의 원본 바이트.
///
/// 저장할 때 바뀐 구역과 DocInfo 스트림만 새로 압축하고, 나머지 스트림은 저장돼 있던
/// 바이트를 그대로 옮긴다.
struct Hwp5DocumentSource: HwpDocumentSource {
    let format = HwpDocumentFormat.hwp

    private let container: HwpCompoundFile
    private let docInfo: Hwp5DocInfoEditor
    private let sectionPaths: [[String]]
    private let isCompressed: Bool
    private let version: HwpVersion
    private let limits: HwpReadLimits
    /// 원본 구역마다 최상위 문단의 글자 수 (문단 끝 포함) — 저장된 캐럿이 문서 안인지 본다.
    private let paragraphLengths: [[Int]]

    var sectionCount: Int {
        sectionPaths.count
    }

    /// - Parameter file: 같은 바이트에서 연 모델
    init(data: Data, file: HwpFile, limits: HwpReadLimits) throws {
        container = try HwpCompoundFile(data: data)
        isCompressed = file.fileHeader.fileProperty.isCompressed
        version = file.fileHeader.version
        self.limits = limits
        docInfo = try Hwp5DocInfoEditor(
            Self.plainData(
                at: [HwpStreamName.docInfo.rawValue], in: container,
                isCompressed: isCompressed, limits: limits
            ),
            version: version, readLimits: limits
        )
        sectionPaths = file.sectionArray.indices.map {
            [HwpStreamName.bodyText.rawValue, "Section\($0)"]
        }
        let existing = Set(container.streamPaths)
        for path in sectionPaths where !existing.contains(path) {
            throw HwpEditError.unsupportedContent(
                "stream '\(path.joined(separator: "/"))' does not exist"
            )
        }
        paragraphLengths = file.sectionArray.map { section in
            section.paragraph.map { $0.editLength + 1 }
        }
    }

    /// 편집하면 안 되는 문서면 그 이유.
    func readOnlyReason(for file: HwpFile) -> HwpDocumentReadOnlyReason? {
        // 표시용 본문이 깨져 파서가 버린 문서도 한글은 그것을 그리려 하므로 저장소 유무로 본다.
        if container.contains(storage: HwpStreamName.viewText.rawValue) {
            return .containsViewText
        }
        if file.fileHeader.fileProperty.doesHaveSignature {
            return .unsupportedStructure("전자 서명")
        }
        return nil
    }

    // MARK: 읽기

    func section(at index: Int) throws -> HwpSectionSource {
        guard sectionPaths.indices.contains(index) else {
            throw HwpEditError.invalidPosition("section \(index) of \(sectionPaths.count)")
        }
        return try HwpRecordScanner.section(
            of: plainData(at: sectionPaths[index]), maxNestingDepth: limits.maxNestingDepth
        )
    }

    func codec(for _: HwpAppendedShapes) -> any HwpParagraphSourceCodec {
        Hwp5ParagraphCodec(version: version, readLimits: limits)
    }

    func charShape(
        applying change: HwpCharShapeChange, to id: Int, model: HwpCharShape,
        shapes: inout HwpAppendedShapes
    ) throws -> (id: Int, model: HwpCharShape) {
        try docInfo.charShape(applying: change, to: id, model: model, shapes: &shapes)
    }

    func paraShape(
        applying alignment: HwpParagraphAlignment, to id: Int, model: HwpParaShape,
        shapes: inout HwpAppendedShapes
    ) throws -> (id: Int, model: HwpParaShape) {
        try docInfo.paraShape(applying: alignment, to: id, model: model, shapes: &shapes)
    }

    private func plainData(at path: [String]) throws -> Data {
        try Self.plainData(at: path, in: container, isCompressed: isCompressed, limits: limits)
    }

    private static func plainData(
        at path: [String], in container: HwpCompoundFile, isCompressed: Bool, limits: HwpReadLimits
    ) throws -> Data {
        let stored = try container.streamData(at: path)
        return isCompressed
            ? try HwpInflate.decompress(stored, limit: limits.maxDecompressedStreamBytes) : stored
    }

    // MARK: 저장

    /// 바뀐 부분이 개수·순서 규칙을 새로 어기면 저장하지 않는다. 원본이 이미 어기던 것은
    /// 편집 탓이 아니므로 막지 않는다.
    func fileData(sections: [Int: HwpSectionSource], shapes: HwpAppendedShapes) throws -> Data {
        var info = try docInfo.data(appending: shapes)
        var plain: [[String]: Data] = [:]
        var lengths = paragraphLengths
        var added: [HwpDocumentIntegrity.Violation] = []
        for (index, section) in sections.sorted(by: { $0.key < $1.key }) {
            guard sectionPaths.indices.contains(index) else {
                throw HwpEditError.invalidPosition("section \(index) of \(sectionPaths.count)")
            }
            let content = section.data
            let original = try plainData(at: sectionPaths[index])
            guard content != original else {
                continue
            }
            let report = try check(content, at: index, docInfo: info)
            added += try HwpDocumentIntegrity.added(
                in: report.violations,
                since: check(original, at: index, docInfo: docInfo.source).violations
            )
            lengths[index] = report.paragraphLengths
            plain[sectionPaths[index]] = content
        }
        // 처음부터 문서 밖을 가리키던 캐럿은 그대로 둔다. 그런 문서도 한글이 열고, 고치면 편집하지
        // 않은 저장이 원본과 달라진다.
        if caretIsInside(info, lengths: paragraphLengths), !caretIsInside(info, lengths: lengths) {
            info = try Hwp5DocInfoEditor.resettingCaret(
                in: info, firstParagraphLength: lengths.first?.first ?? 0
            )
        }
        if info != docInfo.source {
            added += HwpDocumentIntegrity.added(
                in: violations(inDocInfo: info), since: violations(inDocInfo: docInfo.source)
            )
            plain[[HwpStreamName.docInfo.rawValue]] = info
        }
        if let first = added.first {
            throw HwpEditError.integrityViolation(
                "\(first)" + (added.count > 1 ? " (+\(added.count - 1))" : "")
            )
        }
        return try container.replacing(plain.mapValues {
            isCompressed ? try HwpCompressedStream.encode($0) : $0
        })
    }

    private func check(
        _ section: Data, at index: Int, docInfo: Data
    ) throws -> HwpDocumentIntegrity.SectionReport {
        guard let counts = HwpDocumentIntegrity.referenceCounts(of: docInfo) else {
            throw HwpEditError.integrityViolation("DocInfo has no ID_MAPPINGS")
        }
        return HwpDocumentIntegrity.check(
            section: section, at: index, version: version, counts: counts
        )
    }

    private func caretIsInside(_ docInfo: Data, lengths: [[Int]]) -> Bool {
        HwpDocumentIntegrity.caretViolations(
            docInfo: docInfo, paragraphLengths: lengths.flatMap { $0 }
        ).isEmpty
    }

    private func violations(inDocInfo data: Data) -> [HwpDocumentIntegrity.Violation] {
        HwpDocumentIntegrity.violations(
            docInfo: data, version: version, sectionCount: sectionCount
        )
    }
}
