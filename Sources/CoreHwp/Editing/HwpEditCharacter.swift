import Foundation

/// 모델 문단의 WCHAR 스트림을 편집기가 다루는 단위로 본 것.
///
/// 원본 바이트를 풀지 않고 캐럿 이동·선택·복사를 계산하는 데 쓴다.
struct HwpEditCharacter: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// UTF-16 단위 하나
        case text
        case lineBreak
        case tab
        /// 글자처럼 보이는 폭 1 특수 문자 (하이픈·묶음 빈칸·고정폭 빈칸)
        case symbol
        /// 구역·단 정의. 문단 맨 앞에 있으면 캐럿이 그 앞으로 갈 수 없다.
        case definition
        /// 화면에 자리를 차지하지 않는 제어 문자 (책갈피·필드 경계·머리말 등)
        case hidden(isFieldEnd: Bool)
        /// 화면에 보이는 개체 (표·그림·각주 번호 등)
        case object
    }

    var kind: Kind
    var value: UInt16
    var offset: Int
    var width: Int
    /// `ctrlHeaderArray` 인덱스 — 슬롯이 있는 제어 문자만
    var control: Int?

    var end: Int {
        offset + width
    }
}

extension HwpParagraph {
    /// 문단 끝 문자(13)를 뺀 WCHAR 길이.
    var editLength: Int {
        guard let paraText else {
            return 0
        }
        let hasTerminator = paraText.charArray.last.map { $0.type == .char && $0.value == 13 }
        return paraText.wcharCount - (hasTerminator == true ? 1 : 0)
    }

    var editCharacters: [HwpEditCharacter] {
        var characters: [HwpEditCharacter] = []
        characters.reserveCapacity(paraText?.charArray.count ?? 0)
        var offset = 0
        var control = 0
        for char in paraText?.charArray ?? [] {
            if char.type == .char, char.value == 13 {
                break
            }
            var character = HwpEditCharacter(
                kind: .text, value: char.value, offset: offset,
                width: char.type == .char ? 1 : 8, control: nil
            )
            switch char.type {
            case .char:
                switch char.value {
                case 10: character.kind = .lineBreak
                case 24, 30, 31: character.kind = .symbol
                case 0 ..< 32: character.kind = .hidden(isFieldEnd: false)
                default: break
                }
            case .inline:
                character.kind = char.value == 9 ? .tab : .hidden(isFieldEnd: char.value == 4)
            case .extended:
                character.control = control
                character.kind = controlKind(at: control)
                control += 1
            }
            characters.append(character)
            offset += character.width
        }
        return characters
    }

    private func controlKind(at index: Int) -> HwpEditCharacter.Kind {
        guard let controls = ctrlHeaderArray, controls.indices.contains(index) else {
            return .object
        }
        switch controls[index] {
        case .section, .column:
            return .definition
        case .table, .shape, .line, .rectangle, .ellipse, .arc, .polygon, .curve, .equation,
             .equationLegacy, .picture, .ole, .container, .genShapeObject, .footnote, .endnote,
             .form, .autoNumber, .overlapping, .comment, .notImplemented, .unknown:
            return .object
        case .pageNumberPosition, .header, .footer, .newNumber, .pageHide, .pageCT, .indexmark,
             .bookmark, .hiddenComment, .other, .hyperLink, .memo, .revision, .field:
            return .hidden(isFieldEnd: false)
        }
    }

    /// 맨 앞 구역·단 정의의 폭 — 캐럿이 갈 수 있는 첫 자리.
    var leadingDefinitionWidth: Int {
        var width = 0
        for char in paraText?.charArray ?? [] {
            guard char.type == .extended, char.value == 2 else {
                break
            }
            width += 8
        }
        return width
    }
}

/// 문단 안에서 캐럿이 설 수 있는 자리와 한 번에 지워지는 단위.
///
/// 자소 묶음(한글 자모 조합·이모지) 안에는 서지 않고, 보이지 않는 제어 문자의 양쪽은
/// 화면에서 같은 자리이므로 하나로 친다.
struct HwpCaretStops: Sendable {
    /// 화면에 보이는 한 덩어리 — 자소 묶음, 탭·줄 나눔, 개체 하나.
    struct Cluster: Sendable, Equatable {
        var range: Range<Int>
        var isObject: Bool
    }

    let clusters: [Cluster]
    /// 오름차순. 언제나 하나 이상이다.
    let offsets: [Int]

    init(_ paragraph: HwpParagraph) {
        let characters = paragraph.editCharacters
        var clusters: [Cluster] = []
        var stops = [characters.prefix { $0.kind == .definition }.last?.end ?? 0]
        var index = 0
        while index < characters.count {
            let character = characters[index]
            switch character.kind {
            case .text:
                let end = characters[index...].firstIndex { $0.kind != .text } ?? characters.count
                var offset = character.offset
                let units = characters[index ..< end].map(\.value)
                for cluster in String(decoding: units, as: UTF16.self) {
                    let next = offset + cluster.utf16.count
                    clusters.append(Cluster(range: offset ..< next, isObject: false))
                    stops.append(next)
                    offset = next
                }
                index = end
                continue
            case .lineBreak, .tab, .symbol, .object:
                clusters.append(Cluster(
                    range: character.offset ..< character.end, isObject: character.kind == .object
                ))
                stops.append(character.end)
            case .hidden(isFieldEnd: true) where stops.last == character.offset:
                // 필드 끝 뒤에 서야 이어 친 글자가 링크 밖으로 나간다. 그 밖의 숨은 제어
                // 문자는 앞에 선다.
                stops[stops.count - 1] = character.end
            case .hidden, .definition:
                break
            }
            index += 1
        }
        self.clusters = clusters
        offsets = stops
    }

    var first: Int {
        offsets.first ?? 0
    }

    var last: Int {
        offsets.last ?? 0
    }

    func previous(before offset: Int) -> Int? {
        offsets.last { $0 < offset }
    }

    func next(after offset: Int) -> Int? {
        offsets.first { $0 > offset }
    }

    /// 캐럿이 설 수 없는 자리를 가장 가까운 앞자리로 옮긴다.
    func nearest(to offset: Int) -> Int {
        offsets.last { $0 <= offset } ?? first
    }
}
