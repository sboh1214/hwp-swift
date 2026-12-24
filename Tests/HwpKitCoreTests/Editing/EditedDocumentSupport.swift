@testable import CoreHwp
import Foundation
@testable import HwpKitCore

/// 편집기가 넘기는 것과 같은 꼴의 바뀐 모델을 만든다 — 글자를 더하거나 지우고, 그 문단부터
/// 구역 끝까지 줄 캐시를 비운다.
struct EditedDocument {
    var sections: [CoreHwp.HwpSection]
    var index: HwpIndex
    let imageStore: HwpImageStore
    let previewText: String?

    init(file: CoreHwp.HwpFile) {
        sections = file.displaySectionArray
        index = HwpIndex(from: file)
        imageStore = HwpImageStore(from: file)
        previewText = nil
    }

    /// 합성 구역으로 만든 문서.
    init(sections: [CoreHwp.HwpSection], index: HwpIndex = HwpIndex(from: CoreHwp.HwpFile())) {
        self.sections = sections
        self.index = index
        imageStore = HwpImageStore()
        previewText = nil
    }

    static func fixture(_ id: String) throws -> EditedDocument {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("CoreHwpTests/Fixtures/\(id)/document.hwp")
        return EditedDocument(file: try CoreHwp.HwpFile(fromPath: url.path))
    }

    /// 문단 끝 문자 앞에 글자를 넣는다.
    mutating func append(
        _ text: String, section: Int, paragraph: Int
    ) -> HwpRelayoutRequest.Change {
        var edited = sections[section].paragraph[paragraph]
        var characters = edited.paraText?.charArray ?? [HwpChar(type: .char, value: 13)]
        let end = characters.last?.value == 13 ? characters.count - 1 : characters.count
        characters.insert(
            contentsOf: text.utf16.map { HwpChar(type: .char, value: $0) }, at: end
        )
        edited.setCharacters(characters)
        sections[section].paragraph[paragraph] = edited
        clearLineCaches(section: section, from: paragraph)
        return .init(section: section, firstParagraph: paragraph, oldCount: 1, newCount: 1)
    }

    /// 제어 문자만 남기고 글자를 모두 지운다.
    mutating func removeText(section: Int, paragraph: Int) -> HwpRelayoutRequest.Change {
        var edited = sections[section].paragraph[paragraph]
        edited.setCharacters((edited.paraText?.charArray ?? []).filter {
            $0.type != .char || $0.value == 13
        })
        sections[section].paragraph[paragraph] = edited
        clearLineCaches(section: section, from: paragraph)
        return .init(section: section, firstParagraph: paragraph, oldCount: 1, newCount: 1)
    }

    /// `paragraph` 뒤에 같은 모양의 문단들을 넣는다.
    mutating func insert(
        _ texts: [String], section: Int, after paragraph: Int
    ) throws -> HwpRelayoutRequest.Change {
        let source = sections[section].paragraph[paragraph]
        let inserted = texts.map { text in
            var copy = source
            copy.ctrlHeaderArray = nil
            copy.memoParagraphArray = nil
            copy.memoParagraphGroups = nil
            copy.paraRangeTagArray = nil
            copy.setCharacters(text.utf16.map { HwpChar(type: .char, value: $0) }
                + [HwpChar(type: .char, value: 13)])
            copy.setColumnType(0)
            return copy
        }
        sections[section].paragraph.insert(contentsOf: inserted, at: paragraph + 1)
        clearLineCaches(section: section, from: paragraph + 1)
        return .init(
            section: section, firstParagraph: paragraph + 1, oldCount: 0, newCount: texts.count
        )
    }

    mutating func remove(section: Int, paragraphs: Range<Int>) -> HwpRelayoutRequest.Change {
        sections[section].paragraph.removeSubrange(paragraphs)
        clearLineCaches(section: section, from: paragraphs.lowerBound)
        return .init(
            section: section, firstParagraph: paragraphs.lowerBound,
            oldCount: paragraphs.count, newCount: 0
        )
    }

    mutating func clearLineCaches(section: Int, from first: Int) {
        for index in sections[section].paragraph.indices where index >= first {
            sections[section].paragraph[index].paraLineSeg.paraLineSegInternalArray = []
        }
    }

    /// 글자 모양 하나를 바꾸거나 더한 표로 바꾼다. nil이면 지운다.
    mutating func setCharShape(_ shape: CoreHwp.HwpCharShape?, id: UInt32) {
        var charShapes = index.charShapes
        charShapes[id] = shape
        replaceIndex(charShapes: charShapes)
    }

