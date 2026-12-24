import CoreGraphics
import CoreHwp
import Foundation

/// 편집기가 보는 조판 결과. 편집을 조판에 넘기고, 화면의 자리와 문서의 자리를 오간다.
///
/// 편집은 조판을 기다리지 않는다. 그래서 화면의 쪽은 문서보다 몇 걸음 뒤처져 있을 수 있고,
/// 긴 문서에서는 앞쪽만 새것이고 뒤쪽은 옛것인 때가 있다. 쪽마다 어느 내용에서 조판됐는지
/// 기억해 두었다가, 그때의 자리를 그 뒤의 편집만큼 옮겨 지금 자리로 바꾼다.
@MainActor
final class HwpEditorLayoutModel {
    /// 같은 내용에서 조판한 쪽들을 읽는 조회기.
    private struct Frame {
        let locator: HwpEditorTextLocator
        let revision: Int
    }

    /// 조판에 아직 넘기지 않은 편집.
    private struct Pending {
        var changes: [HwpParagraphChange] = []
        var changesShapes = false
    }

    private struct Run {
        /// 세션에서 도는 조판. 끊을 때는 이것만 끊는다 — 이미 나온 갱신을 버리면 어느 쪽이
        /// 바뀌었는지 놓친다.
        let layout: Task<Void, Never>
        /// 갱신을 끝까지 받는 일.
        let delivery: Task<Void, Never>
        /// 편집한 쪽이 화면에 나왔다. 그 전에 끊으면 빠르게 치는 동안 화면이 멈춘다.
        var hasShownEdit = false
        var isSuperseded = false
    }

    private(set) var document: HwpDocument
    /// 내용이 바뀐 쪽을 알린다.
    var onUpdate: ((IndexSet) -> Void)?

    private let session: HwpEditLayoutSession
    private let fontResolver: HwpFontResolver
    private var file: CoreHwp.HwpFile
    private var index: HwpIndex
    private var revision = 0
    private var pending: Pending?
    private var run: Run?

    /// 화면에 남아 있는 쪽들이 온 내용의 번호 → 그 조회기. 번호마다 마지막 것만 둔다.
    private var frames: [Int: Frame] = [:]
    private var pageRevisions: [Int?] = []
    private var provisionalPages = IndexSet()
    /// 내용 번호마다 바로 앞 내용에서 바뀐 문단. 화면에 남은 가장 오래된 쪽까지만 둔다.
    private var history: [(revision: Int, changes: [HwpParagraphChange])] = []

    init(file: CoreHwp.HwpFile, fontResolver: HwpFontResolver) {
        self.file = file
        self.fontResolver = fontResolver
        index = HwpIndex(from: file)
        session = HwpEditLayoutSession(file: file, fontResolver: fontResolver)
        document = .empty
    }

    deinit {
        run?.layout.cancel()
    }

    // MARK: 조판 요청

    func start() {
        begin(nil)
    }

    func update(file: CoreHwp.HwpFile, changes: [HwpParagraphChange], changesShapes: Bool) {
        self.file = file
        revision += 1
        history.append((revision, changes))
        var next = pending ?? Pending()
        next.changes += changes
        next.changesShapes = next.changesShapes || changesShapes
        pending = next
        guard let run else {
            beginPending()
            return
        }
        self.run?.isSuperseded = true
        if run.hasShownEdit {
            run.layout.cancel()
        }
    }

    private func beginPending() {
        guard let pending else {
            return
        }
        self.pending = nil
        if pending.changesShapes {
            index = HwpIndex(from: file)
        }
        begin(HwpRelayoutRequest(
            revision: revision, sections: file.displaySectionArray,
            index: pending.changesShapes ? index : nil,
            changes: pending.changes.map {
                HwpRelayoutRequest.Change(
                    section: $0.section, firstParagraph: $0.firstParagraph,
                    oldCount: $0.oldCount, newCount: $0.newCount
                )
            }
        ))
    }

