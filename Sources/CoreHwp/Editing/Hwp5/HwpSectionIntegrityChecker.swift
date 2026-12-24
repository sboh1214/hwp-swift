import Foundation

/// 구역 스트림 검사기. 레코드를 한 번씩만 지나므로 걸리는 시간이 구역 크기에 비례한다.
struct HwpSectionIntegrityChecker {
    typealias Rule = HwpDocumentIntegrity.Rule
    typealias Location = HwpIntegrityLocation

    let version: HwpVersion
    let counts: HwpDocumentIntegrity.ReferenceCounts
    private(set) var violations: [HwpDocumentIntegrity.Violation] = []
    private(set) var paragraphLengths: [Int] = []

    init(version: HwpVersion, counts: HwpDocumentIntegrity.ReferenceCounts) {
        self.version = version
        self.counts = counts
    }

    private enum Tag {
        static let paragraph: UInt32 = 66
        static let text: UInt32 = 67
        static let charShape: UInt32 = 68
        static let lineSegment: UInt32 = 69
        static let rangeTag: UInt32 = 70
        static let control: UInt32 = 71
        static let list: UInt32 = 72
        static let table: UInt32 = 77
        static let memoList: UInt32 = 93
    }

    private enum ControlId {
        static let section: UInt32 = 0x7365_6364 // secd
        static let column: UInt32 = 0x636F_6C64 // cold
        static let table: UInt32 = 0x7462_6C20 // 'tbl '
        static let memo: UInt32 = 0x2525_6D65 // %%me
        static let unknownField: UInt32 = 0x2575_6E6B // %unk
    }

    private mutating func report(_ rule: Rule, _ location: Location, _ detail: String) {
        violations.append(.init(rule: rule, location: location.text, detail: detail))
    }

    // MARK: 구역

    mutating func check(_ data: Data, location: Location) {
        let root: HwpRecord
        do {
            root = try parseTreeRecord(data: data)
        } catch {
            report(.recordTree, location, String(describing: error))
            return
        }
        // 문단이 아닌 최상위 레코드는 로더가 보존하는 것이라 문제 삼지 않는다.
        let paragraphs = root.children.filter { $0.tagId == Tag.paragraph }
        guard !paragraphs.isEmpty else {
            report(.recordTree, location, "section has no paragraph")
            return
        }
        for (index, paragraph) in paragraphs.enumerated() {
            let place = location.paragraph(index)
            let controls = check(
                paragraph, isLast: index == paragraphs.count - 1, location: place
            )
            if index == 0 {
                checkSectionStart(controls, location: place)
            }
            paragraphLengths.append(
                Int((word(paragraph.payload, 0) ?? 0) & 0x7FFF_FFFF)
            )
        }
    }

    /// 구역은 언제나 구역 정의와 단 정의 두 제어 문자(8 WCHAR씩)로 시작한다. 순서는 둘 다 있다.
    private mutating func checkSectionStart(_ controls: [Control], location: Location) {
        let leading = controls.prefix(2)
        if leading.map(\.position) != [0, 8]
            || Set(leading.map(\.id)) != [ControlId.section, ControlId.column]
        {
            report(.sectionStart, location, "section does not start with secd and cold")
        }
        if controls.dropFirst(2).contains(where: { $0.id == ControlId.section }) {
            report(.sectionStart, location, "section has more than one secd")
        }
    }

    // MARK: 문단

    /// extended 제어 문자 하나
    private struct Control {
        var id: UInt32
        var position: Int
    }

    /// PARA_TEXT를 한 번 훑은 결과
    private struct TextScan {
        var controls: [Control] = []
        var mask: UInt32 = 0
        /// 글자가 시작하는 자리만 true. 제어 문자·대리 쌍의 안쪽은 false다.
        var isStart: [Bool]
    }

    @discardableResult
    private mutating func check(
        _ paragraph: HwpRecord, isLast: Bool?, location: Location
    ) -> [Control] {
        let header = paragraph.payload
        let expectedLength = version >= HwpVersion(5, 0, 3, 2) ? 24 : 22
        guard header.count == expectedLength, let countWord = word(header, 0),
              let mask = word(header, 4)
        else {
            report(.headerLength, location, "\(header.count) bytes, not \(expectedLength)")
            return []
        }
        if let isLast, countWord >> 31 != (isLast ? 1 : 0) {
            report(.lastParagraph, location, isLast ? "missing" : "set before the last paragraph")
        }
        let count = Int(countWord & 0x7FFF_FFFF)
        let children = classify(paragraph.children, location: location)
        let scan = checkText(children.text, count: count, location: location)
        if mask != scan.mask {
            report(.controlMask, location, "\(mask), text needs \(scan.mask)")
        }
        checkReferences(header, location: location)
        checkCharShapes(children.charShape, header, scan, location: location)
        checkLineSegments(children.lineSegment, header, scan, location: location)
        checkRangeTags(children.rangeTag, header, count: count, location: location)
        checkControls(children.controls, scan.controls, location: location)
        checkMemos(children.memos, scan.controls, location: location)
        return scan.controls
    }

