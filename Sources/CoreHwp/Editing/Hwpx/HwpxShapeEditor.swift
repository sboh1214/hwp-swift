import Foundation

/// 모양 정의 하나의 바이트에서 바꿀 토큰만 고친다.
///
/// 모델에서 다시 만들지 않는다 — 읽기 경로가 옮기지 않는 속성과, `hh:paraPr`가 값의
/// 두 표현을 함께 싣는 `hp:switch`(여백이 서로 2배다)를 잃는다.
struct HwpxShapeEditor {
    /// `hh:charPr` 자식의 스키마 순서 (한컴 공개 모델 `CharShapeType`).
    private static let charShapeChildren = [
        "fontRef", "ratio", "spacing", "relSz", "offset", "italic", "bold", "underline",
        "strikeout", "outline", "shadow", "emboss", "engrave", "supscript", "subscript",
    ]

    private let markup: HwpxMarkup
    private let node: HwpxMarkupNode
    private let prefix: String
    private var edits = HwpxByteEdits()
    /// 빈 태그로 적힌 정의에 더할 자식. 여는 태그를 고쳐야 해서 한 번에 쓴다.
    private var firstChildren: [UInt8] = []

    private init(_ definition: ArraySlice<UInt8>, envelope: HwpxFragmentEnvelope) throws {
        markup = try HwpxMarkup(Array(definition), bindings: envelope.bindings)
        guard let root = markup.soleRoot else {
            throw HwpEditError.unsupportedContent("shape definition is not a single element")
        }
        node = root
        let tag = try HwpxOpenTag(markup.data(root.openTag))
        prefix = String(decoding: tag.prefix, as: UTF8.self)
    }

    static func applying(
        _ change: HwpCharShapeChange, to definition: ArraySlice<UInt8>,
        envelope: HwpxFragmentEnvelope
    ) throws -> [UInt8] {
        var editor = try HwpxShapeEditor(definition, envelope: envelope)
        try editor.requireUnconditional(charShapeChildren)
        // 빈 태그에 자식을 더할 때 스키마 순서가 되도록 기울임을 먼저 다룬다.
        editor.setElement("italic", isPresent: change.isItalic)
        editor.setElement("bold", isPresent: change.isBold)
        try editor.setLines(isUnderlined: change.isUnderlined, isStruck: change.isStruckThrough)
        if let size = change.baseSize {
            try editor.setAttribute("height", to: String(size), on: editor.node)
        }
        if let color = change.textColor {
            try editor.setTextColor(color)
        }
        return editor.finish()
    }

    static func applying(
        _ alignment: HwpParagraphAlignment, to definition: ArraySlice<UInt8>,
        envelope: HwpxFragmentEnvelope
    ) throws -> [UInt8] {
        var editor = try HwpxShapeEditor(definition, envelope: envelope)
        try editor.requireUnconditional(["align"])
        try editor.setAlignment(alignment)
        return editor.finish()
    }

    /// 고칠 자식이 `hp:switch` 분기에 있으면 고르지 않은 분기에 옛 값이 남는다.
    private func requireUnconditional(_ names: [String]) throws {
        let isConditional = HwpxMarkup.resolvedChildren(of: node).contains { child in
            child.isConditional && names.contains { child.node.isHead($0) }
        }
        guard !isConditional else {
            throw HwpEditError.unsupportedContent("hp:switch inside \(node.localName)")
        }
    }

    private func finish() -> [UInt8] {
        var edits = edits
        if !firstChildren.isEmpty {
            let end = node.openTag.upperBound
            let name = "\(prefix)\(node.localName)"
            edits.replace(end - 2 ..< end, with: .joining(
                [.greaterThan], firstChildren, Array("</\(name)>".utf8)
            ))
        }
        return edits.isEmpty ? markup.bytes : edits.applied(to: markup.bytes)
    }
}

private extension HwpxShapeEditor {
    func child(_ name: String) -> HwpxMarkupNode? {
        node.children.first { $0.isHead(name) }
    }

    mutating func insertChild(_ name: String, attributes: String = "", order: [String]) {
        let element = Array("<\(prefix)\(name)\(attributes)/>".utf8)
        guard !node.isSelfClosing else {
            firstChildren += element
            return
        }
        let preceding = order.prefix { $0 != name }
        let offset = node.children.last { child in preceding.contains { child.isHead($0) } }
            .map(\.range.upperBound) ?? node.openTag.upperBound
        edits.replace(offset ..< offset, with: element)
    }

    /// 요소의 유무가 곧 값인 자식 (`hh:bold`·`hh:italic`).
    mutating func setElement(_ name: String, isPresent: Bool?) {
        guard let isPresent else {
            return
        }
        let existing = node.children.filter { $0.isHead(name) }
        if isPresent, existing.isEmpty {
            insertChild(name, order: Self.charShapeChildren)
        } else if !isPresent {
            for element in existing {
                edits.replace(element.range, with: [])
            }
        }
    }

