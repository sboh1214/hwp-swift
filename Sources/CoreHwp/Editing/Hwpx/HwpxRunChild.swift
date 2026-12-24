import Foundation

/// `hp:run`·`hp:ctrl` 자식 하나가 편집 표현에서 차지하는 자리.
///
/// `HwpxControlMapper.classify`와 같은 분류여야 한다 — 여기서 센 자리가 모델의 WCHAR
/// 스트림과 어긋나면 편집이 엉뚱한 바이트를 고친다. 코덱은 문단마다 모델과 대조하므로
/// 매퍼에만 요소가 늘면 손상이 아니라 거부로 드러난다.
struct HwpxRunChild {
    var kind: HwpParagraphContent.Atom.Kind
    /// HWP5 제어 문자 코드
    var code: UInt32

    /// 매퍼가 앵커를 만들지 않는 요소면 nil이다.
    init?(_ node: HwpxMarkupNode) {
        guard node.namespaceURI == HwpxNamespace.paragraph else {
            return nil
        }
        switch node.localName {
        case "secPr":
            self.init(kind: .sectionDefinition, code: 2)
        case "colPr":
            self.init(kind: .columnDefinition, code: 2)
        case "fieldBegin":
            self.init(kind: .fieldBegin, code: 3)
        case "fieldEnd":
            self.init(kind: .fieldEnd, code: 4)
        case "header", "footer":
            self.init(kind: .object, code: 16)
        case "footNote", "endNote":
            self.init(kind: .object, code: 17)
        case "autoNum":
            self.init(kind: .object, code: 18)
        case "tbl", "pic", "ole":
            self.init(kind: .object, code: 11)
        default:
            let name = node.localName
            if let mark = HwpxSectionMarkMapper.marks[name] {
                self.init(kind: .object, code: UInt32(mark.code))
            } else if let attachment = HwpxControlMapper.sectionAttachments[name] {
                self.init(kind: .object, code: UInt32(attachment.code))
            } else if name == "pageNum" {
                self.init(kind: .object, code: 21)
            } else if HwpxControlMapper.objectFourCCs[name] != nil {
                self.init(kind: .object, code: 11)
            } else {
                return nil
            }
        }
    }

    private init(kind: HwpParagraphContent.Atom.Kind, code: UInt32) {
        self.kind = kind
        self.code = code
    }

    /// `ctrlHeaderArray` 슬롯 하나와 그 요소.
    struct ControlSlot {
        var node: HwpxMarkupNode
        /// `hp:switch`의 고른 분기에서 왔는가. 다른 분기에도 같은 개체가 있어 한쪽만
        /// 고치면 두 표현이 갈린다.
        var isConditional: Bool
    }

    /// 문단의 컨트롤 슬롯을 `ctrlHeaderArray`와 같은 순서로 낸다. 편집할 수 없는 문단에도
    /// 쓴다 — 셀만 고칠 때 품은 문단의 다른 내용은 바이트째 남기 때문이다.
    ///
    /// 모르는 요소를 만나면 거기서 멈춘다. 매퍼가 그 요소에 슬롯을 준다면 뒤의 번호가 모두
    /// 밀려, 고르지 않은 표를 고치게 된다.
    static func controlSlots(of paragraph: HwpxMarkupNode) -> [ControlSlot] {
        var slots: [ControlSlot] = []
        for run in HwpxMarkup.resolvedChildren(of: paragraph) where run.node.isParagraph("run") {
            for child in HwpxMarkup.resolvedChildren(of: run.node)
                where !child.node.isParagraph("t")
            {
                let isWrapped = child.node.isParagraph("ctrl")
                let targets = isWrapped ? HwpxMarkup.resolvedChildren(of: child.node) : [child]
                for target in targets {
                    guard let classified = HwpxRunChild(target.node) else {
                        return slots
                    }
                    guard classified.kind != .fieldEnd else {
                        continue
                    }
                    slots.append(ControlSlot(
                        node: target.node,
                        isConditional: run.isConditional || child.isConditional
                            || target.isConditional
                    ))
                }
            }
        }
        return slots
    }
}
