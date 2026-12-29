import Foundation

/// 조판 하나가 확정해 밖에 내도 되는 것.
///
/// 취소로 끊긴 조판을 다시 하면 답할 조판이 둘이 된다 — 끊긴 것과 다시 하는 것. 같은 입력의 조판이라 한쪽의
/// 쪽·목록은 언제나 다른 쪽의 앞부분이므로, 더 나아간 쪽을 고르면 이미 낸 것이 줄지 않는다.
struct HwpPaginatorConfirmed {
    var pages: [Int: HwpPage] = [:]
    var outline: [HwpOutlineItem] = []
    var isOutlineTruncated = false
    var unsupported: [HwpUnsupportedElement] = []
    /// 처리한 문단의 비율 (`HwpPaginator.progressEstimate`)
    var progress: Double = 0

    func merged(with other: HwpPaginatorConfirmed) -> HwpPaginatorConfirmed {
        HwpPaginatorConfirmed(
            pages: pages.count >= other.pages.count ? pages : other.pages,
            outline: outline.count >= other.outline.count ? outline : other.outline,
            isOutlineTruncated: isOutlineTruncated || other.isOutlineTruncated,
            unsupported: unsupported.count >= other.unsupported.count
                ? unsupported : other.unsupported,
            progress: max(progress, other.progress)
        )
    }
}
