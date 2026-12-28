@testable import HwpKitCore
import Nimble
import XCTest

final class HwpFrontQueueTests: XCTestCase {
    /// 넣은 차례대로, 준비된 앞부분만 떼어 낸다 — 준비된 것이 뒤에 있어도 앞지르지 않는다.
    func testOnlyTheReadyPrefixIsPoppedInOrder() {
        var queue = HwpFrontQueue<Int>()
        var popped: [Int] = []
        for step in 0 ..< 100 {
            queue.append(step * 2)
            queue.append(step * 2 + 1)
            let limit = step % 7 == 0 ? step : step / 2
            while let value = queue.popFirst(where: { $0 <= limit || $0 == step * 2 + 1 }) {
                popped.append(value)
            }
        }
        expect(popped) == Array(0 ... 98)
        while let value = queue.popFirst(where: { _ in true }) {
            popped.append(value)
        }
        expect(popped) == Array(0 ..< 200)
        expect(queue.popFirst(where: { _ in true })).to(beNil())
    }

    /// 많이 남은 채 하나씩 떼어도 남은 것을 매번 옮기지 않는다.
    func testPoppingOneAtATimeDoesNotMoveTheRest() {
        let count = 200_000
        var queue = HwpFrontQueue<SIMD4<Int>>()
        for value in 0 ..< count {
            queue.append(SIMD4(repeating: value))
        }
        let elapsed = ContinuousClock().measure {
            for value in 0 ..< count where queue.popFirst(where: { $0.x == value }) == nil {
                fail("\(value)")
            }
        }
        print("HWP_PERF front queue: N=\(count) \(elapsed)")
        expect(elapsed) < .seconds(3)
    }
}
