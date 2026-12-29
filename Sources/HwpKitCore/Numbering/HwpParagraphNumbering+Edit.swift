import CoreHwp
import Foundation

/// 편집 뒤의 번호 표를 이전 표에서 얻는다.
///
/// 번호는 앞 문단들의 함수라 편집이 번호 문단이나 구역 정의를 건드리지 않으면 값은 그대로이고,
/// 문단 수가 달라졌을 때 그 구역의 열쇠만 밀린다. 그 밖에는 처음부터 다시 만든다.
extension HwpParagraphNumbering {
    /// 이 표를 만든 조판 입력과 새 입력.
    struct Source {
        let sections: [CoreHwp.HwpSection]
        let index: HwpIndex
    }

    /// - Parameter edits: 구역마다 하나. 줄 캐시만 달라진 문단은 들어 있지 않아도 된다.
    func updated(
        by edits: [HwpSectionEdit], from old: Source, to new: Source
    ) -> HwpParagraphNumbering {
        let keepsNumbers = !isTruncated && edits.allSatisfy { edit in
            // 모양 번호의 뜻이 실행 취소로 달라질 수 있어 각자의 모양 표로 푼다.
            guard let oldMarks = Self.marks(in: old, edit: edit, count: edit.oldCount),
                  let newMarks = Self.marks(in: new, edit: edit, count: edit.newCount)
            else { return false }
            // 개체 번호는 캡션이 보일 때만 값이 되므로, 캡션 없는 문서는 그림을 넣거나 옮겨도
            // 다시 만들지 않는다.
            let countsObjects = !captions.isEmpty
                || (oldMarks + newMarks).contains(where: \.hasCaption)
            let marks = [oldMarks, newMarks].map { marks in
                countsObjects ? marks : marks.filter { !$0.countsObject }
            }
            return edit.delta == 0 ? marks[0] == marks[1] : marks.allSatisfy(\.isEmpty)
        }
        guard keepsNumbers else {
            return .generate(sections: new.sections, index: new.index)
        }
        let shifts = edits.filter { $0.delta != 0 }
        return shifts.isEmpty ? self : shifted(by: shifts)
    }

    /// 같은 표의 사본인가. 다르다고 답해도 내용은 같을 수 있다.
    func sharesStorage(with other: HwpParagraphNumbering) -> Bool {
        Self.sharesStorage(paths, other.paths)
            && Self.sharesStorage(captions.owners, other.captions.owners)
    }

    private static func sharesStorage<Element>(_ lhs: [Element], _ rhs: [Element]) -> Bool {
        lhs.withUnsafeBufferPointer { buffer in
            rhs.withUnsafeBufferPointer { otherBuffer in
                buffer.count == otherBuffer.count
                    && (buffer.isEmpty || buffer.baseAddress == otherBuffer.baseAddress)
            }
        }
    }

    /// 두 표에서 번호가 갈리는 문단 구간. 같으면 nil.
    ///
    /// 문서 순서로 앞뒤에서 같은 몫을 걷어 낸 나머지다.
    func differingRange(from other: HwpParagraphNumbering) -> HwpLayoutInvalidation? {
        guard !sharesStorage(with: other) else { return nil }
        let paragraphs = Self.differingEnds(paths, other.paths) { numbers[$0] == other.numbers[$0] }
        let objects = Self.differingEnds(captions.owners, other.captions.owners) {
            captions.numbers[$0] == other.captions.numbers[$0]
        }
        let cursors = (paragraphs + objects.map(\.host)).map {
            HwpLayoutCursor(
                section: $0.paragraph.sectionIndex, paragraph: $0.paragraph.paragraphIndex
            )
        }
        guard let first = cursors.min(), let last = cursors.max() else { return nil }
        return HwpLayoutInvalidation(
            start: first,
            end: HwpLayoutCursor(section: last.section, paragraph: last.paragraph + 1)
        )
    }

    /// 두 목록에서 앞뒤로 같은 몫을 걷어 낸 나머지의 양 끝.
    private static func differingEnds<Key: Equatable>(
        _ keys: [Key], _ others: [Key], hasSameNumber: (Key) -> Bool
    ) -> [Key] {
        func matches(_ index: Int, _ otherIndex: Int) -> Bool {
            keys[index] == others[otherIndex] && hasSameNumber(keys[index])
        }
        let shared = min(keys.count, others.count)
        var prefix = 0
        while prefix < shared, matches(prefix, prefix) {
            prefix += 1
        }
        var suffix = 0
        while suffix < shared - prefix,
              matches(keys.count - 1 - suffix, others.count - 1 - suffix)
        {
            suffix += 1
        }
        return [keys[prefix ..< keys.count - suffix], others[prefix ..< others.count - suffix]]
            .flatMap { [$0.first, $0.last].compactMap { $0 } }
    }

    /// 번호 생성이 읽는 것 — 문단 머리, 구역 정의, 세는 개체, 새 번호 지정 하나.
    private enum Mark: Equatable {
        case heading(HwpParagraphPath, type: UInt32, level: UInt32, id: UInt16)
        case section(HwpParagraphPath, CoreHwp.HwpSectionDef)
        case object(
            HwpCaptionNumbers.Owner, CoreHwp.HwpCommonCtrlNumberingCategory, hasCaption: Bool,
            grouped: [CoreHwp.HwpObjectNumberingStep]
        )
        case newNumber(CoreHwp.HwpAutoNumberKind, UInt16)
        case uninterpreted([CoreHwp.HwpObjectNumberingStep])

