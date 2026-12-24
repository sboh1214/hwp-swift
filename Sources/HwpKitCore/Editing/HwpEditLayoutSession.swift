import CoreHwp
import Foundation

/// 편집 중인 문서 하나의 조판을 소유한다.
///
/// 처음에는 앞에서부터 모든 쪽을 조판하며 쪽마다 `HwpPaginatorCheckpoint`를 남긴다. 편집이
/// 오면 바뀐 문단 앞의 마지막 상태에서 이어 조판해 그 쪽을 먼저 내보내고, 나머지 쪽은 뒤이어
/// 채운다. 새 상태가 편집 전 같은 자리의 상태와 같아지면 거기서부터는 옛 쪽이 곧 답이므로
/// 멈춘다.
///
/// 결과는 바뀐 구역 배열을 같은 `absoluteCacheMode`로 처음부터 조판한 것과 같다. 새 요청은
/// 진행 중인 요청을 문단 사이에서 세우고 이어받으며, 앞 요청이 이미 조판한 쪽도 유효한 만큼
/// 쓴다.
package actor HwpEditLayoutSession {
    /// 문서를 처음 열 때 정한 줄 위치 해석. 편집은 줄 캐시를 지우므로 다시 정하면 뒤집힐 수
    /// 있어 끝까지 이 값을 쓴다.
    package nonisolated let absoluteCacheMode: Bool
    package nonisolated let imageStore: HwpImageStore

    let fontResolver: HwpFontResolver
    let previewText: String?
    let loadToken: UUID
    let baseShapeCounts: HwpIndex.BaseCounts
    let undefinedShapes: HwpUndefinedShapes

    // MARK: 조판 입력

    private(set) var sections: [CoreHwp.HwpSection]
    private(set) var index: HwpIndex
    private(set) var numbering: HwpParagraphNumbering
    private(set) var attributeCache = HwpTextAttributeCache(paragraphFrames: HwpParagraphFrameMemo())
    private(set) var revision = 0

    // MARK: 조판 결과

    /// 문서 처음부터 이어진 확정 쪽들.
    private(set) var front = HwpLayoutSegment()
    /// 지금 구역 배열에 대해 유효하지만 아직 `front`에 이어지지 않은 조각들. 오래된 것부터.
    private(set) var spares: [HwpLayoutSegment] = []
    /// 편집으로 답이 아니게 된 상태들. 쪽을 확정하는 데는 못 쓰지만, `front`가 멀리 있을 때 편집한
    /// 쪽을 어림잡아 먼저 보여 주는 출발점이 된다. 문단 번호는 편집마다 지금 것으로 옮긴다.
    private(set) var outdated: [HwpPaginatorCheckpoint] = []
    private var nextSerial = 0

    // MARK: 내보낸 문서

    /// 마지막으로 내보낸 쪽들.
    var displayed: [HwpLaidOutPage] = []
    var displayedOutline: [HwpOutlineItem] = []
    /// `front`가 아직 닿지 않은 자리에 먼저 보여 줄 쪽들
    private(set) var provisional: HwpLayoutSegment?

    // MARK: 실행

    private var generation = 0
    private var stopToken = HwpLayoutStopToken()
    private var isRunning = false
    private var hasPublishedInRun = false
    /// 갱신을 하나도 내지 못하고 밀려난 조판이 이어진 수
    private var unpublishedRuns = 0
    /// 아직 반영하지 않은 요청들. 앞 조판의 첫 갱신을 기다리는 동안 쌓인다.
    private var waitingRequests: [HwpRelayoutRequest] = []
    private var latestTicket = 0
    private var firstUpdateWaiters: [CheckedContinuation<Void, Never>] = []
    /// 이번 요청에서 편집한 문단을 다 놓았으면 그 쪽들
    private(set) var editedPages: ClosedRange<Int>?
    /// 취소된 Task에서 번호 표를 만들어 뒤가 잘렸을 수 있는가
    private var needsNumbering: Bool

    /// - Parameters:
    ///   - absoluteCacheMode: nil이면 `sections`의 줄 캐시로 정한다. 이미 편집한 구역을 넘길
    ///     때는 원본에서 정한 값을 줘야 한다.
    ///   - loadToken: 뷰가 같은 문서의 갱신인지 가리는 표식
    package init(
        sections: [CoreHwp.HwpSection],
        index: HwpIndex,
        fontResolver: HwpFontResolver = HwpFontResolver(),
        imageStore: HwpImageStore = HwpImageStore(),
        absoluteCacheMode: Bool? = nil,
        previewText: String? = nil,
        loadToken: UUID = UUID()
    ) {
        self.sections = sections
        self.index = index
        self.fontResolver = fontResolver
        self.imageStore = imageStore
        self.absoluteCacheMode = absoluteCacheMode
            ?? HwpAbsoluteCachePlacer.detectAbsoluteCacheMode(sections: sections)
        self.previewText = previewText
        self.loadToken = loadToken
        baseShapeCounts = index.baseCounts
        undefinedShapes = HwpUndefinedShapes(in: sections, index: index)
        numbering = .generate(sections: sections, index: index)
        needsNumbering = numbering.isTruncated && Task.isCancelled
    }

    /// 파일의 표시 대상 구역으로 만든다.
    package init(file: CoreHwp.HwpFile, fontResolver: HwpFontResolver = HwpFontResolver()) {
        let preview = file.previewText.text
        self.init(
            sections: file.displaySectionArray,
            index: HwpIndex(from: file),
            fontResolver: fontResolver,
            imageStore: HwpImageStore(from: file),
            previewText: preview.isEmpty ? nil : String(preview.prefix(500))
        )
    }

    // MARK: 요청

    /// 아직 확정되지 않은 쪽을 앞에서부터 조판한다.
    ///
    /// 첫 쪽이 나오면 바로 내보내고 그 뒤에는 `batchSize`쪽 이상씩 묶는다
    /// (`HwpDocumentActor`의 점진 로드와 같은 간격). `onUpdate`는 세션 안에서 차례대로 불린다.
    @discardableResult
    package func layoutAll(
        batchSize: Int = 24,
        onUpdate: @Sendable (HwpLayoutUpdate) -> Void
    ) async -> HwpLayoutOutcome {
        beginRun()
        repairNumbering()
        return await run(
            edited: nil, schedule: HwpPublishSchedule(batchSize: batchSize, startsSmall: false),
            onUpdate: onUpdate
        )
    }

    /// 편집을 반영한다.
    ///
    /// 첫 갱신은 처음 바뀐 문단이 놓인 쪽들이 준비되는 대로 나간다. 이어서 쪽이 차는 대로 점점
    /// 큰 묶음으로 나가고, 마지막 갱신만 `isComplete`가 true다. 새 요청에 밀리면 마지막 갱신
    /// 없이 돌아온다 — 남은 쪽은 그 요청이 끝낸다.
    ///
    /// 새 요청은 앞 조판을 곧바로 세운다. 다만 갱신을 못 낸 조판이 두 번 이어서 밀리지는 않게
    /// 앞 조판의 첫 갱신을 기다린다 — 키를 누르고 있으면 첫 갱신보다 빨리 요청이 와서, 그러지
    /// 않으면 키를 뗄 때까지 화면이 멈춘다. 기다리는 사이 더 온 요청은 하나로 합쳐 반영한다.
    ///
    /// 요청은 `revision` 순서로 와야 한다. 늦게 온 옛 요청은 구역을 되돌리지 않고, 그 요청이
    /// 바꾼 구역부터 끝까지 다시 조판하게 할 뿐이다.
    @discardableResult
    package func relayout(
        _ request: HwpRelayoutRequest,
        onUpdate: @Sendable (HwpLayoutUpdate) -> Void
    ) async -> HwpLayoutOutcome {
        latestTicket += 1
        let ticket = latestTicket
        waitingRequests.append(request)
        while isRunning, !hasPublishedInRun, unpublishedRuns > 0 {
            await withCheckedContinuation { firstUpdateWaiters.append($0) }
        }
        guard ticket == latestTicket else { return .superseded }
        beginRun()
        let requests = waitingRequests
        waitingRequests = []
        var edited: HwpLayoutCursor?
        for request in requests {
            edited = apply(request)
        }
        return await run(
            edited: edited, schedule: HwpPublishSchedule(batchSize: 24, startsSmall: true),
            onUpdate: onUpdate
        )
    }

    /// 마지막으로 내보낸 문서. 아직 내보낸 적이 없으면 빈 문서다.
    package func currentDocument() -> HwpDocument {
        displayedDocument()
    }

    /// 갱신을 내기 직전에 부른다.
    func noteFirstUpdate() {
        hasPublishedInRun = true
        resumeWaiters()
    }

    private func resumeWaiters() {
        let waiters = firstUpdateWaiters
        firstUpdateWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func beginRun() {
        unpublishedRuns = isRunning && !hasPublishedInRun ? unpublishedRuns + 1 : 0
        isRunning = true
        hasPublishedInRun = false
        stopToken.stop()
        stopToken = HwpLayoutStopToken()
        generation += 1
        provisional = nil
        editedPages = nil
    }
}

// MARK: - 요청 반영

private extension HwpEditLayoutSession {
    /// 구역·모양·번호를 새 값으로 바꾸고, 바뀐 문단에 닿은 결과를 버린다.
    ///
    /// - Returns: 첫 바뀐 문단
    func apply(_ request: HwpRelayoutRequest) -> HwpLayoutCursor? {
        guard request.revision >= revision else {
            let sections = request.changes.map(\.section)
            invalidate(from: HwpLayoutCursor(section: max(0, sections.min() ?? 0), paragraph: 0))
            return nil
        }
        let old = HwpParagraphNumbering.Source(sections: sections, index: index)
        revision = request.revision
        sections = request.sections
        var keepsPages = old.sections.count == sections.count
        if let replacement = request.index {
            index = replacement
            let sharesBase = old.index.sharesBase(with: index, counts: baseShapeCounts)
            // 글꼴 이름과 탭 정의도 모양 번호로 캐시되므로 그 표가 바뀌어도 새로 만든다.
            if !sharesBase || !old.index.isExtended(by: index) {
                attributeCache = HwpTextAttributeCache(paragraphFrames: HwpParagraphFrameMemo())
            }
            keepsPages = keepsPages && sharesBase
                && !undefinedShapes.areRedefined(from: old.index, to: index)
        }
        let new = HwpParagraphNumbering.Source(sections: sections, index: index)
        guard keepsPages else {
            numbering = .generate(sections: new.sections, index: new.index)
            needsNumbering = numbering.isTruncated && Task.isCancelled
            front = HwpLayoutSegment()
            spares = []
            outdated = []
            return nil
        }
        let edits = HwpLayoutEdit.sectionEdits(
            request.changes, from: old.sections, to: new.sections
        )
        let invalidations = edits.map {
            HwpLayoutEdit.invalidation(of: $0, from: old.sections, to: new.sections)
        }
        let oldNumbering = numbering
        numbering = oldNumbering.updated(by: edits, from: old, to: new)
        needsNumbering = numbering.isTruncated && Task.isCancelled
        for (edit, invalidation) in zip(edits, invalidations) {
            discard(invalidation)
            moveOutdated(by: edit)
        }
        if let differing = numbering.differingRange(from: oldNumbering) {
            discard(differing)
        }
        // 초기 용지와 각주 번호는 문서의 첫 구역 정의에서 온다.
        if HwpPaginator.firstSectionDef(for: old.sections)
            != HwpPaginator.firstSectionDef(for: new.sections)
        {
            retireFront()
        }
        return invalidations.first?.start
    }

    /// 취소된 Task가 만들다 만 번호 표를 다시 만들고 달라진 자리를 버린다.
    func repairNumbering() {
        guard needsNumbering else { return }
        let old = numbering
        numbering = .generate(sections: sections, index: index)
        needsNumbering = numbering.isTruncated && Task.isCancelled
        if let differing = numbering.differingRange(from: old) {
            discard(differing)
        }
    }

    /// `start`부터 끝까지의 결과를 모두 버린다.
    func invalidate(from start: HwpLayoutCursor) {
        discard(HwpLayoutInvalidation(
            start: start, end: HwpLayoutCursor(section: Int.max, paragraph: 0)
        ))
    }

    /// 모든 조각에서 `invalidation`에 닿은 몫을 덜어 낸다.
    func discard(_ invalidation: HwpLayoutInvalidation) {
        for segment in spares + [front] {
            retire(segment.checkpoints(touchedBy: invalidation))
        }
        let pieces = spares.flatMap { spare in
            [spare.leading(before: invalidation), spare.trailing(after: invalidation)]
        }
        spares = pieces.compactMap { $0 }.filter { !$0.pages.isEmpty }
        if let trailing = front.trailing(after: invalidation) {
            spares.append(trailing)
        }
        front = front.leading(before: invalidation) ?? HwpLayoutSegment()
        front.dropStaleEditPoints()
        // 짧은 조각부터 버린다. 한 문단에 글자를 칠 때마다 바로 뒤 몇 쪽짜리 조각이 하나씩 생기므로,
        // 오래된 순서로 버리면 문서 끝까지 이어지는 긴 조각이 밀려나 남은 쪽을 다 다시 조판한다.
        while spares.count > Self.maximumSpares,
              let shortest = spares.indices.min(by: {
                  spares[$0].pages.count < spares[$1].pages.count
              })
        {
            retire(spares.remove(at: shortest).checkpoints)
        }
    }

    /// 버리는 상태들을 `outdated`에 넣는다. 같은 자리의 더 오래된 상태는 밀어낸다.
    func retire(_ checkpoints: [HwpPaginatorCheckpoint]) {
        guard let first = checkpoints.first, let last = checkpoints.last else { return }
        outdated.removeAll { first.cursor <= $0.cursor && $0.cursor <= last.cursor }
        outdated.append(contentsOf: checkpoints)
    }

    func moveOutdated(by edit: HwpSectionEdit) {
        let edited = edit.first ..< edit.first + edit.oldCount
        // 고친 문단을 이미 한 번 처리한 상태는 그 문단의 옛 표·쪽 장식 기록을 들고 있다.
        outdated.removeAll { point in
            point.cursor.section == edit.section && edited.contains(point.cursor.paragraph)
                && (point.isRetry || point.cursor.paragraph != edit.first)
        }
        guard edit.delta != 0 else { return }
        for index in outdated.indices where outdated[index].cursor.section == edit.section
            && outdated[index].cursor.paragraph >= edited.upperBound
        {
            outdated[index].cursor.paragraph += edit.delta
        }
    }

    /// `front`를 이어 조판할 수 없게 됐지만 뒤쪽 상태는 스스로 완결돼 있어 조각으로 남긴다.
    func retireFront() {
        let start = HwpLayoutCursor(section: 0, paragraph: 0)
        if let trailing = front.trailing(after: .init(start: start, end: start)) {
            spares.append(trailing)
        }
        front = HwpLayoutSegment()
    }

    static let maximumSpares = 8
}

// MARK: - 실행

private extension HwpEditLayoutSession {
    func run(
        edited: HwpLayoutCursor?, schedule: HwpPublishSchedule,
        onUpdate: @Sendable (HwpLayoutUpdate) -> Void
    ) async -> HwpLayoutOutcome {
        var schedule = schedule
        let generation = generation
        defer {
            // 밀려났으면 이어받은 조판이 기다리는 요청을 깨운다.
            if generation == self.generation {
                isRunning = false
                resumeWaiters()
            }
        }
        do {
            if let edited {
                try await layOutProvisionally(edited, generation: generation, onUpdate: onUpdate)
                if editedPages != nil {
                    schedule.didPublish(pageCount: front.pageEnd)
                }
            }
            while generation == self.generation, !front.isFinished {
                try await extendFront(
                    edited: edited, generation: generation, schedule: &schedule, onUpdate: onUpdate
                )
            }
        } catch {
            return generation == self.generation ? .cancelled : .superseded
        }
        guard generation == self.generation else { return .superseded }
        // 남은 조각은 이제 쓸모가 없다 — 모든 쪽이 `front`에 있다.
        spares = []
        outdated = []
        provisional = nil
        publish(onUpdate)
        return .completed
    }

    /// 조각이 이어 붙거나 문서가 끝날 때까지 `front`를 늘린다.
    func extendFront(
        edited: HwpLayoutCursor?, generation: Int, schedule: inout HwpPublishSchedule,
        onUpdate: @Sendable (HwpLayoutUpdate) -> Void
    ) async throws {
        let stop = stopToken
        let paginator = await makePaginator(resuming: front, precedingPages: front.pages)
        while generation == self.generation, !front.isFinished {
            let advance = try await paginator.advancePage(
                stop: stop, edited: front.hasPassed(edited) ? nil : edited
            )
            guard generation == self.generation, advance.end != .stopped else { return }
            front.append(advance, pages: numbered(advance.pages))
            noteEditedPages(advance, edited: edited, in: front)
            var didConverge = false
            while converge() {
                didConverge = true
            }
            // 편집한 문단이 놓인 마지막 쪽까지 차야 첫 갱신을 낸다. 아직 보여 준 적 없는 쪽은
            // 기다리지 않는다 — 첫 조판 중에 뒤쪽 문단이 바뀐 경우다.
            let isEditReady = edited == nil || schedule.hasPublished
                || front.pageEnd > displayed.count
                || editedPages.map { $0.upperBound < front.pageEnd } ?? false
            if !front.isFinished, isEditReady, schedule.isDue(pageCount: front.pageEnd) {
                publish(onUpdate)
                schedule.didPublish(pageCount: front.pageEnd)
            }
            if didConverge {
                return
            }
        }
    }

    /// 새로 이른 상태가 어느 조각의 상태와 같으면 그 뒤를 그대로 붙인다.
    func converge() -> Bool {
        guard !front.isFinished, let point = front.resumePoint else { return false }
        for (offset, spare) in spares.enumerated().reversed() {
            guard let position = spare.position(equivalentTo: point), front.splice(
                spare, after: position,
                maximumOutlineItems: HwpOutlineCollector.maximumDocumentItems
            ) else { continue }
            spares.remove(at: offset)
            return true
        }
        return false
    }

    /// `front`가 편집한 쪽에서 멀리 떨어져 있으면, 그 쪽 바로 앞의 상태에서 먼저 이어 조판해
    /// 보여 준다. 쪽 번호가 밀릴 문서에서는 옛 번호로 보이다가 `front`가 닿으면 바뀐다.
    ///
    /// 유효한 조각이 가까이 없으면 답이 아니게 된 상태에서라도 시작한다. 구역 앞쪽을 고친 뒤 먼
    /// 뒤쪽을 고친 경우로, 그 사이가 모두 다시 조판되기를 기다리면 친 글자가 몇 초 뒤에 나온다.
    func layOutProvisionally(
        _ edited: HwpLayoutCursor, generation: Int,
        onUpdate: @Sendable (HwpLayoutUpdate) -> Void
    ) async throws {
        guard let (start, spareOffset) = provisionalStart(for: edited) else { return }
        var segment = start
        let stop = stopToken
        let paginator = await makePaginator(
            resuming: segment, precedingPages: Array(displayed.prefix(segment.pageEnd))
        )
        while !segment.isFinished, segment.pageEnd < displayed.count {
            guard generation == self.generation else { return }
            let advance = try await paginator.advancePage(stop: stop, edited: edited)
            guard generation == self.generation, advance.end != .stopped else { return }
            segment.append(advance, pages: numbered(advance.pages))
            if let spareOffset {
                spares[spareOffset] = segment
            }
            noteEditedPages(advance, edited: edited, in: segment)
            if let editedPages, editedPages.upperBound < segment.pageEnd || segment.isFinished {
                provisional = segment
                publish(onUpdate)
                return
            }
        }
    }

    /// 편집한 쪽을 먼저 조판할 출발점. `front`가 곧 닿을 자리이면 nil이다.
    ///
    /// - Returns: 이어 갈 조각과, 유효한 조각이면 `spares`에서의 자리
    func provisionalStart(
        for edited: HwpLayoutCursor
    ) -> (segment: HwpLayoutSegment, spareOffset: Int?)? {
        func isUsable(_ point: HwpPaginatorCheckpoint) -> Bool {
            point.isValid(whenChangedFrom: edited)
                && point.pageCount > front.pageEnd + Self.maximumWaitedPages
                && point.pageCount <= displayed.count
        }
        let spare = spares.indices.filter { offset in
            !spares[offset].isFinished && spares[offset].resumePoint.map(isUsable) ?? false
        }.max { spares[$0].pageEnd < spares[$1].pageEnd }
        let nearest = outdated.filter { isUsable($0) && $0.state.blocks.isEmpty }.max {
            ($0.cursor, $0.pageCount) < ($1.cursor, $1.pageCount)
        }
        if let nearest,
           spare.map({ spares[$0].pageEnd + Self.maximumWaitedPages < nearest.pageCount }) ?? true
        {
            return (HwpLayoutSegment(origin: nearest), nil)
        }
        return spare.map { (spares[$0], $0) }
    }

    /// 편집한 문단이 놓인 쪽을 적어 둔다. 그 자리의 문단이 지워져 없으면 이어진 쪽으로 본다.
    func noteEditedPages(
        _ advance: HwpPaginatorAdvance, edited: HwpLayoutCursor?, in segment: HwpLayoutSegment
    ) {
        if let found = advance.editedPages {
            editedPages = found
        } else if editedPages == nil, let edited, segment.hasPassed(edited) {
            let last = max(0, segment.pageEnd - 1)
            editedPages = last ... last
        }
    }

    /// 이만큼까지는 `front`가 곧 닿으므로 기다린다.
    static let maximumWaitedPages = 2

    func makePaginator(
        resuming segment: HwpLayoutSegment, precedingPages: [HwpLaidOutPage]
    ) async -> HwpPaginator {
        let paginator = HwpPaginator(
            sections: sections, index: index, fontResolver: fontResolver, imageStore: imageStore,
            shared: HwpPaginatorSharedInput(
                attributeCache: attributeCache, absoluteCacheMode: absoluteCacheMode,
                paragraphNumbering: numbering
            )
        )
        if let point = segment.resumePoint {
            await paginator.resume(
                from: point, pages: precedingPages.prefix(point.pageCount).map(\.page)
            )
        }
        return paginator
    }

    func numbered(_ pages: [HwpPage]) -> [HwpLaidOutPage] {
        pages.map { page in
            nextSerial += 1
            return HwpLaidOutPage(page: page, serial: nextSerial)
        }
    }
}
