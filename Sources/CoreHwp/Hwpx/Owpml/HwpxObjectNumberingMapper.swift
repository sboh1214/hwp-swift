/// 강등한 개체가 그림·표·수식 번호에 미치는 몫을 문서 순서로 모은다.
///
/// 한컴오피스 한글 12.30(macOS)의 규칙이다 (합성 HWPX 실측): 개체 자신을 먼저 세고, 안쪽 글의 개체와
/// 새 번호 지정을 이어 센 뒤 캡션을 센다. 묶음 개체는 하나로 세지만, 묶인 도형의 글 안에 있는 표는
/// 따로 센다.
enum HwpxObjectNumberingMapper {
    static func steps(
        in object: HwpxXMLNode, context: HwpxMappingContext
    ) -> [HwpObjectNumberingStep] {
        var collector = Collector(remainingDepth: context.unknownDepthLimit - context.depth)
        collector.collectObject(object, isGrouped: false)
        return collector.steps
    }

    /// 본문 매퍼(`HwpxParagraphMapper` 등)가 읽는 자리만 내려간다 — 자리를 벗어난 요소는 본문도 읽지 않는다.
    /// 필드 안의 글(메모)은 본문이 아니다.
    private struct Collector {
        /// 더 내려갈 수 있는 글 목록과 묶음의 깊이. 호출자가 정한 한도보다 깊은 것은 진단 트리처럼 자른다.
        var remainingDepth: Int
        var steps: [HwpObjectNumberingStep] = []

        mutating func collectObject(_ object: HwpxXMLNode, isGrouped: Bool) {
            let category = HwpxObjectCommonMapper.numberingCategory(of: object)
            if !isGrouped, category != .none {
                steps.append(.object(category))
            }
            switch object.localName {
            case "tbl":
                for row in object.paragraphChildren(named: "tr") {
                    row.paragraphChildren(named: "tc").forEach { collectList(of: $0) }
                }
            case "container":
                descend {
                    for child in object.childElements where isObject(child) {
                        $0.collectObject(child, isGrouped: true)
                    }
                }
            default:
                object.paragraphFirstChild(named: "drawText").map { collectList(of: $0) }
            }
            object.paragraphFirstChild(named: "caption").map { collectList(of: $0) }
        }

        /// `node`가 담은 글의 개체와 새 번호를 센다.
        private mutating func collectList(of node: HwpxXMLNode) {
            guard let list = node.paragraphFirstChild(named: "subList") else { return }
            descend {
                for run in list.paragraphChildren(named: "p")
                    .flatMap({ $0.paragraphChildren(named: "run") })
                {
                    for child in run.childElements {
                        let isWrapper = child.isNamed("ctrl", in: HwpxNamespace.paragraph)
                        for item in isWrapper ? child.childElements : [child] {
                            $0.collectItem(item)
                        }
                    }
                }
            }
        }

        private mutating func collectItem(_ item: HwpxXMLNode) {
            if isObject(item) {
                collectObject(item, isGrouped: false)
            } else if item.isNamed("newNum", in: HwpxNamespace.paragraph) {
                if let (kind, number) = HwpxSectionMarkMapper.newNumberFields(of: item),
                   let kind = HwpAutoNumberKind(rawValue: kind)
                {
                    steps.append(.newNumber(kind, number))
                }
            } else if ["header", "footer", "footNote", "endNote"].contains(item.localName),
                      item.isNamed(item.localName, in: HwpxNamespace.paragraph)
            {
                collectList(of: item)
            }
        }

        private mutating func descend(_ body: (inout Collector) -> Void) {
            guard remainingDepth > 0 else { return }
            remainingDepth -= 1
            body(&self)
            remainingDepth += 1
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
