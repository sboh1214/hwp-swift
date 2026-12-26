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

    /// 높이가 `heights`인 행들.
    private func rows(_ heights: [CGFloat]) -> [HwpTableRowFrame] {
        var top: CGFloat = 0
        return heights.enumerated().map { index, height in
            defer { top += height }
            let rect = CGRect(x: 0, y: top, width: 100, height: height)
            return HwpTableRowFrame(rowFrame: rect, cells: [HwpTableCellFrame(
                cellFrame: rect, row: index, column: 0, rowSpan: 1, columnSpan: 1, paragraphs: [],
                borders: .uniform(width: 0, color: HwpRGBColor(red: 0, green: 0, blue: 0)), fillColor: nil
            )])
        }
    }

    /// 단마다 끝을 하나씩 바꿔 가며 실어 본 가장 많은 행. `header`는 제목 행의 수와 되풀이할 높이다 — 제목을 다
    /// 실은 뒤에 시작하는 뒤 단에 든다.
    private func mostRows(
        _ heights: [CGFloat], notes: [CGFloat], rooms: [CGFloat], header: (rows: Int, height: CGFloat),
        from start: Int = 0, noteRoom: CGFloat = .infinity, minimum: Int = 1
    ) -> Int {
        guard var room = rooms.first, start < heights.count else { return start }
        // 첫 단에서만 적어도 한 행을 싣는다.
        if minimum == 0, start >= header.rows {
            room -= header.height
        }
        var best = start
        for end in start + minimum ..< heights.count + 1 {
            let height = heights[start ..< end].reduce(0, +)
            let used = notes[..<end].reduce(0, +)
            guard height + used <= room, end == start || used <= noteRoom else { break }
            best = max(best, mostRows(
                heights, notes: notes, rooms: Array(rooms.dropFirst()), header: header, from: end,
                noteRoom: min(noteRoom, room - height), minimum: 0
            ))
        }
        return best
    }

    func testFillsThePageAsMuchAsPossible() {
        var random = Random(state: 7)
        var reservedCounts = [0, 0, 0, 0]
        for round in 0 ..< 6000 {
            let heights = (0 ..< Int.random(in: 1 ... 9, using: &random)).map { _ in
                CGFloat(Int.random(in: 1 ... 5, using: &random) * 10)
            }
            let notes = heights.map { _ in
                CGFloat(Int.random(in: 0 ... 3, using: &random) == 0
                    ? Int.random(in: 1 ... 6, using: &random) * 10 : 0)
            }
            let room = CGFloat(Int.random(in: 3 ... 10, using: &random) * 10)
            let header = round % 8 < 4 ? (rows: 0, height: 0) : (
                rows: Int.random(in: 0 ... 3, using: &random),
                height: CGFloat(Int.random(in: 1 ... 6, using: &random) * 10)
            )
            let later = HwpTableNotePlan.LaterColumns(
                count: round % 4, height: 100, repeatedHeight: header.height, headerRowsLeft: header.rows
            )
            let frames = rows(heights)
            let plan = HwpTableNotePlan(
                rows: frames[...], first: HwpTableSplitter.firstGroup(frames[...], capacity: 100),
                columnHeight: 100, reach: room + CGFloat(later.count) * 100
            ) { notes[..<$0].reduce(0, +) }
            let name = "\(heights) \(notes) \(room) \(later)"
            let longest = plan.segment(room: room, noteRoom: .infinity)
            let chosen = plan.segment(room: room, noteRoom: .infinity, later: later)
            expect(chosen == nil).to(equal(longest == nil), description: name)
            guard let longest, let chosen else { continue }
            // 고른 조각을 싣고 뒤 단을 채우면 가장 많은 행이 실린다.
            let height = heights[..<chosen.maximumRowCount].reduce(0, +)
            expect(chosen.height).to(equal(height), description: name)
            let laterRooms = Array(repeating: CGFloat(100), count: later.count)
            let reached = mostRows(
                heights, notes: notes, rooms: laterRooms, header: header, from: chosen.maximumRowCount,
                noteRoom: room - height, minimum: 0
            )
            expect(reached).to(
                equal(mostRows(heights, notes: notes, rooms: [room] + laterRooms, header: header)),
                description: name
            )
            expect(chosen.maximumRowCount) <= longest.maximumRowCount
            reservedCounts[later.count] += chosen.maximumRowCount < longest.maximumRowCount ? 1 : 0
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
                columnHeight: 100, reach: 140
            ) { $0 == 3 ? 30 : 0 }
            return plan.segment(
                room: 40, noteRoom: noteRoom, later: .init(count: 1, height: 120), skipsColumn: true
            )
        }
        // 20pt 행을 이 단에 실으면 각주 자리가 20pt만 남는다.
        expect(segment(noteRoom: 30)).to(beNil())
        // 앞 단에 놓은 조각이 각주를 막으면 건너뛰어도 끝 행이 안 실린다.
        expect(segment(noteRoom: 10)) == .init(height: 20, maximumRowCount: 1)
    }
}
