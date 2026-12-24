import CoreGraphics

/// 캐럿이 보이도록 스크롤할 일이 남았는가.
///
/// 긴 문서의 뒤쪽을 고치면 앞쪽이 다시 조판되는 동안 캐럿의 쪽이 밀린다. 그래서 자리가 확정될
/// 때까지 따라가되, 그사이 사용자가 다른 곳을 보러 가면 끌어오지 않는다.
struct HwpEditorCaretReveal {
    private var isPending = false
    /// 마지막으로 캐럿을 보인 뒤의 스크롤 자리.
    private var revealedOffset: CGPoint?

    /// 캐럿을 옮겼거나 글을 고쳤다.
    mutating func request() {
        isPending = true
        revealedOffset = nil
    }

    mutating func isNeeded(at offset: CGPoint) -> Bool {
        if let revealedOffset, Self.isScrolled(from: revealedOffset, to: offset) {
            isPending = false
        }
        return isPending
    }

    mutating func didReveal(at offset: CGPoint, isFinal: Bool) {
        revealedOffset = offset
        isPending = !isFinal
    }

    /// 문서를 다시 놓으며 화소에 맞추느라 조금 움직인 것은 사용자가 옮긴 것이 아니다.
    private static func isScrolled(from old: CGPoint, to new: CGPoint) -> Bool {
        abs(old.x - new.x) > 4 || abs(old.y - new.y) > 4
    }
}
