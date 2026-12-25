import Foundation

/// 편집 명령. 어느 명령이든 새 문단 바이트와 모델을 **모두 만든 뒤에** 적용하므로, 중간에
/// 오류가 나면 문서는 그대로다.
package extension HwpEditableDocument {
    /// 구간을 `text`로 바꾼다. 구간이 캐럿이면 넣기, `text`가 비면 지우기다.
    ///
    /// `text`의 줄 바꿈은 문단을 나눈다. 넣은 글자는 바꾸는 구간의 첫 글자 모양을, 캐럿이면
    /// 왼쪽 글자의 모양을 물려받는다. 캐럿인데 넣을 수 있는 글자가 하나도 없으면(BOM·제어 문자)
    /// 바뀌는 것이 없으므로 nil이다.
    ///
    /// - Parameters:
    ///   - shapeId: 물려받는 모양 대신 쓸 글자 모양. 방금 지운 글자를 되돌려 넣을 때 쓴다.
    ///   - change: 넣을 글자에 더 적용할 모양 (캐럿에서 굵게를 켠 경우 등)
    ///   - selection: 실행 취소가 되돌릴 선택. nil이면 `range`다 — 지우기 키는 지운 구간이
    ///     아니라 캐럿으로 돌아가야 하므로 따로 준다.
    mutating func replace(
        _ range: HwpEditRange, with text: String, shapeId: UInt32? = nil,
        applying change: HwpCharShapeChange? = nil,
        kind: HwpEditKind = .command, selection: HwpEditRange? = nil
    ) throws -> HwpEditOutcome? {
        let source = try editableSource()
        guard !range.isEmpty
            || !HwpParagraphContent.atoms(for: text, run: 0, textGroup: 0).isEmpty
        else {
            return nil
        }
        var shapes = shapes
        var splices: [HwpPendingSplice] = []
        var caret = range.start
        let segments = listSegments(of: range)
        guard !segments.isEmpty else {
            throw HwpEditError.invalidPosition("\(range)")
        }
        for (index, segment) in segments.enumerated() {
            try loadSection(segment.start.path.section)
            let codec = source.codec(for: shapes.sources)
            // 구역이 여럿이면 글자는 첫 구역에만 넣고, 구역끼리는 합치지 않는다.
            let result = try replacement(
                for: segment, with: index == 0 ? text : "",
                shapeId: shapeId.map(Int.init), applying: change,
                codec: codec, shapes: &shapes
            )
            if index == 0 {
                caret = result.caret
            }
            try splices.append(splice(
                listOf: segment.start.path,
                replacing: segment.start.path.indexInList ..< segment.end.path.indexInList + 1,
                with: result.contents, codec: source.codec(for: shapes.sources)
            ))
        }
        return commit(
            splices, shapes: shapes,
            selection: (old: selection ?? range, new: HwpEditRange(caret: caret)), kind: kind
        )
    }

    /// 구간의 글자 모양을 바꾼다. 문단 전체를 고르거나 문단 끝을 넘는 구간이면 문단 끝 문자의
    /// 모양도 바꾼다 — 남겨 두면 줄 높이가 옛 크기에 묶인다. 이미 그 모양이면 nil이다.
    mutating func applyCharShape(
        _ change: HwpCharShapeChange, in range: HwpEditRange
    ) throws -> HwpEditOutcome? {
        try rewriteParagraphs(in: range) { document, source, content, offsets, shapes in
            let length = content.length
            let coversAll = offsets.lowerBound <= content.leadingDefinitionWidth
                && offsets.upperBound >= length
            let continues = document.isFollowedInRange
            try content.setCharShapes(in: offsets, includesEnd: coversAll || continues) { id in
                try document.charShape(applying: change, to: id, source: source, shapes: &shapes)
            }
        }
    }

    /// 구간에 걸친 문단의 정렬을 바꾼다. 이미 그 정렬이면 nil이다.
    mutating func applyAlignment(
        _ alignment: HwpParagraphAlignment, in range: HwpEditRange
    ) throws -> HwpEditOutcome? {
        try rewriteParagraphs(in: range) { document, source, content, _, shapes in
            content.lineCache = nil
            content.paraShapeId = try document.paraShape(
                applying: alignment, to: content.paraShapeId, source: source, shapes: &shapes
            )
        }
    }
}

// MARK: - 문단 다시 쓰기

extension HwpEditableDocument {
    /// 문단 하나를 고치는 동안 필요한 읽기 전용 문맥.
    struct RewriteContext {
        let document: HwpEditableDocument
        /// 선택이 이 문단의 끝을 넘어 다음 문단까지 이어지는가
        let isFollowedInRange: Bool

