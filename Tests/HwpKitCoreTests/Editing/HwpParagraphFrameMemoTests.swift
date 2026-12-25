import CoreGraphics
@testable import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    final class HwpParagraphFrameMemoTests: XCTestCase {
        private let shape = CoreHwp.HwpParaShape()
        private let body = "줄을 나눌 만큼 긴 문단입니다. 넓이가 달라지면 줄 수가 달라집니다."

        private func text(_ string: String, size: CGFloat = 10) -> NSMutableAttributedString {
            let text = NSMutableAttributedString(string: string, attributes: [
                kCTFontAttributeName as NSAttributedString.Key:
                    CTFontCreateWithName("Menlo" as CFString, size, nil),
            ])
            HwpParagraphLayout.attachParagraphStyle(to: text, paraShape: shape)
            return text
        }

        private func expectSame(
            _ memo: HwpParagraphFrameMemo, _ text: NSAttributedString,
            _ shape: CoreHwp.HwpParaShape, _ width: CGFloat, hits: Int, _ label: String
        ) {
            let expected = HwpParagraphLayout().layout(
                attributedString: text, paraShape: shape, columnWidth: width
            )
            expect(memo.frame(of: text, paraShape: shape, columnWidth: width))
                .to(equal(expected), description: label)
            expect(memo.hitCount).to(equal(hits), description: label)
        }

        func testEveryInputSeparatesEntries() {
            let memo = HwpParagraphFrameMemo()
            expectSame(memo, text(body), shape, 100, hits: 0, "first")
            expectSame(memo, text(body), shape, 100, hits: 1, "equal text in a new object")
            expectSame(memo, text(body), shape, 60, hits: 1, "width")
            expectSame(memo, text(body, size: 14), shape, 100, hits: 1, "font size")
            expectSame(memo, text(body + "."), shape, 100, hits: 1, "text")
            let spaced = CoreHwp.HwpParaShape(
                property1: 0, marginLeft: 0, paragraphSpacingTop: 4000, tabDefId: 0
            )
            expectSame(memo, text(body), spaced, 100, hits: 1, "paragraph shape")
            // 정규화 형태만 다른 글자는 글리프 수와 글자 범위가 다르다.
            expectSame(memo, text("각각"), shape, 100, hits: 1, "composed")
            expectSame(
                memo, text("각각".decomposedStringWithCanonicalMapping), shape, 100,
                hits: 1, "decomposed"
            )
        }

        /// 담은 뒤에 호출부가 문자열을 고쳐도 기억이 흐트러지지 않는다.
        func testStoredTextIsACopy() {
            let memo = HwpParagraphFrameMemo()
            let mutable = text(body)
            expectSame(memo, mutable, shape, 100, hits: 0, "original")
            mutable.deleteCharacters(in: NSRange(location: 0, length: 20))
            expectSame(memo, mutable, shape, 100, hits: 0, "shortened")
            expectSame(memo, text(body), shape, 100, hits: 1, "original again")
        }

        func testOldEntriesAreDroppedAndUsedOnesStay() {
            let memo = HwpParagraphFrameMemo(maximumEntries: 4)
            _ = memo.frame(of: text("쓰는 문단"), paraShape: shape, columnWidth: 100)
            for index in 0 ..< 40 {
                _ = memo.frame(of: text("문단 \(index)"), paraShape: shape, columnWidth: 100)
                expectSame(
                    memo, text("쓰는 문단"), shape, 100, hits: index + 1, "round \(index)"
                )
                expect(memo.entryCount) <= 8
            }
        }

        func testCharacterBudgetBoundsMemory() {
            let memo = HwpParagraphFrameMemo(maximumEntries: 100, maximumCharacters: 50)
            for index in 0 ..< 20 {
                let string = String(repeating: "가", count: 20) + "\(index)"
                _ = memo.frame(of: text(string), paraShape: shape, columnWidth: 100)
                expect(memo.entryCount) <= 4
            }
            let long = text(String(repeating: "가", count: 51))
            let count = memo.entryCount
            _ = memo.frame(of: long, paraShape: shape, columnWidth: 100)
            expect(memo.entryCount) == count
        }

        /// 뷰어의 조판은 기억하지 않는다 — 문단을 한 번씩만 놓아 메모리만 쓴다.
        func testOnlyTheEditSessionMemoizes() {
            expect(HwpTextAttributeCache().paragraphFrames).to(beNil())
        }
    }
#endif
