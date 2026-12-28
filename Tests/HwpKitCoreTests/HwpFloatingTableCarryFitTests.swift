import CoreGraphics
@testable import CoreHwp
import Foundation
@testable import HwpKitCore
import Nimble
import XCTest

#if canImport(CoreText)
    /// 쪽 끝에 꼭 맞는 글 앞·뒤로 표 (PR 리뷰).
    final class HwpFloatingTableCarryFitTests: XCTestCase {
        private typealias Support = TablePageBreakSupport

        /// 표가 쪽에 들어가면 그 자리에, 아니면 다음 쪽에 놓이고, 어느 쪽이든 뒤 글은 밀리지 않는다. 들어가는지를 놓을 때 한 번 더
        /// 셈하면 본문 하단에 꼭 맞는 표가 소수의 끝자리 때문에 본문 흐름을 통째로 다음 쪽으로 넘긴다.
        func testATableThatJustFitsDoesNotPushTheText() async throws {
            for pageBreakProperty in [0, 1, 2] as [UInt32] {
                for textWrap in [.inFrontOfText, .behindText] as [CoreHwp.HwpCommonCtrlTextWrap] {
                    // 표의 자리는 글 다섯 줄 아래의 104.80pt다.
                    for height in [10478, 10479, 10480, 10483, 10490] as [CoreHwp.HWPUNIT] {
                        let table = try Support.host(
                            rowHeights: [height], cells: [Support.lines("칸", 1)],
                            pageBreakProperty: pageBreakProperty, textWrap: textWrap
                        ) { $0.commonCtrlProperty.marginArray = [0, 0, 0, 0] }
                        let pages = try await Support.pages(
                            bodyParagraphs: Support.lines("앞", 5) + [table] + Support.lines("뒤", 3)
                        )
                        let label = "나눔 \(pageBreakProperty), \(textWrap), 높이 \(height)"
                        let room = try XCTUnwrap(pages[0].blocks.first {
                            $0.attributedString?.string.hasPrefix("앵커") ?? false
                        }).frame.minY
                        expect(Support.bodyBottom(of: pages[0]) - room)
                            .to(beCloseTo(104.8, within: 1e-6), description: label)
                        expect(Support.texts(on: pages[0]).last).to(equal("뒤 2"), description: label)
                        // '나눔'은 넘치는 만큼 갈라 첫 쪽부터 놓는다.
                        if height <= 10480 || pageBreakProperty != 2 {
                            expect(pages.map { Support.tables(on: $0).count })
                                .to(equal(height <= 10480 ? [1] : [0, 1]), description: label)
                        }
                    }
                }
            }
        }

        /// 여러 쪽에 걸친 한 행의 이어지는 조각들 — 제목이 있는가와, 첫 글줄의 글자 상자가 조각 안에 있는가. 칸의 글은 모두
        /// `size`pt 한 줄 문단이다.
        private static func continuations(
            header: Int, size: Int32, spacing rule: HwpLineSpacingRule
        ) async throws -> [(repeatsHeader: Bool, holdsFirstLine: Bool)] {
            let index = HwpIndex(
                charShapes: [0: try HwpNumberingHeadingRenderTests.charShape(baseSize: size * 100)],
                paraShapes: [0: LineBoxFixtures.paraShape(rule: rule)],
                borderFills: [:], tabDefs: [:], styles: [:], bullets: [:], numberings: [:],
                binData: [:], faceNamesKorean: [:], faceNamesEnglish: [:], faceNamesChinese: [:],
                faceNamesJapanese: [:], faceNamesEtc: [:], faceNamesSymbol: [:], faceNamesUser: [:]
            )
            let paginator = try HwpPaginator(
                sections: [HwpSynthetic.section(
                    firstParagraphControls: [.section(HwpSynthetic.sectionDef(pageHeight: 30000))],
                    bodyParagraphs: [TablePageBreakSupport.host(
                        rowHeights: [CoreHwp.HWPUNIT(header * 100), 60000],
                        cells: [
                            TablePageBreakSupport.lines("제목", 1), TablePageBreakSupport.lines("글", 30),
                        ],
                        pageBreakProperty: 1, headerRowCount: 1, textWrap: .inFrontOfText
                    )]
                )],
                index: index, fontResolver: .testDeterministic
            )
            var pieces: [(Bool, Bool)] = []
            for number in 0 ..< 60 {
                guard let page = try await paginator.page(at: number) else { break }
                for piece in TablePageBreakSupport.tables(on: page) {
                    let paragraphs = piece.table.rows.flatMap(\.cells).flatMap(\.paragraphs)
                    let lines = paragraphs.filter { $0.attributedString.string.hasPrefix("글") }
                    guard let first = lines.first else { continue }
                    pieces.append((
                        lines.count < paragraphs.count,
                        first.rect.minY + CGFloat(size) <= piece.frame.height + 0.5
                    ))
                }
            }
            return pieces
        }

        /// 되풀이한 제목 아래에 한 줄이라도 들어가면 제목을 뺀 조각을 만들지 않는다 (한글 12.30 실측) — 뒤 줄의 줄 간격만
        /// 조각을 넘는 것은 까닭이 아니다. 단 안쪽은 195.14pt다. 제목을 빼면 남은 행이 통째로 놓이는 마지막 조각은 보지 않는다.
        func testTheHeaderIsRepeatedWhileTheFirstLineFits() async throws {
            // 앞 조각에서 넘어온 줄 간격 아래에도 한 줄이 제 줄 간격까지 들어가는 높이까지다.
            for header in stride(from: 20, through: 173, by: 3) {
                let pieces = try await Self.continuations(
                    header: header, size: 10, spacing: .init(kind: .percent, value: 160)
                )
                expect(pieces.count).to(beGreaterThan(2), description: "제목 \(header)pt")
                expect(pieces.dropFirst().dropLast().allSatisfy(\.repeatsHeader))
                    .to(beTrue(), description: "제목 \(header)pt: \(pieces)")
            }
        }

        /// 줄 간격이 글자보다 좁아 줄의 자리는 들어가도 글자는 안 들어가면 그 조각에는 되풀이하지 않는다 (PR 리뷰) — 글자가
        /// 조각 밖의 각주 위에 그려진다. 글자까지 들어가면 되풀이한다.
        func testTheHeaderIsLeftOutWhenTheFirstLineIsDrawnBelowThePiece() async throws {
            for (size, spacing) in [(20, 10), (30, 15), (10, 5)] as [(Int32, CGFloat)] {
                for header in stride(from: 150, through: 192, by: 3) {
                    let pieces = try await Self.continuations(
                        header: header, size: size, spacing: .init(kind: .fixed, value: spacing)
                    )
                    let label = "\(size)pt 글자, 제목 \(header)pt: \(pieces)"
                    let fits = CGFloat(header) + CGFloat(size) <= 195.14
                    expect(pieces.count).to(beGreaterThan(fits ? 2 : 0), description: label)
                    expect(pieces.allSatisfy(\.holdsFirstLine)).to(beTrue(), description: label)
                    expect(pieces.dropFirst().dropLast().allSatisfy { $0.repeatsHeader == fits })
                        .to(beTrue(), description: label)
                }
            }
        }
    }
#endif
