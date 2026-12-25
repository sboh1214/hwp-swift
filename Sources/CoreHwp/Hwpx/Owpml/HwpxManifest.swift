import Foundation

/// `Contents/content.hpf`(OPF package) 해석 — 구역 순서와 BinData 목록의 정본.
///
/// `opf:manifest/opf:item`이 컨테이너 안 파일을 id로 등재하고,
/// `opf:spine/opf:itemref`가 본문 구역의 순서를 정한다. 그림 등 첨부
/// (`BinData/*` href)는 manifest 등재 순서가 곧 HWP5식 BinItem id 공간의
/// 순서가 된다 (`HwpxBinDataMapper`).
struct HwpxManifest {
    struct Item {
        let id: String
        let href: String
        let mediaType: String

        /// spine에 실린 이 항목이 본문 구역일 수 있는가 — XML이 아니라고
        /// **선언한** 항목만 아니라고 답한다. 구역은 정의상 XML(`hs:sec`)이다.
        ///
        /// 관례 이름(`Contents/section{N}.xml`)은 형식과 무관하게 구역이다. 그
        /// 이름의 엔트리는 여기서 빼도 아카이브 폴백(`HwpxDocumentAssembler`)이
        /// spine 본문 **뒤에** 되살리므로, 빼면 문서 순서만 뒤집힌다.
        ///
        /// 형식을 적지 않은 항목은 구역으로 둔다: 거르면 유효한 구역이 조용히
        /// 사라지지만, 두면 틀렸을 때 구역 파싱 실패로 드러난다. 매개변수
        /// (`;charset=…`)와 대소문자는 형식을 가르지 않는다(RFC 2045). XML 형식은
        /// RFC 7303의 이름으로 견준다 — 부분 문자열 `xml`은 OOXML 형식
        /// (`…openxmlformats…`)에도 들어 있다.
        var canBeSection: Bool {
            guard HwpxContainer.sectionIndex(of: href) == nil else {
                return true
            }
            let type = mediaType.prefix { $0 != ";" }
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return type.isEmpty || type == "application/xml" || type == "text/xml"
                || type.hasSuffix("+xml")
        }
    }

    let items: [Item]
    /// spine 순서로 나열한 구역 엔트리 이름 — 헤더와 XML이 아닌 항목(스크립트)을
    /// 뺀 나머지다(`Item.canBeSection`). 이름은 관례(`Contents/section{N}.xml`)를
    /// 따르지 않을 수 있다.
    let sectionHrefs: [String]
    /// 이 패키지 문서가 실제로 읽힌 엔트리 이름 — container.xml이 관례
    /// 경로가 아닌 rootfile을 지목할 수 있으므로 진단은 이것을 가리켜야 한다.
    let entry: String

    /// 헤더 파트의 **선언** 경로 — manifest가 `id="header"`로 등재한다.
    ///
    /// media-type으로는 특정할 수 없다 — 구역·설정과 같은 `application/xml`
    /// 이라(실측: 전 픽스처 31건이 같은 값) 타입 기반 식별이 불가능하다.
    /// `id="header"`는 픽스처 10종·한컴 템플릿 전수가 쓰는 관례이고, 선언이
    /// 없으면 호출자가 관례 경로로 폴백한다 (다른 id를 쓰는 생산자를
    /// 거부하지 않게).
    var headerHref: String? {
        items.first { $0.id == "header" }?.href
    }

    /// 헤더로 **실제 읽는** 엔트리 이름 — 선언이 없으면 관례 경로 폴백.
    /// spine 제외(`parse`)와 헤더 로드(`HwpxDocumentAssembler`)가 같은 값을
    /// 봐야 한다 — 기준이 갈리면 관례 href를 다른 id로 등재한 생산자의
    /// 헤더가 구역으로 새어 들어가 기본 로드가 무너진다.
    var resolvedHeaderHref: String {
        headerHref ?? HwpxContainer.EntryName.header
    }

