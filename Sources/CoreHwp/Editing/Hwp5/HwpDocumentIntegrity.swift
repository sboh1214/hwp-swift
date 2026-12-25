import Foundation

/// HWP 5.0 레코드가 한글이 쓰는 개수·순서 규칙을 지키는지 검사한다.
///
/// 우리 파서는 관대해서 틀린 제어 문자 마스크나 빠진 마지막 문단 표시를 알아채지 못한다. 그런
/// 파일을 저장하지 않도록 저장 직전 바뀐 부분을 이것으로 본다. **편집 코덱의 코드를 쓰지
/// 않는다** — 같은 표와 같은 계산을 나눠 쓰면 코덱이 틀렸을 때 검사기도 함께 틀린다. 레코드 틀은
/// 문서를 여는 데 쓰는 `parseTreeRecord`로 읽는다.
///
/// 규칙은 한글 저장본 60개(문단 15,780개)에서 예외가 없던 것만 담았다. 그래도 다른 프로그램이
/// 만든 문서는 손대기 전부터 어길 수 있으므로, 원본의 위반을 `added(in:since:)`로 뺀 나머지만
/// 저장을 막는 근거로 쓴다.
enum HwpDocumentIntegrity {
    enum Rule: String, Sendable, CaseIterable {
        /// 레코드 머리·크기·level이 트리를 이루지 않는다
        case recordTree
        /// PARA_HEADER 길이가 문서 버전과 다르다
        case headerLength
        /// 글자 수가 PARA_TEXT 길이와 다르다
        case characterCount
        /// 문단 끝 문자(13)가 없거나 가운데 있다
        case paragraphEnd
        /// 제어 문자 마스크가 본문의 코드와 다르다
        case controlMask
        /// 제어 문자가 잘렸거나 꼬리 코드가 다르다
        case controlCharacter
        /// extended 제어 문자와 CTRL_HEADER의 개수·id가 다르다
        case controlRecord
        /// 대리 코드의 짝이 없다
        case surrogatePair
        /// PARA_CHAR_SHAPE의 개수·위치가 틀리다
        case charShapePosition
        /// PARA_LINE_SEG의 개수·위치가 틀리다 (편집 뒤 남은 옛 캐시 포함)
        case lineSegment
        /// PARA_RANGE_TAG의 개수·범위가 틀리다
        case rangeTag
        /// 문단 자식 레코드의 순서나 개수가 틀리다
        case childOrder
        /// 목록의 마지막 문단 표시가 틀리다
        case lastParagraph
        /// LIST_HEADER가 적은 문단 수와 실제가 다르다
        case listCount
        /// 메모 필드와 메모 목록의 개수가 다르다
        case memoList
        /// 구역 정의·단 정의가 구역 첫 문단 맨 앞에 없다
        case sectionStart
        /// TABLE의 행별 셀 수가 실제 셀과 다르다
        case tableRow
        /// 모양·스타일 번호가 DocInfo의 개수를 넘는다
        case shapeReference
        /// ID_MAPPINGS 개수가 실제 레코드 수와 다르다
        case idMappingCount
        /// DocInfo 정의 레코드가 제 종류의 자리에 없다
        case idMappingOrder
        /// DocInfo 레코드 길이가 문서 버전과 다르다
        case docInfoLength
        /// 구역 수가 DOCUMENT_PROPERTIES와 다르다
        case sectionCount
        /// 저장된 캐럿이 본문 밖을 가리킨다
        case savedCaret
        /// 압축 스트림 끝의 CRC-32·길이가 틀리다
        case streamTrailer
    }

    struct Violation: Sendable, Equatable, CustomStringConvertible {
        var rule: Rule
        /// 문서 안 자리 (예: `section 0 > paragraph 3 > tbl 0 > list 2 > paragraph 0`)
        var location: String
        var detail: String

        var description: String {
            "\(rule.rawValue) at \(location): \(detail)"
        }
    }

    /// 본문이 참조하는 DocInfo 정의의 개수.
    struct ReferenceCounts: Sendable, Equatable {
        var charShapes: Int
        var paraShapes: Int
        var styles: Int
    }

    /// 구역 하나의 검사 결과.
    struct SectionReport: Sendable {
        var violations: [Violation]
        /// 최상위 문단마다의 글자 수 (문단 끝 포함). 저장된 캐럿을 검사할 때 쓴다.
        var paragraphLengths: [Int]
    }

    // MARK: 진입점

