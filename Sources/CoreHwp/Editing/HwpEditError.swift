import Foundation

/// 편집·저장이 거부된 이유.
package enum HwpEditError: Error, Equatable, Sendable {
    /// 문서가 읽기 전용이다.
    case readOnly(HwpDocumentReadOnlyReason)
    /// 주소가 문서 안의 문단을 가리키지 않거나, 오프셋이 문자 경계가 아니다.
    case invalidPosition(String)
    /// 원본을 그대로 되쓸 수 없는 구조의 문단이라 손상을 피하려고 거부한다.
    case unsupportedContent(String)
    /// 저장 결과가 포맷의 개수·순서 규칙을 어긴다 (저장하지 않는다).
    case integrityViolation(String)
    /// 결과가 포맷의 한도(4 GiB·65,535 항목 등)를 넘는다.
    case outputLimitExceeded(String)
}

extension HwpEditError: CustomStringConvertible {
    package var description: String {
        switch self {
        case let .readOnly(reason):
            "읽기 전용 문서입니다: \(reason.description)"
        case let .invalidPosition(detail):
            "편집 위치가 올바르지 않습니다: \(detail)"
        case let .unsupportedContent(detail):
            "편집할 수 없는 내용입니다: \(detail)"
        case let .integrityViolation(detail):
            "저장 결과가 문서 규칙을 어깁니다: \(detail)"
        case let .outputLimitExceeded(detail):
            "저장 결과가 포맷 한도를 넘습니다: \(detail)"
        }
    }
}

package extension HwpEditError {
    /// 종류를 알리는 머리말을 뺀 설명.
    var detail: String {
        switch self {
        case let .readOnly(reason): reason.description
        case let .invalidPosition(detail), let .unsupportedContent(detail),
             let .integrityViolation(detail), let .outputLimitExceeded(detail): detail
        }
    }
}

/// 편집기가 문서를 읽기 전용으로 연 이유.
///
/// 읽기 전용이어도 보기·선택·복사는 할 수 있다. 편집하면 원본의 일부를 잃거나 한글이
/// 다른 내용을 그리게 되는 문서만 여기에 해당한다. 공개 표면은 HwpKitCore의
/// `HwpEditorReadOnlyReason`이다.
package enum HwpDocumentReadOnlyReason: HwpPrimitive {
    /// 표시용 본문(`ViewText`)이 따로 저장된 문서다 (변경 추적 저장본 등).
    /// 한글은 이 본문을 그리므로, 원본 본문만 고치면 화면과 저장 내용이 갈린다.
    case containsViewText
    /// 변경 추적 표시가 본문에 들어 있는 문서다.
    case containsTrackedChanges
    /// 손상된 부분을 건너뛰고 연 문서다. 저장하면 건너뛴 내용을 잃는다.
    case recoveredFromDamage
    /// 원본을 그대로 되쓸 수 없는 구조가 있는 문서다. 연관 값은 그 구조의 설명이다.
    case unsupportedStructure(String)
}

extension HwpDocumentReadOnlyReason: CustomStringConvertible {
    package var description: String {
        switch self {
        case .containsViewText:
            "표시용 본문이 따로 저장된 문서라 편집하면 화면과 저장 내용이 달라집니다."
        case .containsTrackedChanges:
            "변경 추적이 기록된 문서라 편집할 수 없습니다."
        case .recoveredFromDamage:
            "손상된 부분을 건너뛰고 연 문서라 저장하면 내용을 잃을 수 있습니다."
        case let .unsupportedStructure(detail):
            "그대로 다시 저장할 수 없는 구조가 있어 편집할 수 없습니다 (\(detail))."
        }
    }
}
