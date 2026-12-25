@testable import CoreHwp
import Foundation
import Nimble
import XCTest

/// 구역·secPr·lineseg 매핑의 구조 불변식 — 조작·불완전 입력이 조판 전제를
/// 조용히 어기지 않는지 고정한다.
final class HwpxSectionInvariantTests: XCTestCase {
    private func parse(_ xml: String) throws -> HwpxXMLNode {
        try HwpxXMLTreeParser.parse(Data(xml.utf8), entry: "Contents/section0.xml")
    }

    func testSectionWhoseFirstParagraphLacksSecPrIsRejected() {
        // 문단은 파싱되지만 첫 문단에 secPr가 없다 — 그대로 받으면 paginator가
        // 구역 경계를 인식하지 못해 앞 구역의 기하로 조판된다.
        let body = "<hp:p id=\"1\" paraPrIDRef=\"0\" styleIDRef=\"0\">"
            + "<hp:run charPrIDRef=\"7\"><hp:t>가</hp:t></hp:run></hp:p>"
        expect {
            _ = try HwpxSectionFixture.mapSection(body)
        }.to(throwError { error in
            guard case let HwpError.invalidXML(_, reason) = error else {
                return fail("Expected invalidXML, got \(error)")
            }
            expect(reason).to(contain("secPr"))
        })
    }

