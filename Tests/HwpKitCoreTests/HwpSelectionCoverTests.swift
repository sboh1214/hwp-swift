import CoreGraphics
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 가린 것은 렌더러가 실제로 칠한 것으로 잰다 (PR 리뷰).
final class HwpSelectionCoverTests: XCTestCase {
    private typealias Order = HwpSelectionPaintOrderTests

    private static let frame = CGRect(x: 50, y: 100, width: 300, height: 60)

    /// `lifted(by:)`의 첫 줄 끝 — 줄바꿈까지다.
    private static let firstLineEnd = 3

    /// 둘째 줄이 `lift`만큼 위로 옮겨진 두 줄
    private static func lifted(by lift: CGFloat) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: Order.text("WW\nWWWWWWWWWWWWWWWW"))
        text.addAttribute(
            HwpAttributedStringKey.glyphBaselineOffset, value: NSNumber(value: Double(lift)),
            range: NSRange(location: firstLineEnd, length: 16)
        )
        return text
    }

    private static func image(_ frame: CGRect, plane: HwpBlockPaintPlane) -> AnyHwpBlock {
        AnyHwpBlock(
            frame: frame, kind: .image, payload: .image(HwpImageBlockInfo(binItemId: 1)),
            paintPlane: plane, zOrder: plane == .front ? 1 : -1
        )
    }

    /// 글이 하나뿐인 자리에서도 불투명한 그림이 덮은 글자는 고르지 않는다 — 옮겨진 글자가 그림 아래에 있으면 그 자리의 줄이다.
    func testACoveredShiftedLineIsNotPicked() throws {
        let plain = Order.geometry([Order.page([AnyHwpBlock(
            frame: Self.frame, kind: .text, attributedString: Self.lifted(by: 0)
        )])])
        let lines = plain.drawnLines(pageIndex: 0, unitOrdinal: 0).map(\.selectionRect)
        let text = Self.lifted(by: lines[1].minY - lines[0].minY)
        // 둘째 줄의 글자만 보이는 첫 줄의 오른쪽
        let point = CGPoint(x: lines[0].maxX + 60, y: lines[0].midY)
        let covering = CGRect(x: point.x - 20, y: lines[0].minY, width: 40, height: lines[0].height)
        let block = AnyHwpBlock(frame: Self.frame, kind: .text, attributedString: text)
        for (label, blocks, line) in [
            ("그림 없음", [block], 1),
            ("앞 그림", [block, Self.image(covering, plane: .front)], 0),
            ("뒤 그림", [block, Self.image(covering, plane: .behind)], 1),
            ("옆 그림", [block, Self.image(covering.offsetBy(dx: 60, dy: 0), plane: .front)], 1),
        ] {
            let picked = Order.geometry([Order.page(blocks)]).position(nearest: point, pageIndex: 0)
            expect((picked?.characterOffset ?? 0) > Self.firstLineEnd).to(equal(line == 1), description: label)
        }
        // 같은 블록 안의 그림도 마찬가지다.
        for (label, dx, line) in [("칸 안 그림", 0, 0), ("칸 안 옆 그림", 60, 1)] as [(String, CGFloat, Int)] {
            let table = try Order.table([text], plane: .normal, images: [HwpCellImage(
                rect: covering.offsetBy(dx: dx - Order.frame.minX, dy: -Order.frame.minY),
                binItemId: 1, style: nil, controlInstanceId: 0
            )])
            let picked = Order.geometry([Order.page([table])]).position(nearest: point, pageIndex: 0)
            expect((picked?.characterOffset ?? 0) > Self.firstLineEnd).to(equal(line == 1), description: label)
        }
    }

    static let separator = CGRect(x: 50, y: 98, width: 300, height: 1)

    private static func note(
        _ text: NSAttributedString, at frame: CGRect, separator: CGRect = separator
    ) throws -> AnyHwpBlock {
        let model = try XCTUnwrap(
            TablePageEndCutPerformanceTests.row(paragraphCount: 1).cells.first?.paragraphs.first
        )
        return AnyHwpBlock(frame: frame, kind: .footnote, payload: .footnote(HwpFootnoteBlock(
            frame: frame,
            paragraphs: [HwpLaidOutParagraph(
                attributedString: text, frame: model.frame,
                rect: CGRect(origin: .zero, size: frame.size), paragraphId: 0
            )],
            number: 1, separatorLine: separator
        )))
    }

    /// 각주들이 나눠 쓰는 구분선은 처음 그려지는 각주만 긋는다 — 뒤 각주의 그리지 않은 선이 앞 각주의 글자를 가리지 않는다.
    func testASharedSeparatorCoversOnlyWhatIsDrawnBeforeIt() throws {
        let plain = Order.geometry([Order.page([AnyHwpBlock(
            frame: Self.frame, kind: .text, attributedString: Self.lifted(by: 0)
        )])])
        let second = plain.drawnLines(pageIndex: 0, unitOrdinal: 0)[1].selectionRect
        let text = Self.lifted(by: second.midY - Self.separator.midY)
        let point = CGPoint(x: 150, y: Self.separator.midY)
        let above = CGRect(x: 50, y: 95, width: 300, height: 20)
        let cases: [(String, [AnyHwpBlock])] = try [
            // 구분선 위에 그려진 글자다. 뒤 각주의 상자가 이 자리를 덮어도 그 구분선은 그리지 않는다.
            ("각주 하나", [Self.note(text, at: Self.frame)]),
            ("같은 선", [Self.note(text, at: Self.frame), Self.note(Order.text("W"), at: above)]),
            // 제 구분선이 따로 있으면(미주) 그 선이 앞 글자를 덮는다.
            ("다른 선", [
                Self.note(text, at: Self.frame, separator: CGRect(x: 50, y: 90, width: 300, height: 1)),
                Self.note(Order.text("W"), at: above),
            ]),
            // 구분선은 각주의 상자 밖에 그어진다.
            ("본문 위의 선", [
                AnyHwpBlock(frame: Self.frame, kind: .text, attributedString: text),
                Self.note(Order.text("W"), at: Self.frame.offsetBy(dx: 0, dy: 100)),
            ]),
        ]
        for ((label, blocks), expected) in zip(cases, [(0, true), (0, true), (1, false), (0, false)]) {
            let picked = Order.geometry([Order.page(blocks)]).position(nearest: point, pageIndex: 0)
            expect(picked?.blockIndex).to(equal(expected.0), description: label)
            expect((picked?.characterOffset ?? 0) > Self.firstLineEnd).to(equal(expected.1), description: label)
        }
    }
}
