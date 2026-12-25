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
        for child in object.childElements where !isCaption(child) {
            if isObject(child) {
                collectObject(child, isGrouped: true, into: &steps)
            } else if isContainer(child) {
                collect(in: child, into: &steps)
            }
        }
        for caption in object.childElements where isCaption(caption) {
            collect(in: caption, into: &steps)
        }
    }

    private static func collect(
        in node: HwpxXMLNode, into steps: inout [HwpObjectNumberingStep]
    ) {
        for child in node.childElements {
            if isObject(child) {
                collectObject(child, isGrouped: false, into: &steps)
            } else if child.isNamed("newNum", in: HwpxNamespace.paragraph) {
                if let (kind, number) = HwpxSectionMarkMapper.newNumberFields(of: child),
                   let kind = HwpAutoNumberKind(rawValue: kind)
                {
                    steps.append(.newNumber(kind, number))
                }
            } else if isContainer(child) {
                collect(in: child, into: &steps)
            }
        }
    }

    /// 본문의 글로 이어지는 요소인가. 낯선 요소와 그 안에 든 것은 본문 매퍼도 읽지 않는다. 필드 안의 글(메모)은
    /// 본문이 아니다.
    private static func isContainer(_ node: HwpxXMLNode) -> Bool {
        containers.contains(node.localName)
            && node.isNamed(node.localName, in: HwpxNamespace.paragraph)
    }

    private static let containers: Set<String> = [
        "drawText", "subList", "p", "run", "ctrl", "tr", "tc",
        "header", "footer", "footNote", "endNote",
    ]

    private static func isCaption(_ node: HwpxXMLNode) -> Bool {
        node.isNamed("caption", in: HwpxNamespace.paragraph)
    }

    private static func isObject(_ node: HwpxXMLNode) -> Bool {
        guard node.namespaceURI.isEmpty || node.namespaceURI == HwpxNamespace.paragraph else {
            return false
        }
        return ["tbl", "pic", "ole"].contains(node.localName)
            || HwpxControlMapper.objectFourCCs[node.localName] != nil
    }
}
