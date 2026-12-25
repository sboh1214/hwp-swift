/// 강등한 개체가 그림·표·수식 번호에 미치는 몫을 문서 순서로 모은다.
///
/// 한컴오피스 한글 12.30(macOS)의 규칙이다 (합성 HWPX 실측): 개체 자신을 먼저 세고, 안쪽 글의 개체와
/// 새 번호 지정을 이어 센 뒤 캡션을 센다. 묶음 개체는 하나로 세지만, 묶인 도형의 글 안에 있는 표는
/// 따로 센다.
enum HwpxObjectNumberingMapper {
    static func steps(in object: HwpxXMLNode) -> [HwpObjectNumberingStep] {
        var steps: [HwpObjectNumberingStep] = []
        collectObject(object, isGrouped: false, into: &steps)
        return steps
    }

    /// 재귀 깊이는 XML 파서의 요소 깊이 한도가 묶는다.
    private static func collectObject(
        _ object: HwpxXMLNode, isGrouped: Bool, into steps: inout [HwpObjectNumberingStep]
    ) {
        let category = HwpxObjectCommonMapper.numberingCategory(of: object)
        if !isGrouped, category != .none {
            steps.append(.object(category))
        }
        switch object.localName {
        case "tbl":
            for cell in object.paragraphChildren(named: "tr")
                .flatMap({ $0.paragraphChildren(named: "tc") })
            {
                collectList(of: cell, into: &steps)
            }
        case "container":
            for child in object.childElements where isObject(child) {
                collectObject(child, isGrouped: true, into: &steps)
            }
        default:
            if let text = object.paragraphFirstChild(named: "drawText") {
                collectList(of: text, into: &steps)
            }
        }
        if let caption = object.paragraphFirstChild(named: "caption") {
            collectList(of: caption, into: &steps)
        }
    }

    /// `node`가 담은 글의 개체와 새 번호를 센다. 본문 매퍼(`HwpxParagraphMapper` 등)가 읽는 자리만
    /// 내려간다 — 자리를 벗어난 요소는 본문도 읽지 않는다. 필드 안의 글(메모)은 본문이 아니다.
    private static func collectList(
        of node: HwpxXMLNode, into steps: inout [HwpObjectNumberingStep]
    ) {
        let runs = node.paragraphFirstChild(named: "subList")?.paragraphChildren(named: "p")
            .flatMap { $0.paragraphChildren(named: "run") } ?? []
        for child in runs.flatMap(\.childElements) {
            if child.isNamed("ctrl", in: HwpxNamespace.paragraph) {
                child.childElements.forEach { collectItem($0, into: &steps) }
            } else {
                collectItem(child, into: &steps)
            }
        }
    }

    private static func collectItem(
        _ item: HwpxXMLNode, into steps: inout [HwpObjectNumberingStep]
    ) {
        if isObject(item) {
            collectObject(item, isGrouped: false, into: &steps)
        } else if item.isNamed("newNum", in: HwpxNamespace.paragraph) {
            if let (kind, number) = HwpxSectionMarkMapper.newNumberFields(of: item),
               let kind = HwpAutoNumberKind(rawValue: kind)
            {
                steps.append(.newNumber(kind, number))
            }
        } else if ["header", "footer", "footNote", "endNote"].contains(item.localName),
                  item.isNamed(item.localName, in: HwpxNamespace.paragraph)
        {
            collectList(of: item, into: &steps)
        }
    }

    private static func isObject(_ node: HwpxXMLNode) -> Bool {
        guard node.namespaceURI.isEmpty || node.namespaceURI == HwpxNamespace.paragraph else {
            return false
        }
        return ["tbl", "pic", "ole"].contains(node.localName)
            || HwpxControlMapper.objectFourCCs[node.localName] != nil
    }
}
