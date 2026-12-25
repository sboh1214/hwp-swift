import Foundation

/// 편집 중인 HWPX 문서의 원본 바이트.
///
/// 읽기 전용이어야 할 구조를 만나도 `init`은 던지지 않는다 — 그런 문서도 보기는 되어야
/// 하므로 이유를 `readOnlyReason(for:)`로 알린다. `init`이 던지는 것은 읽기 경로도 열지
/// 못하는 파일뿐이다.
struct HwpxDocumentSource: HwpDocumentSource {
    let format = HwpDocumentFormat.hwpx

    /// 모델의 `sectionArray`와 같은 순서의 항목 이름
    let sectionNames: [String]
    let headerName: String

    private let limits: HwpReadLimits
    private let archive: HwpxArchive
    private let package: HwpxPackageWriter?
    private let header: HwpxHeaderSource?
    private let outlines: [HwpxSectionOutline]
    private let issue: HwpDocumentReadOnlyReason?
    private let envelope: HwpxFragmentEnvelope
    private let context: HwpxMappingContext
    /// 새 모양에 붙이면 안 되는 번호
    private let referencedShapes: HwpxReferencedShapeIds

    var sectionCount: Int {
        sectionNames.count
    }

    init(data: Data, limits: HwpReadLimits) throws {
        try self.init(
            data: data,
            options: HwpLoadOptions(readLimits: limits, preserveRawPayload: false)
        )
    }

    /// - Parameter options: 문단 모델을 만들 때의 옵션. 문서를 연 옵션과 같아야 편집한
    ///   문단의 원본 보존 필드도 나머지 문단과 같은 꼴이 된다.
    init(data: Data, options: HwpLoadOptions) throws {
        let limits = options.readLimits
        try limits.validate()
        self.limits = limits
        archive = try HwpxArchive(data: data, limits: limits)
        var container = try HwpxContainer(data: data, limits: limits)

        // 항목 이름은 `HwpxDocumentAssembler`와 같은 식으로 구한다 — 갈리면 화면에 보이는
        // 구역이 아닌 다른 파트를 고친다.
        let packageName = try container.packageEntryName()
        let manifest = try HwpxManifest.parse(
            container.requiredEntry(packageName), entry: packageName
        )
        let listed = Set(manifest.sectionHrefs)
        let names = manifest.sectionHrefs
            + container.sectionEntryNames.filter { !listed.contains($0) }
        guard !names.isEmpty else {
            throw HwpError.archiveEntryDoesNotExist(name: "Contents/section0.xml")
        }
        sectionNames = names
        headerName = manifest.resolvedHeaderHref

        var parts = PartReader(names: names, headerName: headerName)
        package = parts.package(data, limits: limits)
        let headerData = try container.requiredEntry(headerName)
        let catalog = Self.binDataCatalog(of: manifest)
        let (docInfo, idTables) = try HwpxHeaderMapper.map(
            headerData, binDataCatalog: catalog, options: options,
            sectionCount: names.count, entry: headerName
        )
        header = parts.header(headerData, matching: docInfo)
        outlines = parts.outlines(from: &container)
        envelope = try parts.envelope(for: outlines)
        issue = parts.issue
        var referenced = header?.referencedShapes ?? HwpxReferencedShapeIds()
        for outline in outlines {
            referenced.formUnion(outline.referencedShapes)
        }
        referencedShapes = referenced
        // 문서를 부분 복구로 열었어도 편집한 문단은 온전히 읽혀야 한다.
        var bodyOptions = options
        bodyOptions.recoverPartialContent = false
        context = HwpxMappingContext(
            idTables: idTables,
            binItemIdByManifestId: catalog.binItemIdByManifestId,
            options: bodyOptions,
            entry: names[0]
        )
    }

    /// 그림·OLE 참조 번호만 담은 목록. `HwpxBinDataMapper`와 같은 번호를 매기되 첨부
    /// 내용은 풀지 않는다.
    private static func binDataCatalog(of manifest: HwpxManifest) -> HwpxBinDataCatalog {
        var catalog = HwpxBinDataCatalog()
        for (index, item) in manifest.binDataItems.enumerated() where !item.id.isEmpty {
            guard let binItemId = UInt16(exactly: index + 1),
                  catalog.binItemIdByManifestId[item.id] == nil
            else {
                continue
            }
            catalog.binItemIdByManifestId[item.id] = binItemId
        }
        return catalog
    }

