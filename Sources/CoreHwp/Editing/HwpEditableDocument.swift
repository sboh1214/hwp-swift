import Foundation

/// 열어서 고치고 같은 포맷으로 저장하는 문서 하나.
///
/// 문단마다 **원본 바이트와 모델을 함께** 들고 있다. 편집은 해당 문단의 바이트를 다시 만들고
/// 모델은 그 바이트를 파서로 다시 읽어 얻는다 — 그래서 화면에 그리는 모델이 저장한 파일을
/// 다시 연 결과와 같다. 모델에서 파일을 새로 만드는 경로는 없다: 파서가 해석하지 않는 내용이
/// 사라지기 때문이다.
///
/// 값 타입이라 복사가 곧 스냅숏이다. 조합 중인 글자(IME)와 백그라운드 저장이 이 성질을 쓴다.
package struct HwpEditableDocument: Sendable {
    /// 한 구역의 편집 상태.
    struct SectionState: Sendable {
        let prefix: Data
        let suffix: Data
        /// 최상위 문단의 원본 바이트. `file.sectionArray[s].paragraph`와 개수·순서가 같다.
        var paragraphs: [Data]
        /// 이 인덱스부터 줄 캐시가 무효다. 모델에서는 이미 지웠고 바이트에서는 저장할 때
        /// 지운다 — 글자 하나를 칠 때마다 구역 끝까지 바이트를 다시 만들지 않기 위해서다.
        var cacheLimit: Int
        /// 0이면 연 그대로다. 실행 취소로 돌아오면 다시 0이 되어 원본을 복사해 저장한다.
        var revision: Int
    }

    /// 지금 내용의 문서 모델.
    package internal(set) var file: HwpFile
    /// 읽기 전용인 이유. 편집할 수 있으면 nil.
    package let readOnlyReason: HwpDocumentReadOnlyReason?
    package let format: HwpDocumentFormat
    /// 부분 복구 없이도 열리는 문서인가. 저장한 결과도 그래야 한다.
    let opensStrictly: Bool
    /// 지금 내용의 번호. 실행 취소로 같은 내용에 돌아오면 번호도 돌아온다.
    package internal(set) var state = 0

    /// 원본 컨테이너. 원본을 나눌 수 없는 문서만 nil이다.
    let source: (any HwpDocumentSource)?
    var sections: [SectionState?]
    var shapes = HwpEditTransaction.Shapes()
    var undoStack: [HwpEditTransaction] = []
    var redoStack: [HwpEditTransaction] = []
    var nextState = 1
    /// 다음 입력을 앞 단계에 합쳐도 되는가. 저장이나 캐럿 이동이 끊는다.
    var canCoalesce = false

    init(
        file: HwpFile, format: HwpDocumentFormat, source: (any HwpDocumentSource)?,
        readOnlyReason: HwpDocumentReadOnlyReason?, opensStrictly: Bool = true
    ) {
        self.file = file
        self.opensStrictly = opensStrictly
        self.format = format
        self.source = source
        self.readOnlyReason = readOnlyReason
        sections = Array(repeating: nil, count: file.sectionArray.count)
    }

    package var canUndo: Bool {
        !undoStack.isEmpty
    }

    package var canRedo: Bool {
        !redoStack.isEmpty
    }

    /// 다음 입력이 새 실행 취소 단계를 열게 한다.
    package mutating func endCoalescing() {
        canCoalesce = false
    }

    // MARK: 원본 접근

    func editableSource() throws -> any HwpDocumentSource {
        if let readOnlyReason {
            throw HwpEditError.readOnly(readOnlyReason)
        }
        return try availableSource()
    }

    private func availableSource() throws -> any HwpDocumentSource {
        guard let source else {
            throw HwpEditError.readOnly(readOnlyReason ?? .unsupportedStructure("원본 없음"))
        }
        return source
    }

    /// 구역의 원본을 처음 쓸 때 나눈다. 열 때 전부 나누지 않아 열기가 느려지지 않는다.
    mutating func loadSection(_ index: Int) throws {
        guard sections.indices.contains(index) else {
            throw HwpEditError.invalidPosition("section \(index) of \(sections.count)")
        }
        guard sections[index] == nil else {
            return
        }
        let section = try editableSource().section(at: index)
        let count = file.sectionArray[index].paragraph.count
        guard section.paragraphs.count == count else {
            throw HwpEditError.unsupportedContent(
                "section \(index) has \(section.paragraphs.count) source paragraphs, \(count) parsed"
            )
        }
        sections[index] = SectionState(
            prefix: section.prefix, suffix: section.suffix, paragraphs: section.paragraphs,
            cacheLimit: count, revision: 0
        )
    }

    /// 문단 하나의 원본 바이트. 셀 안이면 표를 품은 문단에서 꺼낸다.
    func paragraphSource(
        at path: HwpEditPath, codec: any HwpParagraphSourceCodec
    ) throws -> Data {
        guard sections.indices.contains(path.section),
              let paragraphs = sections[path.section]?.paragraphs,
              paragraphs.indices.contains(path.paragraph)
        else {
            throw HwpEditError.invalidPosition("\(path)")
        }
        var source = paragraphs[path.paragraph]
        for step in path.steps {
            let list = try codec.cellParagraphs(in: source, control: step.control, cell: step.cell)
            guard list.indices.contains(step.paragraph) else {
                throw HwpEditError.invalidPosition("\(path)")
            }
            source = list[step.paragraph]
        }
        return source
    }

    // MARK: 적용·취소

    /// 준비가 끝난 편집을 적용한다. 여기서부터는 실패하지 않으므로 문서가 반만 바뀌는 일이 없다.
    ///
    /// 교체는 구역마다 하나씩이다 — 기록이 모두 편집 전 상태를 기준으로 하므로, 한 구역에
    /// 둘을 넣으면 뒤의 것이 인덱스와 줄 캐시 경계를 잘못 덮어쓴다. `listSegments`가 이를 지킨다.
    mutating func commit(
        _ splices: [HwpPendingSplice], shapes newShapes: HwpEditTransaction.Shapes,
        selection: (old: HwpEditRange, new: HwpEditRange), kind: HwpEditKind
    ) -> HwpEditOutcome {
        let transaction = HwpEditTransaction(
            splices: splices.map(recorded),
            oldShapes: shapes, newShapes: newShapes,
            oldSelection: selection.old, newSelection: selection.new,
            kind: kind, oldState: state, newState: nextState
        )
        nextState += 1
        let outcome = apply(transaction)
        redoStack.removeAll()
        if canCoalesce, let merged = undoStack.last?.merged(with: transaction) {
            undoStack[undoStack.count - 1] = merged
        } else {
            undoStack.append(transaction)
        }
        canCoalesce = true
        return outcome
    }

    private func recorded(_ pending: HwpPendingSplice) -> HwpEditTransaction.Splice {
        let models = file.sectionArray[pending.section].paragraph
        let section = sections[pending.section]
        let limit = section?.cacheLimit ?? models.count
        let isFirstClear = pending.range.lowerBound < limit
        return HwpEditTransaction.Splice(
            section: pending.section,
            index: pending.range.lowerBound,
            oldSources: section.map { Array($0.paragraphs[pending.range]) } ?? [],
            newSources: pending.sources,
            oldModels: Array(models[pending.range]),
            newModels: pending.models,
            clearedTail: isFirstClear && pending.range.upperBound < limit
                ? Array(models[pending.range.upperBound ..< limit]) : [],
            oldCacheLimit: limit,
            newCacheLimit: min(limit, pending.range.lowerBound),
            oldRevision: section?.revision ?? 0,
            newRevision: nextState
        )
    }

    private mutating func apply(_ transaction: HwpEditTransaction) -> HwpEditOutcome {
        for splice in transaction.splices {
            let old = splice.index ..< splice.index + splice.oldSources.count
            let tail = splice.index + splice.newSources.count
            sections[splice.section]?.paragraphs.replaceSubrange(old, with: splice.newSources)
            sections[splice.section]?.cacheLimit = splice.newCacheLimit
            sections[splice.section]?.revision = splice.newRevision
            file.sectionArray[splice.section].paragraph.replaceSubrange(old, with: splice.newModels)
            for index in tail ..< tail + splice.clearedTail.count {
                file.sectionArray[splice.section].paragraph[index].removeLineCache()
            }
        }
        let changesShapes = setShapes(transaction.newShapes)
        state = transaction.newState
        return HwpEditOutcome(
            changes: transaction.splices.map {
                HwpParagraphChange(
                    section: $0.section, firstParagraph: $0.index,
                    oldCount: $0.oldSources.count, newCount: $0.newSources.count
                )
            },
            changesShapes: changesShapes,
            selection: transaction.newSelection
        )
    }

    private mutating func revert(_ transaction: HwpEditTransaction) -> HwpEditOutcome {
        for splice in transaction.splices.reversed() {
            let new = splice.index ..< splice.index + splice.newSources.count
            let tail = splice.index + splice.oldSources.count
            sections[splice.section]?.paragraphs.replaceSubrange(new, with: splice.oldSources)
            sections[splice.section]?.cacheLimit = splice.oldCacheLimit
            sections[splice.section]?.revision = splice.oldRevision
            file.sectionArray[splice.section].paragraph.replaceSubrange(new, with: splice.oldModels)
            file.sectionArray[splice.section].paragraph.replaceSubrange(
                tail ..< tail + splice.clearedTail.count, with: splice.clearedTail
            )
        }
        let changesShapes = setShapes(transaction.oldShapes)
        state = transaction.oldState
        return HwpEditOutcome(
            changes: transaction.splices.map {
                HwpParagraphChange(
                    section: $0.section, firstParagraph: $0.index,
                    oldCount: $0.newSources.count, newCount: $0.oldSources.count
                )
            },
            changesShapes: changesShapes,
            selection: transaction.oldSelection
        )
    }

    /// 더한 모양을 통째로 갈아 끼운다. 번호는 원본 개수에 이어지므로 원본 구간은 그대로다.
    private mutating func setShapes(_ newShapes: HwpEditTransaction.Shapes) -> Bool {
        guard newShapes != shapes else {
            return false
        }
        file.docInfo.idMappings.charShapeArray.removeLast(shapes.charShapes.count)
        file.docInfo.idMappings.charShapeArray += newShapes.charShapes
        file.docInfo.idMappings.paraShapeArray.removeLast(shapes.paraShapes.count)
        file.docInfo.idMappings.paraShapeArray += newShapes.paraShapes
        shapes = newShapes
        return true
    }

    /// 마지막 편집을 되돌린다. 되돌릴 것이 없으면 nil.
    package mutating func undo() -> HwpEditOutcome? {
        guard let transaction = undoStack.popLast() else {
            return nil
        }
        redoStack.append(transaction)
        canCoalesce = false
        return revert(transaction)
    }

    /// 되돌린 편집을 다시 적용한다. 다시 할 것이 없으면 nil.
    package mutating func redo() -> HwpEditOutcome? {
        guard let transaction = redoStack.popLast() else {
            return nil
        }
        undoStack.append(transaction)
        canCoalesce = false
        return apply(transaction)
    }

    // MARK: 저장

    /// 지금 내용을 원본과 같은 포맷의 파일 바이트로 만든다.
    ///
    /// 바뀐 구역과 모양 표만 다시 쓰고 나머지는 원본 바이트를 옮긴다. 읽기 전용 문서도 내용이
    /// 그대로이므로 사본을 만들 수 있다.
    package func fileData() throws -> Data {
        let source = try availableSource()
        let codec = source.codec(for: shapes.sources)
        var changed: [Int: HwpSectionSource] = [:]
        for (index, section) in sections.enumerated() {
            guard let section, section.revision != 0 else {
                continue
            }
            var paragraphs = section.paragraphs
            for paragraph in paragraphs.indices.dropFirst(section.cacheLimit) {
                paragraphs[paragraph] = try codec.removingLineCache(from: paragraphs[paragraph])
            }
            changed[index] = HwpSectionSource(
                prefix: section.prefix, paragraphs: paragraphs, suffix: section.suffix
            )
        }
        return try source.fileData(sections: changed, shapes: shapes.sources)
    }
}

/// 적용할 준비가 끝난 문단 교체.
struct HwpPendingSplice: Sendable {
    var section: Int
    var range: Range<Int>
    var sources: [Data]
    var models: [HwpParagraph]
}

extension HwpParagraph {
    /// 자기 줄 캐시를 지운다. 캐시 레코드가 없는 파일을 읽은 결과와 같다.
    mutating func removeLineCache() {
        guard !paraLineSeg.paraLineSegInternalArray.isEmpty || paraHeader.alignInfoCount != 0 else {
            return
        }
        paraLineSeg.paraLineSegInternalArray = []
        paraLineSeg.rawPayload = Data()
        paraHeader.alignInfoCount = 0
    }
}
