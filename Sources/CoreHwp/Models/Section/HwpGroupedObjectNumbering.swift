import Foundation

/// 묶음 개체의 번호. 묶인 도형은 해석하지 않은 레코드로 남으므로 그 글상자에 든 표와 새 번호를 레코드에서 센다.
///
/// 세는 순서는 HWPX의 `HwpxObjectNumberingMapper`와 같다. 묶음은 하나로 세고 묶인 도형은 세지 않으며, 표는 셀을 다
/// 센 뒤에 캡션을 센다.
package extension HwpShapeComponent {
    /// 묶인 도형의 글이 그림·표·수식 번호에 미치는 몫 (문서 순서). 묶음이 아니면 비어 있다.
    var groupedNumberingSteps: [HwpObjectNumberingStep] {
        var steps: [HwpObjectNumberingStep] = []
        for child in unknownChildren where child.tagId == HwpSectionTag.shapeComponent.rawValue {
            child.collectShape(into: &steps)
        }
        return steps
    }
}

package extension HwpCommonCtrlPropertyInfo {
    /// 개체를 셀 때 쓰는 번호 종류. 한글은 아래 두 비트만 읽는다 — 셋째 비트가 켜진 저장본도 센다.
    var countedCategory: HwpCommonCtrlNumberingCategory {
        HwpCommonCtrlNumberingCategory(rawValue: numberingCategoryRawValue & 0b11) ?? .none
    }
}

/// 재귀의 깊이는 레코드 트리의 한도(`maxNestingDepth`)로 묶여 있다.
private extension HwpUnknownRecord {
    /// 개체 요소 하나 — 글상자의 문단과, 더 묶인 요소.
    func collectShape(into steps: inout [HwpObjectNumberingStep]) {
        for child in children {
            if child.tagId == HwpSectionTag.shapeComponent.rawValue {
                child.collectShape(into: &steps)
            } else {
                child.collectParagraph(into: &steps)
            }
        }
    }

    /// 문단의 컨트롤들. 문단이 아니면 세지 않는다.
    func collectParagraph(into steps: inout [HwpObjectNumberingStep]) {
        guard tagId == HwpSectionTag.paraHeader.rawValue else { return }
        for child in children where child.tagId == HwpSectionTag.ctrlHeader.rawValue {
            child.collectControl(into: &steps)
        }
    }

    func collectControl(into steps: inout [HwpObjectNumberingStep]) {
        do {
            let ctrlId = try payload.readLittleEndianUInt32(at: 0)
            if HwpCommonCtrlId(rawValue: ctrlId) != nil {
                let property = try HwpCommonCtrlPropertyInfo.load(payload.readLittleEndianUInt32(at: 4))
                if property.countedCategory != .none {
                    steps.append(.object(property.countedCategory))
                }
                collectObjectContents(into: &steps)
                return
            }
            switch HwpOtherCtrlId(rawValue: ctrlId) {
            case .newNumber:
                let property = try payload.readLittleEndianUInt32(at: 4)
                if let kind = HwpAutoNumberKind(rawValue: property & 0xF) {
                    steps.append(.newNumber(kind, try payload.readLittleEndianUInt16(at: 8)))
                }
            case .header, .footer, .footnote, .endnote:
                children.forEach { $0.collectParagraph(into: &steps) }
            default:
                break
            }
        } catch {
            // 잘린 컨트롤은 본문에서도 개체로 읽지 않는다.
        }
    }

    /// 표의 셀이나 도형의 글을 먼저, 그 앞에 저장된 캡션을 나중에 센다.
    private func collectObjectContents(into steps: inout [HwpObjectNumberingStep]) {
        let body = children.firstIndex {
            $0.tagId == HwpSectionTag.table.rawValue || $0.tagId == HwpSectionTag.shapeComponent.rawValue
        } ?? children.endIndex
        for child in children[body...] {
            if child.tagId == HwpSectionTag.shapeComponent.rawValue {
                child.collectShape(into: &steps)
            } else {
                child.collectParagraph(into: &steps)
            }
        }
        children[..<body].forEach { $0.collectParagraph(into: &steps) }
    }
}
