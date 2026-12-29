import CoreGraphics
import CoreHwp
import Foundation

/// 문단의 줄에 글자처럼 놓은, 각주나 미주가 있는 표와 그 밖의 개체들.
///
/// 각주나 미주를 품은 개체는 문단의 마지막 조각을 놓은 뒤에 그리고 셀 각주도 그때 걷는다. 그래서 그런 개체의
/// 줄부터 문단 끝까지가 셀 각주와 함께 한 단에 있어야, 개체가 제 줄에 놓이고 각주가 캡션을 덮지 않는다. 같은
/// 문단의 줄에 캡션을 그리는 표가 없으면 nil이다 — 그런 문단의 셀 각주는 종전대로 재지 않는다.
struct HwpInlineNotedTables {
    let paragraph: CoreHwp.HwpParagraph
    /// 셀에 각주가 있는 표와 그 컨트롤 서수. 놓는 순서다.
    let tables: [(ordinal: Int, table: CoreHwp.HwpTable)]
    /// 마지막 조각까지 기다리는 개체들의, 문단 조판 문자열 안의 자리. 오름차순이다.
    private let locations: [Int]
    /// 조각마다 각주를 걷는 문단의 귀속 문맥.
    let fragmentFootnotes: HwpFlowFragmentFootnotes?
    /// 문단의 각주가 모두 `tables`의 셀에 있는가.
    let holdsEveryFootnote: Bool

    /// `waitsForLastFragment`는 문단의 마지막 조각을 놓은 뒤에 그리는 개체인지, `holdsFootnotes`는 안에 각주가
    /// 있는지다.
    init?(
        paragraph: CoreHwp.HwpParagraph,
        attributedString: NSAttributedString,
        fragmentFootnotes: HwpFlowFragmentFootnotes?,
        waitsForLastFragment: (CoreHwp.HwpCtrlId) -> Bool,
        holdsFootnotes: (CoreHwp.HwpCtrlId) -> Bool
    ) {
        let ctrls = paragraph.ctrlHeaderArray ?? []
        let inline = ctrls.enumerated().compactMap { ordinal, ctrl in
            if case let .table(table) = ctrl, table.commonCtrlProperty.propertyInfo.treatAsChar {
                return (ordinal: ordinal, table: table)
            }
            return nil
        }
        guard Self.hasCaptionedTable(in: paragraph) else { return nil }
        let tables = inline.filter { holdsFootnotes(.table($0.table)) }
        var locations: [Int] = []
        attributedString.enumerateAttribute(
            HwpAttributedStringKey.controlIndex, in: NSRange(location: 0, length: attributedString.length)
        ) { value, range, _ in
            guard let ordinal = (value as? NSNumber)?.intValue, ctrls.indices.contains(ordinal),
                  waitsForLastFragment(ctrls[ordinal])
            else { return }
            locations.append(range.location)
        }
        guard !locations.isEmpty else { return nil }
        self.paragraph = paragraph
        self.tables = tables
        self.locations = locations
        self.fragmentFootnotes = fragmentFootnotes
        holdsEveryFootnote = tables.count == ctrls.filter { ctrl in
            if case .footnote = ctrl {
                return true
            }
            return holdsFootnotes(ctrl)
        }.count
    }

    /// 문단의 줄에 글자처럼 놓은, 캡션을 그리는 표가 있는가. 캡션은 칸에 든 표의 것이어도 된다.
    static func hasCaptionedTable(in paragraph: CoreHwp.HwpParagraph) -> Bool {
        (paragraph.ctrlHeaderArray ?? []).contains { ctrl in
            guard case let .table(table) = ctrl else { return false }
            return table.commonCtrlProperty.propertyInfo.treatAsChar && drawsCaption(table)
        }
    }

    /// 표나, 그 칸에 그려지는 표가 캡션을 그리는가. `depth`는 표를 담은 표의 수다.
    private static func drawsCaption(_ table: CoreHwp.HwpTable, depth: Int = 0) -> Bool {
        if HwpTableLayout.drawnCaption(of: table) != nil { return true }
        guard depth < HwpTableLayout.maximumNestingDepth else { return false }
        let holding = table.cellArray.indices.filter { index in
            table.cellArray[index].paragraphArray.contains { paragraph in
                (paragraph.ctrlHeaderArray ?? []).contains { ctrl in
                    if case let .table(nested) = ctrl { drawsCaption(nested, depth: depth + 1) } else { false }
                }
            }
        }
        // 캡션이 없는 문서에서는 어느 칸이 그려지는지 세지 않는다.
        guard !holding.isEmpty, let grid = HwpTableLayout.grid(of: table) else { return false }
        let drawn = HwpTableLayout.acceptedCells(of: table, rowCount: grid.rows, columnCount: grid.columns)
        return !Set(holding).isDisjoint(with: drawn.map(\.index))
    }

    /// 다음 줄부터 `count`줄 가운데 마지막 조각까지 기다리는 개체가 있는 줄들.
    func lines(in remainder: HwpFragmentRemainder, taking count: Int) -> [Int] {
        let end = min(remainder.lines.count, remainder.lineIndex + count)
        return (remainder.lineIndex ..< max(remainder.lineIndex, end)).filter { line in
            let range = remainder.lines[line].attributedRange
            return firstLocation(from: range.location).map { $0 < NSMaxRange(range) } ?? false
        }
    }

    /// 기다리는 개체가 모두 `location`부터 있는가.
    func begin(at location: Int) -> Bool {
        firstLocation(from: 0).map { $0 >= location } ?? true
    }

    /// `lines`에서 `fits`인 첫 줄의 차례. 없으면 줄의 수다. 뒤의 줄일수록 잘 들어가면(`isOrdered`) 둘로 나눠 찾고,
    /// 아니면 차례로 본다. 줄마다 단 하나의 글을 다시 재므로 차례로 보는 줄 수에는 상한이 있고, 나머지는 둘로 나눠 찾는다.
    static func firstFitting(_ lines: [Int], isOrdered: Bool, fits: (Int) -> Bool) -> Int {
        let head = lines.prefix(isOrdered ? 0 : HwpFragmentRemainder.maximumRemeasures)
        return head.firstIndex(where: fits)
            ?? head.count + Array(lines.dropFirst(head.count)).partitioningIndex(where: fits)
    }

    private func firstLocation(from location: Int) -> Int? {
        var (low, high) = (0, locations.count)
        while low < high {
            let middle = (low + high) / 2
            if locations[middle] < location {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low < locations.count ? locations[low] : nil
    }
}