        func charShape(
            applying change: HwpCharShapeChange, to id: Int,
            source: any HwpDocumentSource, shapes: inout HwpEditTransaction.Shapes
        ) throws -> Int {
            let models = document.file.docInfo.idMappings.charShapeArray
            let base = models.count - document.shapes.charShapes.count
            let known = Array(models[..<base]) + shapes.charShapes
            guard known.indices.contains(id) else {
                throw HwpEditError.unsupportedContent("char shape \(id) of \(known.count)")
            }
            let result = try source.charShape(
                applying: change, to: id, model: known[id], shapes: &shapes.sources
            )
            if result.id == known.count {
                shapes.charShapes.append(result.model)
            }
            return result.id
        }

        func paraShape(
            applying alignment: HwpParagraphAlignment, to id: Int,
            source: any HwpDocumentSource, shapes: inout HwpEditTransaction.Shapes
        ) throws -> Int {
            let models = document.file.docInfo.idMappings.paraShapeArray
            let base = models.count - document.shapes.paraShapes.count
            let known = Array(models[..<base]) + shapes.paraShapes
            guard known.indices.contains(id) else {
                throw HwpEditError.unsupportedContent("para shape \(id) of \(known.count)")
            }
            let result = try source.paraShape(
                applying: alignment, to: id, model: known[id], shapes: &shapes.sources
            )
            if result.id == known.count {
                shapes.paraShapes.append(result.model)
            }
            return result.id
        }
    }

    private typealias Rewrite = (
        RewriteContext, any HwpDocumentSource, inout HwpParagraphContent, Range<Int>,
        inout HwpEditTransaction.Shapes
    ) throws -> Void

    /// 구간에 걸친 문단을 하나씩 고친다. 문단 수와 선택은 그대로다. 모양이 하나도 바뀌지 않으면
    /// 편집이 아니므로 nil이다 — 적용하면 다시 실행할 것을 잃고 저장하지 않은 문서가 된다.
    private mutating func rewriteParagraphs(
        in range: HwpEditRange, _ body: @escaping Rewrite
    ) throws -> HwpEditOutcome? {
        let source = try editableSource()
        var shapes = shapes
        var splices: [HwpPendingSplice] = []
        var isChanged = false
        let rewrite: Rewrite = { context, source, content, offsets, shapes in
            let original = content
            try body(context, source, &content, offsets, &shapes)
            isChanged = isChanged || content.paraShapeId != original.paraShapeId
                || content.runs != original.runs || content.endRun != original.endRun
                || content.atoms != original.atoms
        }
        let segments = listSegments(of: range)
        guard !segments.isEmpty else {
            throw HwpEditError.invalidPosition("\(range)")
        }
        for segment in segments {
            try loadSection(segment.start.path.section)
            let codec = source.codec(for: shapes.sources)
            let indices = segment.start.path.indexInList ... segment.end.path.indexInList
            var contents: [HwpParagraphContent] = []
            for index in indices {
                let path = segment.start.path.sibling(at: index)
                let length = length(of: path)
                let lower = index == indices.lowerBound ? min(segment.start.offset, length) : 0
                let upper = index == indices.upperBound ? min(segment.end.offset, length) : length
                let host = try rewritingCells(
                    in: paragraphSource(at: path, codec: codec), of: paragraph(at: path),
                    offsets: lower ..< max(lower, upper), from: source, shapes: &shapes, rewrite
                )
                var content = try source.codec(for: shapes.sources).content(of: host)
                let context = RewriteContext(
                    document: self,
                    isFollowedInRange: path != range.end.path
                )
                try rewrite(context, source, &content, lower ..< max(lower, upper), &shapes)
                contents.append(content)
            }
            try splices.append(splice(
                listOf: segment.start.path,
                replacing: indices.lowerBound ..< indices.upperBound + 1,
                with: contents, codec: source.codec(for: shapes.sources)
            ))
        }
        guard isChanged else {
            return nil
        }
        return commit(splices, shapes: shapes, selection: (old: range, new: range), kind: .command)
    }