    /// 구역 하나를 검사한다.
    /// - Parameter section: 위반 위치에 적을 구역 번호
    static func check(
        section data: Data, at section: Int, version: HwpVersion, counts: ReferenceCounts
    ) -> SectionReport {
        var checker = HwpSectionIntegrityChecker(version: version, counts: counts)
        checker.check(data, location: .root("section \(section)"))
        return SectionReport(
            violations: checker.violations, paragraphLengths: checker.paragraphLengths
        )
    }

    /// DocInfo와 전 구역을 검사한다. 캐럿과 구역 수까지 본다.
    static func violations(
        docInfo: Data, sections: [Data], version: HwpVersion
    ) -> [Violation] {
        var violations = violations(
            docInfo: docInfo, version: version, sectionCount: sections.count
        )
        guard let counts = referenceCounts(of: docInfo) else {
            return violations
        }
        var lengths: [Int] = []
        for (index, section) in sections.enumerated() {
            let report = check(section: section, at: index, version: version, counts: counts)
            violations += report.violations
            lengths += report.paragraphLengths
        }
        return violations + caretViolations(docInfo: docInfo, paragraphLengths: lengths)
    }

    /// `current` 가운데 `baseline`에 이미 있던 것을 뺀다.
    ///
    /// 편집하면 문단 번호가 밀려 위치로는 짝을 찾을 수 없으므로 규칙마다 개수로 뺀다 — 편집이
    /// 같은 규칙을 새로 어겼다면 개수가 늘어 남는다. 남는 것은 뒤쪽 항목이라 위치는 어림이다.
    ///
    /// 없는 모양을 가리키는 참조와 레코드 길이는 개수가 아니라 내용으로 뺀다. 그런 문단을 나누거나
    /// 그런 모양을 고치면 같은 것이 둘이 될 뿐인데 개수로 세면 저장이 막힌다.
    static func added(in current: [Violation], since baseline: [Violation]) -> [Violation] {
        var allowance: [Rule: Int] = [:]
        var inherited: Set<Inherited> = []
        for violation in baseline {
            if violation.isInheritedByCopies {
                inherited.insert(Inherited(violation))
            } else {
                allowance[violation.rule, default: 0] += 1
            }
        }
        return current.filter { violation in
            if violation.isInheritedByCopies {
                return !inherited.contains(Inherited(violation))
            }
            guard let remaining = allowance[violation.rule], remaining > 0 else {
                return true
            }
            allowance[violation.rule] = remaining - 1
            return false
        }
    }
}

/// 자리와 상관없이 같은 위반인지 가리는 열쇠
private struct Inherited: Hashable {
    var rule: HwpDocumentIntegrity.Rule
    var detail: String

    init(_ violation: HwpDocumentIntegrity.Violation) {
        rule = violation.rule
        detail = violation.detail
    }
}

private extension HwpDocumentIntegrity.Violation {
    /// 원본을 베껴 만든 문단과 모양이 물려받는 위반인가.
    var isInheritedByCopies: Bool {
        rule == .shapeReference || rule == .headerLength || rule == .docInfoLength
    }
}

/// 위반 위치. 문자열은 위반이 있을 때만 만든다 — 문단마다 만들면 검사가 느려진다.
struct HwpIntegrityLocation {
    private enum Step {
        case text(String)
        case indexed(String, Int)
        case control(UInt32, Int)
    }

    private var steps: [Step]

    static func root(_ text: String) -> Self {
        Self(steps: [.text(text)])
    }

    func paragraph(_ index: Int) -> Self {
        Self(steps: steps + [.indexed("paragraph", index)])
    }

    func list(_ index: Int) -> Self {
        Self(steps: steps + [.indexed("list", index)])
    }

    func memo(_ index: Int) -> Self {
        Self(steps: steps + [.indexed("memo", index)])
    }

    func control(_ id: UInt32, _ index: Int) -> Self {
        Self(steps: steps + [.control(id, index)])
    }

    var text: String {
        steps.map { step in
            switch step {
            case let .text(text):
                text
            case let .indexed(name, index):
                "\(name) \(index)"
            case let .control(id, index):
                "\(Self.name(of: id)) \(index)"
            }
        }.joined(separator: " > ")
    }

    /// 제어 문자 id의 네 글자 이름. 읽을 수 없는 글자는 `.`로 적는다.
    static func name(of id: UInt32) -> String {
        [24, 16, 8, 0].map { shift -> String in
            let byte = UInt8(truncatingIfNeeded: id >> UInt32(shift))
            return (0x21 ... 0x7E).contains(byte) ? String(Unicode.Scalar(byte)) : "."
        }.joined()
    }
}
