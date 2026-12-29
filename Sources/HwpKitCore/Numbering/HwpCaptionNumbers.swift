import CoreHwp
import Foundation

/// 캡션을 지닌 개체의 번호 표 — "표 3"의 3.
///
/// 한글은 번호 종류(그림·표·수식)가 있는 개체를 문서 순서로 세고, 캡션이 있든 없든 하나씩
/// 늘린다. 캡션 안 자동 번호는 저장된 값이 아니라 그 캡션을 지닌 개체의 번호를 보인다.
/// `HwpParagraphNumbering`이 문단 번호와 같은 순회에서 만든다.
struct HwpCaptionNumbers: Sendable, Hashable {
    /// 개체 하나 — 개체를 품은 문단과 그 문단 안의 컨트롤 서수.
    struct Owner: Sendable, Hashable {
        var host: HwpParagraphPath
        let controlIndex: Int
    }

    private(set) var numbers: [Owner: Int] = [:]
    /// 문서 순서.
    private(set) var owners: [Owner] = []

    var isEmpty: Bool {
        owners.isEmpty
    }

    mutating func append(_ number: Int, for owner: Owner) {
        numbers[owner] = number
        owners.append(owner)
    }

    /// 개체를 품은 문단의 경로만 바꾼 사본.
    func mappingHosts(_ transform: (HwpParagraphPath) -> HwpParagraphPath) -> HwpCaptionNumbers {
        var result = HwpCaptionNumbers()
        for owner in owners {
            guard let number = numbers[owner] else { continue }
            result.append(number, for: Owner(
                host: transform(owner.host), controlIndex: owner.controlIndex
            ))
        }
        return result
    }
}

/// 그림·표·수식 번호를 문서 순서로 센다.
///
/// 한컴오피스 한글 12.30(macOS)의 규칙이다 (합성 HWPX 실측):
/// - 번호 종류가 있는 개체를 만나면 그 종류를 하나 늘리고, 안쪽 개체보다 바깥 개체를 먼저
///   센다. 표 안에서는 셀을 다 센 뒤에 캡션을 센다.
/// - 구역 정의의 시작 번호는 0이면 앞 구역에 잇고, 아니면 그 값부터 다시 센다. 문서의 시작
///   번호(DocInfo)는 첫 개체의 번호다.
/// - 도형과 묶음 개체도 하나로 센다. 우리가 해석하지 않는 HWPX 개체는 파서가 남긴 몫
///   (`HwpCtrlHeader.numberingSteps`)으로 센다. `.hwp`의 묶인 도형은 레코드로 남아 있어 거기서
///   센다(`HwpShapeComponent.visitGroupedObjects`).
/// - 새 번호 지정 컨트롤은 **다음** 개체의 번호를 정한다. 캡션 안에 있어도 그 캡션을 지닌
///   개체의 번호는 바뀌지 않는다.
struct HwpObjectNumberCounter {
    typealias Category = CoreHwp.HwpCommonCtrlNumberingCategory

    /// 종류별 다음 번호.
    private var next: [Category: Int]

    init(startNumbers: HwpObjectStartNumbers) {
        next = [
            .figure: max(1, startNumbers.picture),
            .table: max(1, startNumbers.table),
            .equation: max(1, startNumbers.equation),
        ]
    }

    /// 개체 하나를 세고 그 번호를 돌려준다. 번호 종류가 없는 개체의 캡션은 늘 1이다.
    mutating func count(_ category: Category) -> Int {
        guard let number = next[category] else { return 1 }
        next[category] = number + 1
        return number
    }

    mutating func beginSection(_ sectionDef: CoreHwp.HwpSectionDef) {
        for (category, start) in [
            (Category.figure, sectionDef.pictureStartNumber),
            (.table, sectionDef.tableStartNumber),
            (.equation, sectionDef.equationNumber),
        ] where start > 0 {
            next[category] = Int(start)
        }
    }

    mutating func apply(_ info: CoreHwp.HwpOtherControlNewNumberInfo) {
        apply(.newNumber(info.kind, info.number))
    }

    mutating func apply(_ step: CoreHwp.HwpObjectNumberingStep) {
        switch step {
        case let .object(category):
            _ = count(category)
        case let .newNumber(kind, number):
            guard let category = kind.objectCategory else { return }
            next[category] = Int(number)
        }
    }
}

/// 문서의 그림·표·수식 시작 번호 (DocInfo 시작 번호).
struct HwpObjectStartNumbers: Sendable, Hashable {
    var picture = 1
    var table = 1
    var equation = 1
}

extension HwpObjectStartNumbers {
    init(_ startingIndex: CoreHwp.HwpStartingIndex) {
        picture = Int(startingIndex.picture)
        table = Int(startingIndex.table)
        equation = Int(startingIndex.equation)
    }
}

extension CoreHwp.HwpAutoNumberKind {
    /// 개체를 세는 번호면 그 종류. 쪽·각주·미주 번호는 nil이다.
    var objectCategory: CoreHwp.HwpCommonCtrlNumberingCategory? {
        switch self {
        case .picture: .figure
        case .table: .table
        case .equation: .equation
        case .page, .footnote, .endnote: nil
        }
    }
}

extension CoreHwp.HwpCtrlId {
    /// 캡션에서 개체의 번호를 보이는 자동 번호인가.
    var isObjectAutoNumber: Bool {
        guard case let .autoNumber(other) = self else { return false }
        return other.autoNumberInfo?.kind.objectCategory != nil
    }
}

extension CoreHwp.HwpCaption {
    /// 개체의 번호를 보이는 자동 번호가 있는가. 본 문단과 컨트롤만큼 `budget`에서 빼고, 다 쓰면 멈춘다.
    func hasObjectNumber(budget: inout Int) -> Bool {
        for paragraph in paragraphArray {
            budget -= 1
            guard budget > 0 else { return false }
            for control in paragraph.ctrlHeaderArray ?? [] {
                budget -= 1
                guard budget > 0 else { return false }
                if control.isObjectAutoNumber { return true }
            }
        }
        return false
    }
}

extension HwpTextRunBuilder {
    /// 캡션 문단의 자동 번호 마커를 번호 글자로 바꿀 목록. 종류가 그림·표·수식인 자동 번호는
    /// 모두 `number`(캡션을 지닌 개체의 번호)를 보이고, nil이면 저장된 값을 보인다. 모양과 앞뒤
    /// 문자는 자동 번호 자신의 것이다.
    static func captionNumberReplacements(
        in paragraph: CoreHwp.HwpParagraph, number: Int?
    ) -> [Int: HwpControlMarkerReplacement] {
        var replacements: [Int: HwpControlMarkerReplacement] = [:]
        for (ordinal, control) in (paragraph.ctrlHeaderArray ?? []).enumerated() {
            guard case let .autoNumber(other) = control, let info = other.autoNumberInfo,
                  info.kind.objectCategory != nil
            else { continue }
            replacements[ordinal] = HwpControlMarkerReplacement(text: decoratedNoteNumber(
                number: number ?? Int(info.number),
                shape: info.numberShapeRawValue,
                decorationHead: info.decorationHead,
                decorationTail: info.decorationTail
            ))
        }
        return replacements
    }
}
