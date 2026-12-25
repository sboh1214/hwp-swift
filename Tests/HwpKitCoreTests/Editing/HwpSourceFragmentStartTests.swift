import CoreGraphics
@testable import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

/// 조판이 모델 자리를 잇는 두 표식 — 조각 시작(`sourceFragmentStart`)과 문단 경로.
final class HwpSourceFragmentStartTests: XCTestCase {
    private static let key = HwpAttributedStringKey.sourceFragmentStart

    private static func built(_ text: String) throws -> NSAttributedString {
        try HwpTextRunBuilder(index: HwpIndex(from: HwpFile()), fontResolver: .testDeterministic)
            .build(paragraph: HwpSynthetic.textParagraph(text))
    }

    /// 속성이 갈리는 자리의 수 — CoreText run 경계의 상한이다.
    private static func attributeRuns(_ text: NSAttributedString) -> Int {
        var count = 0
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { _, _, _ in
            count += 1
        }
        return count
    }

    private static func glyphRuns(_ text: NSAttributedString) -> Int {
        CFArrayGetCount(CTLineGetGlyphRuns(CTLineCreateWithAttributedString(text)))
    }

    func testStartIsStampedOnlyPastTheHead() throws {
        let built = try Self.built("가나다라마바사")
        let head = HwpParagraphLayout.continuationFragment(
            of: built, range: NSRange(location: 0, length: 3)
        )
        expect(head.attribute(Self.key, at: 0, effectiveRange: nil)).to(beNil())
        expect(HwpParagraphLayout.sourceFragmentStart(of: head)) == 0

        let tail = HwpParagraphLayout.continuationFragment(
            of: built, range: NSRange(location: 3, length: 4)
        )
        var range = NSRange()
        let value = tail.attribute(
            Self.key, at: 0, longestEffectiveRange: &range,
            in: NSRange(location: 0, length: tail.length)
        ) as? Int
        expect(value) == 3
        expect(range) == NSRange(location: 0, length: 4)
        // 원본은 그대로다.
        expect(built.attribute(Self.key, at: 3, effectiveRange: nil)).to(beNil())
    }

    /// 이미 잘린 조각을 다시 잘라도 문단 전체 기준이다.
    func testStartsCompose() throws {
        let built = try Self.built("가나다라마바사")
        let tail = HwpParagraphLayout.continuationFragment(
            of: built, range: NSRange(location: 2, length: 5)
        )
        let inner = HwpParagraphLayout.continuationFragment(
            of: tail, range: NSRange(location: 3, length: 2)
        )
        expect(inner.string) == "바사"
        expect(HwpParagraphLayout.sourceFragmentStart(of: inner)) == 5
        // 앞에서부터 다시 자른 조각도 앞 값을 지킨다.
        let same = HwpParagraphLayout.continuationFragment(
            of: tail, range: NSRange(location: 0, length: 2)
        )
        expect(HwpParagraphLayout.sourceFragmentStart(of: same)) == 2
        let empty = HwpParagraphLayout.continuationFragment(
            of: tail, range: NSRange(location: 1, length: 0)
        )
        expect(empty.length) == 0
        expect(HwpParagraphLayout.sourceFragmentStart(of: empty)) == 0
    }

    /// 표식은 run 경계를 늘리지 않는다 — 늘면 자간·합자·글리프 묶음이 갈려 렌더가 달라진다.
    func testStampAddsNoRunBoundaries() throws {
        for id in ["CharShape", "script-decorations", "line-shapes"] {
            let source = try EditorFixture.hwp(id)
            let builder = HwpTextRunBuilder(
                index: HwpIndex(from: source.file), fontResolver: .testDeterministic
            )
            EditorFixture.forEachParagraph(in: source.file.displaySectionArray) { paragraph, _ in
                let built = builder.build(paragraph: paragraph)
                guard built.length > 2 else { return }
                let range = NSRange(location: 1, length: built.length - 1)
                let plain = built.attributedSubstring(from: range)
                let stamped = NSMutableAttributedString(
                    attributedString: HwpParagraphLayout.continuationFragment(
                        of: built, range: range
                    )
                )
                expect(HwpParagraphLayout.sourceFragmentStart(of: stamped)) == 1
                expect(Self.attributeRuns(stamped)) == Self.attributeRuns(plain)
                expect(Self.glyphRuns(stamped)) == Self.glyphRuns(plain)
                stamped.removeAttribute(
                    Self.key, range: NSRange(location: 0, length: stamped.length)
                )
                expect(stamped.string) == plain.string
            }
        }
    }

