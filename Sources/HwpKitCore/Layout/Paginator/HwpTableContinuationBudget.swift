/// 쪽 끝에서 나뉜 표들이 문서 하나에서 나눠 쓰는, 이어지는 조각의 몫.
///
/// 이어지는 조각은 앞 조각에 있던 것을 다시 만든다 — 되풀이한 제목의 칸과, 쪽 끝에서 갈린 행·병합 칸과, 쪽보다 커서
/// 조각마다 잘리는 그림이다. 그래서 칸이 많은 행 하나나 병합 칸 1,000개가 걸친 큰 행 하나, 큰 그림 1,000개를 겹쳐 둔 칸
/// 하나면 작은 문서도 쪽마다 그만큼을 새로 만든다. 표마다의 조각 상한
/// (`HwpTableLayout.maximumTableSegments`)은 칸 수를 보지 않으므로 앞 조각과 겹치는 칸을 문서 전체에서 센다 (PR 리뷰 —
/// 칸 1,024개짜리 제목과 큰 행 하나로 된 표가 3GB 가까이 썼다).
///
/// 자리 차지 표들과 글 앞·뒤로 표들은 **몫을 따로** 든다. 글 앞·뒤로 표의 조각은 쪽을 확정할 때 놓이므로, 몫이 하나면
/// 자리 차지 표가 다음 쪽으로 넘어가는 사이에 줄어 방금 정한 것과 어긋난다 (PR 리뷰).
struct HwpTableContinuationBudget {
    /// 글 앞·뒤로 표들이 더 낼 수 있는 이어지는 조각 수. 이 표들은 같은 쪽에 겹쳐 이어지므로 표마다의 상한과 쪽 상한만으로는
    /// 조각이 표 수 × 쪽 수까지 는다. 쪽 상한과 같은 자릿수다 — 쪽마다 한 조각꼴이다. 자리 차지 표는 쓰지 않는다.
    var floatingFragments = 10000
    /// 되풀이한 제목에 더 쓸 수 있는 칸 수 (`cellCount`). 모자라면 제목만 뺀다 — 글은 첫 제목에 있다.
    var headerCells = 1 << 17
    /// 앞 조각에서 이어진 칸에 더 쓸 수 있는 몫 (`continuedCount`). 다하면 조각 상한에 걸린 것처럼 표를 거기서 그친다. 쪽 상한
    /// (10,000쪽)까지 쪽마다 칸 13개인 행이 갈려도 남는 크기다.
    var continuedCells = 1 << 17
    /// 되풀이한 제목과 이어진 칸의 테두리 무늬에 더 쓸 수 있는 경로 점 수 (점 하나에 18바이트쯤). 다하면 그 뒤의 조각은 무늬를
    /// 실선으로 긋는다 (`keepsBorderPatterns`).
    var borderPoints = 1 << 23

    /// 칸 하나로 치는 작은 것의 수 — 하나씩 옮긴 개체와 문단, 도형 경로의 점
    private static let partsPerCell = 16

    /// 이어진 칸 하나의 몫. 잘려 두 조각에 모두 실린 그림은 하나마다 새로 만드니 칸처럼 세고, 하나씩 옮긴 개체와 문단은
    /// 열여섯을 칸 하나로 친다 (PR 리뷰).
    ///
    /// 남은 개체는 아래로 가는 차례로 늘어놓아 통째로 넘기므로(`HwpTableCellObjectList`) 보통은 하나씩 옮기는 것이 없다.
    /// 쪽보다 큰 개체나 앞 문단에 걸고 멀리 내려 놓은 개체가 섞이면 그 차례가 막히고, 음수 간격으로 겹쳐 놓인 문단들은
    /// 처음부터 하나씩 본다. 어떻게 섞여도 다시 보는 일이 이 몫을 넘지 않는다.
    static func continuedCount(slicedImages: Int, movedContents: Int) -> Int {
        1 + slicedImages + movedContents / partsPerCell
    }

    /// 앞 조각에 이어 `rows`를 더 낼 수 있는가 — 행 사이에서 나뉘었으면 겹치는 칸이 없어 몫과 상관없다.
    func continues(_ rows: HwpTableRows) -> Bool {
        rows.continuedCellCount == 0 || continuedCells > 0
    }

