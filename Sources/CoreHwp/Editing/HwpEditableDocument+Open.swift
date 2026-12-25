import Foundation

package extension HwpEditableDocument {
    /// 파일 바이트를 편집할 수 있게 연다.
    ///
    /// 편집하면 원본을 잃는 문서도 던지지 않고 `readOnlyReason`을 달아 연다 — 보기와 복사는
    /// 되어야 하기 때문이다. 던지는 것은 뷰어도 열지 못하는 파일뿐이다.
    ///
    /// 엄격하게 열리지 않는 문서도 버린 내용이 없으면 편집할 수 있다. 미리보기가 글자 중간에서
    /// 잘렸거나 스타일 이름 한 글자가 깨진 문서가 그렇다 — 저장은 원본 바이트를 옮기므로 잃을 것이
    /// 없다.
    init(data: Data, readLimits: HwpReadLimits = .default) throws {
        let isPackage = HwpxFormatDetection.sniff(data.prefix(8)) == .zip
        var options = HwpLoadOptions(
            readLimits: readLimits, preserveRawPayload: false, recoverPartialContent: false
        )
        let file: HwpFile
        do {
            file = try HwpFile(fromData: data, options: options)
        } catch let error as HwpError where !error.isRecoveryExempt {
            options.recoverPartialContent = true
            file = try HwpFile(fromData: data, options: options)
            guard !file.hasRecoveredContent else {
                self.init(
                    file: file, format: isPackage ? .hwpx : .hwp, source: nil,
                    readOnlyReason: .recoveredFromDamage
                )
                return
            }
        }
        do {
            if isPackage {
                let source = try HwpxDocumentSource(data: data, options: options)
                try self.init(
                    file: file, format: .hwpx, source: source,
                    readOnlyReason: source.readOnlyReason(for: file),
                    opensStrictly: !options.recoverPartialContent
                )
            } else {
                let source = try Hwp5DocumentSource(data: data, file: file, limits: readLimits)
                self.init(
                    file: file, format: .hwp, source: source,
                    readOnlyReason: source.readOnlyReason(for: file),
                    opensStrictly: !options.recoverPartialContent
                )
            }
        } catch {
            // 읽기는 되지만 원본을 나눠 담을 수 없는 문서다. 뷰어처럼 보여 주기만 한다.
            self.init(
                file: file, format: isPackage ? .hwpx : .hwp, source: nil,
                readOnlyReason: .unsupportedStructure(String(describing: error))
            )
        }
    }

    /// 새 빈 문서를 만든다.
    init(blank format: HwpDocumentFormat) throws {
        try self.init(data: HwpBlankDocument.data(for: format))
    }

    /// 저장할 바이트를 만들고, 다시 열어 같은 문서인지 확인한다.
    ///
    /// 앱이 원본 위에 덮어쓰므로 틀린 바이트를 돌려주느니 저장을 거부하는 편이 낫다.
    func verifiedFileData() throws -> Data {
        let data = try fileData()
        let reopened: HwpFile
        do {
            reopened = try HwpFile(fromData: data, options: HwpLoadOptions(
                preserveRawPayload: false,
                recoverPartialContent: readOnlyReason != nil || !opensStrictly
            ))
        } catch {
            throw HwpEditError.integrityViolation("saved file does not reopen: \(error)")
        }
        guard opensStrictly || readOnlyReason != nil || !reopened.hasRecoveredContent else {
            throw HwpEditError.integrityViolation("saved file reopens as a damaged document")
        }
        guard reopened.sectionArray.count == file.sectionArray.count else {
            throw HwpEditError.integrityViolation("saved file has a different section count")
        }
        for (index, section) in reopened.sectionArray.enumerated() {
            let expected = file.sectionArray[index].paragraph
            guard section.paragraph.count == expected.count,
                  zip(section.paragraph, expected).allSatisfy({
                      $0.paraText == $1.paraText && $0.paraHeader.paraShapeId == $1.paraHeader.paraShapeId
                  })
            else {
                throw HwpEditError.integrityViolation("saved section \(index) reopens differently")
            }
        }
        return data
    }
}

private extension HwpFile {
    /// 읽지 못해 빈 것으로 바꿔 넣은 구역이나 문단이 있는가. 표 셀과 메모 안까지 본다.
    var hasRecoveredContent: Bool {
        parseDiagnostics().contains { diagnostic in
            switch diagnostic.kind {
            case .recoveredSection, .recoveredParagraph, .recoveredMemoParagraph:
                true
            case .unknownRecord, .unknownControl, .notImplementedControl:
                false
            }
        }
    }
}
