import CoreHwp
import Foundation

// 각주가 배치되기 전에 그 번호를 미리 아는 셈 — 라벨의 폭이 줄 수를 바꾸므로 예약의 높이는 실릴 때 받을 번호로 잰다.

extension HwpFootnoteCoordinator {
    /// `rows` 행의 셀 각주가 소비할 번호의 수 — 수집(`collectTableCellFootnotes`)과 같은 순회다.
    static func tableCellFootnoteCount(
        cellsByRow: [Int: [(index: Int, cell: CoreHwp.HwpTableCell)]], rows: ClosedRange<Int>,
        childParagraphs: ChildParagraphs
    ) -> Int {
        cellsInRows(cellsByRow, rows: rows).flatMap(\.cell.paragraphArray).reduce(0) {
            $0 + footnoteCount(
                in: $1, childParagraphs: childParagraphs, depth: 1, includeTableCells: true
            )
        }
    }

    /// 컨테이너 안의 각주 수 — 비최종 조각 예약의 번호 미리보기용. 수집(`collectFootnotes(depth:)`)과
    /// 같은 순회다 (PR 리뷰 2): 깊이 `depth`의 컨테이너는 그 자식 문단(깊이 `depth + 1`)의 직접
    /// 각주를 세고, 각주 컨트롤을 포함한 모든 컨테이너(표 셀 제외)로 내려가되 자식 문단의 깊이가
    /// 3을 넘는 곳까지는 가지 않는다 — 각주 안 각주도 번호를 소비한다.
    static func nestedFootnoteCount(
        in ctrl: CoreHwp.HwpCtrlId, childParagraphs: ChildParagraphs, depth: Int = 0,
        includeTableCells: Bool = false
    ) -> Int {
        guard depth < 3 else { return 0 }
        return childParagraphs(ctrl).reduce(0) {
            $0 + footnoteCount(
                in: $1.0, childParagraphs: childParagraphs, depth: depth + 1,
                includeTableCells: includeTableCells
            )
        }
    }

    /// 깊이 `depth`의 문단이 소비하는 각주 번호의 수 — 직접 단 각주와 그 컨테이너들 안의 각주다.
    private static func footnoteCount(
        in paragraph: CoreHwp.HwpParagraph, childParagraphs: ChildParagraphs, depth: Int,
        includeTableCells: Bool
    ) -> Int {
        var count = 0
        for ctrl in paragraph.ctrlHeaderArray ?? [] {
            if case let .footnote(list) = ctrl, !list.listArray.flatMap(\.paragraphArray).isEmpty {
                count += 1
            }
            if !includeTableCells, case .table = ctrl {
                continue
            }
            count += nestedFootnoteCount(
                in: ctrl, childParagraphs: childParagraphs, depth: depth,
                includeTableCells: includeTableCells
            )
        }
        return count
    }

    /// 새 쪽의 첫 각주가 받을 번호 — '쪽마다 새로 시작'이면 시작 번호로 돌아간다.
    func numberOnFreshPage(_ shape: CoreHwp.HwpFootnoteShape?) -> Int {
        guard Self.restartsOnEachPage(shape) else { return footnoteCounter }
        return Self.initialNumber(startingNumber: shape?.startingNumber)
    }

    /// 각주·미주 번호의 시작 — 시작 번호가 없거나 0이면 1이다.
    static func initialNumber(startingNumber: UInt16?) -> Int {
        max(1, Int(startingNumber ?? 1))
    }

    /// 각주 번호를 쪽마다 새로 시작하는가 (표 134 bit 10-11 = 2)
    static func restartsOnEachPage(_ shape: CoreHwp.HwpFootnoteShape?) -> Bool {
        shape?.numberingModeRawValue == 2
    }
}