    /// 편집하면 안 되는 문서면 그 이유.
    ///
    /// - Parameter file: 같은 바이트에서 연 모델. 문단 수가 원본과 다르면 위치로 문단을
    ///   찾는 편집이 엉뚱한 문단을 고친다.
    func readOnlyReason(for file: HwpFile) throws -> HwpDocumentReadOnlyReason? {
        let isRecovered = file.sectionArray.contains { section in
            section.parseFailure != nil || section.paragraph.contains { $0.parseFailure != nil }
        }
        if isRecovered {
            return .recoveredFromDamage
        }
        if let issue {
            return issue
        }
        guard file.sectionArray.count == sectionCount else {
            return .unsupportedStructure("section count differs from the model")
        }
        for (index, section) in file.sectionArray.enumerated()
            where section.paragraph.count != outlines[index].paragraphs.count
        {
            return .unsupportedStructure("paragraph count differs in \(sectionNames[index])")
        }
        return nil
    }
}

// MARK: 읽기

extension HwpxDocumentSource {
    private func entryData(_ name: String) throws -> Data {
        var budget = HwpxByteBudget(limits: limits)
        return try archive.entryData(named: name, limits: limits, budget: &budget)
    }

    func section(at index: Int) throws -> HwpSectionSource {
        guard sectionNames.indices.contains(index) else {
            throw HwpEditError.invalidPosition("section \(index) is out of range")
        }
        let bytes = [UInt8](try entryData(sectionNames[index]))
        return try HwpxSectionOutline(bytes).source(of: bytes)
    }

    func codec(for shapes: HwpAppendedShapes) -> any HwpParagraphSourceCodec {
        paragraphCodec(for: shapes)
    }

    func paragraphCodec(for shapes: HwpAppendedShapes) -> HwpxParagraphCodec {
        var tables = context.idTables
        let charShapes = references(
            tables.charShape, family: header?.charShapes, appended: shapes.charShapes
        )
        let paraShapes = references(
            tables.paraShape, family: header?.paraShapes, appended: shapes.paraShapes
        )
        tables.charShape = charShapes.table
        tables.paraShape = paraShapes.table
        return HwpxParagraphCodec(
            envelope: envelope,
            context: HwpxMappingContext(
                idTables: tables, binItemIdByManifestId: context.binItemIdByManifestId,
                options: context.options, entry: context.entry
            ),
            charShapes: charShapes, paraShapes: paraShapes
        )
    }

    private func references(
        _ table: HwpxIdTable, family: HwpxHeaderSource.Family?, appended: [Data]
    ) -> HwpxShapeReferences {
        var references = HwpxShapeReferences(
            table: table, ids: family?.definitions.map(\.id) ?? []
        )
        for definition in appended {
            // 읽지 못하는 정의는 빈 id로 자리만 지킨다. 그 모양을 쓰려 하면 거부된다.
            references.append(id: appendedDefinition(definition)?.id ?? "")
        }
        return references
    }

    private func appendedDefinition(_ data: Data) -> HwpxHeaderSource.Definition? {
        guard let header else {
            return nil
        }
        do {
            return try HwpxHeaderSource.Definition(data, envelope: header.envelope)
        } catch {
            return nil
        }
    }
}

// MARK: 모양

extension HwpxDocumentSource {
    /// `charShapeId`·`paraShapeId`는 16비트라 이보다 많은 정의는 가리킬 수 없다.
    private static let maximumShapeCount = 65536

    func charShape(
        applying change: HwpCharShapeChange, to id: Int, model: HwpCharShape,
        shapes: inout HwpAppendedShapes
    ) throws -> (id: Int, model: HwpCharShape) {
        let header = try editableHeader()
        let definitions = try header.charShapes.definitions + shapes.charShapes.map {
            try HwpxHeaderSource.Definition($0, envelope: header.envelope)
        }
        guard definitions.indices.contains(id) else {
            throw HwpEditError.invalidPosition("char shape \(id) is out of range")
        }
        let edited = try HwpxShapeEditor.applying(
            change, to: definitions[id].bytes, envelope: header.envelope
        )
        guard !edited.elementsEqual(definitions[id].bytes) else {
            return (id, model)
        }
        return try Self.register(
            edited, among: definitions, avoiding: referencedShapes.charShapes, in: header,
            appended: &shapes.charShapes
        ) { definition in
            let nodes = try header.envelope.parse(Data(definition), entry: headerName)
            guard let node = nodes.first(where: { $0.isNamed("charPr", in: HwpxNamespace.head) })
            else {
                throw HwpEditError.unsupportedContent("char shape definition is not hh:charPr")
            }
            let model = HwpxCharShapeMapper.mapCharShape(node, tables: context.idTables)
            guard change.isSatisfied(by: model) else {
                throw HwpEditError.unsupportedContent("char shape change did not take effect")
            }
            return model
        }
    }

