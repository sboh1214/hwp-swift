import CoreGraphics
import CoreHwp
import Foundation

/// 문서 순서로 비교되는 최상위 문단 자리.
struct HwpLayoutCursor: Hashable, Comparable, Sendable {
    var section: Int
    var paragraph: Int

    static func < (lhs: HwpLayoutCursor, rhs: HwpLayoutCursor) -> Bool {
        (lhs.section, lhs.paragraph) < (rhs.section, rhs.paragraph)
    }
}

/// 문서 전체를 훑어야 얻는 조판 입력. 다시 조판할 때 앞서 구한 값을 넘긴다. nil이면 조판기가
/// 스스로 구한다.
struct HwpPaginatorSharedInput {
    var attributeCache: HwpTextAttributeCache?
    var absoluteCacheMode: Bool?
    var paragraphNumbering: HwpParagraphNumbering?
}

/// 문단 경계에서 뜬 조판 상태. 여기서 이어 조판하면 처음부터 조판한 것과 같은 쪽이 나온다.
///
/// **어디서 이어도 되는가.** 조판기는 문단을 순서대로 하나씩 처리하고 뒤 문단을 미리 보지
/// 않는다. 문서 전체를 보는 입력은 넷뿐이다 — 문서의 첫 구역 정의(초기 용지·각주 번호),
/// 절대 캐시 모드 투표, 문단 번호 표, 글자·문단 모양 표. 그래서 커서 앞 문단이 그대로이고
/// 그 네 값이 같으면 상태도 그대로다.
///
/// 커서의 문단 자신은 경우가 갈린다. 그 문단이 남은 자리에 안 들어가 쪽을 넘긴 뒤라면
/// (`isRetry`) 앞 쪽의 모습이 이미 그 문단의 함수이므로, 그 문단이 바뀌면 쓸 수 없다.
struct HwpPaginatorCheckpoint: Sendable {
    /// 다음에 처리할 문단
    var cursor: HwpLayoutCursor
    /// 커서의 문단을 이미 한 번 처리해 쪽이 넘어갔는가
    var isRetry: Bool
    /// 편집한 문단 바로 앞이라 뜬 상태인가. 같은 문단을 이어서 고칠 때 그 문단부터 다시 한다.
    var isEditPoint = false
    /// 확정된 쪽 수. 다음 쪽의 번호를 정하므로 상태의 일부다.
    var pageCount: Int
    /// 여기까지 모은 탐색 항목 수
    var outlineCount: Int
    /// 여기까지 모은 미지원 요소 수
    var unsupportedCount: Int
    var state: HwpPaginatorState

    /// `position`의 문단부터 바뀌었을 때도 이 상태가 유효한가.
    func isValid(whenChangedFrom position: HwpLayoutCursor) -> Bool {
        cursor < position || (cursor == position && !isRetry)
    }
}

/// 뒤에 나올 쪽을 정하는 조판기의 변하는 값 전부 (`HwpPaginator.makeCheckpoint`).
///
/// 값과 불변 참조만 담아 여러 조판기가 나눠 써도 된다. 배열과 사전은 조판기가 고칠 때 갈라진다.
struct HwpPaginatorState: @unchecked Sendable {
    var pageGeometry: HwpPageGeometry
    var sectionDef: CoreHwp.HwpSectionDef?
    var blocks: [AnyHwpBlock]
    var trackChangeParagraphIds: Set<UInt32>
    var contentHeightUsed: CGFloat
    var firstPlacedPage: Int?
    var truncatedTableRowLimits: [UInt32: [(table: CoreHwp.HwpTable, rowLimit: Int)]]
    var memoBalloons: [HwpMemoPanelPainter.Balloon]
    var paragraphAnchorTop: CGFloat
    var lastPlacedSpacingBottom: CGFloat
    var paragraphMargins: (left: CGFloat, right: CGFloat)
    var trailingSpacesBelowLineBox: [Int: CGFloat]
    /// 커서의 문단이 글줄 앞 표를 이미 처리했으면 그 기록, 아니면 nil
    var tablesPlacedBeforeText: [Int: Int]?
    /// 커서의 문단이 진입 처리를 마치고 빈 쪽을 넘겼는가
    var leavesEmptyPage: Bool
    /// 그 표들의 옆 캡션에서 보인 몫 — 이어 조판할 때는 그 표를 다시 놓지 않는다
    var sideCaptions: HwpSideCaptionLog.Entries
    var chromeRegisteredBeforeText: Set<Int>
    var chromeScannedBefore: Int
    var nextLogicalPageNumber: Int
    var pendingPageNumber: Int?
    var chrome: HwpPageChromeBuilder.State
    var band: HwpColumnBandController
    var paragraphContext: (blockFrame: CGRect, lines: [HwpLineFrame])?
    var cachePlacer: HwpAbsoluteCachePlacer
    var notes: HwpFootnoteCoordinator.ResumableState
    var outlineReachedLimit: Bool
}

/// `HwpPaginator.advancePage` 한 번이 새로 만든 것.
struct HwpPaginatorAdvance: Sendable {
    enum End: Sendable {
        /// 쪽이 확정돼 돌아왔다
        case page
        /// 문서가 끝났다
        case finished
        /// 새 요청이 와서 문단 사이에서 멈췄다
        case stopped
    }

    var end = End.stopped
    var pages: [HwpPage] = []
    /// 문서 순서. 마지막은 `end == .page`이면 언제나 지금 상태다.
    var checkpoints: [HwpPaginatorCheckpoint] = []
    var outline: [HwpOutlineItem] = []
    var unsupported: [HwpUnsupportedElement] = []
    var outlineReachedLimit = false
    /// 요청한 문단이 놓인 쪽들 (0-기반). 그 문단을 이번에 다 놓았을 때만 있다.
    var editedPages: ClosedRange<Int>?
}

/// 진행 중인 조판을 문단 사이에서 세우는 신호.
final class HwpLayoutStopToken: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }
}