    private struct ParagraphChildren {
        var text: HwpRecord?
        var charShape: HwpRecord?
        var lineSegment: HwpRecord?
        var rangeTag: HwpRecord?
        var controls: [HwpRecord] = []
        /// MEMO_LIST부터 끝까지
        var memos: ArraySlice<HwpRecord> = []
    }

    /// 자식을 `TEXT CHAR_SHAPE LINE_SEG RANGE_TAG CTRL_HEADER* 메모*` 순서로 나눈다.
    private mutating func classify(
        _ children: [HwpRecord], location: Location
    ) -> ParagraphChildren {
        var result = ParagraphChildren()
        var previous: UInt32 = 0
        for (index, child) in children.enumerated() {
            if child.tagId == Tag.memoList {
                result.memos = children[index...]
                break
            }
            guard (Tag.text ... Tag.control).contains(child.tagId) else {
                report(.childOrder, location, "unexpected child tag \(child.tagId)")
                continue
            }
            let isRepeated = child.tagId == previous && child.tagId != Tag.control
            if child.tagId < previous || isRepeated {
                report(.childOrder, location, "tag \(child.tagId) after \(previous)")
            }
            previous = max(previous, child.tagId)
            switch child.tagId {
            case Tag.text:
                result.text = result.text ?? child
            case Tag.charShape:
                result.charShape = result.charShape ?? child
            case Tag.lineSegment:
                result.lineSegment = result.lineSegment ?? child
            case Tag.rangeTag:
                result.rangeTag = result.rangeTag ?? child
            default:
                result.controls.append(child)
            }
        }
        return result
    }

    // MARK: 글자

    private mutating func checkText(
        _ record: HwpRecord?, count: Int, location: Location
    ) -> TextScan {
        guard let record else {
            if count != 1 {
                report(.characterCount, location, "\(count) characters but no PARA_TEXT")
            }
            return TextScan(isStart: [true])
        }
        let units = halfWords(record.payload)
        if count == 1 {
            report(.characterCount, location, "PARA_TEXT in an empty paragraph")
        } else if record.payload.count != count * 2 {
            report(
                .characterCount, location,
                "\(count) characters but PARA_TEXT has \(record.payload.count) bytes"
            )
        }
        if units.last != 13 {
            report(.paragraphEnd, location, "PARA_TEXT does not end with 13")
        }
        return scan(units, location: location)
    }

    private mutating func scan(_ units: [UInt16], location: Location) -> TextScan {
        var scan = TextScan(isStart: [Bool](repeating: false, count: units.count))
        var index = 0
        while index < units.count {
            let unit = units[index]
            scan.isStart[index] = true
            if unit < 32, unit != 13 {
                scan.mask |= 1 << UInt32(unit)
            }
            switch unit {
            case 2 ... 9, 11, 12, 14 ... 23:
                guard index + 8 <= units.count, units[index + 7] == unit else {
                    report(.controlCharacter, location, "code \(unit) at \(index) is malformed")
                    index += 1
                    continue
                }
                // 4~9·19·20은 레코드 없는 inline 제어 문자다.
                if !(4 ... 9).contains(unit), unit != 19, unit != 20 {
                    let id = UInt32(units[index + 1]) | UInt32(units[index + 2]) << 16
                    scan.controls.append(Control(id: id, position: index))
                }
                index += 8
            case 13:
                if index != units.count - 1 {
                    report(.paragraphEnd, location, "13 at \(index) in the middle of the text")
                }
                index += 1
            case 0xD800 ... 0xDBFF:
                let hasPair = index + 1 < units.count
                    && (0xDC00 ... 0xDFFF).contains(units[index + 1])
                if !hasPair {
                    report(.surrogatePair, location, "unpaired high surrogate at \(index)")
                }
                index += hasPair ? 2 : 1
            case 0xDC00 ... 0xDFFF:
                report(.surrogatePair, location, "unpaired low surrogate at \(index)")
                index += 1
            default:
                index += 1
            }
        }
        return scan
    }

    // MARK: 모양·줄·구간

    private mutating func checkReferences(_ header: Data, location: Location) {
        if let shape = halfWord(header, 8), Int(shape) >= counts.paraShapes {
            report(.shapeReference, location, "para shape \(shape) is not defined")
        }
        if let style = halfWord(header, 10).map({ $0 & 0xFF }), Int(style) >= counts.styles {
            report(.shapeReference, location, "style \(style) is not defined")
        }
    }