    /// 밑줄 종류 `CENTER`는 밑줄이 아니라 취소선이다 (한글이 "취소선만"을 적는 꼴). 그때 밑줄의
    /// 모양과 색은 취소선의 것이라, 이 꼴을 벗어날 때 제 요소로 옮기고 밑줄에서는 비운다.
    mutating func setLines(isUnderlined: Bool?, isStruck: Bool?) throws {
        guard let underline = child("underline"),
              try markup.attribute("type", of: underline) == "CENTER"
        else {
            try setUnderline(isUnderlined)
            try setStrikeout(isStruck)
            return
        }
        guard isUnderlined == true || isStruck == false else {
            return
        }
        let shape = try markup.attribute("shape", of: underline) ?? "SOLID"
        let color = try markup.attribute("color", of: underline) ?? "#000000"
        try setAttribute("type", to: isUnderlined == true ? "BOTTOM" : "NONE", on: underline)
        try setAttribute("shape", to: "SOLID", on: underline)
        try setAttribute("color", to: "#000000", on: underline)
        guard isStruck != false else {
            try setStrikeout(false)
            return
        }
        if let strikeout = child("strikeout") {
            try setAttribute("shape", to: shape, on: strikeout)
            try setAttribute("color", to: color, on: strikeout)
        } else {
            insertChild(
                "strikeout", attributes: " shape=\"\(shape)\" color=\"\(color)\"",
                order: Self.charShapeChildren
            )
        }
    }

    /// 켤 때 이미 다른 종류(글자 위 등)면 그대로 둔다 — 사용자가 고른 종류를 잃는다.
    mutating func setUnderline(_ isOn: Bool?) throws {
        guard let isOn else {
            return
        }
        guard let underline = child("underline") else {
            if isOn {
                insertChild(
                    "underline", attributes: " type=\"BOTTOM\" shape=\"SOLID\" color=\"#000000\"",
                    order: Self.charShapeChildren
                )
            }
            return
        }
        let type = try markup.attribute("type", of: underline) ?? "NONE"
        let isUnderlined = HwpxCharShapeMapper.underlineTypes[type].map { $0 != .none } ?? false
        if isUnderlined != isOn {
            try setAttribute("type", to: isOn ? "BOTTOM" : "NONE", on: underline)
        }
    }

    mutating func setStrikeout(_ isOn: Bool?) throws {
        guard let isOn else {
            return
        }
        guard let strikeout = child("strikeout") else {
            if isOn {
                insertChild(
                    "strikeout", attributes: " shape=\"SOLID\" color=\"#000000\"",
                    order: Self.charShapeChildren
                )
            }
            return
        }
        let isStruck = try (markup.attribute("shape", of: strikeout) ?? "NONE") != "NONE"
        if isStruck != isOn {
            try setAttribute("shape", to: isOn ? "SOLID" : "NONE", on: strikeout)
        }
    }

    mutating func setTextColor(_ color: HwpColor) throws {
        let components = [color.red, color.green, color.blue].map { component -> String in
            let value = String(min(max(component, 0), 255), radix: 16, uppercase: true)
            return value.count == 1 ? "0" + value : value
        }
        let value = "#" + components.joined()
        // 대소문자만 다른 같은 색으로 새 정의를 만들지 않는다.
        guard try markup.attribute("textColor", of: node)?.uppercased() != value else {
            return
        }
        try setAttribute("textColor", to: value, on: node)
    }

    mutating func setAlignment(_ alignment: HwpParagraphAlignment) throws {
        let value = HwpxParaShapeMapper.alignments.first { $0.value == alignment.rawValue }?.key
        guard let value else {
            throw HwpEditError.unsupportedContent("alignment \(alignment) has no OWPML name")
        }
        guard let align = child("align") else {
            insertChild(
                "align", attributes: " horizontal=\"\(value)\" vertical=\"BASELINE\"", order: []
            )
            return
        }
        let current = try markup.attribute("horizontal", of: align) ?? "JUSTIFY"
        if HwpxParaShapeMapper.alignments[current] ?? 0 != alignment.rawValue {
            try setAttribute("horizontal", to: value, on: align)
        }
    }

    mutating func setAttribute(
        _ name: String, to value: String, on element: HwpxMarkupNode
    ) throws {
        guard try markup.attribute(name, of: element) != value else {
            return
        }
        let escaped = HwpxMarkupText.escapedAttribute(value)
        if let range = HwpxMarkup.attributeRange(
            name, in: element.attributes, of: markup.bytes
        ) {
            edits.replace(range, with: escaped)
            return
        }
        let end = element.attributes.last.map { $0.value.upperBound + 1 }
            ?? element.openTag.lowerBound + 1 + "\(prefix)\(element.localName)".utf8.count
        edits.replace(
            end ..< end, with: .joining(Array(" \(name)=\"".utf8), escaped, [.quote])
        )
    }
}
