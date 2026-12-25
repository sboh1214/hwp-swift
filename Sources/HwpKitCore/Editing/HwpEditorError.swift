import CoreHwp
import Foundation

/// 편집이나 저장이 거절된 까닭이다. `description`은 사용자에게 그대로 보일 수 있는 문장이다.
public enum HwpEditorError: Error, Hashable, Sendable {
    /// 읽기 전용으로 연 문서다.
    case readOnly(HwpEditorReadOnlyReason)
    /// 원본을 잃지 않고는 고칠 수 없는 자리다. 문서는 편집하기 전 그대로다.
    case cannotEdit(String)
    /// 파일을 만들지 못했다. 문서와 저장된 파일은 그대로다.
    case cannotSave(String)

    init(editing error: any Error) {
        self = switch error {
        case let HwpEditError.readOnly(reason): .readOnly(HwpEditorReadOnlyReason(reason))
        case let error as HwpEditorError: error
        default: .cannotEdit(Self.detail(of: error))
        }
    }

    init(saving error: any Error) {
        self = switch error {
        case let HwpEditError.readOnly(reason): .readOnly(HwpEditorReadOnlyReason(reason))
        case let error as HwpEditorError: error
        default: .cannotSave(Self.detail(of: error))
        }
    }

    private static func detail(of error: any Error) -> String {
        (error as? HwpEditError)?.detail ?? error.localizedDescription
    }
}

extension HwpEditorError: CustomStringConvertible, LocalizedError {
    public var description: String {
        switch self {
        case let .readOnly(reason): "읽기 전용 문서입니다: \(reason)"
        case let .cannotEdit(detail): "이 부분은 편집할 수 없습니다: \(detail)"
        case let .cannotSave(detail): "문서를 저장하지 못했습니다: \(detail)"
        }
    }

    public var errorDescription: String? {
        description
    }
}
