import CoreHwp
import Foundation

/// 진행 중인 조판을 얼마나 자주 내보낼지 정한다.
///
/// 갱신마다 쪽 배열 전체가 새로 만들어지므로 간격을 쪽 수에 비례해 키워 총비용을 쪽 수에
/// 비례하게 묶는다. 편집 뒤에는 바로 뒤쪽들도 화면에 있을 수 있어 작은 묶음에서 시작한다.
struct HwpPublishSchedule {
    let batchSize: Int
    let startsSmall: Bool
    private var interval = 1
    private var nextPageCount = 0
    private(set) var hasPublished = false

    init(batchSize: Int, startsSmall: Bool) {
        self.batchSize = max(1, batchSize)
        self.startsSmall = startsSmall
    }

    func isDue(pageCount: Int) -> Bool {
        pageCount >= nextPageCount
    }

    mutating func didPublish(pageCount: Int) {
        let limit = max(batchSize, pageCount / 4)
        interval = startsSmall ? min(limit, interval * 2) : limit
        let next = pageCount.addingReportingOverflow(interval)
        nextPageCount = next.overflow ? Int.max : next.partialValue
        hasPublished = true
    }
}

extension HwpEditLayoutSession {
    /// 지금까지의 결과로 문서를 만들어 내보낸다.
    func publish(_ onUpdate: @Sendable (HwpLayoutUpdate) -> Void) {
        noteFirstUpdate()
        let pages = composedPages()
        let changed = pages.indices.filter { index in
            index >= displayed.count || displayed[index].serial != pages[index].serial
        }
        displayedOutline = composedOutline()
        displayed = pages
        onUpdate(HwpLayoutUpdate(
            revision: revision,
            document: displayedDocument(),
            numbering: numbering,
            changedPages: IndexSet(changed),
            settledPages: settledPages,
            provisionalPages: settledPages.subtracting(IndexSet(integersIn: 0 ..< front.pageEnd)),
            editedPageIndex: editedPages.map { min($0.lowerBound, max(0, pages.count - 1)) },
            progress: progress
        ))
    }

    func displayedDocument() -> HwpDocument {
        HwpDocument(
            pages: displayed.map(\.page),
            metadata: HwpDocumentMetadata(
                title: nil,
                pageCount: displayed.count,
                previewText: previewText,
                loadToken: loadToken,
                isComplete: front.isFinished,
                outline: displayedOutline,
                isOutlineTruncated: front.outlineReachedLimit
            ),
            unsupportedElements: front.isFinished ? front.unsupported : [],
            imageStore: imageStore
        )
    }

    /// 확정된 쪽 뒤에, 아직 닿지 않은 자리의 이전 쪽을 잇는다.
    private func composedPages() -> [HwpLaidOutPage] {
        guard !front.isFinished else { return front.pages }
        var pages = front.pages
        if displayed.count > pages.count {
            pages.append(contentsOf: displayed[pages.count...])
        }
        if let provisional {
            for (offset, page) in provisional.pages.enumerated() {
                let index = provisional.firstPage + offset
                if index >= front.pageEnd, index < pages.count {
                    pages[index] = page
                }
            }
        }
        return pages
    }

    /// 확정된 쪽의 항목 뒤에, 아직 닿지 않은 쪽의 이전 항목을 잇는다. 배치 도중 모인 항목은
    /// 아직 없는 쪽을 가리킬 수 있어 확정된 쪽까지만 담는다.
    private func composedOutline() -> [HwpOutlineItem] {
        let settled = Array(front.outline.prefix { $0.pageNumber <= front.pageEnd })
        guard !front.isFinished else { return settled }
        let remaining = displayedOutline.drop { $0.pageNumber <= front.pageEnd }
        return settled + remaining.enumerated().map { offset, item in
            item.renumbered(by: settled.count + offset - item.ordinal)
        }
    }

    private var settledPages: IndexSet {
        var settled = IndexSet(integersIn: 0 ..< front.pageEnd)
        if !front.isFinished, let provisional {
            let end = min(provisional.pageEnd, displayed.count)
            settled.insert(integersIn: min(provisional.firstPage, end) ..< end)
        }
        return settled
    }

    private var progress: Double {
        guard !front.isFinished, let cursor = front.resumePoint?.cursor else {
            return front.isFinished ? 1 : 0
        }
        let total = sections.reduce(0) { $0 + $1.paragraph.count }
        let done = sections.prefix(cursor.section).reduce(0) { $0 + $1.paragraph.count }
        return total > 0 ? min(1, Double(done + cursor.paragraph) / Double(total)) : 1
    }
}
