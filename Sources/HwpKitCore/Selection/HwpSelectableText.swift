import CoreGraphics
import Foundation

/// 선택 가능한 텍스트 단위 하나 — `.drawText` 명령과 동형인
/// (attributedString, 페이지 로컬 rect) 쌍.
public struct HwpTextUnit {
    public let blockIndex: Int
    public let unitIndex: Int
    public let attributedString: NSAttributedString
    /// 페이지 로컬 top-down — `HwpPaintListBuilder`의 drawText origin/width와 동일
    public let rect: CGRect
    /// 원본 문단의 paraId — 반복 머리행 클론 복사 dedup의 출처 식별과, 위치
    /// 열쇠가 없는 컨테이너 문단의 이어짐 판정에 쓴다 (nil이면 미상). 문단마다
    /// 고유하지 않다 (#145) — 같은 문단인지는 `paragraphKey`가 가른다.
    public let paragraphId: UInt32?
    /// 본문 문단의 위치 열쇠 — 같은 문단이 열/쪽에 걸쳐 여러 단위로 쪼개졌는지
    /// 판정해 복사 텍스트에 헛개행을 넣지 않는 데 쓴다. 컨테이너(표 셀·글상자·
    /// 각주) 문단과 손으로 만든 블록은 nil이다.
    public let paragraphKey: HwpParagraphKey?
    /// 표 칸 문단이 든 칸 — 쪽 끝에서 갈린 문단의 짝을 찾는 열쇠다. 칸 안 글상자·중첩 표의 문단은 nil이다.
    var cellKey: CellKey?

    /// 표와 그 칸, 칸 안 문단의 순번.
    struct CellKey: Hashable {
        let table: HwpTableOccurrence?
        /// 자리를 모르는(손으로 만든) 표는 인스턴스 id로만 가린다.
        let tableId: UInt32?
        let row: Int
        let column: Int
        /// 원본 표의 몇 번째 칸인가 — 저장본의 칸 둘이 같은 행·열 주소를 쓸 수 있다. 손으로 만든 표는 nil이다.
        let index: Int?
        /// 나누기 전 칸에서 몇 번째 문단인가 — 겹쳐 놓인 두 문단이 함께 갈리면 조각이 엇갈려 온다. 손으로 만든 표는 nil이다.
        var paragraph: Int?
    }

    public init(
        blockIndex: Int,
        unitIndex: Int,
        attributedString: NSAttributedString,
        rect: CGRect,
        paragraphId: UInt32? = nil,
        paragraphKey: HwpParagraphKey? = nil
    ) {
        self.blockIndex = blockIndex
        self.unitIndex = unitIndex
        self.attributedString = attributedString
        self.rect = rect
        self.paragraphId = paragraphId
        self.paragraphKey = paragraphKey
    }
}

/// 페이지의 블록을 문서 순서의 텍스트 단위로 전개한다. 전개 순서·오프셋은
/// `HwpBlockContentWalker`를 렌더 (`HwpPaintListBuilder`)와 공유해 선택
/// 지오메트리가 렌더와 같은 입력을 쓰게 한다 — 계약은
/// `HwpSelectableTextPaintParityTests`가 고정한다.
public enum HwpSelectableText {
    public static func units(in page: HwpPage) -> [HwpTextUnit] {
        var units: [HwpTextUnit] = []
        for (blockIndex, block) in page.blocks.enumerated() {
            // 머리말/꼬리말/쪽 번호는 본문 선택·복사에서 제외한다
            guard block.role == .body else { continue }
            // paragraphId는 워커가 문단/블록별로 준다 — 본문 조각은 열/쪽에
            // 걸친 연속 판정에, 표/글상자/각주 셀 문단은 반복 머리행 복사
            // dedup의 출처 식별에 쓴다 (#8). 서로 다른 셀은 서로 다른 paraId.
            // 본문 `.text` 블록은 블록 자체가 단위 하나라 위치 열쇠를 블록 source에서
            // 바로 싣는다 (#145). 컨테이너 문단은 열쇠가 없어 이어짐 표식과 칸으로
            // 접합을 판정한다 (`HwpSelectionGeometry.joinsWithPrevious`).
            let paragraphKey = block.payload == nil ? block.source?.paragraphKey : nil
            var unitIndex = 0
            let occurrence: HwpTableOccurrence? = if case let .table(table)? = block.payload {
                table.occurrence
            } else {
                nil
            }
            var cellKey: HwpTextUnit.CellKey?
            HwpBlockContentWalker.walkListedText(block: block, onCell: { cell in
                cellKey = cell.map {
                    HwpTextUnit.CellKey(
                        table: occurrence, tableId: block.source?.controlInstanceId,
                        row: $0.row, column: $0.column, index: $0.contentPlacement.cellIndex
                    )
                }
            }, visit: { attributed, rect, paragraphId, _, cellOrdinal in
                var unit = HwpTextUnit(
                    blockIndex: blockIndex,
                    unitIndex: unitIndex,
                    attributedString: attributed,
                    rect: rect,
                    paragraphId: paragraphId,
                    paragraphKey: paragraphKey
                )
                unit.cellKey = cellKey
                unit.cellKey?.paragraph = cellOrdinal
                units.append(unit)
                unitIndex += 1
            })
        }
        return units
    }
}