    /// 모든 탭 정의를 `location` 하나에 서는 것으로 바꾼다.
    mutating func setTabStops(at location: UInt32) {
        var tabDef = CoreHwp.HwpTabDef(property: 0)
        tabDef.tabInfoArray = [CoreHwp.HwpTabInfo(
            rawPayload: Data(), location: location, type: 0, fillType: 0, reserved: 0
        )]
        replaceIndex(tabDefs: index.tabDefs.mapValues { _ in tabDef })
    }

    /// 준 표만 바꾼다.
    mutating func replaceIndex(
        charShapes: [UInt32: CoreHwp.HwpCharShape]? = nil,
        paraShapes: [UInt32: CoreHwp.HwpParaShape]? = nil,
        tabDefs: [UInt32: CoreHwp.HwpTabDef]? = nil
    ) {
        index = HwpIndex(
            charShapes: charShapes ?? index.charShapes, paraShapes: paraShapes ?? index.paraShapes,
            borderFills: index.borderFills, tabDefs: tabDefs ?? index.tabDefs,
            styles: index.styles, bullets: index.bullets,
            numberings: index.numberings, binData: index.binData,
            faceNamesKorean: index.faceNamesKorean, faceNamesEnglish: index.faceNamesEnglish,
            faceNamesChinese: index.faceNamesChinese, faceNamesJapanese: index.faceNamesJapanese,
            faceNamesEtc: index.faceNamesEtc, faceNamesSymbol: index.faceNamesSymbol,
            faceNamesUser: index.faceNamesUser,
            isCompatibilityDocument: index.isCompatibilityDocument,
            compatibleDocumentTarget: index.compatibleDocumentTarget
        )
    }

    /// 문단 전체에 글자 모양 하나를 준다.
    mutating func apply(
        charShape id: UInt32, section: Int, paragraph: Int
    ) -> HwpRelayoutRequest.Change {
        sections[section].paragraph[paragraph].paraCharShape.startingIndex = [0]
        sections[section].paragraph[paragraph].paraCharShape.shapeId = [id]
        clearLineCaches(section: section, from: paragraph)
        return .init(section: section, firstParagraph: paragraph, oldCount: 1, newCount: 1)
    }

    /// 같은 모드로 처음부터 조판한 쪽들.
    func pagesFromScratch(absoluteCacheMode: Bool) async throws -> ScratchLayout {
        let paginator = HwpPaginator(
            sections: sections, index: index, fontResolver: .testDeterministic,
            imageStore: imageStore,
            shared: HwpPaginatorSharedInput(absoluteCacheMode: absoluteCacheMode)
        )
        var pages: [HwpPage] = []
        while let page = try await paginator.page(at: pages.count) {
            pages.append(page)
        }
        return await ScratchLayout(
            pages: pages, outline: paginator.outline(),
            unsupported: paginator.unsupportedElements()
        )
    }
}

struct ScratchLayout {
    let pages: [HwpPage]
    let outline: [HwpOutlineItem]
    let unsupported: [HwpUnsupportedElement]
}

extension CoreHwp.HwpParagraph {
    mutating func setCharacters(_ characters: [CoreHwp.HwpChar]) {
        var text = paraText ?? CoreHwp.HwpParaText(rawPayload: Data(), charArray: [])
        text.charArray = characters
        paraText = text
    }

    /// 머리의 단·쪽 나누기 비트를 바꾼다.
    mutating func setColumnType(_ columnType: UInt8) {
        rebuildHeader(paraShapeId: paraHeader.paraShapeId, columnType: columnType)
    }

    mutating func setParaShape(_ id: UInt16) {
        rebuildHeader(paraShapeId: id, columnType: paraHeader.columnType)
    }

    mutating func setParagraphId(_ id: UInt32) {
        rebuildHeader(
            paraShapeId: paraHeader.paraShapeId, columnType: paraHeader.columnType, paraId: id
        )
    }

    /// 저장 프로퍼티가 `let`이라 HWPX 합성 init으로 다시 만든다.
    private mutating func rebuildHeader(
        paraShapeId: UInt16, columnType: UInt8, paraId: UInt32? = nil
    ) {
        let old = paraHeader
        paraHeader = CoreHwp.HwpParaHeader(
            hwpxCharCount: old.charCount, controlMask: old.controlMask,
            paraShapeId: paraShapeId, paraStyleId: old.paraStyleId, columnType: columnType,
            charShapeInfoCount: old.charShapeInfoCount, alignInfoCount: old.alignInfoCount,
            paraId: paraId ?? old.paraId, isLastInList: old.isLastInList
        )
    }
}
