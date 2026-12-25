import Foundation

/// 문단 바이트를 레코드 단위로 나눈 것. PARA_HEADER와 그 직속 자식의 자리만 안다.
///
/// 읽는 규칙이 다른 두 쓰임이 있다. 글자를 고치는 코덱은 모든 자식을 해석해야 하지만, 줄
/// 캐시를 지우거나 마지막 표시를 바꾸는 일은 나머지를 몰라도 할 수 있어 여기까지만 쓴다.
struct Hwp5ParagraphRecords {
    let source: Data
    let frames: [HwpRecordFrame]
    /// 직속 자식마다 그 서브트리의 `frames` 구간
    let children: [Range<Int>]

    init(_ source: Data, maxNestingDepth: Int) throws {
        self.source = source
        do {
            frames = try HwpRecordScanner.scan(
                source, isFragment: true, maxNestingDepth: maxNestingDepth
            )
        } catch let error as HwpError {
            throw HwpEditError.unsupportedContent(String(describing: error))
        }
        guard let first = frames.first, first.tag == HwpSectionTag.paraHeader.rawValue else {
            throw HwpEditError.unsupportedContent("paragraph does not start with PARA_HEADER")
        }
        children = HwpRecordScanner.children(of: 0, in: frames)
    }

    var level: Int {
        frames[0].level
    }

    /// 문단 서브트리가 끝난 다음 프레임. 이 뒤에 레코드가 남아 있으면 문단의 것이 아니다.
    var end: Int {
        children.last?.upperBound ?? 1
    }

    func tag(of child: Range<Int>) -> UInt32 {
        frames[child.lowerBound].tag
    }

    func payload(of frame: Int) -> Data {
        Hwp5Bytes.slice(source, frames[frame].payloadRange)
    }

    /// 서브트리 하나의 원본 바이트.
    func bytes(of subtree: Range<Int>) -> Data {
        Hwp5Bytes.slice(source, byteRange(of: subtree))
    }

    func byteRange(of subtree: Range<Int>) -> Range<Int> {
        frames[subtree.lowerBound].range.lowerBound
            ..< frames[subtree.upperBound - 1].range.upperBound
    }
}

/// PARA_HEADER payload의 자리.
enum Hwp5ParaHeaderLayout {
    static let charCount = 0
    static let controlMask = 4
    static let paraShapeId = 8
    static let paraStyleId = 10
    static let columnType = 11
    /// `columnType`에서 이 문단이 단 정의로 시작한다는 표시 (다단 나누기)
    static let columnDefinitionBit: UInt8 = 0b10
    static let charShapeCount = 12
    static let rangeTagCount = 14
    static let lineSegCount = 16
    static let paraId = 18

    /// 목록의 마지막 문단 표시. 글자 수와 한 WORD를 나눠 쓴다.
    static let lastParagraphBit: UInt32 = 0x8000_0000

    /// 되쓸 수 있는 길이. 뒤쪽 필드(변경 추적 병합 여부, 5.0.0.5의 뜻을 모르는 4바이트)는 버전과
    /// 어긋나게 있거나 없는 저장본이 있다. 위 자리는 모두 앞 22바이트 안이라 뒤는 그대로 옮긴다.
    static let sizes: Set<Int> = [22, 24, 26]
}
