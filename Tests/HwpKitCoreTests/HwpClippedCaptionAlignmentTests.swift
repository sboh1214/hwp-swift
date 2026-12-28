import CoreGraphics
@testable import CoreHwp
import CoreText
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 옆 캡션의 줄 가운데가 잘려도 글자처럼 놓인 개체가 제 글자를 따라가고, 높이가 다른 줄도 저마다의 아래에서
    /// 잘리는지.
    final class HwpClippedCaptionAlignmentTests: XCTestCase {
        private typealias Support = TableCaptionSupport

        private static func index(alignment: UInt32) -> HwpIndex {
            HwpSynthetic.outlineIndex(paraShapes: [
                0: CoreHwp.HwpParaShape(
                    property1: alignment << 2, marginLeft: 0, tabDefId: 0, lineSpacing2: 160
                ),
            ])
        }

        /// 그려지는 줄에서 개체의 글자가 시작하는 자리 (캡션 좌표).
        private static func markerPositions(in box: HwpTextboxFrame) -> [CGPoint] {
            box.paragraphs.flatMap { paragraph in
                HwpDrawnTextLayout.lines(
                    attributedString: paragraph.attributedString, origin: paragraph.rect.origin,
                    lineWidth: paragraph.rect.width
                ).flatMap { line in
                    HwpParagraphLayout().inlineAnchors(in: line.line).filter { $0.ascent > 0 }
                        .map { CGPoint(x: line.baselineOrigin.x + $0.xOffset, y: line.baselineOrigin.y) }
                }
            }
        }

        func testInlineObjectFollowsItsTextWhenTheLineIsCut() async throws {
            let digits = String(repeating: "0123456789", count: 3)
            // 한글이 네 줄로 나눈 글이 우리 글꼴에서는 한두 줄에 다 들어간다. 표는 두 줄 높이다.
            var paragraph = try HwpSynthetic.columnCacheParagraph(digits, segments: [
                .init(textIndex: 0, location: 0, height: 900, width: 3000),
                .init(textIndex: 18, location: 900, height: 900, width: 3000),
                .init(textIndex: 28, location: 1800, height: 900, width: 3000),
            ])
            paragraph.paraText?.charArray.insert(.init(type: .extended, value: 11), at: 5)
            paragraph.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 500, height: 500)),
            ]
            for alignment in [UInt32(0), 1, 2, 3] {
                for width in [UInt32(20000), 40000] {
                    let caption = Support.caption(.left, paragraphs: [paragraph], width: width)
                    let host = Support.host(HwpSynthetic.placed(
                        try Support.table(caption: caption), treatAsChar: false
                    ))
                    let pages = try await Support.pages(
                        in: [Support.section([host], sectionDef: HwpSynthetic.sectionDef())],
                        index: Self.index(alignment: alignment)
                    )
                    let name = "\(alignment) \(width)"
                    let box = try XCTUnwrap(pages.flatMap(\.blocks).lazy
                        .compactMap { block -> HwpTextboxFrame? in
                            guard case let .textbox(textbox) = block.payload else { return nil }
                            return textbox
                        }.first)
                    expect(box.paragraphs.map(Support.text)).to(
                        equal([String(digits.prefix(20))]), description: name
                    )
                    let markers = Self.markerPositions(in: box)
                    expect(markers.count).to(equal(1), description: name)
                    expect(box.shapes.count).to(equal(1), description: name)
                    let marker = try XCTUnwrap(markers.first)
                    let shape = try XCTUnwrap(box.shapes.first)
                    expect(shape.rect.minX).to(beCloseTo(marker.x, within: 0.1), description: name)
                }
            }
        }

        /// 빈칸을 벌려 그리는 줄에서도 개체는 그려진 제 글자에 놓인다. 옆 캡션은 둘째 줄부터 가려진다.
        func testInlineObjectFollowsTheLineSpreadWhenDrawn() async throws {
            for direction in [Support.Direction.top, .left] {
                for alignment in [UInt32(0), 3, 4, 5] {
                    for suffix in ["", String(repeating: " word", count: 30)] {
                        var paragraph = try HwpSynthetic.textParagraph("A B " + suffix)
                        paragraph.paraText?.charArray.insert(.init(type: .extended, value: 11), at: 4)
                        paragraph.ctrlHeaderArray = [
                            .genShapeObject(HwpSynthetic.inlineShapeObject(width: 500, height: 500)),
                        ]
                        let host = Support.host(HwpSynthetic.placed(
                            try Support.table(caption: Support.caption(
                                direction, paragraphs: [paragraph], width: 10000
                            )), treatAsChar: false
                        ))
                        let pages = try await Support.pages(
                            in: [Support.section([host])], index: Self.index(alignment: alignment)
                        )
                        let name = "\(direction) \(alignment) \(suffix.count)"
                        let box = try XCTUnwrap(pages.flatMap(\.blocks).lazy
                            .compactMap { block -> HwpTextboxFrame? in
                                guard case let .textbox(textbox) = block.payload else { return nil }
                                return textbox
                            }.first)
                        let marker = try XCTUnwrap(Self.markerPositions(in: box).first)
                        let shape = try XCTUnwrap(box.shapes.first)
                        expect(marker.x).to(beGreaterThan(10), description: name)
                        expect(shape.rect.minX).to(beCloseTo(marker.x, within: 0.01), description: name)
                    }
                }
            }
        }

        /// 고정 줄 간격이라 줄은 16pt마다 있고, 큰 개체가 든 가운데 줄은 66pt까지 내려가는 세 줄을 옆 캡션으로
        /// 지닌 표의 쪽.
        private static func page(
            tableHeight: UInt32, alignment: CoreHwp.HwpListHeaderVerticalAlignment = .top
        ) async throws -> [Support.Placed] {
            var paragraph = try HwpSynthetic.textParagraph("첫줄\n\n끝줄")
            paragraph.paraText?.charArray.insert(.init(type: .extended, value: 11), at: 3)
            paragraph.ctrlHeaderArray = [
                .genShapeObject(HwpSynthetic.inlineShapeObject(width: 500, height: 5000)),
            ]
            var paraShape = CoreHwp.HwpParaShape(
                property1: 1, marginLeft: 0, lineSpacing: 3200, tabDefId: 0, lineSpacing2: 3200
            )
            paraShape.property3 = 1
            var table = try Support.table(caption: Support.caption(
                .left, paragraphs: [paragraph], width: 20000, verticalAlignment: alignment
            ))
            table.cellArray[0].header.cellProperty?.height = tableHeight
            return try await Support.pages(
                in: [Support.section([
                    Support.host(HwpSynthetic.placed(table, treatAsChar: false)),
                ])],
                index: HwpSynthetic.outlineIndex(paraShapes: [0: paraShape])
            ).flatMap(Support.placed)
        }

        /// 고정 줄 간격에서 큰 개체가 든 줄은 마지막 줄보다 아래로 내려간다. 표 밖으로 나가면 가린다.
        func testTallLineIsCutAtItsOwnBottom() async throws {
            for (height, text) in [(UInt32(4500), "첫줄"), (7000, "첫줄\n\n끝줄")] {
                let page = try await Self.page(tableHeight: height)
                let caption = try XCTUnwrap(page.first { $0.kind == .textbox })
                expect(caption.text.trimmingCharacters(in: .newlines))
                    .to(equal(text), description: "\(height)")
            }
        }

        /// 세로 정렬은 가장 낮은 줄이 아니라 마지막 줄의 아래가 기준이다 — 칸과 같다. 한글 12.30 실측.
        func testSideCaptionIsAlignedByItsLastLine() async throws {
            // 마지막 줄은 42pt에서 끝나고 표는 70pt다.
            for (alignment, offset) in [
                (CoreHwp.HwpListHeaderVerticalAlignment.top, CGFloat(0)), (.center, 14), (.bottom, 28),
            ] {
                let page = try await Self.page(tableHeight: 7000, alignment: alignment)
                let caption = try XCTUnwrap(page.first { $0.kind == .textbox }).frame
                let table = try XCTUnwrap(page.first { $0.kind == .table }).frame
                expect(caption.height).to(beCloseTo(42, within: 0.01))
                expect(caption.minY - table.minY)
                    .to(beCloseTo(offset, within: 0.01), description: "\(alignment)")
            }
        }

        /// 뒷줄을 자르고 남은 줄이 한 줄로 그려지면 개체도 그 줄에 놓인다. 셋째 줄에는 폭이 넓은 개체가 있다.
        func testInlineObjectFollowsLinesThatFoldAfterTheCut() async throws {
            for alignment in [UInt32(1), 2, 3] {
                var paragraph = try HwpSynthetic.columnCacheParagraph("", segments: [
                    .init(textIndex: 0, location: 0, height: 1000, width: 10000),
                    .init(textIndex: 11, location: 1600, height: 1000, width: 10000),
                    .init(textIndex: 19, location: 3200, height: 1000, width: 10000),
                ])
                paragraph.paraText?.charArray = Array(
                    repeating: CoreHwp.HwpChar(type: .char, value: "가".utf16.first ?? 0), count: 11
                ) + Array(repeating: CoreHwp.HwpChar(type: .extended, value: 11), count: 2)
                paragraph.ctrlHeaderArray = [700, 9800].map {
                    .genShapeObject(HwpSynthetic.inlineShapeObject(width: $0, height: 500))
                }
                var table = try Support.table(caption: Support.caption(
                    .left, paragraphs: [paragraph], width: 10000
                ))
                table.cellArray[0].header.cellProperty?.height = 3000
                let pages = try await Support.pages(
                    in: [Support.section([Support.host(HwpSynthetic.placed(table, treatAsChar: false))])],
                    index: Self.index(alignment: alignment)
                )
                let box = try XCTUnwrap(pages.flatMap(\.blocks).lazy.compactMap { block -> HwpTextboxFrame? in
                    guard case let .textbox(textbox) = block.payload else { return nil }
                    return textbox
                }.first)
                let marker = try XCTUnwrap(Self.markerPositions(in: box).first)
                let shape = try XCTUnwrap(box.shapes.first)
                expect(box.paragraphs.map { Support.text(of: $0).count }).to(equal([11]), description: "\(alignment)")
                expect(shape.rect.minX).to(beCloseTo(marker.x, within: 0.1), description: "\(alignment)")
                expect(abs(shape.rect.maxY - marker.y)).to(beLessThan(2), description: "\(alignment)")
            }
        }
    }
#endif