    func testLineCacheMissingGeometryAttributeDegradesToReflow() throws {
        // vertsize 부재 — 0을 합성하면 높이 0 줄이 절대 조판에 채택된다.
        // 대조군: 속성이 온전한 blankBody 캐시는 채택된다.
        let clean = try HwpxSectionFixture.mapSection(HwpxSectionFixture.blankBody)
        expect(clean.paragraph[0].paraLineSeg.paraLineSegInternalArray.count) == 1

        let degraded = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody.replacingOccurrences(
                of: " vertsize=\"1000\"", with: ""
            )
        )
        expect(degraded.paragraph[0].paraLineSeg.paraLineSegInternalArray).to(beEmpty())
    }

    func testNestedUnknownElementsAreRetainedRecursively() throws {
        // 바이너리 변환(HwpUnknownRecord(HwpRecord))과 같은 재귀 보존 —
        // 평탄 변환이면 진단 walker의 .child[i] 재귀가 안쪽에 닿지 못한다.
        let section = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody
                + "<ext:outer xmlns:ext=\"urn:x\"><ext:inner/></ext:outer>"
        )

        let outer = try XCTUnwrap(section.unknownRecords.first {
            String(bytes: $0.payload, encoding: .utf8) == "outer"
        })
        expect(outer.children.count) == 1
        expect(outer.children.first.flatMap {
            String(bytes: $0.payload, encoding: .utf8)
        }) == "inner"
    }

    func testRecoveredParagraphPlaceholderPreservesOriginalSubtree() throws {
        // 복구 placeholder가 합성 p 레코드만 남기면 원본 자식이 사라진다 —
        // .viewer는 구역 rawPayload도 비우므로 유일한 흔적이다.
        // 셀 컨텍스트마다 descending()이 한 번이라 한도만큼 중첩해야
        // 문단 매핑이 실패한다. 한도는 보존 트리의 깊이 상한이기도 하므로
        // p > run > tbl이 들어갈 만큼(4) 잡는다 — 1로 낮추면 실패는 나지만
        // 보존이 첫 단계에서 잘려 이 테스트의 대상이 사라진다.
        let innerTable = "<hp:tbl id=\"10\" rowCnt=\"1\" colCnt=\"1\">"
            + "<hp:tr><hp:tc><hp:subList>"
            + "<hp:p id=\"4\" paraPrIDRef=\"4\" styleIDRef=\"0\">"
            + "<hp:run charPrIDRef=\"7\"><hp:t>안쪽</hp:t></hp:run></hp:p>"
            + "</hp:subList></hp:tc></hp:tr></hp:tbl>"
        func wrapping(_ inner: String, id: Int) -> String {
            "<hp:tbl id=\"\(id)\" rowCnt=\"1\" colCnt=\"1\">"
                + "<hp:tr><hp:tc><hp:subList>"
                + "<hp:p id=\"\(id)\" paraPrIDRef=\"4\" styleIDRef=\"0\">"
                + "<hp:run charPrIDRef=\"7\">\(inner)</hp:run></hp:p>"
                + "</hp:subList></hp:tc></hp:tr></hp:tbl>"
        }
        // 표 N겹이면 descending()이 N회라 한도 4를 넘으려면 5겹이다.
        let nested = wrapping(
            wrapping(wrapping(wrapping(innerTable, id: 11), id: 12), id: 13), id: 14
        )
        let deep = "<hp:p id=\"2\" paraPrIDRef=\"4\" styleIDRef=\"0\">"
            + "<hp:run charPrIDRef=\"7\">\(nested)</hp:run></hp:p>"
        let options = HwpLoadOptions(
            readLimits: HwpReadLimits(maxNestingDepth: 4),
            preserveRawPayload: false,
            recoverPartialContent: true
        )

        let section = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody + deep, options: options
        )

        expect(section.paragraph.count) == 2
        let placeholder = section.paragraph[1]
        expect(placeholder.parseFailure).notTo(beNil())
        expect(placeholder.paraText).to(beNil())
        // 원본 요소가 자식 트리째 남는다 — 진단 walker의 .child[i] 재귀가
        // 안쪽 표까지 닿는다.
        let record = try XCTUnwrap(placeholder.unknownChildren.first)
        expect(String(bytes: record.payload, encoding: .utf8)) == "p"
        let names = record.children.flatMap { child in
            [child] + child.children
        }.compactMap { String(bytes: $0.payload, encoding: .utf8) }
        expect(names).to(contain("run"))
        expect(names).to(contain("tbl"))
    }

    func testChildrenOfRecognizedInlineElementsAreDemoted() throws {
        // <hp:tab> 같은 인식 인라인 요소는 잎이다 — 하위를 삼키면 진단에서
        // 빠지고 positionCertain이 참으로 남아 잘못된 lineseg 캐시를 쓴다.
        // 대조군: 빈 인라인 요소는 위치 확실로 남아 캐시가 채택된다.
        let clean = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody.replacingOccurrences(
                of: "<hp:t/>", with: "<hp:t>가<hp:tab/></hp:t>"
            )
        )
        expect(clean.paragraph[0].paraLineSeg.paraLineSegInternalArray.count) == 1

        let section = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody.replacingOccurrences(
                of: "<hp:t/>",
                with: "<hp:t>가<hp:tab><ext:metadata xmlns:ext=\"urn:x\"/></hp:tab></hp:t>"
            )
        )

        let paragraph = section.paragraph[0]
        let names = paragraph.unknownChildren.compactMap {
            String(bytes: $0.payload, encoding: .utf8)
        }
        expect(names).to(contain("metadata"))
        expect(paragraph.paraLineSeg.paraLineSegInternalArray).to(beEmpty())
        // 인식된 tab 컨트롤 자체는 종전대로 방출된다.
        expect(paragraph.paraText?.charArray.contains {
            $0.type == .inline && $0.value == 9
        }) == true
    }

    /// 한글은 하이픈을 `hypen`으로 쓴다. 모르는 요소로 세면 하이픈과 줄 캐시를 함께 잃는다.
    func testHyphenIsReadInBothSpellings() throws {
        for name in ["hypen", "hyphen"] {
            let paragraph = try HwpxSectionFixture.mapSection(
                HwpxSectionFixture.blankBody.replacingOccurrences(
                    of: "<hp:t/>", with: "<hp:t>가<hp:\(name)/>나</hp:t>"
                )
            ).paragraph[0]
            expect(paragraph.paraText?.charArray.suffix(4).map(\.value))
                == [0xAC00, 24, 0xB098, 13]
            expect(paragraph.unknownChildren).to(beEmpty())
            expect(paragraph.paraLineSeg.paraLineSegInternalArray.count) == 1
        }
    }

    func testUnknownSubtreeDepthHonorsTheCallerLimit() throws {
        // 파서의 512는 XML 요소 깊이 상한이지 호출자 한도가 아니다 —
        // 낮은 maxNestingDepth를 준 호출자가 수백 단계 진단 트리를 받으면
        // 안 된다.
        let depth = 40
        let nested = String(repeating: "<ext:n xmlns:ext=\"urn:x\">", count: depth)
            + String(repeating: "</ext:n>", count: depth)
        let options = HwpLoadOptions(readLimits: HwpReadLimits(maxNestingDepth: 4))

        let section = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody + nested, options: options
        )

        let record = try XCTUnwrap(section.unknownRecords.first)
        var levels = 1
        var node = record
        while let child = node.children.first {
            levels += 1
            node = child
        }
        expect(levels) == 4
    }

    func testPageStartsOnLandsInTheSectionPropertyBitField() throws {
        // 카운터만 옮기면 홀수쪽 시작이 '양쪽'으로 보고된다. raw와 파생
        // 필드가 함께 서야 둘이 어긋나지 않는다.
        //
        // 값은 한글이 저장하는 대로 **EVEN 1 · ODD 2**다 (#173) — 표 130이 값을
        // 적지 않은 자리라 ODD를 1로 가정하던 매핑은 HWP 쌍(홀수 `0x200000`·
        // 짝수 `0x100000`)과 반대였고, 이 테스트의 기대값도 그 매핑을 그대로
        // 베껴 실물과의 대응을 검증하지 못했다. 실물 대조는
        // `section-page-starts-on` 쌍의 등가 축(`sectionSettings`)이 한다.
        //
        // 미지 이름과 속성 생략은 한컴 모델 `GetAttribute` 규약대로 생성자
        // 기본값 `BOTH`(0)로 접는다 — 여기서도 잠가 두지 않으면 폴백 상수를
        // 바꿔도 아무 테스트가 빨개지지 않는다.
        for (name, expected) in [("BOTH", 0), ("EVEN", 1), ("ODD", 2), ("ODDD", 0), (nil, 0)] {
            let attribute = name.map { "pageStartsOn=\"\($0)\" " } ?? ""
            let label = name ?? "(생략)"
            let section = try HwpxSectionFixture.mapSection(
                HwpxSectionFixture.blankBody.replacingOccurrences(
                    of: "pageStartsOn=\"BOTH\" ", with: attribute
                )
            )
            let sectionDef = try XCTUnwrap(
                firstSectionDef(in: section), "\(label) 구역 정의"
            )
            expect(sectionDef.propertyInfo.newPageNumberApplyRawValue)
                .to(equal(expected), description: label)
            expect(Int((sectionDef.property >> 20) & 0b11))
                .to(equal(expected), description: "\(label) property bits 20-21")
            // 표현이 셋이다 — 바이너리는 load(property)가 셋을 함께 세운다.
            expect(sectionDef.propertyInfo.rawValue)
                .to(equal(sectionDef.property), description: "\(label) rawValue")
            // 다른 비트를 건드리지 않는다 — 시작 종류만 실린 값이어야 한다.
            expect(sectionDef.property & ~(0b11 << 20)) == 0
        }
    }

    func testUserPageStartNumberKeepsPageStartsOnBoth() throws {
        // 사용자 지정 시작 쪽 번호는 `BOTH` + `page` 속성이다 — 종류 비트는 0이고
        // 번호는 `pageStartNumber`에 따로 실린다 (한글 12.30.0 `구역 설정 > 종류 =
        // 사용자` 저장본과 같은 배치, #173).
        let section = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody.replacingOccurrences(
                of: "pageStartsOn=\"BOTH\" page=\"0\"",
                with: "pageStartsOn=\"BOTH\" page=\"7\""
            )
        )
        let sectionDef = try XCTUnwrap(firstSectionDef(in: section))
        expect(sectionDef.propertyInfo.newPageNumberApplyRawValue) == 0
        expect((sectionDef.property >> 20) & 0b11) == 0
        expect(sectionDef.pageStartNumber) == 7
    }

    private func firstSectionDef(in section: HwpSection) -> HwpSectionDef? {
        for ctrl in section.paragraph[0].ctrlHeaderArray ?? [] {
            if case let .section(sectionDef) = ctrl {
                return sectionDef
            }
        }
        return nil
    }

    func testLineCacheUnknownsSurviveWhenPositionIsAlreadyUncertain() throws {
        // 문단에 미지 요소가 있어 캐시를 이미 버리기로 한 경우에도 캐시 안
        // 미지 요소는 진단에 남아야 한다 — 바깥 문단 루프가 linesegarray를
        // 건너뛰므로 여기서 안 걷으면 아무 데도 안 남는다.
        let section = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody + """
            <hp:p><hp:run charPrIDRef="7"><ext:mystery xmlns:ext="urn:x"/></hp:run>\
            <hp:linesegarray><ext:cacheGhost xmlns:ext="urn:x"/></hp:linesegarray></hp:p>
            """
        )

        let names = section.paragraph[1].unknownChildren.compactMap {
            String(bytes: $0.payload, encoding: .utf8)
        }
        expect(names).to(contain("mystery"))
        expect(names).to(contain("cacheGhost"))
    }

    func testDuplicateLineSegArrayIsDemotedAndDiscardsTheCache() throws {
        // 캐시는 첫 배열만 읽는다 — 둘째를 그냥 건너뛰면 값도 진단도 없이
        // 사라지고(그 안 미지 요소까지) 낡은 캐시가 positionCertain인 채
        // 절대 조판에 채택된다.
        let section = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody.replacingOccurrences(
                of: "</hp:linesegarray>",
                with: "</hp:linesegarray>"
                    + "<hp:linesegarray><hp:ghostSeg/></hp:linesegarray>"
            )
        )

        let paragraph = section.paragraph[0]
        let names = paragraph.unknownChildren.compactMap {
            String(bytes: $0.payload, encoding: .utf8)
        }
        expect(names).to(contain("linesegarray"))
        expect(paragraph.paraLineSeg.paraLineSegInternalArray).to(beEmpty())
    }

    func testForeignLineSegArrayDecoyDoesNotHijackTheCacheLookup() throws {
        // 캐시 조회가 전역 known이면 <hh:linesegarray> 디코이를 집어 그 자식을
        // 한 번 더 보고한다 — 좁혀 조회한 자리는 조회와 소비가 같은 술어여야
        // 한다. 디코이 자신은 강등 레코드로 한 번만 남는다.
        let section = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody.replacingOccurrences(
                of: "<hp:linesegarray>",
                with: "<hh:linesegarray "
                    + "xmlns:hh=\"http://www.hancom.co.kr/hwpml/2011/head\">"
                    + "<hh:decoyChild/></hh:linesegarray><hp:linesegarray>"
            )
        )

        let names = section.paragraph[0].unknownChildren.compactMap {
            String(bytes: $0.payload, encoding: .utf8)
        }
        expect(names).to(contain("linesegarray"))
        expect(names).toNot(contain("decoyChild"))
    }

    func testLineCacheWithNestedUnknownInsideSegmentIsRejected() throws {
        // lineseg는 속성 전용 — 유효 lineseg 안의 미지 자식은 직계 수
        // 대조를 통과하므로 세그먼트 층에서 따로 거부해야 한다.
        let section = try HwpxSectionFixture.mapSection(
            HwpxSectionFixture.blankBody.replacingOccurrences(
                of: "flags=\"393216\"/>",
                with: "flags=\"393216\"><hp:cacheExtra/></hp:lineseg>"
            )
        )

        let paragraph = section.paragraph[0]
        expect(paragraph.paraLineSeg.paraLineSegInternalArray).to(beEmpty())
        let names = paragraph.unknownChildren.compactMap {
            String(bytes: $0.payload, encoding: .utf8)
        }
        expect(names).to(contain("cacheExtra"))
    }

    func testSecPrWrapperDescendantsDegradeIntoDiagnostics() throws {
        // pagePr는 margin만, margin·startNum은 속성만 읽는다 — 래퍼 안
        // 확장 요소가 진단에 남아야 한다.
        let xml = """
        <hp:secPr xmlns:hp="http://www.hancom.co.kr/hwpml/2011/paragraph" id="">\
        <hp:pagePr width="59528" height="84186"><hp:pagePrExtra/>\
        <hp:margin left="8504"><hp:marginExtra/></hp:margin></hp:pagePr>\
        <hp:startNum page="0"><hp:startNumExtra/></hp:startNum>\
        </hp:secPr>
        """
        let sectionDef = try HwpxSecPrMapper.mapSectionDef(
            try parse(xml), tables: HwpxIdTables(), options: .default,
            maxDepth: HwpReadLimits.default.maxNestingDepth
        )

        let names = sectionDef.unknownChildren.compactMap {
            String(bytes: $0.payload, encoding: .utf8)
        }
        expect(names).to(contain("pagePrExtra"))
        expect(names).to(contain("marginExtra"))
        expect(names).to(contain("startNumExtra"))
        // 소비되는 래퍼 자체는 강등되지 않는다 (음성 대조).
        expect(names).toNot(contain("margin"))
    }

    func testPagePrLookupIgnoresOtherVocabularyDecoy() throws {
        // firstChild 전역 매칭이면 진짜 앞의 hh:pagePr 디코이가 쪽 기하를 대체한다.
        let xml = """
        <hp:secPr xmlns:hp="http://www.hancom.co.kr/hwpml/2011/paragraph" \
        xmlns:hh="http://www.hancom.co.kr/hwpml/2011/head" id="">\
        <hh:pagePr width="11111" height="22222"/>\
        <hp:pagePr width="59528" height="84186"/>\
        </hp:secPr>
        """
        let sectionDef = try HwpxSecPrMapper.mapSectionDef(
            try parse(xml), tables: HwpxIdTables(), options: .default,
            maxDepth: HwpReadLimits.default.maxNestingDepth
        )

        expect(sectionDef.pageDef.width) == 59528
        expect(sectionDef.pageDef.height) == 84186
        // 디코이는 소비되지 않았으므로 진단에 남는다.
        let names = sectionDef.unknownChildren.compactMap {
            String(bytes: $0.payload, encoding: .utf8)
        }
        expect(names).to(contain("pagePr"))
    }

    func testVariableColumnCountFollowsParsedSizes() throws {
        // 선언 colCount=3에 colSz 2개 — 파싱 구조가 정본이다. 선언을 믿으면
        // columnFrames의 count 대조(widths.count == count)가 widthArray를
        // 버리고 등폭으로 그린다.
        let xml = """
        <hp:colPr xmlns:hp="http://www.hancom.co.kr/hwpml/2011/paragraph" id="" \
        type="NEWSPAPER" layout="LEFT" colCount="3" sameSz="0" sameGap="0">\
        <hp:colSz width="100" gap="1"/><hp:colSz width="200" gap="2"/>\
        </hp:colPr>
        """
        let column = HwpxSecPrMapper.mapColumn(
            try parse(xml), maxDepth: HwpReadLimits.default.maxNestingDepth
        )

        expect(column.property.count) == 2
        expect(column.widthArray) == [100, 200]
    }

    func testOversizedVariableColumnListFallsBackToEqualWidth() throws {
        // 8비트 count가 못 담는 폭 목록은 채택 불능 — 등폭 폴백으로 그리되
        // 버려진 colSz가 진단에 남아야 조용히 지나가지 않는다.
        let sizes = String(repeating: "<hp:colSz width=\"10\" gap=\"1\"/>", count: 256)
        let xml = """
        <hp:colPr xmlns:hp="http://www.hancom.co.kr/hwpml/2011/paragraph" id="" \
        type="NEWSPAPER" layout="LEFT" colCount="256" sameSz="0" \
        sameGap="0">\(sizes)</hp:colPr>
        """
        let column = HwpxSecPrMapper.mapColumn(
            try parse(xml), maxDepth: HwpReadLimits.default.maxNestingDepth
        )

        expect(column.widthArray).to(beNil())
        let names = column.unknownChildren.compactMap {
            String(bytes: $0.payload, encoding: .utf8)
        }
        expect(names.filter { $0 == "colSz" }.count) == 256
    }

    func testColumnLookupsIgnoreOtherVocabularyDecoys() throws {
        let xml = """
        <hp:colPr xmlns:hp="http://www.hancom.co.kr/hwpml/2011/paragraph" \
        xmlns:hh="http://www.hancom.co.kr/hwpml/2011/head" id="" type="NEWSPAPER" \
        layout="LEFT" colCount="2" sameSz="0" sameGap="0">\
        <hh:colSz width="999" gap="9"/>\
        <hp:colSz width="100" gap="1"/><hp:colSz width="200" gap="2"/>\
        <hh:colLine type="SOLID" width="0.4 mm" color="#FF0000"/>\
        </hp:colPr>
        """
        let column = HwpxSecPrMapper.mapColumn(
            try parse(xml), maxDepth: HwpReadLimits.default.maxNestingDepth
        )

        expect(column.widthArray) == [100, 200]
        // hh:colLine 디코이는 구분선을 만들지 않는다.
        expect(column.dividerType) == 0
        let names = column.unknownChildren.compactMap {
            String(bytes: $0.payload, encoding: .utf8)
        }
        expect(names).to(contain("colSz"))
        expect(names).to(contain("colLine"))
    }

    func testSectionControlDemotionDepthHonorsTheCallerLimit() throws {
        // secPr·colPr 강등도 같은 호출자 한도를 따라야 한다 — 그림·표와 함께
        // 매퍼 네 곳이 모두 본문·헤더와 한 규약을 쓴다.
        let deep = "<ext:deep xmlns:ext=\"urn:x\">"
            + "<ext:a><ext:b><ext:c/></ext:b></ext:a></ext:deep>"
        let body = HwpxSectionFixture.blankBody
            .replacingOccurrences(of: "</hp:secPr>", with: deep + "</hp:secPr>")
            .replacingOccurrences(
                of: "sameSz=\"1\" sameGap=\"0\"/>",
                with: "sameSz=\"1\" sameGap=\"0\">" + deep + "</hp:colPr>"
            )
        func depth(of record: HwpUnknownRecord) -> Int {
            1 + (record.children.map(depth(of:)).max() ?? 0)
        }
        func deepDepth(_ records: [HwpUnknownRecord]) throws -> Int {
            depth(of: try XCTUnwrap(records.first {
                String(bytes: $0.payload, encoding: .utf8) == "deep"
            }))
        }
        func depths(_ options: HwpLoadOptions) throws -> (section: Int, column: Int) {
            let section = try HwpxSectionFixture.mapSection(body, options: options)
            let ctrls = try XCTUnwrap(section.paragraph[0].ctrlHeaderArray)
            guard case let .section(sectionDef) = ctrls[0],
                  case let .column(column) = ctrls[1]
            else {
                throw HwpError.invalidXML(entry: "", reason: "unexpected controls")
            }
            return (
                try deepDepth(sectionDef.unknownChildren),
                try deepDepth(column.unknownChildren)
            )
        }

        // 대조군: 기본 한도에서는 네 겹이 그대로 남는다.
        let full = try depths(.default)
        expect(full.section) == 4
        expect(full.column) == 4

        let capped = try depths(
            HwpLoadOptions(readLimits: HwpReadLimits(maxNestingDepth: 2))
        )
        expect(capped.section) == 2
        expect(capped.column) == 2
    }

    func testColumnPropertyRawValueMatchesTypedFields() throws {
        // typed 필드만 채우면 rawValue가 0으로 남아 같은 모델이 "일반 다단·
        // 1단·등폭"이라는 어긋난 값을 함께 주장한다.
        let xml = """
        <hp:colPr xmlns:hp="http://www.hancom.co.kr/hwpml/2011/paragraph" \
        type="BALANCED_NEWSPAPER" colCount="3" sameSz="0">\
        <hp:colSz width="100" gap="10"/><hp:colSz width="200" gap="10"/>\
        </hp:colPr>
        """
        let column = HwpxSecPrMapper.mapColumn(
            try parse(xml), maxDepth: HwpReadLimits.default.maxNestingDepth
        )

        expect(column.property.rawValue) != 0
        let decoded = try HwpColumnProperty.load(column.property.rawValue)
        expect(decoded.type) == column.property.type
        expect(decoded.direction) == column.property.direction
        expect(decoded.isSameWidth) == column.property.isSameWidth
        // 비등폭 분기가 count를 colSz 수로 고쳐 쓴 **뒤**의 값이 실려야 한다.
        expect(decoded.count) == 2
        expect(column.property.count) == 2
    }
}