    // MARK: 문단 경로

    func testPathTakesPartInIdentity() {
        func paragraph(_ path: HwpParagraphPath?) -> HwpLaidOutParagraph {
            HwpLaidOutParagraph(
                attributedString: NSAttributedString(string: "가"),
                frame: HwpParagraphFrame(totalHeight: 10, lines: []),
                rect: .zero, paragraphId: 0, path: path
            )
        }
        let first = HwpParagraphPath(sectionIndex: 0, paragraphIndex: 1)
        let second = HwpParagraphPath(sectionIndex: 0, paragraphIndex: 2)
        expect(paragraph(first)) == paragraph(first)
        expect(paragraph(first).hashValue) == paragraph(first).hashValue
        expect(paragraph(first)) != paragraph(second)
        expect(paragraph(first)) != paragraph(nil)
    }

    /// 글상자는 편집 대상이 아니라 아래 전수 검사에 안 걸린다 — 가운데로 밀린 문단에도 경로가 남는다.
    func testCenteredTextboxParagraphKeepsItsPath() async throws {
        var object = try HwpSynthetic.inlineTextboxObject(width: 9000, height: 9000, text: "상자")
        // 문단 수 1, 세로 정렬(bits 5-6) 가운데.
        let property = UInt32(HwpListHeaderVerticalAlignment.center.rawValue) << 5
        object.shapeComponentArray[0].textBoxListArray = try [HwpListControlList(
            header: HwpListHeader.load(Data([1, 0, 0, 0, UInt8(property), 0, 0, 0])),
            headerRawPayload: Data(), headerUnknownChildren: [],
            paragraphArray: [HwpSynthetic.textParagraph("상자")]
        )]
        var host = HwpSynthetic.paragraphWithInlineControl(prefix: "앞", suffix: "뒤")
        host.ctrlHeaderArray = [.genShapeObject(object)]
        let laid = try await EditorFixture.lay(
            sections: [HwpSynthetic.section(
                firstParagraphControls: [.section(HwpSynthetic.sectionDef()), .column(HwpColumn())],
                bodyParagraphs: [host]
            )],
            index: HwpIndex(from: HwpFile())
        )
        let block = try XCTUnwrap(laid.document.pages[0].blocks.first { $0.kind == .textbox })
        guard case let .textbox(textbox) = block.payload else {
            return fail("글상자 블록이 없다")
        }
        let paragraph = try XCTUnwrap(textbox.paragraphs.first)
        // 전제: 정말 아래로 밀렸다.
        expect(paragraph.rect.minY) > 20
        expect(paragraph.path) == HwpParagraphPath(sectionIndex: 0, paragraphIndex: 1)
            .appending(controlIndex: 0, childIndex: 0)
    }

    /// 두 포맷의 모든 픽스처에서 편집할 문단 전부가 화면에서 찾아진다 — 문단을 다시 만드는 경로
    /// (세로 정렬·행 이동·분할) 하나라도 경로를 흘리면 그 셀의 문단이 여기서 빠진다.
    func testEveryEditableParagraphOfEveryFixtureIsFound() async throws {
        var checked = 0
        for source in try EditorFixture.all() {
            let laid = try await EditorFixture.lay(source)
            for path in laid.editablePaths() {
                let position = try HwpEditPosition(
                    path: path,
                    offset: XCTUnwrap(
                        laid.locator.sourceMap(of: path), "\(laid.id) \(path)"
                    ).firstCaretOffset
                )
                let drawn = laid.locator.textPosition(for: position)
                expect(drawn.flatMap { laid.locator.editPosition(for: $0) }).to(
                    equal(position), description: "\(laid.id) \(path)"
                )
                checked += 1
            }
        }
        expect(checked) >= 1200
    }
}
