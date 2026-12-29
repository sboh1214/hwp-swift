import Foundation

/// `hp:caption`을 `HwpCaption`으로 옮긴다.
///
/// ```xml
/// <hp:caption side="BOTTOM" fullSz="0" width="8504" gap="850" lastWidth="41954">
///   <hp:subList vertAlign="TOP" …><hp:p …>…</hp:p></hp:subList>
/// </hp:caption>
/// ```
///
/// 속성은 HWP5 캡션 속성(표 72)과 하나씩 짝이 맞는다: `side`는 방향, `fullSz`는 폭에 바깥
/// 여백을 포함할지, `lastWidth`는 텍스트의 최대 길이다.
enum HwpxCaptionMapper {
    static func map(_ node: HwpxXMLNode, context: HwpxMappingContext) throws -> HwpCaption {
        let subList = node.paragraphFirstChild(named: "subList")
        let paragraphs = try HwpxTableMapper.paragraphs(of: subList, context: context)
        let listProperty = listProperty(of: subList)

        let depthLimit = context.unknownDepthLimit
        var unknowns = node.unconsumedChildRecords(
            consumed: ["subList"], in: HwpxNamespace.paragraph, maxDepth: depthLimit
        )
        unknowns += node.duplicateSingletonRecords(
            of: ["subList"], in: HwpxNamespace.paragraph, maxDepth: depthLimit
        )
        if let subList {
            unknowns += subList.unconsumedChildRecords(
                consumed: ["p"], in: HwpxNamespace.paragraph, maxDepth: depthLimit
            )
        }

        return HwpCaption(
            header: HwpCaptionHeader(
                paragraphCount: Int32(paragraphs.count),
                property: listProperty.rawValue,
                propertyInfo: listProperty,
                captionProperty: property(of: node),
                unknownChildren: unknowns
            ),
            paragraphArray: paragraphs
        )
    }

    /// 셀이 옮기는 세로 정렬에 글 방향과 줄 나눔을 더한다.
    private static func listProperty(of subList: HwpxXMLNode?) -> HwpListHeaderProperty {
        var property = HwpxTableMapper.listProperty(of: subList)
        property.textDirectionRawValue = subList?.attribute("textDirection")
            .flatMap { textDirections[$0] } ?? 0
        property.textWrapRawValue = subList?.attribute("lineWrap").flatMap { lineWraps[$0] } ?? 0
        property.rawValue = property.synthesizedRawValue
        return property
    }

    /// 한글이 두 포맷의 칸을 같게 그리는 짝이다. 영문을 눕히는 세로쓰기와 세우는 세로쓰기.
    private static let textDirections = ["HORIZONTAL": 0, "VERTICAL": 1, "VERTICALALL": 2]

    /// 일반 줄 나눔, 자간을 줄여 한 줄로, 내용에 따라 폭을 늘려 한 줄로.
    private static let lineWraps = ["BREAK": 0, "SQUEEZE": 1, "KEEP": 2]

    /// 적히지 않은 속성의 기본값은 한글이 그렇게 만든 파일을 그리는 모습에서 얻었다 — 왼쪽,
    /// 폭 0, 간격 850.
    private static func property(of node: HwpxXMLNode) -> HwpCaptionProperty {
        HwpCaptionProperty(
            direction: node.attribute("side").flatMap { directions[$0] } ?? .left,
            includesMargin: node.boolAttribute("fullSz"),
            width: node.uint32Attribute("width", default: 0),
            gap: Int16(clamping: node.intAttribute("gap", default: 850)),
            maximumTextWidth: node.uint32Attribute("lastWidth", default: 0)
        )
    }

    private static let directions: [String: HwpCaptionDirection] = [
        "LEFT": .left, "RIGHT": .right, "TOP": .top, "BOTTOM": .bottom,
    ]
}
