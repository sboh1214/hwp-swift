import Foundation

/// 구역 파트를 한 번 훑어 얻는 문단 경계와 편집 가부.
struct HwpxSectionOutline {
    /// 최상위 `hp:p` 요소의 범위
    private(set) var paragraphs: [Range<Int>] = []
    /// 루트가 연 접두사 선언
    private(set) var bindings: [String: String] = [:]
    private(set) var hasTrackedChanges = false
    private(set) var referencedShapes = HwpxReferencedShapeIds()

    /// 훑지 못한 구역의 자리 채움.
    init() {}

    init(_ bytes: [UInt8]) throws {
        var walker = HwpxMarkupWalker(bytes)
        var hasRoot = false
        var paragraphStart: Int?
        while let event = try walker.next() {
            switch event {
            case let .start(element):
                if walker.depth == 1 {
                    guard !hasRoot else {
                        throw HwpxMarkupScanner.malformed(
                            "second root element", at: element.token.range.lowerBound
                        )
                    }
                    // 이름공간 없는 구역도 읽기 경로는 받지만, 새 태그에 쓸 접두사가 없다.
                    guard element.localName == "sec",
                          element.namespaceURI == HwpxNamespace.section
                    else {
                        throw HwpEditError.unsupportedContent("section root is not hs:sec")
                    }
                    hasRoot = true
                    bindings = walker.currentBindings
                } else if walker.depth == 2, element.isParagraph("p") {
                    paragraphStart = element.token.range.lowerBound
                }
                try checkTrackedChange(element, walker: walker)
                if element.isParagraph("p") || element.isParagraph("run") {
                    try referencedShapes.collect { try walker.attribute($0, of: element) }
                }
            case let .end(range):
                if walker.depth == 1, let start = paragraphStart {
                    paragraphs.append(start ..< range.upperBound)
                    paragraphStart = nil
                }
            case let .content(token):
                try Self.checkOutsideRoot(token, walker: walker)
            }
        }
        guard hasRoot else {
            throw HwpxMarkupScanner.malformed("no root element", at: 0)
        }
    }

    private mutating func checkTrackedChange(
        _ element: HwpxMarkupWalker.Element, walker: HwpxMarkupWalker
    ) throws {
        guard !hasTrackedChanges else {
            return
        }
        if element.isParagraph("p") {
            hasTrackedChanges = HwpxTrackedChange.isReference(
                try walker.attribute("paraTcId", of: element)
            )
        } else if element.isParagraph("run") {
            hasTrackedChanges = HwpxTrackedChange.isReference(
                try walker.attribute("charTcId", of: element)
            )
        } else {
            hasTrackedChanges = HwpxTrackedChange.isMark(element)
        }
    }

    static func checkOutsideRoot(
        _ token: HwpxMarkupScanner.Token, walker: HwpxMarkupWalker
    ) throws {
        guard walker.depth == 0, token.kind == .text || token.kind == .cdata else {
            return
        }
        guard walker.bytes[token.range].allSatisfy(\.isMarkupSpace) else {
            throw HwpxMarkupScanner.malformed("text outside root", at: token.range.lowerBound)
        }
    }

    /// 원본을 문단 단위로 나눈다. 문단 뒤 다음 문단 앞까지의 바이트는 앞 문단에 붙는다.
    func source(of bytes: [UInt8]) -> HwpSectionSource {
        guard let first = paragraphs.first, let last = paragraphs.last else {
            return HwpSectionSource(prefix: Data(bytes), paragraphs: [], suffix: Data())
        }
        let pieces = paragraphs.indices.map { index in
            let end = index + 1 < paragraphs.count
                ? paragraphs[index + 1].lowerBound : last.upperBound
            return Data(bytes[paragraphs[index].lowerBound ..< end])
        }
        return HwpSectionSource(
            prefix: Data(bytes[..<first.lowerBound]),
            paragraphs: pieces,
            suffix: Data(bytes[last.upperBound...])
        )
    }
}

/// 편집할 파트가 UTF-8인지 판정한다.
///
/// 읽기 경로는 UTF-16과, 선언만 다른 ASCII 호환 인코딩(EUC-KR 등)도 받는다. 그런 파트에
/// UTF-8 바이트를 끼워 넣으면 글자가 깨지므로 선언과 바이트를 모두 확인한다.
enum HwpxEncodingGate {
    static func isUTF8(_ data: Data) -> Bool {
        guard String(data: data, encoding: .utf8) != nil else {
            return false
        }
        let head = String(decoding: data.prefix(256), as: UTF8.self)
        guard let start = head.range(of: "<?xml") else {
            return !head.contains("\u{0}")
        }
        // 선언이 앞부분에서 끝나지 않으면 뒤에 다른 인코딩이 적혀 있어도 보이지 않는다.
        guard let end = head.range(of: "?>", range: start.upperBound ..< head.endIndex) else {
            return false
        }
        guard let name = head.range(of: "encoding", range: start.upperBound ..< end.lowerBound)
        else {
            return true
        }
        let quotes: Set<Character> = ["\"", "'"]
        let lead: Set<Character> = quotes.union(["=", " "])
        let value = head[name.upperBound ..< end.lowerBound]
            .drop { lead.contains($0) }
            .prefix { !quotes.contains($0) }
        return value.lowercased() == "utf-8"
    }
}
