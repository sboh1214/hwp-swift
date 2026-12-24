import Foundation

extension HwpxDocumentSource {
    /// 편집에 필요한 파트를 훑으며 처음 만난 읽기 전용 이유를 모은다.
    struct PartReader {
        private let names: [String]
        private let headerName: String
        private(set) var issue: HwpDocumentReadOnlyReason?

        init(names: [String], headerName: String) {
            self.names = names
            self.headerName = headerName
            if Set(names).count != names.count {
                report("the same section part is referenced twice")
            }
        }

        private mutating func report(_ detail: String) {
            if issue == nil {
                issue = .unsupportedStructure(detail)
            }
        }

        private mutating func report(_ error: Error) {
            if case let .unsupportedContent(detail)? = error as? HwpEditError {
                report(detail)
            } else {
                report(String(describing: error))
            }
        }

        mutating func package(_ data: Data, limits: HwpReadLimits) -> HwpxPackageWriter? {
            let package: HwpxPackageWriter
            do {
                package = try HwpxPackageWriter(data: data, limits: limits)
            } catch {
                report(error)
                return nil
            }
            let entryNames = package.entryNames
            // 편집하면 서명이 맞지 않게 된다. OCF는 `META-INF/signatures.xml`을 쓴다.
            if entryNames.contains(where: {
                $0.hasPrefix("META-INF/") && $0.lowercased().contains("signature")
            }) {
                report("the package is digitally signed")
            }
            // 우리는 첫 항목을 읽지만 뒤 항목을 읽는 프로그램에서는 편집이 보이지 않는다.
            let edited = Set(names + [headerName])
            if entryNames.filter(edited.contains).count != edited.count {
                report("a body part is stored more than once")
            }
            return package
        }

        mutating func header(_ data: Data, matching docInfo: HwpDocInfo) -> HwpxHeaderSource? {
            guard HwpxEncodingGate.isUTF8(data) else {
                report("\(headerName) is not UTF-8")
                return nil
            }
            do {
                let header = try HwpxHeaderSource(data)
                if header.hasTrackedChanges {
                    reportTrackedChanges()
                }
                let mappings = docInfo.idMappings
                guard header.charShapes.definitions.count == mappings.charShapeArray.count,
                      header.paraShapes.definitions.count == mappings.paraShapeArray.count
                else {
                    report("shape definitions differ from the model")
                    return nil
                }
                return header
            } catch {
                report(error)
                return nil
            }
        }

        /// 변경 추적은 다른 구조 문제보다 알리기 쉬운 이유라 먼저 내보낸다.
        private mutating func reportTrackedChanges() {
            issue = .containsTrackedChanges
        }

        /// 훑지 못한 구역은 빈 결과로 자리만 지킨다.
        mutating func outlines(from container: inout HwpxContainer) -> [HwpxSectionOutline] {
            var scanned: [String: HwpxSectionOutline] = [:]
            return names.map { name in
                if let outline = scanned[name] {
                    return outline
                }
                var outline = HwpxSectionOutline()
                do {
                    let data = try container.requiredEntry(name)
                    if HwpxEncodingGate.isUTF8(data) {
                        outline = try HwpxSectionOutline([UInt8](data))
                    } else {
                        report("\(name) is not UTF-8")
                    }
                } catch {
                    report(error)
                }
                if outline.hasTrackedChanges {
                    reportTrackedChanges()
                }
                scanned[name] = outline
                return outline
            }
        }

        /// 문단 코덱은 구역을 구별하지 않으므로 모든 구역의 접두사 선언을 합친다. 같은
        /// 접두사가 구역마다 다른 뜻이면 합칠 수 없다.
        mutating func envelope(
            for outlines: [HwpxSectionOutline]
        ) throws -> HwpxFragmentEnvelope {
            var bindings: [String: String] = [:]
            for (prefix, uri) in outlines.flatMap(\.bindings) {
                if let bound = bindings[prefix], bound != uri {
                    report("prefix '\(prefix)' is bound differently across sections")
                }
                bindings[prefix] = uri
            }
            if !bindings.values.contains(HwpxNamespace.paragraph) {
                report("the paragraph namespace is not declared on the section root")
            }
            if !bindings.values.contains(HwpxNamespace.section) {
                // 읽기 전용 문서의 자리 채움이다. 편집은 `issue`가 막는다.
                bindings["hs"] = HwpxNamespace.section
            }
            return try HwpxFragmentEnvelope(
                rootName: "sec", namespace: HwpxNamespace.section, bindings: bindings
            )
        }
    }
}
