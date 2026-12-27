import Foundation

/// 해석하지 않은 `.hwp` 레코드에서 개체의 번호를 센다 — 묶음 개체 안의 도형과, 읽지 못해 날것으로 남긴 개체다.
///
/// 세는 순서는 HWPX의 `HwpxObjectNumberingMapper`와 같다. 묶음은 하나로 세고 묶인 도형은 세지 않으며, 표는 셀을 다
/// 센 뒤에 캡션을 센다.
package extension HwpShapeComponent {
    /// 묶인 도형의 글을 문서 순서로 훑는다. 묶음이 아니면 훑을 것이 없다.
    ///
    /// `visit`은 레코드마다, 번호에 미치는 몫마다 불린다 — 받는 쪽이 걸음을 센다. false를 돌려주면 멈추고 false다.
    func visitGroupedObjects(_ visit: (HwpObjectNumberingStep?) -> Bool) -> Bool {
        for child in unknownChildren {
            guard visit(nil), child.tagId != HwpSectionTag.shapeComponent.rawValue || child.visitShape(visit)
            else { return false }
        }
        return true
    }
}

package extension HwpCommonCtrlPropertyInfo {
    /// 개체를 셀 때 쓰는 번호 종류. 한글은 아래 두 비트만 읽는다 — 셋째 비트가 켜진 저장본도 센다.
    var countedCategory: HwpCommonCtrlNumberingCategory {
        HwpCommonCtrlNumberingCategory(rawValue: numberingCategoryRawValue & 0b11) ?? .none
    }
}

extension HwpCtrlHeader {
    /// 읽지 못한 개체. 번호에 미치는 몫을 여기서 세어 둔다 — 뷰어는 원본 payload를 버린다.
    static func uninterpretedObject(_ record: HwpRecord) throws -> HwpCtrlHeader {
        var header = try load(record)
        let raw = HwpUnknownRecord(
            tagId: record.tagId, level: record.level, payload: record.payload, children: header.unknownChildren
        )
        _ = raw.visitControl { step in
            if let step {
                header.numberingSteps.append(step)
            }
            return true
        }
        return header
    }
}

/// 재귀의 깊이는 레코드 트리의 한도(`maxNestingDepth`)로 묶여 있다.
private extension HwpUnknownRecord {
    typealias Visit = (HwpObjectNumberingStep?) -> Bool

    /// 개체 요소 하나 — 글상자의 문단과, 더 묶인 요소.
    func visitShape(_ visit: Visit) -> Bool {
        for child in children {
            guard visit(nil), child.visitContent(visit) else { return false }
        }
        return true
    }

    private func visitContent(_ visit: Visit) -> Bool {
        tagId == HwpSectionTag.shapeComponent.rawValue ? visitShape(visit) : visitParagraph(visit)
    }

    /// 문단의 컨트롤들. 문단이 아니면 세지 않는다.
    private func visitParagraph(_ visit: Visit) -> Bool {
        guard tagId == HwpSectionTag.paraHeader.rawValue else { return true }
        for child in children {
            guard visit(nil), child.tagId != HwpSectionTag.ctrlHeader.rawValue || child.visitControl(visit)
            else { return false }
        }
        return true
    }

    func visitControl(_ visit: Visit) -> Bool {
        guard let ctrlId = word(at: 0) else { return true }
        if HwpCommonCtrlId(rawValue: ctrlId) != nil {
            if let category = objectCategory, category != .none {
                guard visit(.object(category)) else { return false }
            }
            return visitObjectContents(visit)
        }
        switch HwpOtherCtrlId(rawValue: ctrlId) {
        case .newNumber:
            return newNumber.map(visit) ?? true
        case .header, .footer, .footnote, .endnote:
            for child in children {
                guard visit(nil), child.visitParagraph(visit) else { return false }
            }
            return true
        default:
            return true
        }
    }

    /// 표의 셀이나 도형의 글을 먼저, 그 앞에 저장된 캡션을 나중에 센다.
    private func visitObjectContents(_ visit: Visit) -> Bool {
        func isBody(_ record: HwpUnknownRecord) -> Bool {
            record.tagId == HwpSectionTag.table.rawValue || record.tagId == HwpSectionTag.shapeComponent.rawValue
        }
        var isInBody = false
        for child in children {
            guard visit(nil) else { return false }
            isInBody = isInBody || isBody(child)
            guard !isInBody || child.visitContent(visit) else { return false }
        }
        for child in children {
            guard !isBody(child) else { break }
            guard visit(nil), child.visitParagraph(visit) else { return false }
        }
        return true
    }

    /// 개체 공통 속성(표 70)의 번호 종류. 속성이 잘렸으면 nil.
    private var objectCategory: HwpCommonCtrlNumberingCategory? {
        do {
            return try HwpCommonCtrlPropertyInfo.load(payload.readLittleEndianUInt32(at: 4)).countedCategory
        } catch {
            return nil
        }
    }

    /// 새 번호 지정(표 144). 잘렸거나 모르는 종류면 nil.
    private var newNumber: HwpObjectNumberingStep? {
        do {
            let property = try payload.readLittleEndianUInt32(at: 4)
            let number = try payload.readLittleEndianUInt16(at: 8)
            return HwpAutoNumberKind(rawValue: property & 0xF).map { .newNumber($0, number) }
        } catch {
            return nil
        }
    }

    private func word(at offset: Int) -> UInt32? {
        do {
            return try payload.readLittleEndianUInt32(at: offset)
        } catch {
            return nil
        }
    }
}
