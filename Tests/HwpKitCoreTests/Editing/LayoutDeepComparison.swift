import CoreGraphics
import CoreText
import Foundation
@testable import HwpKitCore

/// 두 조판 결과를 끝까지 견준다.
///
/// `HwpPage`·`AnyHwpBlock`·`HwpLaidOutParagraph`의 `==`는 글자 속성과 paint list를 보지 않으므로
/// "다시 조판한 결과가 처음부터 조판한 결과와 같다"를 증명하지 못한다. 여기서는 저장 프로퍼티를
/// `Mirror`로 모두 훑고 조판 문자열은 속성 구간까지 견준다 — 새 필드가 생겨도 자동으로 본다.
enum LayoutDeepComparison {
    /// 처음으로 갈리는 자리의 설명. 같으면 nil.
    static func difference(_ pages: [HwpPage], _ others: [HwpPage]) -> String? {
        guard pages.count == others.count else {
            return "page count \(pages.count) != \(others.count)"
        }
        for (index, pair) in zip(pages, others).enumerated() where !areCopies(pair.0, pair.1) {
            if let found = difference(pair.0, pair.1, path: "page[\(index)]") {
                return found
            }
        }
        return nil
    }

    /// 저장소까지 나눠 쓰는 같은 쪽의 사본인가 — 훑지 않아도 같다.
    static func areCopies(_ page: HwpPage, _ other: HwpPage) -> Bool {
        func sharesBuffer<Element>(_ array: [Element], _ otherArray: [Element]) -> Bool {
            array.withUnsafeBufferPointer { buffer in
                otherArray.withUnsafeBufferPointer { otherBuffer in
                    !buffer.isEmpty && buffer.count == otherBuffer.count
                        && buffer.baseAddress == otherBuffer.baseAddress
                }
            }
        }
        return page.pageNumber == other.pageNumber
            && sharesBuffer(page.blocks, other.blocks)
            && sharesBuffer(page.paintList.commands, other.paintList.commands)
    }

    static func difference(_ value: Any, _ other: Any, path: String) -> String? {
        if let text = value as? NSAttributedString {
            guard let otherText = other as? NSAttributedString else { return "\(path): type" }
            return textDifference(text, otherText, path: path)
        }
        // 누를 때 재어 담는 값이라 조판 결과가 아니다. 글과 프레임은 따로 견준다.
        guard !(value is HwpTextOverflow) else { return nil }
        let mirror = Mirror(reflecting: value)
        let otherMirror = Mirror(reflecting: other)
        guard mirror.subjectType == otherMirror.subjectType else { return "\(path): type" }
        if mirror.displayStyle == .dictionary || mirror.displayStyle == .set {
            return unorderedDifference(value, other, path: path)
        }
        guard !mirror.children.isEmpty || !otherMirror.children.isEmpty else {
            return leafDifference(value, other, path: path)
        }
        guard mirror.children.count == otherMirror.children.count else {
            return "\(path): \(mirror.children.count) != \(otherMirror.children.count) children"
        }
        for (offset, pair) in zip(mirror.children, otherMirror.children).enumerated() {
            guard pair.0.label == pair.1.label else { return "\(path): case" }
            let name = pair.0.label ?? "[\(offset)]"
            if let found = difference(pair.0.value, pair.1.value, path: "\(path).\(name)") {
                return found
            }
        }
        return nil
    }

    /// 순서가 없는 모음. 값이 `Hashable`이 아니면 원소를 글로 적은 순서로 맞춰 견준다.
    private static func unorderedDifference(
        _ value: Any, _ other: Any, path: String
    ) -> String? {
        if let hashable = value as? AnyHashable, let otherHashable = other as? AnyHashable {
            return hashable == otherHashable ? nil : "\(path): \(value) != \(other)"
        }
        func sorted(_ collection: Any) -> [Any] {
            Mirror(reflecting: collection).children.map(\.value)
                .sorted { String(describing: $0) < String(describing: $1) }
        }
        return difference(sorted(value), sorted(other), path: path)
    }

    private static func leafDifference(_ value: Any, _ other: Any, path: String) -> String? {
        if let hashable = value as? AnyHashable, let otherHashable = other as? AnyHashable {
            return hashable == otherHashable ? nil : "\(path): \(value) != \(other)"
        }
        return areEqualReferences(value, other) ? nil : "\(path): \(value) != \(other)"
    }

    /// CoreFoundation 값과 `NSObject`. run delegate는 만들 때마다 다른 객체라 종류만 본다 —
    /// 그 폭과 높이는 줄 프레임과 paint list에 드러난다.
    private static func areEqualReferences(_ value: Any, _ other: Any) -> Bool {
        let reference = value as CFTypeRef
        let otherReference = other as CFTypeRef
        guard CFGetTypeID(reference) == CFGetTypeID(otherReference) else { return false }
        if CFGetTypeID(reference) == CTRunDelegateGetTypeID() {
            return true
        }
        return CFEqual(reference, otherReference)
            || String(describing: value) == String(describing: other)
    }

    private static func textDifference(
        _ text: NSAttributedString, _ other: NSAttributedString, path: String
    ) -> String? {
        guard (text.string as NSString).isEqual(to: other.string) else {
            return "\(path): \"\(text.string.prefix(60))\" != \"\(other.string.prefix(60))\""
        }
        var location = 0
        while location < text.length {
            var range = NSRange()
            var otherRange = NSRange()
            let attributes = text.attributes(at: location, effectiveRange: &range)
            let otherAttributes = other.attributes(at: location, effectiveRange: &otherRange)
            guard Set(attributes.keys) == Set(otherAttributes.keys) else {
                return "\(path)@\(location): attribute keys"
            }
            for (key, value) in attributes {
                guard let otherValue = otherAttributes[key],
                      areEqualReferences(value, otherValue)
                else { return "\(path)@\(location): \(key.rawValue)" }
            }
            location = min(NSMaxRange(range), NSMaxRange(otherRange))
        }
        return nil
    }
}
