import CoreGraphics
@testable import HwpKitCore
import Nimble
import XCTest

/// 각주가 달린 표의 조각을 끝낼 행을, 모든 경우를 세어 본 답과 견준다.
final class HwpTableNotePlanTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    /// 높이가 `heights`인 행들. 사이는 `spacing`만큼 벌어진다.
    private func rows(_ heights: [CGFloat], spacing: CGFloat = 0) -> [HwpTableRowFrame] {
        var top: CGFloat = 0
        return heights.enumerated().map { index, height in
            defer { top += height + spacing }
            let rect = CGRect(x: 0, y: top, width: 100, height: height)
            return HwpTableRowFrame(rowFrame: rect, cells: [HwpTableCellFrame(
                cellFrame: rect, row: index, column: 0, rowSpan: 1, columnSpan: 1, paragraphs: [],
                borders: .uniform(width: 0, color: HwpRGBColor(red: 0, green: 0, blue: 0)), fillColor: nil
            )])
        }
    }

    /// 표 하나와 뒤 단의 규칙. 뒤 단은 100pt고, 제목 행 `headerRows`개를 다 실은 뒤에 시작하는 단은 제목을
    /// 되풀이한다. 첫 행과 그 각주가 함께 안 들어가면 되풀이하지 않는다.
    private struct Sample {
        var heights: [CGFloat]
        var notes: [CGFloat]
        var spacing: CGFloat
        var headerRows: Int
        var headerHeight: CGFloat

        /// 앞에서 센 행 `count`개의 각주.
        func notes(through count: Int) -> CGFloat {
            notes[..<count].reduce(0, +)
        }

        func height(_ range: Range<Int>) -> CGFloat {
            heights[range].reduce(0, +) + spacing * CGFloat(max(0, range.count - 1))
        }

        func laterHeight(from start: Int) -> CGFloat {
            start >= headerRows && headerHeight + heights[start] + notes(through: start + 1) <= 100
                ? 100 - headerHeight : 100
        }

        /// 단마다 끝을 하나씩 바꿔 가며 실어 본 가장 많은 행. `room`은 첫 단의 높이고, nil이면 뒤 단부터 싣는다.
        func mostRows(
            from start: Int = 0, room: CGFloat?, laterCount: Int, noteRoom: CGFloat = .infinity
        ) -> Int {
            guard start < heights.count, room != nil || laterCount > 0 else { return start }
            let height = room ?? laterHeight(from: start)
            var best = start
            // 첫 단에서만 적어도 한 행을 싣는다.
            for end in start + (room == nil ? 0 : 1) ..< heights.count + 1 {
                let (used, notes) = (self.height(start ..< end), notes(through: end))
                guard used + notes <= height, end == start || notes <= noteRoom else { break }
                best = max(best, mostRows(
                    from: end, room: nil, laterCount: room == nil ? laterCount - 1 : laterCount,
                    noteRoom: min(noteRoom, height - used)
                ))
            }
            return best
        }

        static func random(using random: inout Random, hasHeader: Bool, hasSpacing: Bool) -> Sample {
            let heights = (0 ..< Int.random(in: 1 ... 9, using: &random)).map { _ in
                CGFloat(Int.random(in: 1 ... 5, using: &random) * 10)
            }
            return Sample(
                heights: heights,
                notes: heights.map { _ in
                    CGFloat(Int.random(in: 0 ... 3, using: &random) == 0
                        ? Int.random(in: 1 ... 6, using: &random) * 10 : 0)
                },
                spacing: hasSpacing ? CGFloat(Int.random(in: 1 ... 6, using: &random) * 10) : 0,
                headerRows: hasHeader ? Int.random(in: 0 ... 3, using: &random) : 0,
                headerHeight: hasHeader ? CGFloat(Int.random(in: 1 ... 6, using: &random) * 10) : 0
            )
        }
    }

    func testFillsThePageAsMuchAsPossible() {
        var random = Random(state: 7)
        var reservedCounts = [0, 0, 0, 0]
        for round in 0 ..< 8000 {
            let laterCount = round % 4
            let sample = Sample.random(using: &random, hasHeader: round % 8 > 3, hasSpacing: round % 16 > 7)
            let room = CGFloat(Int.random(in: 3 ... 10, using: &random) * 10)
            let frames = rows(sample.heights, spacing: sample.spacing)
            func plan(laterCount: Int) -> HwpTableNotePlan {
                HwpTableNotePlan(
                    rows: frames[...], first: HwpTableSplitter.firstGroup(frames[...], capacity: 100),
                    columnHeight: 100, reach: room + CGFloat(laterCount) * 100,
                    later: .init(count: laterCount) { start, notes in
                        expect(notes) == sample.notes(through: start + 1)
                        return sample.laterHeight(from: start)
                    },
                    notes: { $0.map(sample.notes(through:)) }
                )
            }
            let name = "\(sample) \(room) \(laterCount)"
            let longest = plan(laterCount: 0).segment(room: room, noteRoom: .infinity)
            let chosen = plan(laterCount: laterCount).segment(room: room, noteRoom: .infinity)
            expect(chosen == nil).to(equal(longest == nil), description: name)
            guard let longest, let chosen else { continue }
            // 고른 조각을 싣고 뒤 단을 채우면 가장 많은 행이 실린다.
            let height = sample.height(0 ..< chosen.maximumRowCount)
            expect(chosen.height).to(equal(height), description: name)
            let reached = sample.mostRows(
                from: chosen.maximumRowCount, room: nil, laterCount: laterCount, noteRoom: room - height
            )
            expect(reached).to(
                equal(sample.mostRows(room: room, laterCount: laterCount)), description: name
            )
            expect(chosen.maximumRowCount) <= longest.maximumRowCount
            reservedCounts[laterCount] += chosen.maximumRowCount < longest.maximumRowCount ? 1 : 0
        }
        expect(reservedCounts[0]) == 0
        expect(reservedCounts[1...].min()) > 20
    }

    /// 이 단을 건너뛰어야 더 실리면 이 단에는 싣지 않는다.
    func testSkipsTheColumnWhenItHoldsMore() {
        let frames = rows([20, 30, 40])
        func segment(noteRoom: CGFloat) -> HwpTableNotePlan.Segment? {
            let plan = HwpTableNotePlan(
                rows: frames[...], first: HwpTableSplitter.firstGroup(frames[...], capacity: 100),
                columnHeight: 100, reach: 160, later: .init(count: 1) { _, _ in 120 },
                notes: { $0.map { $0 == 3 ? 30 : 0 } }
            )
            return plan.segment(room: 40, noteRoom: noteRoom, skipsColumn: true)
        }
        // 20pt 행을 이 단에 실으면 각주 자리가 20pt만 남는다.
        expect(segment(noteRoom: 30)).to(beNil())
        // 앞 단에 놓은 조각이 각주를 막으면 건너뛰어도 끝 행이 안 실린다.
        expect(segment(noteRoom: 10)) == .init(height: 20, maximumRowCount: 1)
    }

    /// 먼저 저장된 뒤 행의 각주가 다음 쪽으로 이어지면, 그 행까지 실을 때의 각주가 앞 행까지만 실을 때보다 적다.
    func testFindsMoreRowsWhoseNotesTakeLess() {
        var random = Random(state: 11)
        var shrinkingCount = 0
        for _ in 0 ..< 2000 {
            let frames = rows((0 ..< Int.random(in: 2 ... 7, using: &random)).map { _ in
                CGFloat(Int.random(in: 1 ... 3, using: &random) * 10)
            })
            let notes = frames.map { _ in CGFloat(Int.random(in: 0 ... 6, using: &random) * 10) }
            let plan = HwpTableNotePlan(
                rows: frames[...], first: HwpTableSplitter.firstGroup(frames[...], capacity: 100),
                columnHeight: 100, reach: 100, notes: { $0.map { notes[$0 - 1] } }
            )
            let fitting = frames.indices.filter { frames[$0].rowFrame.maxY + notes[$0] <= 100 }
            expect(plan.segment(room: 100, noteRoom: .infinity)?.maximumRowCount)
                .to(equal(fitting.last.map { $0 + 1 }), description: "\(frames.map(\.rowFrame.height)) \(notes)")
            shrinkingCount += fitting.last.map { $0 + 1 > fitting.count } == true ? 1 : 0
        }
        expect(shrinkingCount) > 100
    }
}
