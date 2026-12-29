import CoreHwp

// MARK: - 문단의 미주를 한꺼번에 걷기

extension HwpFootnoteCoordinator {
    /// 미주를 찾아 내려온 자리.
    private struct EndnoteDepth {
        /// 노트를 찾아 내려온 컨테이너의 수. 흐름에 놓인 표의 칸에서 1부터 다시 센다.
        var note = 0
        /// 흐름이 내려온 컨테이너의 수(`HwpPaginator.appendNestedControlBlocks`). 각주와 미주, 머리말과 꼬리말 안에는
        /// 흐름이 없어 nil이다.
        var flow: Int? = 0
        /// 지금 문단을 담은 컨테이너가 표를 직접 그리는가. 표의 칸과 각주가 그렇고, 글상자 안의 표는 흐름이 따로 놓는다.
        var containerDrawsTables = false

        func inside(_ ctrl: CoreHwp.HwpCtrlId) -> Self {
            switch ctrl {
            case .footnote, .endnote:
                Self(note: note + 1, flow: nil, containerDrawsTables: true)
            case .header, .footer:
                // 글만 그린다 (`HwpPageChromeBuilder`).
                Self(note: note + 1, flow: nil)
            case .table:
                Self(note: note + 1, flow: flow.map { $0 + 1 }, containerDrawsTables: true)
            default:
                Self(note: note + 1, flow: flow.map { $0 + 1 })
            }
        }
    }

    /// 줄에 캡션 표가 있어 미주를 한꺼번에 걷는 문단을 놓는 중인가.
    var holdsEndnotes: Bool {
        endnoteNumbers != nil
    }

    /// 문단을 놓는 동안 미주를 걷지 않게 하고, 직접 미주에 매길 번호를 미리 센다. 미주는 문서나 구역의 끝에 모이므로
    /// 어느 쪽에서 나뉘든, 개체를 어느 쪽에 그리든 차례가 같아야 한다. 문단을 다 놓은 뒤 `collectHeldEndnotes`가
    /// 글상자와 셀의 것까지 문서에 놓인 차례로 걷는다. 문단을 다시 놓을 때마다 불러도 된다.
    mutating func holdEndnotes(of paragraph: CoreHwp.HwpParagraph, childParagraphs: @escaping ChildParagraphs) {
        var preview = self
        preview.previewedNumbers = [:]
        preview.collectEndnotes(
            in: paragraph, childParagraphs: Self.drawn(childParagraphs, keepsFlowTables: true), numbering: nil
        )
        endnoteNumbers = preview.previewedNumbers
    }

    /// `holdEndnotes`가 미룬 문단의 미주를 걷는다. 그 뒤에 놓는 표와 개체에서도 미주는 다시 걷지 않는다.
    mutating func collectHeldEndnotes(
        of paragraph: CoreHwp.HwpParagraph, childParagraphs: @escaping ChildParagraphs,
        numbering: HwpNumberingScope?
    ) {
        guard endnoteNumbers != nil else { return }
        collectEndnotes(
            in: paragraph, childParagraphs: Self.drawn(childParagraphs, keepsFlowTables: true), numbering: numbering
        )
    }

    /// 미주를 다시 만나는 대로 걷는다.
    mutating func releaseEndnotes() {
        endnoteNumbers = nil
    }