    /// `rows`의 첫 행부터 조각 하나를 냈다. `headerCells`는 그 위에 되풀이한 제목의 칸 수다 (없으면 0).
    mutating func charge(_ rows: HwpTableRows, headerCells count: Int) {
        continuedCells -= rows.continuedCellCount
        headerCells -= count
    }

    /// 글 앞·뒤로 표의 남은 `rows`를 더 이을 수 있는가.
    func continuesFloating(_ rows: HwpTableRows) -> Bool {
        floatingFragments > 0 && continues(rows)
    }

    /// 글 앞·뒤로 표의 이어지는 조각 하나를 냈다 (`charge`).
    mutating func chargeFloating(_ rows: HwpTableRows, headerCells count: Int) {
        floatingFragments -= 1
        charge(rows, headerCells: count)
    }

    /// 이어지는 조각 하나의 테두리를 무늬 그대로 그릴 수 있는가 — `header`를 되풀이하고 `rows`의 앞에서 `segment`를 담은 것이다.
    ///
    /// 점선·물결은 조각마다 경로를 새로 만든다: 0.1mm 이중 물결은 쪽 높이 한 변에 점이 3만 개라, 열이 촘촘한 큰 행 하나가 쪽마다
    /// 수백 MB를 쓴다 (PR 리뷰). 칸의 몫에서 떼지는 않는다 — 점선 테두리로 된 긴 표가 도중에 끊긴다. 몫이 다하면 반복 상한을
    /// 넘은 무늬처럼 실선으로 그어, 글과 행은 그대로 남는다. 처음 나온 행의 테두리는 파일에 적힌 만큼이라 세지 않는다.
    mutating func keepsBorderPatterns(
        header: HwpTableSplitter.RepeatedHeader?, segment: [HwpTableRowFrame], of rows: HwpTableRows
    ) -> Bool {
        var points = header?.borderPoints ?? 0
        if rows.continuedCellCount > 0, let first = segment.first {
            points += first.cells.reduce(0) { $0 + $1.borders.patternPointCount(around: $1.cellFrame) }
        }
        guard points > 0 else { return true }
        borderPoints = max(0, borderPoints - points)
        return borderPoints > 0
    }

    /// `rows`를 그대로 다시 그릴 때의 칸 수 — 칸 안의 표도 되풀이마다 칸마다 테두리와 글을 새로 그리므로 그 칸까지 센다
    /// (PR 리뷰 — 바깥 칸만 세면 큰 표 하나를 품은 제목 한 칸이 쪽마다 한 칸이다). 칸 안의 개체와 둘째부터의 문단도 하나씩이고,
    /// 글에 건 링크는 줄에 걸친 조각마다, 도형은 경로의 점 열여섯마다 하나씩 더한다.
    static func cellCount(of rows: some Sequence<HwpTableRowFrame>) -> Int {
        rows.reduce(0) { count, row in
            row.cells.reduce(count) { count, cell in
                let textboxes = cell.textboxes.reduce(0) {
                    $0 + 1 + $1.textbox.paragraphs.count + linkCount(of: $1.textbox.paragraphs)
                        + $1.textbox.images.count + shapeCount(of: $1.textbox.shapes)
                }
                let nested = cell.nestedTables.reduce(0) { $0 + cellCount(of: $1.table.rows) }
                return count + max(1, cell.paragraphs.count) + linkCount(of: cell.paragraphs)
                    + cell.images.count + shapeCount(of: cell.shapes) + textboxes + nested
            }
        }
    }

    /// 쪽마다 경로를 새로 만드는 도형들의 몫 (`HwpPaintListBuilder.shapeCommands`) — 점 수만 개짜리 다각형 하나가 칸
    /// 수백 개만큼 쓴다 (PR 리뷰).
    private static func shapeCount(of shapes: [HwpCellShape]) -> Int {
        shapes.reduce(0) { $0 + 1 + $1.geometry.pathPointCount / partsPerCell }
    }