    /// 구간에 통째로 든 표의 셀 문단을 모두 고친 문단 바이트. 화면은 그런 표를 골라진 것으로
    /// 칠하므로, 셀을 빼고 고치면 명령이 성공했는데 보이는 글은 그대로다.
    private func rewritingCells(
        in host: Data, of paragraph: HwpParagraph?, offsets: Range<Int>,
        from source: any HwpDocumentSource, shapes: inout HwpEditTransaction.Shapes,
        _ rewrite: Rewrite
    ) throws -> Data {
        var host = host
        for (control, table) in paragraph?.tables(in: offsets) ?? [] {
            for (cell, value) in table.cellArray.enumerated()
                where value.header.cellProperty != nil
            {
                var codec = source.codec(for: shapes.sources)
                var list = try codec.cellParagraphs(in: host, control: control, cell: cell)
                guard list.count == value.paragraphArray.count else {
                    throw HwpEditError.unsupportedContent("cell \(cell) of table \(control)")
                }
                for (index, inner) in value.paragraphArray.enumerated() {
                    let nested = try rewritingCells(
                        in: list[index], of: inner, offsets: 0 ..< inner.editLength,
                        from: source, shapes: &shapes, rewrite
                    )
                    var content = try source.codec(for: shapes.sources).content(of: nested)
                    try rewrite(
                        RewriteContext(document: self, isFollowedInRange: true), source,
                        &content, 0 ..< content.length, &shapes
                    )
                    codec = source.codec(for: shapes.sources)
                    list[index] = try codec.markingLast(
                        index == list.count - 1, in: codec.source(of: content)
                    )
                }
                host = try codec.replacingCellParagraphs(
                    in: host, control: control, cell: cell, with: list
                )
            }
        }
        return host
    }

    /// 한 목록 안 구간을 바꾼 결과 문단들과 캐럿.
    private func replacement(
        for range: HwpEditRange, with text: String, shapeId baseShapeId: Int?,
        applying change: HwpCharShapeChange?,
        codec: any HwpParagraphSourceCodec, shapes: inout HwpEditTransaction.Shapes
    ) throws -> (contents: [HwpParagraphContent], caret: HwpEditPosition) {
        let path = range.start.path
        var content = try codec.content(of: paragraphSource(at: path, codec: codec))
        // 구역·단 정의 앞에는 글자를 둘 수 없다.
        var offset = max(range.start.offset, content.leadingDefinitionWidth)
        var shapeId = try baseShapeId ?? (range.isEmpty
            ? content.charShapeIdForInsertion(at: offset)
            : content.charShapeId(atOrAfter: offset))
        try delete(range, from: offset, in: &content, keepsStyle: !text.isEmpty, codec: codec)
        if let change, !text.isEmpty {
            shapeId = try RewriteContext(document: self, isFollowedInRange: false).charShape(
                applying: change, to: shapeId, source: editableSource(), shapes: &shapes
            )
        }

        var contents: [HwpParagraphContent] = []
        for (index, line) in Self.paragraphLines(of: text).enumerated() {
            if index > 0 {
                let parts = try content.split(
                    at: offset, tailHeader: codec.headerForSplit(from: content.header)
                )
                contents.append(parts.head)
                content = parts.tail
                // 단 정의 바로 앞에서 나누면 뒤 문단이 그 정의로 시작하고, 글자는 그 뒤에만 온다.
                offset = content.leadingDefinitionWidth
                if offset > 0 {
                    content.header = try codec.headerForColumnDefinition(from: content.header)
                }
            }
            offset += try content.insert(line, at: offset, charShapeId: shapeId)
        }
        contents.append(content)
        let last = path.sibling(at: path.indexInList + contents.count - 1)
        return (contents, HwpEditPosition(path: last, offset: offset))
    }