    func paraShape(
        applying alignment: HwpParagraphAlignment, to id: Int, model: HwpParaShape,
        shapes: inout HwpAppendedShapes
    ) throws -> (id: Int, model: HwpParaShape) {
        // 정렬을 적지 않은 정의도 양쪽 정렬이다 — 같은 뜻의 정의를 또 만들지 않는다.
        guard model.property1 >> 2 & 0b111 != alignment.rawValue else {
            return (id, model)
        }
        let header = try editableHeader()
        let definitions = try header.paraShapes.definitions + shapes.paraShapes.map {
            try HwpxHeaderSource.Definition($0, envelope: header.envelope)
        }
        guard definitions.indices.contains(id) else {
            throw HwpEditError.invalidPosition("para shape \(id) is out of range")
        }
        let edited = try HwpxShapeEditor.applying(
            alignment, to: definitions[id].bytes, envelope: header.envelope
        )
        guard !edited.elementsEqual(definitions[id].bytes) else {
            return (id, model)
        }
        return try Self.register(
            edited, among: definitions, avoiding: referencedShapes.paraShapes, in: header,
            appended: &shapes.paraShapes
        ) { definition in
            let nodes = try header.envelope.parse(Data(definition), entry: headerName)
            guard let node = nodes.first(where: { $0.isNamed("paraPr", in: HwpxNamespace.head) })
            else {
                throw HwpEditError.unsupportedContent("para shape definition is not hh:paraPr")
            }
            var diagnostics: [HwpUnknownRecord] = []
            let model = HwpxParaShapeMapper.mapParaShape(
                node, tables: context.idTables, diagnostics: &diagnostics
            )
            guard model.property1 >> 2 & 0b111 == alignment.rawValue else {
                throw HwpEditError.unsupportedContent("alignment change did not take effect")
            }
            return model
        }
    }

    private func editableHeader() throws -> HwpxHeaderSource {
        guard let header else {
            throw HwpEditError.readOnly(
                issue ?? .unsupportedStructure("header cannot be rewritten")
            )
        }
        return header
    }

    /// 같은 정의가 있으면 그 번호를, 없으면 새 id를 붙여 `appended`에 더한 번호를 준다.
    private static func register<Model>(
        _ edited: [UInt8], among definitions: [HwpxHeaderSource.Definition],
        avoiding referenced: Set<UInt32>, in header: HwpxHeaderSource, appended: inout [Data],
        model: (ArraySlice<UInt8>) throws -> Model
    ) throws -> (id: Int, model: Model) {
        var candidate = try HwpxHeaderSource.Definition(
            Data(edited), envelope: header.envelope
        )
        for (index, definition) in definitions.enumerated()
            where definition.isSameDefinition(as: candidate)
            // 같은 id가 앞에 또 있으면 그 번호로는 이 정의를 가리킬 수 없다.
            && definitions.firstIndex(where: { $0.id == definition.id }) == index
        {
            return try (index, model(definition.bytes))
        }
        guard definitions.count < maximumShapeCount else {
            throw HwpEditError.outputLimitExceeded("\(definitions.count) shape definitions")
        }
        let identifier = try unusedIdentifier(
            among: definitions, avoiding: referenced
        )
        guard let range = candidate.idRange else {
            throw HwpEditError.unsupportedContent("shape definition without id")
        }
        var edits = HwpxByteEdits()
        edits.replace(range, with: Array(identifier.utf8))
        candidate.bytes = edits.applied(to: edited)[...]
        let result = try model(candidate.bytes)
        appended.append(Data(candidate.bytes))
        return (definitions.count, result)
    }

