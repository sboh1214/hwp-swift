import CoreGraphics
import CoreHwp
import Foundation

/// 문단의 줄에 글자처럼 놓은, 셀에 각주가 있는 표들.
///
/// 이런 표는 문단의 마지막 조각을 놓은 뒤에 그리고 셀 각주도 그때 걷는다. 그래서 첫 표의 줄부터 문단 끝까지가 셀
/// 각주와 함께 한 단에 있어야, 표가 제 줄에 놓이고 각주가 캡션을 덮지 않는다. 같은 문단의 줄에 캡션을 그리는
/// 표가 없으면 nil이다 — 그런 문단의 셀 각주는 종전대로 재지 않는다.
struct HwpInlineNotedTables {
    let paragraph: CoreHwp.HwpParagraph
    /// 셀에 각주가 있는 표와 그 컨트롤 서수. 놓는 순서다.
    let tables: [(ordinal: Int, table: CoreHwp.HwpTable)]
    /// 문단 조판 문자열에서 첫 표의 자리.
    let location: Int
    /// 조각마다 각주를 걷는 문단의 귀속 문맥.
    let fragmentFootnotes: HwpFlowFragmentFootnotes?

    init?(
        paragraph: CoreHwp.HwpParagraph,
        attributedString: NSAttributedString,
        fragmentFootnotes: HwpFlowFragmentFootnotes?,
        holdsFootnotes: (CoreHwp.HwpCtrlId) -> Bool
    ) {
        let inline = (paragraph.ctrlHeaderArray ?? []).enumerated().compactMap { ordinal, ctrl in
            if case let .table(table) = ctrl, table.commonCtrlProperty.propertyInfo.treatAsChar {
                return (ordinal: ordinal, table: table)
            }
            return nil
        }
        guard inline.contains(where: { HwpTableLayout.drawnCaption(of: $0.table) != nil }) else { return nil }
        tables = inline.filter {
            HwpTableLayout.grid(of: $0.table) != nil && holdsFootnotes(.table($0.table))
        }
        guard !tables.isEmpty else { return nil }
        let ordinals = Set(tables.map(\.ordinal))
        var location: Int?
        attributedString.enumerateAttribute(
            HwpAttributedStringKey.controlIndex, in: NSRange(location: 0, length: attributedString.length)
        ) { value, range, stop in
            guard let ordinal = (value as? NSNumber)?.intValue, ordinals.contains(ordinal) else { return }
            location = range.location
            stop.pointee = true
        }
        guard let location else { return nil }
        self.paragraph = paragraph
        self.location = location
        self.fragmentFootnotes = fragmentFootnotes
    }

    /// 다음 줄부터 `count`줄 가운데 첫 표가 있는 줄.
    func firstLine(in remainder: HwpFragmentRemainder, taking count: Int) -> Int? {
        let end = min(remainder.lines.count, remainder.lineIndex + count)
        return (remainder.lineIndex ..< max(remainder.lineIndex, end)).first {
            NSMaxRange(remainder.lines[$0].attributedRange) > location
        }
    }
}