    /// `BinData/` 아래 첨부 항목 — manifest 등재 순서 보존.
    var binDataItems: [Item] {
        items.filter { $0.href.hasPrefix("BinData/") }
    }

    static func parse(_ data: Data, entry: String) throws -> HwpxManifest {
        let root = try HwpxXMLTreeParser.parse(data, entry: entry)
        guard root.isNamed("package", in: HwpxNamespace.opf) else {
            throw HwpError.invalidXML(
                entry: entry,
                reason: "unexpected root element <\(root.localName)>"
            )
        }

        var items: [Item] = []
        if let manifest = Self.opfChild(root, "manifest") {
            for node in Self.opfChildren(manifest, "item") {
                let href = node.attribute("href") ?? ""
                guard !href.isEmpty else {
                    continue
                }
                items.append(Item(
                    id: node.attribute("id") ?? "",
                    href: href,
                    mediaType: node.attribute("media-type") ?? ""
                ))
            }
        }

        var itemById: [String: Item] = [:]
        for item in items where !item.id.isEmpty && itemById[item.id] == nil {
            itemById[item.id] = item
        }

        // spine이 본문 순서의 정본이다 — 이름 관례로 거르면 관례 밖 경로에
        // 둔 유효한 구역이 조용히 사라지고, 아카이브 폴백이 낡은 관례 구역을
        // 대신 집는다. 다만 spine의 첫 itemref는 **헤더**라 (실측: 픽스처
        // 10종 전부 `header→Contents/header.xml`) 그것만 빼야 한다 — 그대로
        // 받으면 헤더가 구역으로 조립돼 문서가 통째로 무너진다. 제외 기준은
        // `resolvedHeaderHref`와 같은 식이다 — 선언 없이 관례 href만 맞춘
        // 생산자(id≠"header")도 헤더는 폴백으로 읽히므로, 선언만 보면 그
        // 헤더 itemref가 구역으로 새어 들어간다.
        //
        // 한글이 저장한 문서 일부는 문서 스크립트도 spine에 싣는다
        // (`headersc→Scripts/headerScripts.js`·`sourcesc→Scripts/sourceScripts.js`,
        // media-type `application/x-javascript ;charset=utf-16`). 구역으로 받으면
        // 기본 로드는 문서 전체가 실패하고, 부분 복구는 손상 구역 둘을 문서 끝에
        // 빈 쪽으로 붙인다. 이름이 아니라 선언된 형식으로 거른다(`canBeSection`).
        //
        // 판정은 항목마다 한 번만 한다 — 같은 항목을 여러 itemref가 가리킬 수 있어
        // itemref마다 형식 문자열을 훑으면 조작 문서에서 비용이 곱으로 는다.
        let headerHref = itemById["header"]?.href ?? HwpxContainer.EntryName.header
        let sectionHrefById = itemById
            .filter { $0.value.href != headerHref && $0.value.canBeSection }
            .mapValues(\.href)
        var sectionHrefs: [String] = []
        if let spine = Self.opfChild(root, "spine") {
            for itemref in Self.opfChildren(spine, "itemref") {
                guard let idref = itemref.attribute("idref"),
                      let href = sectionHrefById[idref]
                else {
                    continue
                }
                sectionHrefs.append(href)
            }
        }

        return HwpxManifest(items: items, sectionHrefs: sectionHrefs, entry: entry)
    }

    /// manifest/spine 자식은 정의상 OPF vocabulary다 — 전역 known 매칭은
    /// 다른 known vocabulary의 동명 요소에 가로채인다 ((namespace, local name)).
    static func opfChild(_ parent: HwpxXMLNode, _ name: String) -> HwpxXMLNode? {
        parent.childElements.first { $0.isNamed(name, in: HwpxNamespace.opf) }
    }

    static func opfChildren(_ parent: HwpxXMLNode, _ name: String) -> [HwpxXMLNode] {
        parent.childElements.filter { $0.isNamed(name, in: HwpxNamespace.opf) }
    }
}