    /// 가장 큰 숫자 id 다음의, 아무도 가리키지 않는 수. `0xFFFFFFFF`는 "참조 없음"으로
    /// 쓰이므로 닿기 전에 멈춘다.
    private static func unusedIdentifier(
        among definitions: [HwpxHeaderSource.Definition], avoiding referenced: Set<UInt32>
    ) throws -> String {
        let defined = definitions.compactMap { UInt32($0.id) }
        var next = defined.max().map { $0 == .max ? $0 : $0 + 1 } ?? 1
        while next < UInt32.max, referenced.contains(next) {
            next += 1
        }
        guard next == UInt32.max else {
            return String(next)
        }
        let taken = referenced.union(defined)
        guard let free = (0 ... UInt32(maximumShapeCount)).first(where: { !taken.contains($0) })
        else {
            throw HwpEditError.outputLimitExceeded("no free shape id")
        }
        return String(free)
    }
}

private extension HwpCharShapeChange {
    /// 읽기 경로로 다시 읽은 모양에 바꾼 값이 실제로 나타나는가.
    func isSatisfied(by model: HwpCharShape) -> Bool {
        let property = model.property
        func holds<Value: Equatable>(_ requested: Value?, _ actual: Value) -> Bool {
            requested == nil || requested == actual
        }
        return holds(isBold, property.isBold)
            && holds(isItalic, property.isItalic)
            && holds(isUnderlined, property.underlineType == .under || property.underlineType == .above)
            && holds(
                isStruckThrough, property.strikethrough != 0 || property.underlineType == .center
            )
            && holds(baseSize, model.baseSize)
            && holds(textColor, model.faceColor)
    }
}

// MARK: 저장

extension HwpxDocumentSource {
    /// 저장할 때도 언제나 다시 쓰기를 거친다. 바꾼 것이 없으면 입력과 같은 바이트가 나온다.
    ///
    /// `settings.xml`의 캐럿 자리와 `Preview/`의 미리보기는 옛 내용 그대로 남는다.
    func fileData(sections: [Int: HwpSectionSource], shapes: HwpAppendedShapes) throws -> Data {
        guard let package else {
            throw HwpEditError.readOnly(
                issue ?? .unsupportedStructure("archive cannot be rewritten")
            )
        }
        var changes: [String: Data] = [:]
        for (index, section) in sections {
            guard sectionNames.indices.contains(index) else {
                throw HwpEditError.invalidPosition("section \(index) is out of range")
            }
            let name = sectionNames[index]
            let content = section.data
            // 되돌린 구역까지 다시 압축하면 바뀐 것이 없는데 파일이 달라진다.
            if try content != entryData(name) {
                changes[name] = content
            }
        }
        if let issue, !changes.isEmpty || !shapes.isEmpty {
            throw HwpEditError.readOnly(issue)
        }
        for (index, section) in sections {
            if let content = changes[sectionNames[index]] {
                try verify(section, content: content, name: sectionNames[index])
            }
        }
        if !shapes.isEmpty {
            changes[headerName] = try headerData(appending: shapes)
        }
        for (name, content) in changes where content.count > limits.maxDecompressedStreamBytes {
            throw HwpEditError.outputLimitExceeded("\(name): \(content.count) bytes")
        }
        return try package.data(replacing: changes)
    }

    /// 쓴 구역이 넘겨받은 문단 그대로 다시 나뉘고 구역 정의로 시작하는지 확인한다.
    private func verify(_ section: HwpSectionSource, content: Data, name: String) throws {
        let outline = try HwpxSectionOutline([UInt8](content))
        guard outline.paragraphs.count == section.paragraphs.count,
              let first = section.paragraphs.first
        else {
            throw HwpEditError.integrityViolation("\(name) lost a paragraph boundary")
        }
        // 구역 정의 없는 구역은 앞 구역의 종이와 여백으로 조판되고, 읽기 경로도 거부한다.
        let markup = try HwpxMarkup([UInt8](first), bindings: envelope.bindings)
        let hasDefinition = markup.content.contains { piece in
            guard case let .element(paragraph) = piece else {
                return false
            }
            return HwpxRunChild.controlSlots(of: paragraph).contains { $0.node.isParagraph("secPr") }
        }
        guard hasDefinition else {
            throw HwpEditError.integrityViolation("\(name) does not start with a section definition")
        }
    }

    private func headerData(appending shapes: HwpAppendedShapes) throws -> Data {
        let header = try editableHeader()
        let content = try header.data(appending: shapes)
        let written = try HwpxHeaderSource(content)
        guard written.charShapes.definitions.count
            == header.charShapes.definitions.count + shapes.charShapes.count,
            written.paraShapes.definitions.count
            == header.paraShapes.definitions.count + shapes.paraShapes.count
        else {
            throw HwpEditError.integrityViolation("\(headerName) lost a shape definition")
        }
        return content
    }
}
