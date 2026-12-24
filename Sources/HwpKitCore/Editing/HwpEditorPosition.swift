import CoreHwp
import Foundation

/// 편집기의 캐럿이 서는 자리로, 문단 하나와 그 안의 오프셋으로 나타낸다.
///
/// 쪽 번호나 화면 좌표가 아니라 **문서 구조** 위의 자리라서, 다시 조판해도 뜻이 바뀌지
/// 않는다. 본문 문단은 `HwpParagraphPath(sectionIndex:paragraphIndex:)`로, 표 셀 안
/// 문단은 여기에 `appending(controlIndex:childIndex:)`를 이어 붙여 만든다.
public struct HwpEditorPosition: Hashable, Sendable {
    /// 캐럿이 든 문단.
    public var paragraph: HwpParagraphPath
    /// 문단 안의 자리. UTF-16 단위로 세되, 탭·표·그림·각주 번호 같은 제어 문자는 하나가 8을
    /// 차지한다 (한글 문서가 글자를 세는 방식이다).
    public var offset: Int

    public init(paragraph: HwpParagraphPath, offset: Int) {
        self.paragraph = paragraph
        self.offset = offset
    }
}

/// 편집기의 선택 구간으로, 양 끝이 같으면 캐럿이다.
///
/// 양 끝이 서로 다른 셀이거나 한쪽만 셀 안이면 명령은 그 표를 통째로 고른 것으로 다룬다 — 서식은
/// 모든 셀에 적용되고, 지우면 표가 지워진다.
public struct HwpEditorSelection: Hashable, Sendable {
    /// 선택을 시작한 자리. 선택을 늘리거나 줄여도 움직이지 않는다.
    public var anchor: HwpEditorPosition
    /// 움직이는 끝. 캐럿이 깜빡이는 자리다.
    public var focus: HwpEditorPosition

    public init(anchor: HwpEditorPosition, focus: HwpEditorPosition) {
        self.anchor = anchor
        self.focus = focus
    }

    /// 글자를 고르지 않은 캐럿을 만든다.
    public init(caret: HwpEditorPosition) {
        anchor = caret
        focus = caret
    }

    /// 고른 글자 없이 캐럿만 있는지 나타낸다.
    public var isCaret: Bool {
        anchor == focus
    }
}

extension HwpEditableDocument {
    /// 공개 주소를 엔진 주소로 바꾼다. 표 셀이 아닌 컨테이너(각주·글상자 등)나 없는 문단이면
    /// nil이다.
    func editPath(for path: HwpParagraphPath) -> HwpEditPath? {
        var result = HwpEditPath(
            section: path.paragraph.sectionIndex, paragraph: path.paragraph.paragraphIndex
        )
        for step in path.steps {
            guard let table = table(in: result, control: step.controlIndex) else {
                return nil
            }
            // 공개 주소는 셀을 펼친 서수라, 셀마다 문단 수를 빼 가며 든 셀을 찾는다.
            var child = step.childIndex
            var cell = 0
            while cell < table.cellArray.count,
                  child >= table.cellArray[cell].paragraphArray.count
            {
                child -= table.cellArray[cell].paragraphArray.count
                cell += 1
            }
            guard child >= 0, cell < table.cellArray.count else {
                return nil
            }
            result.steps.append(HwpEditPath.Step(
                control: step.controlIndex, cell: cell, paragraph: child
            ))
        }
        return paragraph(at: result) == nil ? nil : result
    }

    /// 엔진 주소를 공개 주소로 바꾼다.
    func paragraphPath(for path: HwpEditPath) -> HwpParagraphPath {
        var host = HwpEditPath(section: path.section, paragraph: path.paragraph)
        var result = HwpParagraphPath(sectionIndex: path.section, paragraphIndex: path.paragraph)
        for step in path.steps {
            let cells = table(in: host, control: step.control)?.cellArray.prefix(step.cell) ?? []
            result = result.appending(
                controlIndex: step.control,
                childIndex: cells.reduce(0) { $0 + $1.paragraphArray.count } + step.paragraph
            )
            host.steps.append(step)
        }
        return result
    }

    private func table(in path: HwpEditPath, control: Int) -> CoreHwp.HwpTable? {
        guard let controls = paragraph(at: path)?.ctrlHeaderArray,
              controls.indices.contains(control), case let .table(table) = controls[control]
        else {
            return nil
        }
        return table
    }

    func editPosition(for position: HwpEditorPosition) -> HwpEditPosition? {
        editPath(for: position.paragraph).flatMap {
            validated(HwpEditPosition(path: $0, offset: position.offset))
        }
    }

    func editorPosition(for position: HwpEditPosition) -> HwpEditorPosition {
        HwpEditorPosition(paragraph: paragraphPath(for: position.path), offset: position.offset)
    }
}