    private mutating func checkCharShapes(
        _ record: HwpRecord?, _ header: Data, _ scan: TextScan, location: Location
    ) {
        guard let record else {
            report(.childOrder, location, "PARA_CHAR_SHAPE is missing")
            return
        }
        let words = words(record.payload)
        let declared = Int(halfWord(header, 12) ?? 0)
        if record.payload.count != declared * 8 {
            report(
                .charShapePosition, location,
                "\(declared) entries but PARA_CHAR_SHAPE has \(record.payload.count) bytes"
            )
        }
        var previous: UInt32?
        for index in stride(from: 0, to: words.count - 1, by: 2) {
            let position = words[index]
            let isOrdered = previous.map { position > $0 } ?? (position == 0)
            if !isOrdered || !isCharacterStart(position, scan) {
                report(.charShapePosition, location, "entry \(index / 2) at \(position)")
            }
            if words[index + 1] >= counts.charShapes {
                report(
                    .shapeReference, location, "char shape \(words[index + 1]) is not defined"
                )
            }
            previous = position
        }
    }

    private mutating func checkLineSegments(
        _ record: HwpRecord?, _ header: Data, _ scan: TextScan, location: Location
    ) {
        let declared = Int(halfWord(header, 16) ?? 0)
        let payload = record?.payload ?? Data()
        guard payload.count == declared * 36 else {
            report(
                .lineSegment, location,
                "\(declared) lines but PARA_LINE_SEG has \(payload.count) bytes"
            )
            return
        }
        let words = words(payload)
        var previous: UInt32?
        for index in stride(from: 0, to: words.count, by: 9) {
            let position = words[index]
            let isOrdered = previous.map { position > $0 } ?? (position == 0)
            if !isOrdered || !isCharacterStart(position, scan) {
                report(.lineSegment, location, "line \(index / 9) starts at \(position)")
            }
            previous = position
        }
    }

    private mutating func checkRangeTags(
        _ record: HwpRecord?, _ header: Data, count: Int, location: Location
    ) {
        let declared = Int(halfWord(header, 14) ?? 0)
        let payload = record?.payload ?? Data()
        guard payload.count == declared * 12 else {
            report(
                .rangeTag, location,
                "\(declared) tags but PARA_RANGE_TAG has \(payload.count) bytes"
            )
            return
        }
        let words = words(payload)
        for index in stride(from: 0, to: words.count, by: 3)
            where words[index] > words[index + 1] || words[index + 1] > count
        {
            report(.rangeTag, location, "range \(words[index])..<\(words[index + 1]) of \(count)")
        }
    }

    private func isCharacterStart(_ position: UInt32, _ scan: TextScan) -> Bool {
        let index = Int(position)
        return index < scan.isStart.count && scan.isStart[index]
    }

    // MARK: 제어 문자

    private mutating func checkControls(
        _ records: [HwpRecord], _ characters: [Control], location: Location
    ) {
        if records.count != characters.count {
            report(
                .controlRecord, location,
                "\(characters.count) control characters but \(records.count) CTRL_HEADER records"
            )
        }
        for (index, record) in records.enumerated() {
            let id = word(record.payload, 0) ?? 0
            let place = location.control(id, index)
            if index < characters.count, records.count == characters.count {
                let expected = characters[index].id
                // 메모 필드는 레코드에 `%unk`를 적는 것이 한글의 저장 형태다.
                let isMemo = expected == ControlId.memo && id == ControlId.unknownField
                if id != expected, !isMemo {
                    report(
                        .controlRecord, place, "character says \(Location.name(of: expected))"
                    )
                }
            }
            if id == ControlId.section, !isFirstInSection {
                report(.sectionStart, place, "secd outside the first paragraph")
            }
            if id == ControlId.table {
                checkTable(record.children, location: place)
            }
            checkLists(record.children, location: place)
        }
    }

    /// 지금 보는 문단이 구역 첫 문단인가. 길이는 문단 검사가 끝난 뒤 더하므로, 비어 있으면
    /// 첫 문단이거나 그 안의 목록이다.
    private var isFirstInSection: Bool {
        paragraphLengths.isEmpty && listDepth == 0
    }

    private var listDepth = 0
}

// MARK: - 문단 목록

extension HwpSectionIntegrityChecker {
    private mutating func checkMemos(
        _ records: ArraySlice<HwpRecord>, _ characters: [Control], location: Location
    ) {
        let fields = characters.lazy.filter { $0.id == ControlId.memo }.count
        let memos = records.lazy.filter { $0.tagId == Tag.memoList }.count
        if fields != memos {
            report(.memoList, location, "\(fields) memo fields but \(memos) memo lists")
        }
        var index = records.startIndex
        var memo = 0
        while index < records.endIndex {
            let place = location.memo(memo)
            guard records[index].tagId == Tag.memoList, index + 1 < records.endIndex,
                  records[index + 1].tagId == Tag.list
            else {
                report(.childOrder, place, "unexpected child tag \(records[index].tagId)")
                index += 1
                continue
            }
            index = checkList(in: records, at: index + 1, location: place)
            memo += 1
        }
    }