        var hasCaption: Bool {
            if case .object(_, _, hasCaption: true, _) = self {
                return true
            }
            return false
        }

        var countsObject: Bool {
            switch self {
            case .object, .newNumber, .uninterpreted: true
            case .heading, .section: false
            }
        }

        /// 컨트롤이 개체 번호에 미치는 몫. 없으면 nil.
        init?(_ control: CoreHwp.HwpCtrlId, owner: HwpCaptionNumbers.Owner, budget: inout Int) {
            if case let .newNumber(other) = control {
                guard let info = other.newNumberInfo, info.kind.objectCategory != nil
                else { return nil }
                self = .newNumber(info.kind, info.number)
                return
            }
            if case let .notImplemented(header) = control {
                guard !header.numberingSteps.isEmpty else { return nil }
                budget -= header.numberingSteps.count
                self = .uninterpreted(header.numberingSteps)
                return
            }
            guard let (property, components) = HwpTextRunBuilder.inlineObjectParts(of: control)
            else { return nil }
            var hasCaption = false
            if case let .table(table) = control, let caption = table.caption {
                hasCaption = caption.hasObjectNumber(budget: &budget)
            }
            let category = property?.propertyInfo.countedCategory ?? .none
            var grouped: [CoreHwp.HwpObjectNumberingStep] = []
            for component in components {
                budget -= 1
                guard budget > 0 else { break }
                _ = component.visitGroupedObjects { step in
                    budget -= 1
                    if let step {
                        grouped.append(step)
                    }
                    return budget > 0
                }
            }
            guard hasCaption || category != .none || !grouped.isEmpty else { return nil }
            self = .object(owner, category, hasCaption: hasCaption, grouped: grouped)
        }
    }

    /// 편집 구간이 번호에 미치는 몫. 구간이 너무 크면 nil — 다시 만드는 것과 비용이 같다.
    private static func marks(
        in source: Source, edit: HwpSectionEdit, count: Int
    ) -> [Mark]? {
        let paragraphs = source.sections[edit.section].paragraph
        let range = edit.first ..< min(edit.first + count, paragraphs.count)
        var marks: [Mark] = []
        var budget = maximumInspectedParagraphs
        for paragraphIndex in range {
            let path = HwpParagraphPath(sectionIndex: edit.section, paragraphIndex: paragraphIndex)
            for control in paragraphs[paragraphIndex].ctrlHeaderArray ?? [] {
                budget -= 1
                guard budget > 0 else { return nil }
                if case let .section(sectionDef) = control {
                    marks.append(.section(path, sectionDef))
                }
            }
            collect(
                paragraphs[paragraphIndex], path: path, index: source.index,
                budget: &budget, into: &marks
            )
            guard budget > 0 else { return nil }
        }
        return marks
    }

    /// 문단과 컨트롤을 하나씩 센다.
    private static let maximumInspectedParagraphs = 4096

    /// 컨테이너 안 문단까지 내려간다. 깊이는 파서의 중첩 한도로 묶여 있다.
    private static func collect(
        _ paragraph: CoreHwp.HwpParagraph, path: HwpParagraphPath, index: HwpIndex,
        budget: inout Int, into marks: inout [Mark]
    ) {
        budget -= 1
        guard budget > 0 else { return }
        if let paraShape = index.paraShape(id: UInt32(paragraph.paraHeader.paraShapeId)) {
            let property = paraShape.property1Info
            let type = property.headingTypeRawValue
            if type == 1 || type == 2 {
                marks.append(.heading(
                    path, type: type, level: property.headingLevelRawValue,
                    id: paraShape.numberingOrBulletId
                ))
            }
        }
        for (controlIndex, control) in (paragraph.ctrlHeaderArray ?? []).enumerated() {
            budget -= 1
            guard budget > 0 else { return }
            if let mark = Mark(
                control, owner: .init(host: path, controlIndex: controlIndex), budget: &budget
            ) {
                marks.append(mark)
            }
            let children = HwpPaginator.childParagraphSequence(of: control)
            for (childIndex, (child, _)) in children.enumerated() {
                collect(
                    child,
                    path: path.appending(controlIndex: controlIndex, childIndex: childIndex),
                    index: index, budget: &budget, into: &marks
                )
                guard budget > 0 else { return }
            }
        }
    }

    /// 편집 뒤쪽 문단의 열쇠를 늘거나 준 수만큼 민다. 편집 구간 안에는 번호 문단이 없다.
    private func shifted(by edits: [HwpSectionEdit]) -> HwpParagraphNumbering {
        let bySection = Dictionary(edits.map { ($0.section, $0) }) { first, _ in first }
        func moved(_ path: HwpParagraphPath) -> HwpParagraphPath {
            let key = path.paragraph
            guard let edit = bySection[key.sectionIndex],
                  key.paragraphIndex >= edit.first + edit.oldCount
            else { return path }
            return HwpParagraphPath(
                paragraph: HwpParagraphKey(
                    sectionIndex: key.sectionIndex,
                    paragraphIndex: key.paragraphIndex + edit.delta
                ),
                steps: path.steps
            )
        }
        var movedNumbers: [HwpParagraphPath: HwpParagraphNumber] = [:]
        movedNumbers.reserveCapacity(numbers.count)
        for (path, number) in numbers {
            movedNumbers[moved(path)] = number
        }
        return HwpParagraphNumbering(
            numbers: movedNumbers, paths: paths.map(moved), isTruncated: false,
            captions: captions.mappingHosts(moved)
        )
    }
}
