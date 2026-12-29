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
        /// 되풀이할 제목에서 행 아래로 나간 줄까지의 높이.
        var headerExtent: CGFloat

        /// 앞에서 센 행 `count`개의 각주.
        func notes(through count: Int) -> CGFloat {
            notes[..<count].reduce(0, +)
        }

        func height(_ range: Range<Int>) -> CGFloat {
            heights[range].reduce(0, +) + spacing * CGFloat(max(0, range.count - 1))
        }

        /// `start`번째 행부터 싣는 뒤 단. 제목을 되풀이하면 그 줄이 각주를 막는다.
        func laterColumn(from start: Int) -> HwpTableNotePlan.LaterColumn {
            let notes = notes(through: start + 1)
            guard start >= headerRows, headerHeight + heights[start] + notes <= 100, headerExtent + notes <= 100
            else { return .init(height: 100) }
            return .init(height: 100 - headerHeight, noteRoom: 100 - headerExtent)
        }

        /// 단마다 끝을 하나씩 바꿔 가며 실어 본 가장 많은 행. `room`은 첫 단의 높이고, nil이면 뒤 단부터 싣는다.
        func mostRows(
            from start: Int = 0, room: CGFloat?, laterCount: Int, noteRoom: CGFloat = .infinity
        ) -> Int {
            guard start < heights.count, room != nil || laterCount > 0 else { return start }
            let column = room.map { .init(height: $0) } ?? laterColumn(from: start)
            let height = column.height
            let noteRoom = min(noteRoom, column.noteRoom)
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
            let headerHeight = hasHeader ? CGFloat(Int.random(in: 1 ... 6, using: &random) * 10) : 0
            return Sample(
                heights: heights,
                notes: heights.map { _ in
                    CGFloat(Int.random(in: 0 ... 3, using: &random) == 0
                        ? Int.random(in: 1 ... 6, using: &random) * 10 : 0)
                },
                spacing: hasSpacing ? CGFloat(Int.random(in: 1 ... 6, using: &random) * 10) : 0,
                headerRows: hasHeader ? Int.random(in: 0 ... 3, using: &random) : 0,
                headerHeight: headerHeight,
                headerExtent: hasHeader ? max(headerHeight, CGFloat(Int.random(in: 5 ... 9, using: &random) * 10)) : 0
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
            let groups = HwpTableRowGroups(rows: frames, columnHeight: 100)
            func plan(laterCount: Int, limit: CGFloat = .infinity) -> HwpTableNotePlan {
                HwpTableNotePlan(
                    rows: frames[...], reach: room + CGFloat(laterCount) * 100, noteLimit: limit,
                    later: .init(count: laterCount) { start, _, notes in
                        expect(notes) == sample.notes(through: start + 1)
                        return sample.laterColumn(from: start)
                    },
                    group: groups.first(at:), notes: sample.notes(through:)
                )
            }
            let name = "\(sample) \(room) \(laterCount)"
            let longest = plan(laterCount: 0).segment(room: room, noteRoom: .infinity)
            let (plan, brief) = (plan(laterCount: laterCount), plan(laterCount: laterCount, limit: 100))
            let chosen = plan.segment(room: room, noteRoom: .infinity)
            expect(brief.segment(room: room, noteRoom: .infinity) == chosen).to(beTrue(), description: name)
            expect(brief.holdsNotes).to(equal(plan.holdsNotes), description: name)
            expect(chosen == nil).to(equal(longest == nil), description: name)
            guard let longest, let chosen else { continue }
            // 이 쪽에 실릴 각주가 없으면 이 단을 채우기만 한다.
            guard plan.holdsNotes else {
                expect(chosen).to(equal(longest), description: name)
                continue
            }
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

    /// 뒤 단에 되풀이할 제목의 줄이 각주를 막는 자리에서 이 단을 끝내지 않는다.
    func testEndsWhereTheHeaderOfTheNextColumnLeavesRoomForTheNotes() {
        let frames = rows([150, 25, 20, 20])
        let groups = HwpTableRowGroups(rows: frames, columnHeight: 200)
        for (noteRoom, count) in [(CGFloat(20), 2), (.infinity, 1)] {
            let plan = HwpTableNotePlan(
                rows: frames[...], reach: 400, noteLimit: .infinity,
                later: .init(count: 1) { start, _, _ in
                    start == 1 ? .init(height: 140, noteRoom: noteRoom) : .init(height: 200)
                },
                group: groups.first(at:),
                notes: { [0, 0, 0, 24, 40][$0] }
            )
            expect(plan.segment(room: 200, noteRoom: .infinity)?.maximumRowCount).to(equal(count))
        }
    }

    /// 이 단을 건너뛰어야 더 실리면 이 단에는 싣지 않는다.
    func testSkipsTheColumnWhenItHoldsMore() {
        let frames = rows([20, 30, 40])
        let groups = HwpTableRowGroups(rows: frames, columnHeight: 100)
        func segment(noteRoom: CGFloat) -> HwpTableNotePlan.Segment? {
            let plan = HwpTableNotePlan(
                rows: frames[...], reach: 160, noteLimit: .infinity,
                later: .init(count: 1) { _, _, _ in .init(height: 120) },
                group: groups.first(at:),
                notes: { $0 == 3 ? 30 : 0 }
            )
            return plan.segment(room: 40, noteRoom: noteRoom, skipsColumn: true)
        }
        // 20pt 행을 이 단에 실으면 각주 자리가 20pt만 남는다.
        expect(segment(noteRoom: 30)).to(beNil())
        // 앞 단에 놓은 조각이 각주를 막으면 건너뛰어도 끝 행이 안 실린다.
        expect(segment(noteRoom: 10)) == .init(height: 20, maximumRowCount: 1, groups: [0: groups.first(at: 0)])
    }

    /// 낮은 행 사이가 넓게 벌어진 큰 표에서도 이 쪽에 실릴 수 있는 행까지만 각주를 잰다.
    func testMeasuresOnlyTheRowsThatCanFit() {
        let frames = rows(Array(repeating: 0.01, count: 5000), spacing: 30)
        let groups = HwpTableRowGroups(rows: frames, columnHeight: 100)
        for laterCount in 0 ... 3 {
            var count = 0
            _ = HwpTableNotePlan(
                rows: frames[...], reach: 100 + CGFloat(laterCount) * 100, noteLimit: 100,
                later: .init(count: laterCount) { _, _, _ in .init(height: 100) },
                group: groups.first(at:),
                notes: { _ in
                    count += 1
                    return 0
                }
            )
            // 한 단에 네 행이 실린다.
            expect(count).to(beGreaterThanOrEqualTo((laterCount + 1) * 4), description: "\(laterCount)")
            expect(count).to(beLessThanOrEqualTo((laterCount + 1) * 5 + 1), description: "\(laterCount)")
        }
    }

    /// 각주만으로 단을 넘긴 뒤의 덩어리는 고르지도 재지도 않는다.
    func testStopsWhereTheNotesOverflowTheColumn() {
        let frames = rows(Array(repeating: 1, count: 90))
        let groups = HwpTableRowGroups(rows: frames, columnHeight: 100)
        var asked: [Int] = []
        let plan = HwpTableNotePlan(
            rows: frames[...], reach: 100, noteLimit: 100,
            group: { start in
                asked.append(start)
                return groups.first(at: start)
            },
            notes: { CGFloat($0) * 24 }
        )
        expect(asked) == [0, 1, 2, 3, 4]
        expect(plan.segment(room: 100, noteRoom: .infinity)?.maximumRowCount) == 4
    }
}
