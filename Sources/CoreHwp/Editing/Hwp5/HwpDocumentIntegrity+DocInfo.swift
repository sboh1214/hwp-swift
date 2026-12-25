import Foundation

/// DocInfo와 문서 전체에 걸친 규칙.
extension HwpDocumentIntegrity {
    private enum Tag {
        static let documentProperties: UInt32 = 16
        static let idMappings: UInt32 = 17
        static let charShape: UInt32 = 21
        static let paraShape: UInt32 = 25
        static let style: UInt32 = 26
        /// ID_MAPPINGS 바로 아래에만 있어야 하는 정의 (BIN_DATA~STYLE)
        static let definitions: ClosedRange<UInt32> = 18 ... 26
    }

    /// ID_MAPPINGS 자식 한 종류와 그 개수가 적힌 Int32 순번. 배열 순서가 레코드 순서다 —
    /// 작성자(97)가 내용(96)보다 먼저 오는데 개수는 거꾸로 적힌다 (실측).
    private struct Family {
        var tag: UInt32
        var counts: ClosedRange<Int>

        static let all = [
            Family(tag: 18, counts: 0 ... 0), Family(tag: 19, counts: 1 ... 7),
            Family(tag: 20, counts: 8 ... 8), Family(tag: 21, counts: 9 ... 9),
            Family(tag: 22, counts: 10 ... 10), Family(tag: 23, counts: 11 ... 11),
            Family(tag: 24, counts: 12 ... 12), Family(tag: 25, counts: 13 ... 13),
            Family(tag: 26, counts: 14 ... 14), Family(tag: 92, counts: 15 ... 15),
            Family(tag: 97, counts: 17 ... 17), Family(tag: 96, counts: 16 ... 16),
        ]
    }

    /// 본문이 참조할 수 있는 정의의 개수. 실제 레코드를 센다. 읽을 수 없으면 nil이다.
    static func referenceCounts(of docInfo: Data) -> ReferenceCounts? {
        guard let mappings = tree(docInfo)?.children.first(where: { $0.tagId == Tag.idMappings })
        else {
            return nil
        }
        func count(_ tag: UInt32) -> Int {
            mappings.children.lazy.filter { $0.tagId == tag }.count
        }
        return ReferenceCounts(
            charShapes: count(Tag.charShape), paraShapes: count(Tag.paraShape),
            styles: count(Tag.style)
        )
    }

    /// DocInfo 하나를 검사한다. 본문 없이 볼 수 있는 규칙만이다.
    static func violations(
        docInfo: Data, version: HwpVersion, sectionCount: Int
    ) -> [Violation] {
        var violations: [Violation] = []
        func report(_ rule: Rule, _ detail: String) {
            violations.append(Violation(rule: rule, location: "DocInfo", detail: detail))
        }
        guard let root = tree(docInfo) else {
            report(.recordTree, "records do not form a tree")
            return violations
        }
        let properties = root.children.filter { $0.tagId == Tag.documentProperties }
        let mappings = root.children.filter { $0.tagId == Tag.idMappings }
        guard properties.count == 1, mappings.count == 1 else {
            report(
                .recordTree,
                "\(properties.count) DOCUMENT_PROPERTIES and \(mappings.count) ID_MAPPINGS records"
            )
            return violations
        }
        if properties[0].payload.count < caretOffset + 12 {
            report(.docInfoLength, "DOCUMENT_PROPERTIES has \(properties[0].payload.count) bytes")
        }
        let declaredSections = properties[0].payload.integer(at: 0, bytes: 2)
        if declaredSections != sectionCount {
            report(.sectionCount, "declares \(declaredSections ?? 0) sections, has \(sectionCount)")
        }
        for (rule, detail) in mappingViolations(mappings[0], version: version) {
            report(rule, detail)
        }
        let misplaced = root.children.reduce(0) { sum, record in
            // ID_MAPPINGS의 직속 자식만 제자리다.
            sum + (record.tagId == Tag.idMappings
                ? record.children.reduce(0) { $0 + definitionCount(below: $1) }
                : definitionCount(below: record) + (Tag.definitions.contains(record.tagId) ? 1 : 0))
        }
        if misplaced > 0 {
            report(.idMappingOrder, "\(misplaced) definition records outside ID_MAPPINGS")
        }
        return violations
    }

    private static func mappingViolations(
        _ mappings: HwpRecord, version: HwpVersion
    ) -> [(Rule, String)] {
        var violations: [(Rule, String)] = []
        let expectedLength = 60 + (version >= HwpVersion(5, 0, 2, 1) ? 4 : 0)
            + (version >= HwpVersion(5, 0, 3, 2) ? 8 : 0)
        if mappings.payload.count != expectedLength {
            violations.append(
                (.docInfoLength, "ID_MAPPINGS has \(mappings.payload.count) bytes")
            )
        }

        var actual: [UInt32: Int] = [:]
        var previousRank = 0
        let ranks = Dictionary(
            uniqueKeysWithValues: Family.all.enumerated().map { ($0.element.tag, $0.offset) }
        )
        for record in mappings.children {
            actual[record.tagId, default: 0] += 1
            guard let rank = ranks[record.tagId] else {
                continue
            }
            if rank < previousRank {
                violations.append((.idMappingOrder, "tag \(record.tagId) after a later kind"))
            }
            previousRank = max(previousRank, rank)
        }
        for family in Family.all {
            // 버전이 낮으면 뒤쪽 개수가 아예 없다. 그때는 레코드도 없어야 한다.
            let declared = family.counts.reduce(0) { sum, index in
                sum + (mappings.payload.integer(at: index * 4, bytes: 4) ?? 0)
            }
            let found = actual[family.tag] ?? 0
            if declared != found {
                violations.append(
                    (.idMappingCount, "tag \(family.tag): declares \(declared), found \(found)")
                )
            }
        }
        return violations + definitionViolations(mappings, actual: actual, version: version)
    }