    /// 요청을 하나씩 돌린다. 겹쳐 부르면 액터에 들어가는 순서를 보장할 수 없다.
    private func begin(_ request: HwpRelayoutRequest?) {
        let (updates, continuation) = AsyncStream.makeStream(of: HwpLayoutUpdate.self)
        let session = session
        let layout = Task.detached(priority: .userInitiated) {
            if let request {
                await session.relayout(request) { continuation.yield($0) }
            } else {
                await session.layoutAll { continuation.yield($0) }
            }
            continuation.finish()
        }
        let sections = file.displaySectionArray
        let index = index
        let delivery = Task { [weak self] in
            for await update in updates {
                self?.receive(update, sections: sections, index: index)
                // 갱신마다 쪽을 다시 그린다. 밀린 갱신을 이어서 그리면 그동안 친 글자를 못 받는다.
                await Task.yield()
            }
            self?.runDidEnd()
        }
        run = Run(layout: layout, delivery: delivery)
    }

    private func receive(
        _ update: HwpLayoutUpdate, sections: [CoreHwp.HwpSection], index: HwpIndex
    ) {
        let geometry = HwpSelectionGeometry(document: update.document)
        let locator = HwpEditorTextLocator(
            geometry: geometry, sections: sections, index: index, fontResolver: fontResolver,
            numbering: update.numbering, pages: update.settledPages
        )
        document = update.document
        provisionalPages = update.provisionalPages
        frames[update.revision] = Frame(locator: locator, revision: update.revision)
        pageRevisions = update.pages.indices.map { page in
            if update.settledPages.contains(page) {
                return update.revision
            }
            // 옛 쪽이 다른 자리로 밀려 온 것이면 어느 내용인지 알 수 없다. 확정될 때까지 비워 둔다.
            return update.changedPages.contains(page) || page >= pageRevisions.count
                ? nil : pageRevisions[page]
        }
        let shown = Set(pageRevisions.compactMap { $0 })
        frames = frames.filter { shown.contains($0.key) || $0.key == update.revision }
        let oldest = frames.keys.min() ?? update.revision
        history.removeAll { $0.revision <= oldest }
        run?.hasShownEdit = true
        if run?.isSuperseded == true {
            run?.layout.cancel()
        }
        onUpdate?(update.changedPages)
    }

    private func runDidEnd() {
        run = nil
        beginPending()
    }

    /// 그 쪽이 지금 내용으로 조판된 것인가.
    func isCurrent(page: Int) -> Bool {
        pageRevisions.indices.contains(page) && pageRevisions[page] == revision
    }

    /// 그 쪽이 지금 내용으로 조판됐고, 앞쪽이 확정돼도 밀리지 않는가.
    func isFinal(page: Int) -> Bool {
        isCurrent(page: page) && !provisionalPages.contains(page)
    }

    /// 모든 쪽이 지금 내용으로 조판됐는가.
    var isComplete: Bool {
        run == nil && pending == nil
    }

    /// 넘긴 편집이 모두 화면에 나올 때까지 기다린다.
    func waitUntilComplete() async {
        while let run {
            await run.delivery.value
        }
    }

    // MARK: 자리 옮기기

    /// `revision` 내용의 자리를 지금 내용의 자리로 옮긴다.
    private func current(_ position: HwpEditPosition, from revision: Int) -> HwpEditPosition {
        history.reduce(position) { position, step in
            step.revision > revision
                ? step.changes.reduce(position) { $0.moved(by: $1) } : position
        }
    }

    /// 지금 내용의 자리를 `revision` 내용의 자리로 되돌린다.
    private func past(_ position: HwpEditPosition, at revision: Int) -> HwpEditPosition {
        history.reversed().reduce(position) { position, step in
            step.revision > revision
                ? step.changes.reversed().reduce(position) { $0.moved(by: $1.inverse) } : position
        }
    }

    private func frame(ofPage page: Int) -> Frame? {
        guard pageRevisions.indices.contains(page), let revision = pageRevisions[page] else {
            return nil
        }
        return frames[revision]
    }

    // MARK: 화면 → 문서

    /// 쪽 위의 점에서 가장 가까운 캐럿. 편집할 수 없는 자리면 nil이다.
    func caret(at point: CGPoint, pageIndex: Int) -> HwpEditorCaret? {
        frame(ofPage: pageIndex)?.locator.caret(at: point, pageIndex: pageIndex)
    }