    /// 컨트롤 아래 어디에 있든(셀·글상자·각주·머리말·숨은 설명) 모든 문단 목록을 찾아 검사한다.
    /// 깊이는 레코드 트리의 한도(`maxNestingDepth`)를 넘지 않는다.
    private mutating func checkLists(_ children: [HwpRecord], location: Location) {
        var index = 0
        var list = 0
        while index < children.count {
            let child = children[index]
            switch child.tagId {
            case Tag.list:
                index = checkList(in: children[...], at: index, location: location.list(list))
                list += 1
                continue
            case Tag.paragraph:
                report(.listCount, location, "paragraph without a LIST_HEADER")
                listDepth += 1
                check(child, isLast: nil, location: location)
                listDepth -= 1
            default:
                checkLists(child.children, location: location)
            }
            index += 1
        }
    }

    /// `index`의 LIST_HEADER와 뒤따르는 문단들을 검사하고, 그다음 레코드의 인덱스를 돌려준다.
    private mutating func checkList(
        in records: ArraySlice<HwpRecord>, at index: Int, location: Location
    ) -> Int {
        var end = index + 1
        while end < records.endIndex, records[end].tagId == Tag.paragraph {
            end += 1
        }
        let count = end - index - 1
        let declared = halfWord(records[index].payload, 0).map(Int.init)
        if declared != count || count == 0 {
            report(
                .listCount, location,
                "LIST_HEADER declares \(declared ?? 0) paragraphs, found \(count)"
            )
        }
        listDepth += 1
        for paragraph in 0 ..< count {
            check(
                records[index + 1 + paragraph], isLast: paragraph == count - 1,
                location: location.paragraph(paragraph)
            )
        }
        listDepth -= 1
        return end
    }

    /// TABLE 뒤의 LIST_HEADER가 셀이다 (앞의 것은 캡션). 행마다의 개수를 TABLE의 표와 맞춘다.
    private mutating func checkTable(_ children: [HwpRecord], location: Location) {
        guard let index = children.firstIndex(where: { $0.tagId == Tag.table }) else {
            report(.tableRow, location, "TABLE record is missing")
            return
        }
        let units = halfWords(children[index].payload)
        // 속성 4, 행 수 2, 열 수 2, 셀 간격 2, 안 여백 8 뒤에 행마다의 셀 수가 온다.
        guard units.count > 2, units.count >= 9 + Int(units[2]) else {
            report(.tableRow, location, "TABLE record is too short")
            return
        }
        let declared = units[9 ..< 9 + Int(units[2])].map(Int.init)
        var actual = [Int](repeating: 0, count: declared.count)
        for cell in children[(index + 1)...] where cell.tagId == Tag.list {
            guard let row = halfWord(cell.payload, 10).map(Int.init), row < actual.count else {
                report(.tableRow, location, "cell outside the \(actual.count) rows")
                continue
            }
            actual[row] += 1
        }
        if declared != actual {
            report(.tableRow, location, "TABLE declares \(declared) cells per row, found \(actual)")
        }
    }
}

// MARK: - 리틀 엔디언 읽기

/// 편집 코드의 읽기 도구를 빌리지 않으려고 따로 둔다. 범위를 벗어나면 nil이다.
extension HwpSectionIntegrityChecker {
    private func word(_ data: Data, _ offset: Int) -> UInt32? {
        guard let low = halfWord(data, offset), let high = halfWord(data, offset + 2) else {
            return nil
        }
        return UInt32(low) | UInt32(high) << 16
    }

    private func halfWord(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else {
            return nil
        }
        let start = data.startIndex + offset
        return UInt16(data[start]) | UInt16(data[start + 1]) << 8
    }

    private func halfWords(_ data: Data) -> [UInt16] {
        data.withUnsafeBytes { bytes in
            (0 ..< bytes.count / 2).map { index in
                UInt16(littleEndian: bytes.loadUnaligned(
                    fromByteOffset: index * 2, as: UInt16.self
                ))
            }
        }
    }

    private func words(_ data: Data) -> [UInt32] {
        data.withUnsafeBytes { bytes in
            (0 ..< bytes.count / 4).map { index in
                UInt32(littleEndian: bytes.loadUnaligned(
                    fromByteOffset: index * 4, as: UInt32.self
                ))
            }
        }
    }
}
