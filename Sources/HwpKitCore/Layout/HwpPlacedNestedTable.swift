import CoreGraphics

// MARK: - 셀 문단에 붙은 중첩 표의 자리

extension HwpTableLayout {
    /// 셀 문단에 붙은 중첩 표 하나 — 감싼 `%hlk` 열쇠 (문단 `paraId`,
    /// `ctrlHeaderArray` 서수)까지 나른다. 열쇠가 빠지면 히트가 그 링크를
    /// 이 표의 것으로 알아보지 못해 가림으로 죽는다 (R52).
    struct PlacedNestedTable {
        let instanceId: UInt32
        let controlIndex: Int
        let paragraphId: UInt32
        let frame: HwpTableFrame
        /// 표와 캡션을 함께 담는 저장된 줄의 위 (문단 첫 줄 기준). 있으면 그 줄에 놓고, 없으면 문단
        /// 아래에 쌓는다. 저장된 줄이 없는 문단에서는 0이고 우리가 조판하는 줄에 놓는다.
        private(set) var heldLineTop: CGFloat?
        /// 글자처럼 놓은 표가 아직 제 줄에 놓일 수 있는가. 저장된 줄이 표를 담지 못해 아래에 쌓는 표도 그렇다.
        private(set) var isInline: Bool
        /// 글자처럼 취급하는 표인가. 줄에 놓지 못해 아래에 쌓아도 그렇다.
        let isTreatedAsChar: Bool
        /// 그 줄에서 표와 캡션 둘레에 비울 바깥 여백. 저장된 줄이 여백까지 담지 못하면 줄에 남는 만큼이다.
        private(set) var lineMargins: HwpObjectAnchorGeometry.OuterMargins
        /// 표에 적힌 바깥 여백.
        let outerMargins: HwpObjectAnchorGeometry.OuterMargins
        /// 그 줄의 저장된 높이.
        private(set) var savedLineHeight: CGFloat
        /// 칸이 담아야 하는 표인가. 글 앞·뒤로 놓이거나 쪽을 기준으로 놓인 표는 칸을 키우지 않는다
        /// (`growsContainer`와 같은 규칙).
        let growsCell: Bool
        /// 이 표를 담으려고 비운 저장된 줄에, 저장한 뒤에 커진 표가 안 들어가는가. 아래에 쌓으면 그 줄은 빈 채로 남는다.
        private(set) var outgrowsReservedLine: Bool
        /// 이 표나 그 칸에 든 표에 캡션이 있는가. 그런 표는 저장된 줄과 저작 높이가 캡션의 자리를 담지 못할 수 있어
        /// 칸이 따로 센다.
        let holdsCaption: Bool
        /// 글 뒤로 놓인 표인가.
        let isBehindText: Bool
        let zOrder: Int32

        var isHeldByLine: Bool {
            heldLineTop != nil
        }

        /// 표와 위·아래 캡션 자리의 높이.
        var boxHeight: CGFloat {
            frame.boxSize(tableHeight: frame.outerFrame.height).height
        }

        /// 줄이 담는 높이 — 표와 캡션에 위·아래 바깥 여백을 더한 것.
        var lineBoxHeight: CGFloat {
            boxHeight + lineMargins.vertical
        }

        /// 저장된 줄 대신 우리가 조판하는 줄에 놓는다. 그 줄은 표와 캡션, 바깥 여백을 모두 담으므로, 저장된 줄이 담지
        /// 못해 아래에 쌓던 표도 제 줄에 놓는다 — 줄에는 어차피 그 표의 자리를 비운다.
        mutating func leaveSavedLine() {
            if isInline {
                heldLineTop = heldLineTop ?? 0
            }
            lineMargins = outerMargins
            savedLineHeight = .greatestFiniteMagnitude
            outgrowsReservedLine = false
        }

        /// 줄에 놓지 않고 문단 아래에 쌓는다.
        mutating func leaveLine() {
            heldLineTop = nil
            isInline = false
            outgrowsReservedLine = false
        }
    }
}
