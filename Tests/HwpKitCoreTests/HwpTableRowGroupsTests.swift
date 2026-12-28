import CoreGraphics
@testable import HwpKitCore
import Nimble
import XCTest

/// 갈리지 않는 행들의 묶음을, 앞에서부터 한 행씩 이어 본 답과 견준다.
final class HwpTableRowGroupsTests: XCTestCase {
    /// 높이가 `heights`이고 첫 칸이 `spans`행에 걸친 행들.
    private func rows(_ heights: [CGFloat], spans: [Int]) -> [HwpTableRowFrame] {
        var tops: [CGFloat] = [0]
        for height in heights {
            tops.append((tops.last ?? 0) + height)
        }
        return heights.indices.map { index in
            let end = min(heights.count, index + spans[index])
            return HwpTableRowFrame(
                rowFrame: CGRect(x: 0, y: tops[index], width: 100, height: heights[index]),
                cells: [HwpTableCellFrame(
                    cellFrame: CGRect(x: 0, y: tops[index], width: 100, height: tops[end] - tops[index]),
                    row: index, column: 0, rowSpan: end - index, columnSpan: 1, paragraphs: [],
                    borders: .uniform(width: 0, color: HwpRGBColor(red: 0, green: 0, blue: 0)), fillColor: nil
                )]
            )
        }
    }

    /// `start`번째 행부터, 앞 행들의 합친 칸이 걸친 행을 이어 센 수.
    private func chainedCount(_ spans: [Int], from start: Int) -> Int {
        var end = start + 1
        var index = start
        while index < end {
            end = min(spans.count, max(end, index + spans[index]))
            index += 1
        }
        return end - start
    }

    /// 첫 행의 칸이 걸친 행 가운데, 그 칸보다 더 내려가는 칸이 시작하기 앞까지의 수.
    private func spannedCount(_ spans: [Int], from start: Int) -> Int {
        let end = min(spans.count, start + spans[start])
        return (start + 1 ..< max(start + 1, end)).prefix { min(spans.count, $0 + spans[$0]) <= end }.count + 1
    }

    func testGroupsMatchTheRowByRowAnswer() {
        var random = SystemRandomNumberGenerator()
        for _ in 0 ..< 2000 {
            let count = Int.random(in: 1 ... 12, using: &random)
            let heights = (0 ..< count).map { _ in CGFloat(Int.random(in: 1 ... 5, using: &random) * 10) }
            let spans = (0 ..< count).map { _ in
                Bool.random(using: &random) ? 1 : Int.random(in: 1 ... 5, using: &random)
            }
            let frames = rows(heights, spans: spans)
            var groups = HwpTableRowGroups(rows: frames, columnHeight: 100)
            // 나뉜 행을 되돌려 놓아도 같다.
            let cut = Int.random(in: 0 ..< count, using: &random)
            groups.replace(at: cut, with: rows([1], spans: [1])[0])
            groups.replace(at: cut, with: frames[cut])
            for index in 0 ..< count {
                let name = "\(heights) \(spans) \(index)"
                let counts = [chainedCount(spans, from: index), spannedCount(spans, from: index)]
                let isMerged = frames[index].cells[0].rowSpan > 1
                let fitting = isMerged ? counts.filter { heights[index ..< index + $0].reduce(0, +) <= 100 } : []
                // 걸친 행보다 짧은 묶음도 그 칸의 높이를 쓴다.
                let spanned = frames[index].cells[0].cellFrame.height
                let expected = fitting.filter { _ in spanned <= 100 }
                expect(groups.merged(at: index).map(\.count)).to(equal(expected), description: name)
                let first = groups.first(at: index)
                expect(first.count).to(equal(expected.first ?? 1), description: name)
                expect(first.isMerged).to(equal(!expected.isEmpty), description: name)
                let height = heights[index ..< index + first.count].reduce(0, +)
                expect(first.height).to(
                    equal(first.isMerged ? max(height, spanned) : heights[index]), description: name
                )
            }
        }
    }

    /// 첫 행의 칸이 걸친 행이라도, 더 내려가는 칸 때문에 묶음에 못 든 행은 제 줄이 들어가는지 본다.
    func testRowSpannedByAShorterGroupFitsItsOwnLine() {
        for lineHeight in [CGFloat(40), 80] {
            var frames = rows([20, 20, 20, 20], spans: [3, 3, 1, 1])
            let line = HwpLineFrame(
                origin: .zero, width: 50, baseline: 10, attributedRange: NSRange(location: 0, length: 1),
                boxHeight: lineHeight
            )
            let cell = frames[2].cells[0]
            frames[2] = HwpTableRowFrame(rowFrame: frames[2].rowFrame, cells: [HwpTableCellFrame(
                cellFrame: cell.cellFrame, row: 2, column: 1, rowSpan: 1, columnSpan: 1,
                paragraphs: [HwpLaidOutParagraph(
                    attributedString: NSAttributedString(string: "큰"),
                    frame: HwpParagraphFrame(totalHeight: 20, lines: [line]), rect: cell.cellFrame, paragraphId: 1
                )],
                borders: cell.borders, fillColor: nil
            )])
            // 이어진 칸들은 단보다 길어 첫 행의 칸만 묶는다.
            let groups = HwpTableRowGroups(rows: frames, columnHeight: lineHeight == 80 ? 90 : 70)
            expect(groups.first(at: 0).count) == 1
            let fill = HwpTableSplitter.fillSegment(rows: frames[...], remaining: 90, groups: groups)
            expect(fill.consumed).to(equal(lineHeight == 80 ? 2 : 4), description: "\(lineHeight)")
        }
    }

    /// 합친 칸이 한 행씩 어긋나게 끝까지 이어져도 행마다 한 번씩만 센다.
    func testStaggeredChainIsCountedOnce() {
        let count = 20000
        let start = ContinuousClock.now
        let groups = HwpTableRowGroups(
            rows: rows(Array(repeating: 0.05, count: count), spans: Array(repeating: 2, count: count)),
            columnHeight: 2000
        )
        expect(groups.first(at: 0).count) == count
        expect(groups.first(at: count / 2).count) == count / 2
        // 행마다 끝까지 다시 세면 몇 분이 걸린다.
        expect(ContinuousClock.now - start) < .seconds(20)
    }
}
