import Foundation

/// 압축을 푼 구역 하나를 문단 단위로 나눈 원본.
///
/// `prefix + paragraphs… + suffix`를 이으면 원본과 바이트까지 같다.
struct HwpSectionSource: Sendable, Equatable {
    /// 첫 문단 앞 바이트 (HWPX: XML 선언과 `<hs:sec …>`, HWP: 보통 빈 값)
    var prefix: Data
    /// 최상위 문단. 문단 뒤 다음 문단 앞까지의 바이트(공백·주석·낯선 레코드)는 앞 문단에 붙는다.
    var paragraphs: [Data]
    /// 마지막 문단 뒤 바이트 (HWPX: `</hs:sec>`)
    var suffix: Data

    var data: Data {
        var output = Data(capacity: prefix.count + suffix.count
            + paragraphs.reduce(0) { $0 + $1.count })
        output.append(prefix)
        for paragraph in paragraphs {
            output.append(paragraph)
        }
        output.append(suffix)
        return output
    }
}

/// 편집하며 문서 뒤에 더한 모양 정의. 추가만 하며, 번호는 원본 개수에 이어진다.
struct HwpAppendedShapes: Sendable, Equatable {
    /// HWP: 레코드 payload, HWPX: `hh:charPr` 요소 바이트 (새 id가 이미 들어 있다)
    var charShapes: [Data] = []
    /// HWP: 레코드 payload, HWPX: `hh:paraPr` 요소 바이트
    var paraShapes: [Data] = []

    var isEmpty: Bool {
        charShapes.isEmpty && paraShapes.isEmpty
    }
}

/// 한 포맷의 문단 원본 바이트를 읽고 되쓰는 규칙.
///
/// 여기서 "문단 바이트"는 HWP면 PARA_HEADER 레코드와 그 자손 레코드 전부, HWPX면
/// `<hp:p>…</hp:p>` 요소다. 셀 안 문단도 같은 꼴이라 본문과 셀에 같은 규칙을 쓴다.
protocol HwpParagraphSourceCodec: Sendable {
    /// 문단을 편집 표현으로 푼다. 되쓴 결과가 원본과 다르면 `unsupportedContent`를 던진다.
    func content(of source: Data) throws -> HwpParagraphContent

    /// 편집 표현을 문단 바이트로 되쓴다. 글자 수·마스크·모양 개수 등 파생 값을 다시 계산한다.
    func source(of content: HwpParagraphContent) throws -> Data

    /// 저장한 파일을 다시 읽을 때와 같은 모델을 만든다.
    func model(of source: Data, isLast: Bool) throws -> HwpParagraph

    /// 이 문단 자신의 줄 캐시를 지운다. 셀 안 문단의 캐시는 건드리지 않는다.
    func removingLineCache(from source: Data) throws -> Data

    /// 목록의 마지막 문단 표시를 맞춘다. 위치로 정해지는 포맷(HWPX)은 그대로 돌려준다.
    func markingLast(_ isLast: Bool, in source: Data) throws -> Data

    /// 문단을 나눌 때 뒤쪽 문단이 쓸 머리 — 쪽·단 나누기와 고유 번호를 비운다.
    func headerForSplit(from header: Data) throws -> Data

    /// 나눈 뒤 문단이 단 정의로 시작할 때의 머리 — `.hwp`는 다단 나누기 표시를 머리에도 적는다.
    func headerForColumnDefinition(from header: Data) throws -> Data

    /// `header`에 다른 문단 머리의 스타일 번호를 옮긴다.
    func header(_ header: Data, adoptingStyleOf other: Data) throws -> Data

    /// 표 컨트롤의 셀 하나에 든 문단들.
    /// - Parameters:
    ///   - control: 품은 문단의 `ctrlHeaderArray` 인덱스
    ///   - cell: `HwpTable.cellArray` 인덱스
    func cellParagraphs(in host: Data, control: Int, cell: Int) throws -> [Data]

    /// 셀 하나의 문단 목록을 바꾼 새 문단 바이트. 셀의 문단 개수 필드도 맞춘다.
    func replacingCellParagraphs(
        in host: Data, control: Int, cell: Int, with paragraphs: [Data]
    ) throws -> Data
}

/// 편집 중인 문서의 원본 컨테이너. 손대지 않은 부분은 저장할 때 원본 바이트를 그대로 쓴다.
protocol HwpDocumentSource: Sendable {
    var format: HwpDocumentFormat { get }
    var sectionCount: Int { get }

    /// 압축을 푼 원본 구역.
    func section(at index: Int) throws -> HwpSectionSource

    /// 더한 모양까지 풀 수 있는 문단 코덱.
    func codec(for shapes: HwpAppendedShapes) -> any HwpParagraphSourceCodec

    /// `id` 모양을 복제해 `change`를 적용한 모양을 돌려준다. 같은 정의가 이미 있으면 새로
    /// 만들지 않고 그 번호를 쓴다. 새로 만들면 `shapes` 끝에 더한다.
    ///
    /// - Parameter model: `id` 모양의 현재 모델
    func charShape(
        applying change: HwpCharShapeChange, to id: Int, model: HwpCharShape,
        shapes: inout HwpAppendedShapes
    ) throws -> (id: Int, model: HwpCharShape)

    /// 문단 모양의 정렬을 바꾼 모양을 돌려준다. 규칙은 `charShape`와 같다.
    func paraShape(
        applying alignment: HwpParagraphAlignment, to id: Int, model: HwpParaShape,
        shapes: inout HwpAppendedShapes
    ) throws -> (id: Int, model: HwpParaShape)

    /// 저장할 파일 바이트를 만든다.
    ///
    /// - Parameters:
    ///   - sections: 바뀐 구역만 담는다. 나머지는 압축된 원본을 그대로 복사한다.
    ///   - shapes: 비어 있으면 모양 표를 그대로 복사한다.
    func fileData(sections: [Int: HwpSectionSource], shapes: HwpAppendedShapes) throws -> Data
}

/// 글자 모양에서 바꿀 항목. nil은 그대로 둔다.
package struct HwpCharShapeChange: Hashable, Sendable {
    package var isBold: Bool?
    package var isItalic: Bool?
    package var isUnderlined: Bool?
    package var isStruckThrough: Bool?
    /// 기준 크기 (1/100 pt)
    package var baseSize: Int32?
    package var textColor: HwpColor?

    package init(
        isBold: Bool? = nil, isItalic: Bool? = nil, isUnderlined: Bool? = nil,
        isStruckThrough: Bool? = nil, baseSize: Int32? = nil, textColor: HwpColor? = nil
    ) {
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.isStruckThrough = isStruckThrough
        self.baseSize = baseSize
        self.textColor = textColor
    }
}

/// 문단 정렬. 원시값은 PARA_SHAPE property1 bit 2-4와 같다.
package enum HwpParagraphAlignment: UInt32, Hashable, Sendable, CaseIterable {
    case justify = 0
    case left = 1
    case right = 2
    case center = 3
    case distribute = 4
    case distributeSpace = 5
}
