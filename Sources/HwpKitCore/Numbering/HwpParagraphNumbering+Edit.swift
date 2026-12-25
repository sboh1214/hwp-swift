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
            return edit.delta == 0 ? oldMarks == newMarks : oldMarks.isEmpty && newMarks.isEmpty
        }
        guard keepsNumbers else {
            return .generate(sections: new.sections, index: new.index)
        }
        let shifts = edits.filter { $0.delta != 0 }
        return shifts.isEmpty ? self : shifted(by: shifts)
    }

    /// 같은 표의 사본인가. 다르다고 답해도 내용은 같을 수 있다.
    func sharesStorage(with other: HwpParagraphNumbering) -> Bool {
        paths.withUnsafeBufferPointer { buffer in
            other.paths.withUnsafeBufferPointer { otherBuffer in
                buffer.count == otherBuffer.count
                    && (buffer.isEmpty || buffer.baseAddress == otherBuffer.baseAddress)
            }
        }
    }

    /// 두 표에서 번호가 갈리는 문단 구간. 같으면 nil.
    ///
    /// 문서 순서로 앞뒤에서 같은 몫을 걷어 낸 나머지다.
    func differingRange(from other: HwpParagraphNumbering) -> HwpLayoutInvalidation? {
        func matches(_ index: Int, _ otherIndex: Int) -> Bool {
            let path = paths[index]
            return path == other.paths[otherIndex] && numbers[path] == other.numbers[path]
        }
        guard !sharesStorage(with: other) else { return nil }
        let shared = min(paths.count, other.paths.count)
        var prefix = 0
        while prefix < shared, matches(prefix, prefix) {
            prefix += 1
        }
        var suffix = 0
        while suffix < shared - prefix,
              matches(paths.count - 1 - suffix, other.paths.count - 1 - suffix)
        {
            suffix += 1
        }
        let differing = [
            paths[prefix ..< paths.count - suffix], other.paths[prefix ..< other.paths.count - suffix],
        ].filter { !$0.isEmpty }
        let cursors = differing.flatMap { [$0.first, $0.last] }.compactMap { path in
            path.map {
                HwpLayoutCursor(
                    section: $0.paragraph.sectionIndex, paragraph: $0.paragraph.paragraphIndex
                )
            }
        }
        guard let first = cursors.min(), let last = cursors.max() else { return nil }
        return HwpLayoutInvalidation(
            start: first,
            end: HwpLayoutCursor(section: last.section, paragraph: last.paragraph + 1)
        )
    }

    /// 번호 생성이 읽는 것 — 문단 머리 하나, 또는 구역 정의 하나.
    private enum Mark: Equatable {
        case heading(HwpParagraphPath, type: UInt32, level: UInt32, id: UInt16)
        case section(HwpParagraphPath, CoreHwp.HwpSectionDef)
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
            numbers: movedNumbers, paths: paths.map(moved), isTruncated: false
        )
    }
}