    func position(of caret: HwpEditorCaret) -> HwpEditPosition? {
        guard let frame = frame(ofPage: caret.position.pageIndex) else {
            return nil
        }
        return frame.locator.editPosition(for: caret.position)
            .map { current($0, from: frame.revision) }
    }

    // MARK: 문서 → 화면

    /// 문서의 자리가 그려진 캐럿. 새 쪽부터 찾고, 아직 옛 모습인 쪽에서는 옛 자리로 찾는다.
    func caret(
        for position: HwpEditPosition, affinity: HwpCaretAffinity = .downstream,
        nearPage: Int? = nil
    ) -> HwpEditorCaret? {
        for (revision, frame) in frames.sorted(by: { $0.key > $1.key }) {
            if let found = frame.locator.textPosition(
                   for: past(position, at: revision), affinity: affinity, nearPage: nearPage
               ), pageRevisions.indices.contains(found.pageIndex),
               pageRevisions[found.pageIndex] == revision
            {
                return HwpEditorCaret(position: found, affinity: affinity)
            }
        }
        return nil
    }

    func rect(of caret: HwpEditorCaret) -> CGRect? {
        frame(ofPage: caret.position.pageIndex)?.locator.geometry
            .editorCaretRect(at: caret.position, affinity: caret.affinity)
    }

    // MARK: 줄 이동

    /// 한 줄 위·아래의 자리. 이웃 쪽이 아직 옛 모습이면 그 내용의 조판에서 이웃 줄을 찾는다.
    func linePosition(
        from caret: HwpEditorCaret, moving direction: HwpEditorTextLocator.VerticalDirection,
        preferredX: CGFloat
    ) -> (position: HwpEditPosition, affinity: HwpCaretAffinity)? {
        guard let first = frame(ofPage: caret.position.pageIndex),
              let start = position(of: caret)
        else { return nil }
        for (revision, frame) in frames.sorted(by: { $0.key > $1.key })
            where revision <= first.revision
        {
            let origin = revision == first.revision ? caret : frame.locator.textPosition(
                for: past(start, at: revision), affinity: caret.affinity,
                nearPage: caret.position.pageIndex
            ).map { HwpEditorCaret(position: $0, affinity: caret.affinity) }
            guard let origin, let next = frame.locator.caret(
                from: origin, moving: direction, preferredX: preferredX
            ), let position = frame.locator.editPosition(for: next.position) else { continue }
            let pages = [origin.position.pageIndex, next.position.pageIndex].sorted()
            guard frame.locator.pages?.contains(integersIn: pages[0] ... pages[1]) != false else {
                continue
            }
            return (current(position, from: revision), next.affinity)
        }
        return nil
    }

    func lineStart(of caret: HwpEditorCaret) -> HwpEditorCaret? {
        frame(ofPage: caret.position.pageIndex)?.locator.lineStart(of: caret)
    }

    func lineEnd(of caret: HwpEditorCaret) -> HwpEditorCaret? {
        frame(ofPage: caret.position.pageIndex)?.locator.lineEnd(of: caret)
    }

    /// 화면에 보이는 문서의 지오메트리. 쪽 하나가 어느 내용에서 왔든 화면 자리는 이 문서의
    /// 자리와 같다.
    var geometry: HwpSelectionGeometry? {
        frames.max { $0.key < $1.key }?.value.locator.geometry
    }
}

extension HwpParagraphChange {
    var inverse: HwpParagraphChange {
        HwpParagraphChange(
            section: section, firstParagraph: firstParagraph,
            oldCount: newCount, newCount: oldCount
        )
    }
}

extension HwpEditPosition {
    /// 본문 문단이 늘거나 줄어든 만큼 문단 번호를 옮긴다. 바뀐 구간 안이면 그 안에 머문다.
    func moved(by change: HwpParagraphChange) -> HwpEditPosition {
        guard path.section == change.section, path.paragraph >= change.firstParagraph else {
            return self
        }
        var position = self
        if path.paragraph >= change.firstParagraph + change.oldCount {
            position.path.paragraph += change.newCount - change.oldCount
        } else {
            let last = change.firstParagraph + max(0, change.newCount - 1)
            position.path.paragraph = min(path.paragraph, last)
        }
        return position
    }
}