    /// 모양 레코드의 길이와 스타일이 참조하는 번호.
    private static func definitionViolations(
        _ mappings: HwpRecord, actual: [UInt32: Int], version: HwpVersion
    ) -> [(Rule, String)] {
        let charShapeLength = 68 + (version >= HwpVersion(5, 0, 2, 1) ? 2 : 0)
            + (version >= HwpVersion(5, 0, 3, 0) ? 4 : 0)
        let paraShapeLength = 42 + (version >= HwpVersion(5, 0, 1, 7) ? 4 : 0)
            + (version >= HwpVersion(5, 0, 2, 5) ? 8 : 0)
        // 5.1부터 문서화되지 않은 4바이트가 더 있다. 어느 쪽이든 한 문서 안에서는 같다.
        let firstParaShape = mappings.children.first { $0.tagId == Tag.paraShape }?.payload.count
        let paraShapeLengths = [paraShapeLength, paraShapeLength + 4]

        var violations: [(Rule, String)] = []
        for record in mappings.children {
            let length = record.payload.count
            switch record.tagId {
            case Tag.charShape where length != charShapeLength:
                violations.append((.docInfoLength, "CHAR_SHAPE has \(length) bytes"))
            case Tag.paraShape where length != firstParaShape || !paraShapeLengths.contains(length):
                violations.append((.docInfoLength, "PARA_SHAPE has \(length) bytes"))
            case Tag.style:
                guard let shapes = styleReferences(record.payload) else {
                    violations.append((.docInfoLength, "STYLE has \(length) bytes"))
                    continue
                }
                if shapes.para >= actual[Tag.paraShape] ?? 0
                    || shapes.char >= actual[Tag.charShape] ?? 0
                {
                    violations.append((
                        .shapeReference,
                        "STYLE refers to para shape \(shapes.para), char shape \(shapes.char)"
                    ))
                }
            default:
                break
            }
        }
        return violations
    }

    /// 두 이름(길이 u16 + WCHAR열)과 속성 4바이트 뒤에 문단 모양·글자 모양 번호가 온다.
    private static func styleReferences(_ payload: Data) -> (para: Int, char: Int)? {
        guard let localLength = payload.integer(at: 0, bytes: 2),
              let englishLength = payload.integer(at: 2 + localLength * 2, bytes: 2)
        else {
            return nil
        }
        let offset = 4 + (localLength + englishLength) * 2 + 4
        guard let para = payload.integer(at: offset, bytes: 2),
              let char = payload.integer(at: offset + 2, bytes: 2)
        else {
            return nil
        }
        return (para, char)
    }

    /// `record` 아래(자신 제외)에 있는 정의 레코드 수.
    private static func definitionCount(below record: HwpRecord) -> Int {
        record.children.reduce(0) { sum, child in
            sum + (Tag.definitions.contains(child.tagId) ? 1 : 0) + definitionCount(below: child)
        }
    }

    private static func tree(_ data: Data) -> HwpRecord? {
        do {
            return try parseTreeRecord(data: docInfoRecords(in: data))
        } catch {
            return nil
        }
    }

    // MARK: 캐럿

    private static let caretOffset = 14

    /// 저장된 캐럿이 본문 안을 가리키는지 본다. 문단 번호는 전 구역 최상위 문단을 이어 센 값이다.
    ///
    /// 목록 번호가 0(본문)이 아닌 캐럿은 어느 목록인지 레코드만으로 알 수 없어 검사하지 않는다.
    static func caretViolations(docInfo: Data, paragraphLengths: [Int]) -> [Violation] {
        guard let properties = tree(docInfo)?.children
            .first(where: { $0.tagId == Tag.documentProperties })?.payload,
            let list = properties.integer(at: caretOffset, bytes: 4), list == 0,
            let paragraph = properties.integer(at: caretOffset + 4, bytes: 4),
            let character = properties.integer(at: caretOffset + 8, bytes: 4)
        else {
            return []
        }
        guard paragraph < paragraphLengths.count, character < paragraphLengths[paragraph] else {
            return [Violation(
                rule: .savedCaret, location: "DocInfo",
                detail: "caret at paragraph \(paragraph) character \(character)"
            )]
        }
        return []
    }

    // MARK: 압축 스트림

    /// 한글은 압축 스트림 끝에 푼 바이트의 CRC-32와 길이를 붙인다.
    static func trailerViolations(
        compressed: Data, uncompressed: Data, name: String
    ) -> [Violation] {
        let offset = compressed.count - 8
        guard compressed.integer(at: offset, bytes: 4) == Int(HwpCRC32.checksum(uncompressed)),
              compressed.integer(at: offset + 4, bytes: 4) == uncompressed.count
        else {
            return [Violation(
                rule: .streamTrailer, location: name, detail: "CRC-32 or length does not match"
            )]
        }
        return []
    }
}

private extension Data {
    /// 리틀 엔디언 부호 없는 정수. 범위를 벗어나면 nil이다.
    func integer(at offset: Int, bytes size: Int) -> Int? {
        guard offset >= 0, offset <= count - size else {
            return nil
        }
        let start = startIndex + offset
        return self[start ..< start + size].reversed().reduce(0) { $0 << 8 | Int($1) }
    }
}
