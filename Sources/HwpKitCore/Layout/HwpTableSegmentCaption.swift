import CoreGraphics
import CoreHwp

/// 흐름에 놓는 표의 캡션 — 조각마다 비울 자리와 붙을 조각을 정한다. 나누지 않는 표는 조각이 하나다.
struct HwpTableSegmentCaption {
    enum Placement {
        /// 이 조각에 붙는다.
        case attached
        /// 이 조각 뒤에 따로 놓는다.
        case detached
        case absent
    }

    let direction: CoreHwp.HwpCaptionDirection?
    let rooms: HwpObjectAnchorGeometry.OuterMargins
    /// 첫 조각에서 캡션 자리를 비우는가. 한글은 자리를 비우고 남은 높이에서 첫 행을 나눈다. 빈 단에
    /// 캡션과 한 줄(나누지 않는 표는 표 전체)이 함께 안 들어가면 비우지 않고 캡션을 따로 놓는다 —
    /// 비우면 행이 1pt씩 잘려 쪽이 끝없이 늘고, 표에 붙이면 행이나 캡션이 쪽 밖에 그려진다.
    let reservesRoom: Bool
    /// 표 위에 자리를 쓰는 캡션이 아직 안 놓였는가.
    var awaitsTop: Bool

    /// `minimumTableHeight`는 한 단에 캡션과 함께 놓을 표의 가장 낮은 높이다.
    init(of frame: HwpTableFrame, minimumTableHeight: CGFloat, columnHeight: CGFloat) {
        direction = frame.caption?.direction
        rooms = frame.captionRooms
        reservesRoom = rooms.vertical + minimumTableHeight
            <= columnHeight + HwpTableSplitter.fitTolerance
        awaitsTop = rooms.top > 0
    }

    init(splitting frame: HwpTableFrame, columnHeight: CGFloat) {
        self.init(
            of: frame, minimumTableHeight: HwpTableSplitter.minimumSliceHeight(frame.rows[...]),
            columnHeight: columnHeight
        )
    }

    /// 자리를 쓰지 않는 옆 캡션까지, 캡션이 있는 표인가.
    var isPresent: Bool {
        direction != nil
    }

    var isBesideTable: Bool {
        direction == .left || direction == .right
    }

    /// 다음 조각에서 비워 볼 높이. 어느 조각이 마지막일지는 행을 채운 뒤에야 알 수 있어 아래 캡션 자리는
    /// 조각마다 비운다. 그 조각의 첫 덩어리와 함께 안 들어가면 `HwpPaginator.releaseCaptionRoom`이 거둔다.
    var segmentRoom: CGFloat {
        rooms.bottom + (awaitsTop ? rooms.top : 0)
    }

    /// 첫 조각에서 비워 둘 높이.
    var reservedRoom: CGFloat {
        continuedRoom + (reservesRoom && awaitsTop ? rooms.top : 0)
    }

    /// 첫 조각 뒤의 조각에서 비워 둘 높이.
    var continuedRoom: CGFloat {
        reservesRoom ? rooms.bottom : 0
    }

    /// `reservedRoom`은 이 조각이 실제로 비운 높이다.
    func placement(isFirst: Bool, isLast: Bool, reservedRoom: CGFloat) -> Placement {
        switch direction {
        case .top where isFirst && (rooms.top == 0 || awaitsTop): .attached
        case .left where isFirst, .right where isFirst: .attached
        case .bottom where isLast: rooms.bottom > 0 && reservedRoom == 0 ? .detached : .attached
        default: .absent
        }
    }
}