    /// 미주를 문단에 놓인 차례로 걷는다. 그리지 않는 표에 든 것은 걷지 않는다. `childParagraphs`는 `drawn`이다.
    private mutating func collectEndnotes(
        in paragraph: CoreHwp.HwpParagraph, depth: EndnoteDepth = EndnoteDepth(), childParagraphs: ChildParagraphs,
        numbering: HwpNumberingScope?
    ) {
        for (ordinal, ctrl) in (paragraph.ctrlHeaderArray ?? []).enumerated() {
            let container = numbering?.container(controlIndex: ordinal)
            if case let .endnote(list) = ctrl {
                if depth.note == 0 { previewedNumbers?[ordinal] = endnoteCounter }
                collectEndnotes(list, numbering: container)
            }
            if case let .table(table) = ctrl, !depth.containerDrawsTables {
                guard let flow = depth.flow, flow <= HwpPaginator.maximumContainerDepth,
                      HwpTableLayout.grid(of: table) != nil
                else { continue }
                var inside = depth.inside(ctrl)
                inside.note = 1
                let cells = container?.tableCells(of: table)
                for (cellIndex, cell) in Self.cellsInRows(
                    HwpTableLayout.cellRowIndex(for: table), rows: nil,
                    isCaptioned: HwpTableLayout.drawnCaption(of: table) != nil
                ) {
                    for (paragraphIndex, paragraph) in cell.paragraphArray.enumerated() {
                        collectEndnotes(
                            in: paragraph, depth: inside, childParagraphs: childParagraphs,
                            numbering: cells?.paragraph(cellIndex: cellIndex, paragraphIndex: paragraphIndex)
                        )
                    }
                }
                continue
            }
            guard depth.note < Self.maximumDepth else { continue }
            for (childIndex, (nested, _)) in childParagraphs(ctrl).enumerated() where nested.ctrlHeaderArray != nil {
                collectEndnotes(
                    in: nested, depth: depth.inside(ctrl), childParagraphs: childParagraphs,
                    numbering: container?.paragraph(childIndex: childIndex)
                )
            }
        }
    }

    /// 두 범위의 서수. 떨어져 있으면 사이의 것은 들지 않는다 — 저장된 쪽 나눔이 그려진 것보다 크게 앞서면, 조각마다
    /// 사이를 훑느라 O(조각 × 컨트롤)이 된다.
    static func ordinals(in first: Range<Int>, or second: Range<Int>) -> [Range<Int>] {
        guard first.overlaps(second) else {
            return first.lowerBound < second.lowerBound ? [first, second] : [second, first]
        }
        return [min(first.lowerBound, second.lowerBound) ..< max(first.upperBound, second.upperBound)]
    }

    /// 이 조각의 수집이 직접 각주와 미주(컨트롤 서수)에 매길 번호. 수집과 같은 걷기로 세므로 본문의 참조가 같은 번호를
    /// 쓴다 — 직접 것만 세면 앞에 놓인 글상자 안의 각주만큼 어긋난다. `ordinals`가 nil이면 아직 놓지 않은 문단 전체다.
    /// 쪽마다 번호를 새로 매기는 각주는 문단이 어느 쪽에서 나뉠지 몰라, 문단 전체를 셀 때는 넣지 않는다. 미주를 한꺼번에
    /// 걷지 않는 문단은 비운다.
    func directNoteNumbers(
        from paragraph: CoreHwp.HwpParagraph,
        ordinals: Range<Int>?,
        collectsNested: Bool,
        environment: Environment,
        childParagraphs: ChildParagraphs
    ) -> [Int: Int] {
        guard let endnoteNumbers else { return [:] }
        if ordinals == nil, environment.footnoteShape?.numberingModeRawValue == 2 {
            return endnoteNumbers
        }
        var preview = self
        if ordinals == nil {
            preview.resetDeferredNestedFootnotes()
        }
        preview.previewedNumbers = [:]
        preview.collectFootnotes(
            from: paragraph, includeTableCells: false, ordinals: ordinals, collectsNested: collectsNested,
            environment: environment, childParagraphs: childParagraphs
        )
        var numbers = preview.previewedNumbers ?? [:]
        guard let ordinals else { return numbers.merging(endnoteNumbers) { $1 } }
        // 조각마다 문단의 미주를 다 옮기면 조각과 미주가 많은 문서에서 조판이 멈춘다.
        for ordinal in ordinals {
            numbers[ordinal] = endnoteNumbers[ordinal] ?? numbers[ordinal]
        }
        return numbers
    }
}
