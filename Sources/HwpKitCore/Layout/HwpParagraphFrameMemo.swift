import CoreGraphics
import CoreHwp
import Foundation

/// 줄 나눔 결과를 입력 전체로 기억한다.
///
/// 글자를 하나 입력할 때마다 같은 쪽의 뒤 문단과 각주를 다시 놓는데, 그 문단들은 직전 입력과
/// 똑같다. 각주가 많은 쪽에서는 그 줄 나눔이 한 번 입력의 3/4이라 편집 세션만 이것을 켠다.
/// 뷰어는 문단을 한 번씩만 조판하므로 켜지 않는다.
///
/// `HwpParagraphLayout.layout`은 여기 열쇠로 쓰는 값만의 함수다. 문자열은 속성까지 견주므로
/// 글꼴·탭·개체 예약 폭이 다르면 다른 항목이다. 글자처럼 취급 개체를 든 문단은 예약
/// (`CTRunDelegate`)을 매번 새로 만들고 신원으로만 견줄 수 있어 늘 새로 조판한다.
final class HwpParagraphFrameMemo: @unchecked Sendable {
    private struct Key: Hashable {
        let text: NSAttributedString
        let paraShape: CoreHwp.HwpParaShape
        let width: CGFloat

        static func == (lhs: Key, rhs: Key) -> Bool {
            lhs.width == rhs.width
                && lhs.text.isEqual(to: rhs.text)
                && lhs.paraShape == rhs.paraShape
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(text.string.utf16.count)
            hasher.combine((text.string as NSString).hash)
            hasher.combine(width)
        }
    }

    /// 한 세대의 상한. 편집하는 쪽 앞뒤만 남으면 되므로 문서 크기와 무관하게 작다.
    private let maximumEntries: Int
    private let maximumCharacters: Int
    /// 두 세대로 나눠, 다 차면 오래 쓰지 않은 절반을 버린다.
    private var recent: [Key: HwpParagraphFrame] = [:]
    private var previous: [Key: HwpParagraphFrame] = [:]
    private var recentCharacters = 0
    private var hits = 0
    private var misses = 0
    private let lock = NSLock()

    init(maximumEntries: Int = 256, maximumCharacters: Int = 500_000) {
        self.maximumEntries = maximumEntries
        self.maximumCharacters = maximumCharacters
    }

    var hitCount: Int {
        lock.withLock { hits }
    }

    /// 새로 조판한 수.
    var missCount: Int {
        lock.withLock { misses }
    }

    var entryCount: Int {
        lock.withLock { recent.count + previous.count }
    }

    /// `HwpParagraphLayout().layout(attributedString:paraShape:columnWidth:)`와 같은 값.
    func frame(
        of attributedString: NSAttributedString,
        paraShape: CoreHwp.HwpParaShape,
        columnWidth: CGFloat
    ) -> HwpParagraphFrame {
        let key = Key(text: attributedString, paraShape: paraShape, width: columnWidth)
        if let known = known(key) {
            return known
        }
        let frame = HwpParagraphLayout().layout(
            attributedString: attributedString, paraShape: paraShape, columnWidth: columnWidth
        )
        // 호출부가 넘긴 문자열은 바뀔 수 있는 종류일 수 있어 사본을 담는다.
        store(frame, for: Key(
            text: NSAttributedString(attributedString: attributedString),
            paraShape: paraShape, width: columnWidth
        ))
        return frame
    }

    private func known(_ key: Key) -> HwpParagraphFrame? {
        lock.lock()
        defer { lock.unlock() }
        if let frame = recent[key] {
            hits += 1
            return frame
        }
        guard let index = previous.index(forKey: key) else {
            misses += 1
            return nil
        }
        hits += 1
        let (stored, frame) = previous.remove(at: index)
        insert(frame, for: stored)
        return frame
    }

    private func store(_ frame: HwpParagraphFrame, for key: Key) {
        lock.lock()
        defer { lock.unlock() }
        insert(frame, for: key)
    }

    private func insert(_ frame: HwpParagraphFrame, for key: Key) {
        guard key.text.length <= maximumCharacters else { return }
        if recent.count >= maximumEntries
            || recentCharacters + key.text.length > maximumCharacters
        {
            previous = recent
            recent = [:]
            recentCharacters = 0
        }
        if recent.updateValue(frame, forKey: key) == nil {
            recentCharacters += key.text.length
        }
    }
}

extension HwpTextAttributeCache {
    /// 문단의 줄 나눔. 편집 세션의 캐시면 앞서 조판한 결과를 돌려준다.
    static func paragraphFrame(
        of attributedString: NSAttributedString,
        paraShape: CoreHwp.HwpParaShape,
        columnWidth: CGFloat,
        cache: HwpTextAttributeCache?
    ) -> HwpParagraphFrame {
        guard let memo = cache?.paragraphFrames else {
            return HwpParagraphLayout().layout(
                attributedString: attributedString, paraShape: paraShape,
                columnWidth: columnWidth
            )
        }
        return memo.frame(
            of: attributedString, paraShape: paraShape, columnWidth: columnWidth
        )
    }
}
