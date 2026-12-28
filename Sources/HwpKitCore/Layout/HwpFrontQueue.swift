/// 앞에서부터 떼어 쓰는 줄. 배열의 앞을 뗄 때마다 남은 것을 모두 당기지 않는다 — 떼어 낸 자리가 절반이 되면 한꺼번에
/// 비우므로, 하나를 떼는 값은 남은 수와 무관하다 (PR 리뷰).
struct HwpFrontQueue<Element> {
    private var elements: [Element] = []
    /// 떼어 낸 수 — 이 자리부터 남은 것이다.
    private var head = 0

    mutating func append(_ element: Element) {
        elements.append(element)
    }

    /// 맨 앞의 것이 `isReady`면 떼어 낸다.
    mutating func popFirst(where isReady: (Element) -> Bool) -> Element? {
        guard head < elements.count, isReady(elements[head]) else { return nil }
        let element = elements[head]
        head += 1
        if head * 2 >= elements.count {
            elements.removeFirst(head)
            head = 0
        }
        return element
    }
}
