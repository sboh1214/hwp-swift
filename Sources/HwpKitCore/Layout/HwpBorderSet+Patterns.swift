import CoreGraphics
import CoreHwp

// MARK: - 무늬의 크기 (이어지는 표 조각의 몫 — `HwpTableContinuationBudget.keepsBorderPatterns`)

extension HwpBorderSet {
    /// `rect` 둘레의 점선·물결 경로에 드는 점 수의 어림 — 이웃 칸과 이은 변도 제 길이만큼 센다.
    func patternPointCount(around rect: CGRect) -> Int {
        Position.allCases.reduce(0) { count, position in
            let border = border(position)
            guard border.isDrawn else { return count }
            return count + HwpLineShapeGeometry.patternPointCount(of: .init(
                shape: border.shape, length: position.isHorizontal ? rect.width : rect.height,
                thickness: border.visible, scale: .border, placement: .border,
                inSpacedTable: isSpacedCell
            ))
        }
    }

    /// 점선·물결을 같은 굵기의 실선으로 바꾼 것
    var withoutPatterns: HwpBorderSet {
        func plain(_ shape: HwpBorderType) -> HwpBorderType {
            HwpLineShapeGeometry.isPatterned(shape) || shape == .wave || shape == .doubleWave
                ? .line : shape
        }
        return HwpBorderSet(
            top: top, bottom: bottom, left: left, right: right,
            topColor: topColor, bottomColor: bottomColor,
            leftColor: leftColor, rightColor: rightColor,
            topShape: plain(topShape), bottomShape: plain(bottomShape),
            leftShape: plain(leftShape), rightShape: plain(rightShape), cellSpacing: cellSpacing
        )
    }
}

extension HwpTableRowFrame {
    /// 칸 안의 표까지, 테두리 무늬의 경로에 드는 점 수
    var borderPatternPointCount: Int {
        cells.reduce(0) { count, cell in
            cell.nestedTables.reduce(count + cell.borders.patternPointCount(around: cell.cellFrame)) {
                $1.table.rows.reduce($0) { $0 + $1.borderPatternPointCount }
            }
        }
    }

    /// 칸 안의 표까지, 점선·물결 테두리를 실선으로 바꾼 사본
    func withoutBorderPatterns() -> HwpTableRowFrame {
        HwpTableRowFrame(rowFrame: rowFrame, cells: cells.map { cell in
            var copy = cell.nestedTables.isEmpty ? cell : cell.replacingContents(
                frame: cell.cellFrame, paragraphs: cell.paragraphList, objects: HwpTableCellObjects(
                    nestedTables: cell.nestedTables.map { nested in
                        nested.withTable(HwpTableFrame(
                            outerFrame: nested.table.outerFrame,
                            rows: nested.table.rows.map { $0.withoutBorderPatterns() },
                            borderColor: nested.table.borderColor,
                            borderWidth: nested.table.borderWidth
                        ).identified(as: nested.table.occurrence))
                    },
                    images: cell.images, shapes: cell.shapes, textboxes: cell.textboxes
                )
            )
            copy.borders = cell.borders.withoutPatterns
            return copy
        })
    }
}
