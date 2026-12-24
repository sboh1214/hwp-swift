import CoreGraphics
@testable import HwpKitNative
import Nimble
import XCTest

final class HwpEditorCaretRevealTests: XCTestCase {
    private let top = CGPoint(x: -52.36, y: 1500)

    func testNothingToRevealUntilRequested() {
        var reveal = HwpEditorCaretReveal()
        expect(reveal.isNeeded(at: self.top)) == false
        reveal.request()
        expect(reveal.isNeeded(at: self.top)) == true
    }

    func testStopsOnceThePlaceIsFinal() {
        var reveal = HwpEditorCaretReveal()
        reveal.request()
        reveal.didReveal(at: top, isFinal: false)
        expect(reveal.isNeeded(at: self.top)) == true
        reveal.didReveal(at: top, isFinal: true)
        expect(reveal.isNeeded(at: self.top)) == false
    }

    func testScrollingAwayStopsFollowingUntilTheNextRequest() {
        var reveal = HwpEditorCaretReveal()
        reveal.request()
        reveal.didReveal(at: top, isFinal: false)
        // 화소에 맞추느라 움직인 만큼은 스크롤이 아니다.
        expect(reveal.isNeeded(at: CGPoint(x: -52.5, y: 1500))) == true
        expect(reveal.isNeeded(at: CGPoint(x: -52.5, y: 900))) == false
        // 돌아와도 다시 끌고 가지 않는다.
        expect(reveal.isNeeded(at: self.top)) == false
        reveal.request()
        expect(reveal.isNeeded(at: CGPoint(x: 0, y: 900))) == true
    }
}