    /// 쪽마다 새로 만드는 링크 영역 수 (`HwpPaintListBuilder`) — 문단 하나에도 수백 개가 들어간다 (PR 리뷰).
    private static func linkCount(of paragraphs: [HwpLaidOutParagraph]) -> Int {
        paragraphs.reduce(0) {
            $0 + HwpDrawnTextLayout.hyperlinkRegions(
                attributedString: $1.attributedString, origin: .zero, lineWidth: $1.rect.width
            ).count
        }
    }
}

/// 자리 차지 표 하나가 앞으로 낼 수 있는 조각의 한도 — 표의 조각 상한과 문서의 몫.
///
/// 실제 배치(`HwpPaginator.appendTableSegments`)와 이 쪽의 뒤 단을 내다보는 `reachOnThisPage`가 **같은 셈**을 쓴다.
/// 내다보기가 한도를 하나라도 빠뜨리면 안 그릴 행의 각주를 싣거나, 이 쪽에서 끝날 표의 각주 자리를 비우지 않는다 (PR 리뷰).
struct HwpTableSegmentLimits {
    /// 더 낼 수 있는 조각 수
    private(set) var segments: Int
    private(set) var budget: HwpTableContinuationBudget
    /// 되풀이할 제목의 칸 수
    let headerCells: Int
    /// 조각 하나가 이어 받을 수 있는 가장 큰 몫 (`HwpTableContinuationBudget.continuedCount`) — 한 행을 함께 덮는 칸들의
    /// 것이다. 열 수로는 모자란다: 배치는 같은 자리에 겹쳐 놓인 칸도 모두 받는다 (PR 리뷰).
    private let continuedCellLimit: Int

    /// `rows`는 표의 모든 행이고 `header`는 조각마다 되풀이할 제목 행이다.
    init(
        segments: Int, budget: HwpTableContinuationBudget,
        header: [HwpTableRowFrame], rows: [HwpTableRowFrame]
    ) {
        self.segments = segments
        self.budget = budget
        headerCells = HwpTableContinuationBudget.cellCount(of: header)
        // 행마다 거기서 시작하는 칸의 몫에서 바로 앞 행까지만 덮는 것의 몫을 뺀 것
        var changes = Array(repeating: 0, count: rows.count + 1)
        for (index, row) in rows.enumerated() {
            for cell in row.cells {
                let images = cell.images.count
                let weight = HwpTableContinuationBudget.continuedCount(
                    slicedImages: images, movedContents: cell.paragraphList.count + images
                        + cell.shapes.count + cell.textboxes.count + cell.nestedTables.count
                )
                changes[index] += weight
                changes[min(index + max(1, cell.rowSpan), rows.count)] -= weight
            }
        }
        var covering = 0
        continuedCellLimit = changes.reduce(0) { widest, change in
            covering += change
            return max(widest, covering)
        }
    }

    func allows(_ rows: HwpTableRows) -> Bool {
        segments > 0 && budget.continues(rows)
    }

    var allowsHeader: Bool {
        headerCells <= budget.headerCells
    }

    /// `rows`의 첫 행부터 조각 하나를 냈다.
    mutating func charge(_ rows: HwpTableRows, repeatsHeader: Bool) {
        segments -= 1
        budget.charge(rows, headerCells: repeatsHeader ? headerCells : 0)
    }

    /// `HwpTableContinuationBudget.keepsBorderPatterns`
    mutating func keepsBorderPatterns(
        header: HwpTableSplitter.RepeatedHeader?, segment: [HwpTableRowFrame], of rows: HwpTableRows
    ) -> Bool {
        budget.keepsBorderPatterns(header: header, segment: segment, of: rows)
    }

    /// `rows`에서 `fill`을 내고 나면 남은 행을 더 못 내는가.
    func stops(_ rows: HwpTableRows, after fill: HwpTableSplitter.SegmentFill) -> Bool {
        var next = self
        next.charge(rows, repeatsHeader: false)
        var rest = rows
        fill.advance(&rest)
        return !rest.isEmpty && !next.allows(rest)
    }

    /// 조각을 `count`개 더 내는 사이에 한도에 걸릴 수 있는가 — 걸리지 않는 것이 확실할 때만 거짓이다.
    func mayStop(within count: Int) -> Bool {
        segments <= count || budget.continuedCells <= count * continuedCellLimit
    }
}