    /// 줄 바꿈마다 문단을 나눈다. 수직 탭과 U+2028은 문단 안 줄 나눔으로 남긴다.
    private static func paragraphLines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r" || $0 == "\u{2029}" }
            .map(String.init)
    }

    /// 구간을 지우고 뒤 문단을 이어 붙인다. `content`는 첫 문단이고 결과도 여기 담긴다.
    private func delete(
        _ range: HwpEditRange, from start: Int, in content: inout HwpParagraphContent,
        keepsStyle: Bool, codec: any HwpParagraphSourceCodec
    ) throws {
        let path = range.start.path
        let protection: HwpParagraphContent.Protection =
            path.steps.isEmpty && path.paragraph == 0 ? .sectionStart : .none
        guard range.end.path != path else {
            if range.end.offset > start {
                try content.remove(start ..< range.end.offset, protection: protection)
            }
            return
        }
        let isEmptyHead = start <= content.leadingDefinitionWidth
        try content.remove(start ..< max(start, content.length), protection: protection)
        // 가운데 문단에서 남는 것은 짝의 한쪽만 든 제어 문자뿐이다. 글자만 있으면 풀 필요가 없다.
        for index in path.indexInList + 1 ..< range.end.path.indexInList {
            let middle = path.sibling(at: index)
            guard paragraph(at: middle)?.hasControlCharacters != false else {
                continue
            }
            var removed = try codec.content(of: paragraphSource(at: middle, codec: codec))
            try removed.remove(0 ..< removed.length, protection: .none)
            if removed.length > 0 {
                content.append(removed)
            }
        }
        var tail = try codec.content(of: paragraphSource(at: range.end.path, codec: codec))
        var rest = tail.length - range.end.offset
        try tail.remove(0 ..< range.end.offset, protection: .none)
        // 단 정의가 둘 든 문단이 있으면 한글이 `.hwpx`를 열지 못하는 일이 있다. 합친 문단은 앞
        // 문단의 단을 따르므로 앞의 것만 남긴다.
        if content.atoms.contains(where: { $0.kind == .columnDefinition }) {
            rest -= try tail.removeColumnDefinitions()
        }
        // 앞이 빈 문단이면 뒤 문단의 모양을 따른다 — 빈 줄을 지웠다고 다음 문단의 정렬이
        // 바뀌면 안 된다.
        if isEmptyHead, !keepsStyle, rest > 0 {
            content.paraShapeId = tail.paraShapeId
            content.header = try codec.header(content.header, adoptingStyleOf: tail.header)
        }
        let joint = content.length + tail.length - rest
        content.append(tail)
        // 문단을 넘어 짝이 맞춰진 필드 경계를 마저 지운다.
        if joint > start {
            try content.remove(start ..< joint, protection: protection)
        }
    }

    /// 목록의 `range` 문단을 `contents`로 바꾼 본문 문단 교체를 만든다.
    ///
    /// 셀이면 표를 품은 문단을 안쪽부터 다시 쌓는다. 셀 안에서는 고친 문단부터 셀 끝까지,
    /// 밖에서는 표를 품은 문단의 줄 캐시를 지운다 (구역 나머지는 `commit`이 처리한다).
    private func splice(
        listOf path: HwpEditPath, replacing range: Range<Int>,
        with contents: [HwpParagraphContent], codec: any HwpParagraphSourceCodec
    ) throws -> HwpPendingSplice {
        var sources = try contents.map(codec.source(of:))
        var range = range
        var host = path
        while let step = host.steps.popLast() {
            let hostSource = try paragraphSource(at: host, codec: codec)
            var cell = try codec.cellParagraphs(
                in: hostSource, control: step.control, cell: step.cell
            )
            guard range.upperBound <= cell.count else {
                throw HwpEditError.invalidPosition("\(path)")
            }
            let isLast = range.upperBound == cell.count
            sources = try Self.marked(sources, endsList: isLast, codec: codec)
            cell.replaceSubrange(range, with: sources)
            for index in cell.indices.dropFirst(range.lowerBound + sources.count) {
                cell[index] = try codec.removingLineCache(from: cell[index])
            }
            sources = try [codec.removingLineCache(from: codec.replacingCellParagraphs(
                in: hostSource, control: step.control, cell: step.cell, with: cell
            ))]
            range = host.indexInList ..< host.indexInList + 1
        }
        let count = paragraphCount(inListOf: host)
        guard range.upperBound <= count else {
            throw HwpEditError.invalidPosition("\(path)")
        }
        let isLast = range.upperBound == count
        sources = try Self.marked(sources, endsList: isLast, codec: codec)
        let models = try sources.enumerated().map { index, source in
            try codec.model(of: source, isLast: isLast && index == sources.count - 1)
        }
        return HwpPendingSplice(
            section: host.section, range: range, sources: sources, models: models
        )
    }

    private static func marked(
        _ sources: [Data], endsList: Bool, codec: any HwpParagraphSourceCodec
    ) throws -> [Data] {
        try sources.enumerated().map { index, source in
            try codec.markingLast(endsList && index == sources.count - 1, in: source)
        }
    }
}

extension HwpParagraphContent {
    /// `offset`이나 그 뒤 첫 글자의 모양. 뒤에 글자가 없으면 문단 끝 문자의 모양이다.
    func charShapeId(atOrAfter offset: Int) throws -> Int {
        let first = try atomIndex(at: offset)
        let run = atoms[first...].first { $0.width > 0 }?.run ?? endRun
        return runs[run].charShapeId
    }
}

extension HwpParagraph {
    /// 글자가 아닌 제어 문자가 하나라도 있는가.
    var hasControlCharacters: Bool {
        guard let paraText else {
            return false
        }
        return paraText.charArray.contains { $0.type != .char }
    }
}
