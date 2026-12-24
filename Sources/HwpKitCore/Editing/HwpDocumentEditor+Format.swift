import CoreHwp
import Foundation

extension HwpDocumentEditor {
    /// 툴바가 갱신마다 물어도 선택 구간을 다시 훑지 않게 한다.
    struct FormatCache {
        let revision: Int
        let selection: HwpEditorSelection
        let character: HwpEditorCharacterFormat
        let alignment: HwpEditorAlignment?
    }
}

public extension HwpDocumentEditor {
    /// 선택 구간의 글자 모양. 캐럿이면 거기서 칠 글자의 모양이다.
    var characterFormat: HwpEditorCharacterFormat {
        let format = deletedText?.nextShapeId.flatMap(engine.charFormat(ofShape:))
            .map(HwpEditorCharacterFormat.init) ?? currentFormat.character
        return typingFormat.map(format.overridden) ?? format
    }

    /// 선택 구간에 걸친 문단의 정렬. 문단마다 다르면 `nil`이다.
    var alignment: HwpEditorAlignment? {
        currentFormat.alignment
    }

    /// 선택 구간의 글자 모양을 바꾼다. `nil`인 항목은 그대로 둔다.
    ///
    /// 캐럿이면 문서를 바꾸지 않고 다음에 칠 글자에 쓴다.
    @discardableResult
    func applyCharacterFormat(_ format: HwpEditorCharacterFormat) -> Bool {
        commitMarkedText()
        let format = format.clampingFontSize()
        guard let reason = readOnlyReason else {
            guard anchor != focus else {
                typingFormat = (typingFormat ?? HwpEditorCharacterFormat()).overridden(by: format)
                // 자판이 앞 글자를 이어 조합하면 새 글자가 앞 글자의 모양에 묻힌다.
                observers.forEach { $0.editorDidEndComposition(self) }
                return true
            }
            let range = editRange
            return perform { try $0.applyCharShape(format.change, in: range) }
        }
        lastError = .readOnly(reason)
        return false
    }

    /// 굵게를 켜거나 끈다. 일부만 굵으면 전부 굵게 한다.
    @discardableResult
    func toggleBold() -> Bool {
        applyCharacterFormat(.init(isBold: characterFormat.isBold != true))
    }

    /// 기울임을 켜거나 끈다.
    @discardableResult
    func toggleItalic() -> Bool {
        applyCharacterFormat(.init(isItalic: characterFormat.isItalic != true))
    }

    /// 밑줄을 켜거나 끈다.
    @discardableResult
    func toggleUnderline() -> Bool {
        applyCharacterFormat(.init(isUnderlined: characterFormat.isUnderlined != true))
    }

    /// 취소선을 켜거나 끈다.
    @discardableResult
    func toggleStrikethrough() -> Bool {
        applyCharacterFormat(.init(isStruckThrough: characterFormat.isStruckThrough != true))
    }

    /// 선택 구간에 걸친 문단의 정렬을 바꾼다.
    @discardableResult
    func setAlignment(_ alignment: HwpEditorAlignment) -> Bool {
        commitMarkedText()
        let range = editRange
        return perform { try $0.applyAlignment(alignment.paragraphAlignment, in: range) }
    }

    private var currentFormat: FormatCache {
        if let formatCache, formatCache.revision == contentRevision,
           formatCache.selection == selection
        {
            return formatCache
        }
        let range = editRange
        let cache = FormatCache(
            revision: contentRevision,
            selection: selection,
            character: engine.charFormat(in: range).map(HwpEditorCharacterFormat.init)
                ?? HwpEditorCharacterFormat(),
            alignment: engine.alignment(in: range).map(HwpEditorAlignment.init)
        )
        formatCache = cache
        return cache
    }
}
