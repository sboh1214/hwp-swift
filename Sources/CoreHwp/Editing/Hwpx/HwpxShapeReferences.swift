import Foundation

/// 모양 오프셋과 XML id 문자열의 양방향 대응.
///
/// 편집 모델은 오프셋으로 모양을 가리키고 XML은 문자열 id로 가리킨다. 읽기 경로의
/// `HwpxIdTable`은 id → 오프셋만 알고 댕글링을 0으로 접으므로, 쓸 때는 되짚어 확인한
/// id만 내보낸다 — 틀린 참조는 오류 없이 0번 모양으로 읽힌다.
struct HwpxShapeReferences: Sendable {
    private(set) var table: HwpxIdTable
    private var ids: [String]

    init(table: HwpxIdTable, ids: [String]) {
        self.table = table
        self.ids = ids
    }

    var count: Int {
        ids.count
    }

    mutating func append(id: String) {
        table.register(id: id, offset: ids.count)
        ids.append(id)
    }

    func offset(of reference: String?) -> Int {
        Int(table.resolvedOffset(of: reference))
    }

    func id(at offset: Int) throws -> String {
        guard ids.indices.contains(offset),
              table.offset(of: ids[offset]) == UInt32(exactly: offset)
        else {
            throw HwpEditError.unsupportedContent("shape \(offset) has no usable id")
        }
        return ids[offset]
    }
}
