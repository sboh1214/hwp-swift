# 프로젝트 지식 베이스

## 개요

한글과컴퓨터의 한글 문서 파일(`.hwp`·`.hwpx`)을 파싱하고 렌더링하고 편집하는 Swift
package. HWP 파일은 OLE compound document이며, 그 안의 stream들은 record tree
구조로 인코딩되어 있다. HWPX(OWPML)는 ZIP(OCF) + XML이고, `HwpFile` 진입점이
선두 바이트로 두 포맷을 자동 감지해 **같은 모델로 변환 파싱**한다
(`Sources/CoreHwp/Hwpx/AGENTS.md`). Swift 5.9+, macOS 14+/iOS 17+, LGPL.

**4개 library target**:
- `CoreHwp` — 파서 (HWP·HWPX → typed model) + 편집 엔진 (원본 바이트를 고쳐 쓰기, `package` 접근 수준)
- `HwpKitCore` — 렌더 코어와 편집기 `HwpDocumentEditor` (platform-neutral, CoreGraphics/CoreText/Foundation only)
- `HwpKitNative` — 플랫폼 브릿지 (AppKit + UIKit)
- `HwpKit` — SwiftUI 공개 API (뷰어·편집기) + PDF 내보내기·쪽 축소판

## 구조

```
hwp-swift/
├── Sources/CoreHwp/       # 파서
├── Sources/CHwpZlib/      # 비-Apple deflate 해제용 system zlib module map
├── Sources/HwpKitCore/    # 렌더 코어 — 파이프라인/모델/paint list (AGENTS.md 참조)
├── Sources/HwpKitNative/  # 플랫폼 브릿지 — CALayer/View (AGENTS.md 참조)
├── Sources/HwpKit/        # SwiftUI 공개 API + PDF 내보내기·쪽 축소판 (AGENTS.md 참조)
├── Sources/*/*.docc/      # 타깃별 DocC 카탈로그 (모듈 시작 페이지·Topics 구성)
├── Tests/{CoreHwp,HwpKitCore,HwpKitNative,HwpKit}Tests/
├── Sample/                # HwpSwiftSample.xcodeproj (xcodegen, path: ..)
├── Package.swift          # swift-tools-version:5.9
├── .github/workflows/     # ci.yml, cd.yml, docs-check.yml
├── .github/actions/build-docs-site/  # DocC 사이트 CI 빌드 절차의 단일 원본 (cd.yml + docs-check.yml 공용)
├── .github/pages/         # DocC 사이트 첫 화면 (README 설치 안내의 사본)
└── .github/release-drafter.yml  # 릴리스 노트 분류 + 라벨 → 다음 버전 산정
```

폴더명과 파일명은 **공백 없는 PascalCase**를 사용한다 (예:
`CtrlHeader/`, `DocumentProperties/`, `IdMappings/`). 한컴 공개 문서의
절 제목은 public doc-comment와 문서 설명에서 보존하고, 실제 경로명에서는
공백을 제거한다.

## 어디를 볼 것인가

| 작업 | 위치 |
|------|------|
| 새 stream 파서 추가 | `Sources/CoreHwp/Streams/` + `HwpFile.init(fromOLE:)`에 등록 |
| 새 record 태그 추가 | `Sources/CoreHwp/Enums/Hwp{DocInfo,Section}Tag.swift` |
| 새 컨트롤 ID 추가 | `Sources/CoreHwp/Enums/CtrlId/` + `Models/Section/CtrlHeader/` + `HwpCtrlId` enum + `Models/HwpParseDiagnostic.swift`의 진단 순회 |
| 새 모델 추가 | `Sources/CoreHwp/Models/...` 하위에 `Utils/Protocols/`의 프로토콜을 채택하여 작성 |
| 기본 타입 확장 | `Sources/CoreHwp/Utils/Extensions/` |
| 새 미지원 문서 종류 추가 | `Models/FileHeader/HwpFileProperty.swift`의 `unsupportedFeature`(비트 → 종류) + `HwpError.swift`의 `HwpUnsupportedFeature` → HwpKit의 `HwpUnsupportedDocumentKind` 매핑(`switch`가 모든 케이스를 나열하므로 새 종류가 누락되면 컴파일 오류가 발생한다) + `HwpDocumentLoadError.description` + `HwpDocumentLoaderTests.testErrorDescriptionsCoverEveryCase` 배열 + 픽스처 manifest `expectedError` (#117) |
| 테스트 픽스처 추가 | 테스트 파일과 같은 폴더에 `.hwp` 배치 (`openHwp(#file, "name")` 사용). `Tests/CoreHwpTests/Fixtures/`에 넣으면 `HwpLayoutRenderParitySweepTests`가 자동으로 훑으므로 그쪽 실측 핀(문단 수·측정 수·컨테이너 수)을 함께 갱신한다 |
| HWPX 픽스처 추가 | `Tests/CoreHwpTests/HwpxFixtures/<id>/` (`openHwpx` 사용, 별도 루트라 위 스윕 핀에는 영향 없음 — `HwpxFixtures/README.md`의 생성 정책 참조). 대신 **뷰어 계층 핀**이 걸린다: manifest에 `sourceHwpFixture`(HWP 쌍)와 `pageCount`+`pageCountSource`를 채운다 — `Tests/HwpKitTests/HwpxFixtureRenderTests.swift`가 파싱 가능한 픽스처 전부에 쪽수 핀과 출처를 **등식으로 강제**하므로 빠뜨리면 빨개진다 (`expectedError` 픽스처만 예외). 유실 가드용 하한도 함께 올린다 — `HwpxFixtureRenderTests`에 여덟 곳(픽스처 수 1 + 비교 쌍 6 + 가시 텍스트 1), `HwpxFixtureCopyParityTests`·`HwpxFixtureManifestTests`·`HwpxHwpEquivalenceTests`·`HwpParagraphNumberingFixtureTests`에 각 한 곳이다 (정확한 현재 값은 `rg 'count\) >= ' Tests/`로 확인한다 — 여기 숫자를 적으면 곧 낡는다) |
| HWPX 매핑 확장 (요소 승격) | `Sources/CoreHwp/Hwpx/Owpml/HwpxControlMapper.swift` 분류표 + 대응 매퍼 (`Hwpx/AGENTS.md`의 불변식 준수) |
| 새 공개 진입점 추가 | 해당 타깃의 `Sources/<타깃>/<타깃>.docc/<타깃>.md`에 있는 `## Topics`에도 등재한다. 누락해도 빌드가 성공하므로 CI에서는 감지하지 못한다(아래 "DocC 문서 사이트" 참고). |

## 코드 맵

| 심볼 | 위치 | 역할 |
|------|------|------|
| `HwpFile` | [HwpFile.swift](file:///Users/sboh/Repos/hwp-swift/Sources/CoreHwp/HwpFile.swift) | 유일한 public 진입점: `init(fromPath:)`/`init(fromData:)`/`init(fromWrapper:)` (각각 `readLimits:` 또는 `options:` 오버로드), `init()` |
| `HwpLoadOptions` | [HwpLoadOptions.swift](file:///Users/sboh/Repos/hwp-swift/Sources/CoreHwp/HwpLoadOptions.swift) | `readLimits` + `preserveRawPayload`(기본 true) + `recoverPartialContent`(기본 false — 아래 "부분 복구"). `.viewer` 프리셋은 rawPayload 보존을 끄고 (압축 해제 버퍼를 파싱 후 즉시 해제 — 뷰어 상주 메모리 대폭 절감) 부분 복구를 켠다 |
| `HwpError` | [HwpError.swift](file:///Users/sboh/Repos/hwp-swift/Sources/CoreHwp/HwpError.swift) | `CustomStringConvertible` + `LocalizedError`를 채택한 public error enum |
| `HwpStreamName` | [Enums/HwpStreamName.swift](file:///Users/sboh/Repos/hwp-swift/Sources/CoreHwp/Enums/HwpStreamName.swift) | OLE stream 이름 (`FileHeader`, `DocInfo`, `BodyText`, `\005HwpSummaryInformation`, `PrvText`, `PrvImage`) |
| `parseTreeRecord` | [Utils/HwpRecord.swift](file:///Users/sboh/Repos/hwp-swift/Sources/CoreHwp/Utils/HwpRecord.swift) | stream에서 tag/level/size record tree를 구성 |
| `StreamReader` | [Utils/Readers/StreamReader.swift](file:///Users/sboh/Repos/hwp-swift/Sources/CoreHwp/Utils/Readers/StreamReader.swift) | OLE → `Data` 변환 (압축 stream은 `HwpInflate`에 위임) |
| `HwpInflate` | [Utils/Readers/HwpInflate.swift](file:///Users/sboh/Repos/hwp-swift/Sources/CoreHwp/Utils/Readers/HwpInflate.swift) | raw DEFLATE 압축 해제. Apple `Compression` / 그 외 system zlib(`CHwpZlib`) — 둘 다 스트리밍 |

## 파싱 파이프라인

```
.hwp 파일
  → OLEFile (OLEKit)              # OLE compound document
  → StreamReader                   # 이름 있는 stream → Data (압축이면 HwpInflate)
  → DataReader / BitsReader        # Data 위의 cursor
  → parseTreeRecord (Utils)        # 10-bit tag / 10-bit level / 12-bit size 헤더로 record tree 구성
  → Hwp* 모델 (Models/)            # Hwp{FromData,FromRecord,...} 프로토콜을 통해 디코딩
  → HwpFile (public struct)
```

압축 여부는 `HwpFileHeader.fileProperty.isCompressed`에 있고, 이후 모든
하위 `load` 호출에 인자로 전달된다.

`.hwpx`는 같은 `HwpFile` init에서 선두 바이트(ZIP `PK`)로 갈라져 별도
파이프라인을 탄다: `HwpxArchive`(자체 ZIP 리더, method 8은 `HwpInflate` 재사용)
→ `HwpxContainer`(mimetype·encryption 게이트) → `HwpxXMLTreeParser`(SAX
mini-DOM) → `Hwpx*Mapper`(OWPML → 같은 `Hwp*` 모델 — id 리맵·WCHAR 스트림
합성) → `HwpFile`. 하류(뷰어)는 포맷을 모른다. 불변식·범위·실파일 검증 대기
항목은 `Sources/CoreHwp/Hwpx/AGENTS.md`가 정본이다.

`HwpReadLimits`는 OLE directory의 `streamSize`를 이용해 압축 입력과 비압축
stream을 읽기 전에 제한하고, 압축 해제 결과가 한도를 넘으면 typed
`HwpError.streamSizeLimitExceeded`로 거부한다. `HwpInflate`는 **전 플랫폼에서**
스트리밍 루프를 돌며 이 한도를 압축 해제 **도중**에 적용한다 (Apple은
`compression_stream`, 그 외는 system zlib `inflate`) — 다 풀고 나서 크기를 재는
후처리 거부가 아니라 실제 메모리 할당 cap이다. #101 전에는 비-Apple 폴백만
후처리 거부였으나 그 플랫폼 차이는 사라졌다.

per-stream 한도만으로는 유효한 자식이 많은 파일(BodyText·ViewText·BinData)이
집계로 메모리를 고갈시킬 수 있어 **파일 단위 집계 한도**(`maxAggregateStreamBytes`,
기본 1 GiB)를 둔다. `StreamReader`가 모든 read 경로에서 보유 byte를 누적해
초과 시 `HwpError.aggregateStreamSizeLimitExceeded`를 던진다 (오버플로 안전 비교).
ViewText는 optional이라 파싱 실패엔 빈 폴백이지만, 이 두 자원 한도 error는
폴백하지 않고 그대로 전파한다.

byte 한도와 별개로 **레코드 트리 깊이 한도**(`maxNestingDepth`, 기본 64)를 둔다.
위 두 자원 한도와 달리 이것은 **구조 유효성 한도**다 — 이미 읽어 들인 byte를
파싱하는 단계에서 발동하고, 인접한 level jump 가드와 같은
`HwpError.invalidRecordTree`로 보고되며, 따라서 ViewText의 파싱 폴백에도
동일하게 흡수된다(깊게 중첩된 ViewText는 정의상 손상·적대 입력이므로 BodyText
렌더로 폴백하는 것이 맞다). 전파되는 "자원 한도 error 2종"에 이것을 더하지 말 것.
레코드 헤더의 level은 10비트(≤1023)라 스펙만으로는 수백 단계 중첩이 가능한데,
typed 디코더들이 그 트리를 재귀로 내려가므로(표 셀 문단·리스트 컨트롤·글상자
문단·메모) 조작 문서가 catch 불가능한 스택 오버플로를 일으킬 수 있다.
`parseTreeRecord`는 `parentIndex = Int(level)` + 스택 절단/append 방식이라
`record.level == 실제 트리 깊이` 불변식이 성립하고 typed 재귀는 전부 자식
방향으로만 내려가므로, **이 한 지점의 level 가드가 모든 재귀를 함께 상한한다** —
모델에 depth를 부착하거나 `load` 시그니처를 바꿀 필요가 없다. 가드는 payload와
확장 크기를 읽기 **전**에 있어 조작 입력이 할당을 유도하지 못한다. 전 픽스처
실측 최대 level은 5이며, 회귀 테스트가 `maxNestingDepth: 8`로 이를 잠근다.

## 부분 복구 (#65·#67)

`HwpLoadOptions.recoverPartialContent`(기본 **false**)가 켜지면 손상 문단·구역이
문서 전체를 실패시키는 대신 **placeholder로 대체**되고 나머지 본문이 살아난다.
기본 모드는 종전 그대로 fail-fast다. `.viewer` 프리셋은 이 옵션을 켠다 — 한
문단 손상으로 뷰어가 백지가 되는 대신 나머지를 그리는 쪽이 낫다. **복구는
`CoreHwp` 파서에만 있다 — `HwpKit`/뷰어에 새 공개 API는 없다** (진단 노출은
아래 `HwpPaginator` 경유).

- **placeholder의 형태가 층마다 다르다.** 문단 placeholder
  (`HwpParagraph.parseFailurePlaceholder`)는 `paraText == nil`(하류 run builder가
  빈 문단으로 처리)에 원본 레코드를 `unknownChildren`에 통째로 보존한다. 구역
  placeholder(`HwpSection.parseFailurePlaceholder`)는 빈 문서 템플릿 문단
  (sectionDef+column 컨트롤)을 채워 조판 전제를 지키고 **구역 수를 보존**해 뒤
  구역 자리가 밀리지 않게 한다. 원본 구역 스트림은 보존 모드 한정으로
  (`preservedPayload` 게이트) `rawPayload`에 실어 재파싱 근거를 남긴다.
- **구역의 첫 문단 손상은 문단이 아니라 구역 단위로 승격된다** (#110).
  `sectionDef`는 구역의 첫 문단에만 붙는데 (`blankDocumentParagraph`),
  paginator는 `sectionDef(in:)` **하나로만** 구역 경계를 인식한다
  (`flushPageBeforeProcessing`·`applySectionDef` — `nextSectionIndex` 전진은
  지오메트리에 아무 영향이 없다). 첫 문단을 sectionDef 없는 문단 placeholder로
  삼키면 그 구역이 **앞 구역의 종이·여백·단·번호로 조판된다**. 그래서
  `HwpSection.load`의 문단 루프는 `paragraphs.isEmpty`일 때 복구를 건너뛰고
  전파해, `HwpFile`이 구역 단위 placeholder로 승격시킨다. 중간·뒤 문단 손상은
  종전대로 문단 placeholder다 (그 자리엔 sectionDef가 없으므로 경계가 안전).
- **진단은 `parseFailure: String?` 필드다** — `HwpParagraph.parseFailure` /
  `HwpSection.parseFailure`. 정상 파싱은 nil. **Equatable/Hashable에 참여한다**:
  placeholder와 진짜 빈 문단/구역이 같다고 판정되면 복구 흔적이 비교에서
  지워지기 때문이다. 별도 `HwpRecoveryDiagnostic` 타입은 없다.
- **recovery-exempt는 4종이다** (`HwpError.isRecoveryExempt`):
  자원 한도 3종(`streamSizeLimitExceeded`·`aggregateStreamSizeLimitExceeded`·
  HWPX 컨테이너의 `archiveEntrySizeLimitExceeded`)에
  더해 **`unsupportedFeature`**(암호·배포용·DRM — 뷰어가 그릴 수 있는 최소
  전제). 이 4종은 복구 모드에서도 placeholder로 삼키지 않고 그대로 throw한다.
  집합 멤버십은 `HwpErrorTests.testRecoveryExemptSetCoversResourceLimitsAndUnsupportedFeature`
  가 `HwpError` 케이스 단위로 고정한다 (exempt 4종 + `invalidRecordTree`는
  **비-exempt**로 명시) — **구조 손상은 복구 대상**이다.
- **메모 문단도 복구된다.** 손상 메모 문단을 그대로 전파시키면 호스트 문단
  전체가 placeholder가 되어 본문 텍스트까지 잃고 메모 그룹 경계도 사라진다.
  그래서 `HwpParagraph.load`의 메모 수집 루프가 메모 문단을 개별 placeholder로
  대체한다.
- **ViewText에는 복구를 켜지 않는다** (`HwpFile.parseViewSections`가
  `recoverPartialContent = false`로 강제). 표시본은 구역 하나라도 실패하면
  **전량 폐기해 BodyText로 강등**하는 기존 채택 규칙을 유지한다 — placeholder로
  개수를 보존하면 불완전 표시본이 채택 규칙(`displaySectionArray`)을 통과해 그
  구역을 백지로 만든다. `ViewText`의 "실패 시 빈 배열 폴백"은 종전 그대로다.
- **뷰어 진단 노출**: placeholder는 `HwpPaginator.unsupportedElements()`에
  `kind: .placeholder`로 나온다 — "손상 문단/구역/메모 문단 복구 (파싱 실패:
  …)". 복구가 내용을 조용히 숨기지 않게 하는 채널이다 (렌더는 placeholder의 빈
  텍스트를 그리지 않으므로 이 보고가 유일한 흔적). 메모 placeholder는 호스트
  문단이 정상 파싱돼 `parseFailure`로는 안 드러나므로 paginator가 메모 그룹과
  컨트롤 안 중첩 문단(표 셀·리스트·글상자)까지 재귀로 훑는다. 배너 UI는
  호스트 몫이다.

**버릴 내용이 없는 손상은 placeholder도 진단도 남기지 않는다.** 부분 복구 모드는 보여 주기만 하는
글자(미리보기, 글꼴·스타일 이름, 번호 형식)의 짝 잃은 대리 코드를 U+FFFD로 읽고, 모르는 강조점 번호,
경로가 없는 연결 그림, 참조 범위를 넘는 HWPX 스타일(257번째부터)은 그 항목만 비운다. DocInfo의
레코드 뒤에 남은 옛 데이터 조각은 건너뛴다(`docInfoRecords(in:)`). 한글이 여는 실제 저장본에서 나온
것들이다. 기본 모드는 모두 종전대로 거부한다. 편집기는 이런 문서를 고칠 수
있게 열고, 문단이나 구역이 빠졌을 때만 읽기 전용으로 연다.

**#67이 같은 브랜치에 있는 이유는 복구의 인접 정리라서다** —
`HwpParaText.wcharCount`가 문단당 `reduce` 재계산에서 **파스 루프 누적 저장값**
으로 바뀌었다 (값·공개 API 동일, `charArray` 변경 시 didSet 재동기화). 파생값
이라 Equatable/Hashable에서 제외된다 (payload **유무** 파생이라 `HwpChar`
동등성과 어긋날 수 있음). 표 셀
헤더의 **도달 불가능한** 음수 `paragraphCount` 가드도 제거됐다 — 표 셀은
`UInt16`을 `Int32`로 승격해 읽어 항상 비음수다 (리스트/글상자와 달리 bytes 6-7이
셀 확장 속성이라 읽기 폭을 넓힐 수 없다는 근거를 주석으로 못박음). 되살리지 말 것.

## 미해석 요소 집계 (#66)

`HwpFile.parseDiagnostics()`가 문서 전체를 순회해 파서가 해석하지 못한 요소를
`[HwpParseDiagnostic]`(kind + tagId/ctrlId + path + detail)로 집계한다 —
`HwpFile`의 첫 `extension`이고, 타입은
[`Models/HwpParseDiagnostic.swift`](file:///Users/sboh/Repos/hwp-swift/Sources/CoreHwp/Models/HwpParseDiagnostic.swift)에
있다. 용도는 QA·텔레메트리·버그 리포트·픽스처 회귀 신호다.

- **역할 경계**: `HwpUnsupportedDetector`/`unsupportedElements()`는 "미지원
  요소가 **화면에서** placeholder로 보이는가"(조판된 쪽에 실린 컨트롤 한정)를,
  `parseDiagnostics()`는 "파서가 무엇을 해석하지 못했는가"(조판 무관, ViewText·
  메모·중첩 문단 포함)를 다룬다. 이 문장은 Detector doc-comment에도 있다.
- **kind 6종**: `unknownRecord`(모든 `unknownRecords`/`unknownChildren` +
  `HwpUnknownRecord.children` 재귀 — `.child[i]` 세그먼트),
  `unknownControl`/`notImplementedControl`(컨트롤 단위 — 이때 `ctrlId` 채움),
  `recoveredSection`/`recoveredParagraph`/`recoveredMemoParagraph`
  (복구 placeholder — `detail`에 `parseFailure` 사유).
- **`notImplementedControl`은 `HwpCtrlId.notImplemented`만이 아니다.** typed 승격
  실패 시 표·도형은 `.notImplemented`로 떨어지지만 other/field 계열은 **제네릭
  래퍼**로 보존된다 (`columnOrOther`·`sectionDefOrOther`·
  `pageNumberPositionOrOther`·`listControlOrOther` → `.other`,
  `hyperLinkOrField` → `.field`). 그 래퍼도 같은 kind로 보고한다 — **자식이 없는
  폴백은 보고하지 않으면 진단이 통째로 비어** QA·텔레메트리가 완전한 파스로
  오인한다. 판별은 **비대칭**이다: `.other`는 `HwpOtherCtrlId` 17종이 전용 파서
  7종 아니면 `otherControl`이 이름 붙인 case 10종으로 남김없이 라우팅되므로
  **도달 자체가 폴백의 증거**지만, `.field`는 대부분의 field id에게 제자리라
  `ctrlId == .hyperLink`일 때만 폴백이다. "래퍼면 무조건 보고"로 넓히면 정상
  `.field` 컨트롤이 전부 오탐되므로 음성 대조군이 짝으로 있다
  (`ParseDiagnosticsFallbackTests`). 폴백 자체가 `HwpError` 3종
  (`canFallbackToRawControl`)에만 열려 있어 `recordDoesNotExist`처럼 그 밖의
  오류는 전파된다 — 합성 입력으로 이 경로를 재현하려면 그 집합 안의 오류를
  유도해야 한다.
- **순회 범위**: DocInfo(최상위 `unknownRecords` + idMappings/docData/
  distributeDocData/compatibleDocument/layoutCompatibility/raw record 계열의
  `unknownChildren`) → `sectionArray`·`viewSectionArray`(path 접두사
  `section[i]`/`viewSection[i]`로 갈림) → 문단 → 컨트롤 재귀(표 셀·리스트
  4종·글상자·shape component detail 16종·ctrlData) → 메모 그룹
  (`memo[g].paragraph[m]` — 그룹 인덱스가 메모 하나를 특정).
- **이중 보고 방지 별칭 규칙** — 걷지 않는 필드가 넷 있다:
  `HwpShapeControl.eqEditRecords`/`HwpShapeComponent.oleRecords`(typed 배열의
  raw 사본), `HwpListControl.header.unknownChildren`(`HwpCtrlHeader.load`가
  typed 소비된 리스트·문단까지 **전체** child를 raw로 담음),
  DocInfo **결합 배열의 소유 구간**(`memoShape`/`trackChange`/
  `trackChangeContent`/`trackChangeAuthor`는 idMappings 소유 구간,
  `forbiddenChar`는 idMappings **+ docData** 소유 구간 — 각각
  `docInfo.idMappings.…`/`docInfo.docData.forbiddenChar[i]` 경로에서 이미
  보고되므로 최상위 구간만 결합 인덱스로 걷는다). 최상위
  `docInfo.layoutCompatibility`는 compatibleDocument child의 **폴백 별칭**일 수
  있어 값이 같으면 건너뛴다. `.unknown`/`.notImplemented` 컨트롤의
  `header.unknownChildren`는 반대로 **걷는다** — 그 컨트롤은 아무것도 typed
  소비하지 않았다.
- **인접 정정**: 문단의 메모 계열 소비(`HwpParagraph.unconsumedRecords`)가 태그
  blanket 제외에서 **실제 소비 인덱스** 기반으로 바뀌었다. 종전에는 첫
  MEMO_LIST 앞의 stray 문단(66) child가 typed 소비도 raw 보존도 없이 모델에서
  사라졌고(집계가 구조적으로 볼 수 없는 유실), 문단 없는 MEMO_LIST는 빈 그룹
  으로 typed 소비됐는데도 unknownChildren에 중복 보존됐다. 둘 다 #66 리뷰에서
  발견·수정 — 가드는 `ParagraphMemoRecursionTests`의 stray/빈 그룹 테스트.
- **계약**: 결정적 순서 — 컨테이너(구역·문단·컨트롤) 순회는 문서 순서,
  컨테이너 **안**은 종류별 그룹 순서다(unknown record → 문단/컨트롤 재귀 —
  파스가 두 배열로 분리하며 원 스트림의 interleaving 위치를 버리므로 walker
  층에서 복원 불가). `.default`와 `.viewer`의 진단 동일
  (`HwpUnknownRecord`가 보존 off에서도 payload를 분리 복사로 유지하는 이유).
  walker 자체 깊이 상한 없음 — 파스 시점 `maxNestingDepth`(#64)가 이미 유계.
  정상 픽스처 전수(전 35종 중 expectedError 4종 제외 31종)에서 복구 kind 0건, 실저장본 진단은
  `legacy-common-control-property`의 hiddenComment 계열 3건이 비-공허 앵커다.
  스위트: `Models/Document/ParseDiagnosticsTests.swift`(합성) +
  `FixtureHarness/FixtureRegression/FixtureParseDiagnosticsTests.swift`(픽스처
  전수·manifest 대조·track-changes 주입 분리).

## 컨벤션

- **`HwpPrimitive = Hashable & Sendable`** — 모든 모델이 채택 (typealias는 [`HwpPrimitive.swift`](file:///Users/sboh/Repos/hwp-swift/Sources/CoreHwp/Utils/Protocols/HwpPrimitive.swift)). 전 모델이 값 타입이라 `Sendable`은 자동 충족 — 백그라운드 파싱 → UI 전달이 컴파일러 검증된다.
- [`Utils/Protocols/`](file:///Users/sboh/Repos/hwp-swift/Sources/CoreHwp/Utils/Protocols/)의 **loader 프로토콜**은 `static load(...)`를 default 구현으로 제공하며 EOF를 강제한다 — reader에 잔여 byte가 있으면 `HwpError.bytesAreNotEOF`를 throw. 채택 측은 `init(_ reader: inout DataReader, ...)`만 작성. record 갈래는 **tag 검증까지 default가 흡수한다** — `HwpTagValidatedRecord`(`WithVersion`)를 채택하고 `static let expectedTag`만 선언하면 `load` override가 필요 없다 (#83).
- public 타입의 **한국어 doc-comment**는 한컴 공개 문서의 절을 참조한다. 편집 시 보존할 것.
- **`Tests/` 외부에서 `import XCTest` 금지.**
- **SwiftFormat** (`--swiftversion 5.9 --disable hoistTry`)과 **SwiftLint**가 CI 및 `pre-commit`에서 강제됨 — 다만 **적용 범위가 다르다**: SwiftFormat은 `swiftformat --lint .`이라 저장소 전체를 보고, SwiftLint는 `.swiftlint.yml`의 `included`에 적힌 경로만 본다(목록의 진실 원본은 그 파일이다 — 샘플 앱은 #140에서 들어왔다).

## 안티 패턴 (이 프로젝트 한정)

- 테스트에서 `XCTAssert*` 사용 — SwiftLint custom rule `no_xctassert` (severity: error)로 금지. Nimble `expect(...) == ...` 사용.
- EOF를 검사하지 않고 silent하게 byte 잔여 — loader 프로토콜의 `load`가 `bytesAreNotEOF`를 throw하도록 설계되어 있으므로, manual `init` 호출로 우회 금지. 승인된 opt-out은 tag-검증 모델의 `enforcesEOF = false` 하나뿐이고, 그것도 #83 이전 커스텀 load가 EOF를 보지 않던 **8종의 현행 동작 동결**이지 설계가 아니다 — 새 타입에서 끄지 말 것 (일괄 강제 전환은 실문서 확인과 함께 후속 이슈).
- 공백이 있는 새 파일/디렉터리명 추가 — 경로명은 PascalCase + 무공백을 유지.
- `Package.swift`의 Darwin platform 최소 버전을 더 낮추기 — `SWCompression 4.9.1` / `BitByteData 2.1.0`이 macOS 14+/iOS 17+를 요구한다. #101 이후 이 둘은 테스트 타깃 전용 의존이지만 `platforms:`는 패키지 단위라 하한은 그대로다 (내리려면 압축 해제 기준선부터 갈아야 한다). Linux는 CoreHwp·CoreHwpTests만 지원하며 빌드에 zlib 개발 헤더가 필요하다 (뷰어 타깃은 Apple 전용 프레임워크 의존 — `Package.swift`의 `canImport(Darwin)` 분기; CI matrix: macOS + ubuntu-latest).
- `swift-tools-version` 변경 시 `.swift-version`, `.swiftformat`, `.github/workflows/ci.yml`의 `test-linux` matrix 동시 갱신 누락 (`CONTRIBUTING.md` 참조).
- **설치 안내를 한 곳만 고치기** — 같은 스니펫이 `README.md`와 `.github/pages/index.html` 두 곳에 있다. 후자는 `build-docs-site` 액션의 마지막 단계에서 DocC 산출물의 `index.html`을 덮어써 배포하는 사이트 첫 화면이다 (`cp .github/pages/index.html ./docs/index.html`). README만 고치면 `hwp-swift.sboh.dev`가 낡은 안내를 계속 내보낸다 — 0.16.0 준비에서 실제로 갈렸다 (README는 `.upToNextMinor(from: "0.16.0")`로 옮겼는데 사이트는 `branch: "main"`에 남아 있었다). 릴리스 갱신 목록은 `CONTRIBUTING.md`의 "배포".
- **PR 라벨 누락·오분류** — 라벨은 릴리스 노트 분류만이 아니라 **다음 버전 번호**를 정한다 (`.github/release-drafter.yml`의 `version-resolver`, 기본 `patch`). 공개 API가 깨지면 `api-breaking`을 달아야 minor로 올라간다 — 1.0 전까지 파괴 변경은 major가 아니라 **minor**에 싣는 규약이므로, 이 라벨이 빠지면 브레이킹 릴리스가 patch 번호로 나간다. 분류 라벨은 PR마다 하나만 달며, 0.17.0부터 문서 PR에는 `maintenance`가 아니라 **`documentation`**(📚 Documentation)을 단다. CI·테스트·리팩터링 PR에만 `maintenance`를 단다. 규칙 전문은 `CONTRIBUTING.md`의 "Pull Request 라벨".
- **모듈별 `version` 상수 재도입** — `HwpKit.version` 같은 상수는 git 태그·`CHANGELOG.md`와 갈리는 두 번째 진실 원본이 된다. 타깃을 처음 만들 때 두었던 스텁 3종(`HwpKit.swift`·`HwpKitCore.swift`·`HwpKitNative.swift`, 각각 `version = "0.1.0-dev"`)은 참조 0건인 채 실제 버전과 어긋난 상태로 남아 있다가 0.16.0 준비에서 제거됐다.
- 테스트에서 **CoreFoundation 타입에 `as!`** 쓰기 — SwiftFormat의 `noForceUnwrapInTests`가 이를 `try XCTUnwrap(... as? CFType)`으로 자동 변환하는데, CF 타입 대상 `as?`는 컴파일러가 "항상 성공한다"며 **에러**로 막는다. 즉 포매터가 컴파일 불가능한 코드를 만들어 낸다. `// swiftformat:disable:next` 주석도 듣지 않으므로, 캐스트 자체를 없애 우회한다 (컴파일러 note가 제안하는 방식):
  ```swift
  let ref = value as CFTypeRef
  if CFGetTypeID(ref) == CTParagraphStyleGetTypeID() {
      let style = unsafeBitCast(ref, to: CTParagraphStyle.self)
  }
  ```
  타입을 실제로 검사하므로 `as!`보다 안전하기도 하다. CoreText 객체 (CTFont/CTLine/CTParagraphStyle)를 `Any`로 받아 오는 테스트 코드에서 재발하기 쉽다.
- **CF 컬렉션의 조건 캐스트를 안전망으로 쓰기** — `CFArray`를 `as? [CTTextTab]`처럼 받으면 원소 타입을 **검사하지 않고 성공한다** (실측 2026-08-26: CTTextTab 하나 + CFString 하나를 담은 CFArray가 `as? [CTTextTab]`에 count 2로 통과). 그래서 그 캐스트 실패에 기댄 폴백은 **도달 불능**이고 이물 원소는 뒤에서 터진다. 원소마다 `CFGetTypeID`로 거를 것 — `HwpSelectionRTF`의 탭 정지 변환이 그 형태이고, #118 리뷰가 도달 불능 폴백을 거기서 잡았다. 위 `as!` 항목과 같은 계열이지만 방향이 반대다: 그쪽은 컴파일이 막히고 이쪽은 **조용히 통과**한다.
- **폰트 바이너리 커밋** (`.ttf`/`.otf`/`.ttc`/`.woff`/`.woff2`) — 이 라이브러리는 폰트를 동봉하지 않는다 (README "폰트"). 세 겹으로 막혀 있다: `.gitignore` 확장자 패턴 → pre-commit 훅 `no-font-binaries` (`git add -f` 차단) → CI lint job의 `No font binaries` (훅 미설치 기여자·웹 UI 업로드 차단). 오픈 라이선스 폰트를 의도적으로 동봉하려면 `.gitignore`의 `!` 예외만으로는 안 된다 — 훅과 CI는 확장자만 보고 거부하므로 세 곳이 같은 예외 목록을 공유하도록 함께 고쳐야 한다. 한 번 커밋되면 history에 영구히 남으니 그 전에 라이선스를 확인할 것.
- **최상위 디렉터리를 새로 만들고 `.swiftlint.yml`의 `included`에 넣지 않기** — `included`는 화이트리스트라 새 디렉터리가 자동으로 들어오지 않는 반면 SwiftFormat은 저장소 전체를 보므로, **한쪽만 통과하는 상태가 조용히 유지된다**. `Sample/`이 그렇게 #140까지 SwiftLint 밖에 있었고, 그 사이 쌓인 길이 제한 위반이 편입 시점에 한꺼번에 터졌다. 경로를 더할 때는 그 자리에서 `swiftlint`를 돌려 오류 0을 확인한다.

## 명령어

```bash
swift build                                    # 빌드
swift test                                     # 테스트 실행
swift test --enable-code-coverage              # 커버리지 (lcov 추출·경로별 게이트는 .github/workflows/ci.yml Test (macOS) 잡의 스텝 — CoreHwp 95%·HwpKitCore 91% 하드 게이트)
HWP_PERF=1 swift test --filter Performance     # 성능 실측 (N=20,000 합성 + 타이트 임계; 기본은 N=1,000 스모크)
HWP_SNAPSHOT_TESTS=1 swift test --filter "FixtureRenderHash|FixturePreviewFidelity"  # 환경 의존 스위트 (기본 swift test·CI에서는 skip)
HWP_PARITY_SWEEP=1 swift test --filter HwpLayoutRenderParitySweep  # 측정·렌더 등가 전수 스윕 (기본은 legacy를 stride 31로 표본; 전수는 ~127s)
HWP_HANCOM_FONTS=1 swift test                  # 한컴오피스 번들 폰트 opt-in (기본 off — README "폰트"). 렌더 해시 기준선이 이 모드용으로 따로 있다
RECORD_RENDER_HASHES=1 swift test --filter FixtureRenderHash     # 렌더 픽셀 해시 기준선 레코딩 (Snapshots/ — gitignore, 이 머신·현재 폰트 모드 전용)
RECORD_BLOCK_SNAPSHOTS=1 swift test --filter FixtureBlockLayout  # 블록 좌표 스냅샷 재생성 (기준선은 커밋 대상 — diff 리뷰 필수)
RECORD_RENDER_GOLDENS=1 swift test --filter FixtureRenderGolden  # 결정론 잉크 그리드 골든 재기록 (기준선은 커밋 대상 — diff 리뷰 필수)
RECORD_NUMBERING_SNAPSHOTS=1 swift test --filter HwpParagraphNumberingFixture  # 문단 번호·개요 번호 라벨 스냅샷 재기록 (기준선은 커밋 대상 — diff 리뷰 필수, 레코딩 뒤 의도적으로 실패)
xcodebuild test -scheme Hwp-Swift-Package -destination 'platform=iOS Simulator,name=iPhone 17 Pro'  # iOS 테스트 (#if os(iOS) 코드는 여기서만 실행)
swiftformat .                                  # 포맷
swiftformat --lint .                           # CI lint 체크
swiftlint                                      # lint
pre-commit install && pre-commit run --all     # hook 설치 + 전체 실행
swift package --disable-sandbox preview-documentation --target CoreHwp  # DocC 미리보기 (한 번에 한 타깃만 지원. 전체 사이트 재현은 CONTRIBUTING.md의 "문서" 참고)
```

성능 게이트: CI는 스모크 파라미터만 상시 실행 (공유 러너 wall-time 하드
게이트는 flaky). 타이트 임계는 로컬 `HWP_PERF=1`로 확인 — 성능에 닿는
PR은 실측 수치를 커밋 메시지에 기록한다.

## 렌더 가드 다섯 층 (#69·#95·#178)

| 스위트 | 축 | 기준선 | CI |
|--------|-----|--------|-----|
| `FixtureRenderHashSnapshotTests` | 엄격·비이동 (전 픽스처 × 전 페이지 SHA-256) | `Snapshots/` **gitignore** | ✗ opt-in |
| `FixturePreviewFidelityTests` | 정합성 (PrvImage 오라클) — **1쪽뿐** | 소스 상수 임계 | ✗ opt-in |
| `FixtureBlockLayoutSnapshotTests`·`FixtureRenderGoldenTests`·`testPageCountsMatchManifest`·`HwpxFixtureRenderTests` | 관대·이동 가능 (좌표·잉크 그리드·페이지 수 — HWPX 쌍 포함) | **커밋됨** | ✓ 상시 |
| `FixtureFootnoteOverlapTests` | 성질 (각주 스택 ∩ 본문 = ∅, 각주 ⊆ 종이, 각주 영역 상단 ≥ 본문 상단) | **커밋됨** (소스 상수) | ✓ 상시 |
| `FixtureBaselineAnchorTests` | 정합성 (그려진 베이스라인 = 문서 자신의 줄 캐시 `lineLocation + baselineDistance`) | **문서에 적힌 값** (소스 상수) | ✓ 상시 |

넷째 줄은 좌표를 기록하지 않고 **성질**을 검사한다 (#95) — 위 셋은 전부 "안
바뀜"만 증명해서, 각주가 본문을 덮는 렌더가 헌법주석 362쪽에서 기준선으로 굳어
있어도 아무도 빨개지지 않았다. 겹침 예산은 #165(각주 이어짐, 한글 12.30 PDF
1,030쪽 전수 대조 — `Sources/HwpKitCore/AGENTS.md`)로 **전 픽스처 0**이 됐다 —
쪽수·총 침범·최대 침범 세 축 모두다. 예산이었을 때의 교훈은 남는다: 쪽수 하나로는
오독한다 — #95는 362 → 368쪽으로 **늘리면서** 총 침범을 14,707 → 6,917pt로
줄였다 (각주가 제 페이지로 돌아와 집계 대상 페이지는 늘고, 마지막 조각에 몰렸던
스택은 흩어진다). 각주 영역 **상단**이 본문 상단 위로 올라가지 않는 것과 각주가
**종이 밖으로** 나가지 않는 것은 예산이 아니라 불변식(0)이다. 두 경계는 블록
프레임이 아니라 **그려지는 범위**(프레임 ∪ 자손 개체 rect, 페인트와 같은
walker로 받는다)로 잰다 — 오버레이 개체는 블록을 키우지 않고 그려져 프레임만
보면 종이를 넘는 자손을 놓친다.

프레임 **하단** 초과도 이제 0이다 — 절대 캐시 모드의 스택이 본문 아래 자리에
맞춰 바닥 정렬되고 안 들어가는 각주는 나뉘거나 다음 쪽으로 가기 때문이다. 남는
경우는 빈 쪽에도 안 들어가는 분할 지점 없는 각주를 진행 보장으로 싣는 것뿐이라
(코퍼스 0건) 예산으로 두되 0이다. **문서가 불변식이라고 적은 것을 가드가 절반만
검사하면 그 절반은 없는 것과 같다** — #95 리뷰가 이 구멍을 상단만 보던 가드에서
찾아냈다.

**예산을 올려도 되는 경우는 하나뿐이다** — 정합성 수정이 총량을 늘릴 때. #95
리뷰 반영(조각 경계를 그려진 슬라이스로 통일)이 그 사례다: 368 → 366쪽·최대
353.0pt 불변인데 총 침범은 6,917 → 7,521pt로 올랐다. 캐시 좌표를 믿던 시절
뒷 쪽으로 밀려나 겹침을 면했던 각주가 참조 쪽으로 돌아와 제 쪽 본문 위에 다시
쌓이기 때문이다 (참조가 그 쪽에 없는 각주 43 → 1건). 이때도 **다른 축이
개선됨을 함께 보이고 근거를 소스 상수 옆에 남긴다** — 그러지 않으면 완화와
구분되지 않는다.

다섯째 줄은 기준선을 우리가 기록하지 않는다 (#178) — 오라클이 **문서 자신의 줄
캐시**(`PARA_LINE_SEG`)라 "안 바뀜"이 아니라 "한글이 적어 둔 자리인가"에 답한다.
한글이 그 자리에 실제로 그린다는 것은 PDF 내보내기의 벡터 베이스라인으로 확인했고
(합성 스윕 34줄·`CharShape` 12줄·`noori` 본문 18줄), 앵커가 글꼴 지표의 함수가
아니므로 결정론 resolver에서도 같은 값이라 CI에서 돈다.

CI ✓인 여섯 스위트가 도는 근거는 전부 `HwpFontResolver.testDeterministic`
하나다 — 폰트 조회 세 축(시스템 등록 폰트·한컴 번들·문서 대체 글꼴)을 모두
닫아 설치 폰트와 무관하게 같은 CTFont가 나온다. `HwpxFixtureRenderTests`도
쪽수 두 축(manifest 대조·HWP 쌍 대조)과 쪽 크롬 텍스트 축(HWP 쌍 대조, #135)·
차트 블록 수 축(HWP 쌍 대조, #134)에서 그 resolver를 쓰고, 같은 클래스의 가시
텍스트 축만 기본 resolver다 — 좌표가
아니라 문자열 포함만 보므로 폰트의 함수가 아니다 (HWP 쪽
`testAllFixturesRenderExpectedText`와 같은 기준).
**이 스위트들의 로더를 기본 resolver로 되돌리면 안 된다**: 좌표가 설치 폰트
메트릭의 함수가 되어 한컴오피스가 없는 CI 러너와 갈리고, 굴림·바탕·함초롬체가
설치된 한국인 기여자 머신에서만 빨개진다. **넷째 축은 대체 폰트다** — 세 축을 닫아 모든 face를 Menlo로
보내도 Menlo가 못 가진 글자는 CoreText가 호스트 폰트 목록에서 고른다. 헌법주석은
2,054자 중 1,929자(94%)가 Menlo 밖이라 사실상 조판 전체가 그 선택에 달려 있었고,
로마숫자 `Ⅵ`가 러너마다 다른 폰트로 잡혀 블록 좌표 기준선이 CI에서 갈렸다(#95).
`fallbackCascade`로 대체 목록을 명시해 닫았다 — macOS·iOS가 이제 같은 값을 낸다
(각주 겹침 총 침범 7,542pt 동일). 골든
임계를 잉크량 **비율**로 잡아 그 잔차를 흡수하되, 전역은 페이지 총잉크에
국소는 **그 셀 자신의** 잉크에 비례시킨다 — 국소를 페이지 최대 셀에서 뽑으면
표 테두리처럼 얇은 장식이 저잉크 셀에서 통째로 사라져도 통과한다 (실측:
noori p2에서 비영 셀의 30%까지 지워도 양쪽 통과).

골든 대상은 PrvImage 오라클이 닿지 않는 2쪽 이후만 고른다 (1쪽은 fidelity가
본다). 그래서 **골든을 새로 뜨기 전에 한글.app 실물과 육안 대조할 것** —
골든은 "바뀌었나"에만 답하고 "맞나"에는 답하지 않아, 틀린 렌더를 커밋하면
나중의 올바른 수정이 리뷰에서 회귀처럼 보인다.
`HWP_ALLPAGES=<id> HWP_ALLPAGES_DIR=<dir> swift test --filter testDumpAllPages`.
이 대조로 이미 한 장을 걸렀다 — noori p3은 표 높이가 틀리게 그려져 (선언
627.0pt vs 렌더 181.6pt) 대상에서 뺐고, 그 렌더 버그(#91 — 셀 안 떠 있는
개체가 셀 높이에 안 잡힘)를 고친 뒤 골든에 합류시켰다. **틀린 렌더를 골든에서
먼저 떼어 내는 이 절차가 실제로 작동한 사례다.**

한글.app에서 실측 지점을 찾을 때 **쪽 번호 오프셋**을 확인할 것 —
`legacy-common-control-property`(헌법주석)는 앞 로마자 12쪽 뒤 본문이 1로
재시작하므로 렌더 페이지 인덱스 N ↔ 한글 인쇄/상태바 쪽번호 N−12다. 한글의
찾아가기(`편집 > 찾기 > 찾아가기`)도 인쇄 번호를 받으므로, 렌더 471쪽을 보려면
459를 넣어야 한다 (#94 실측에서 확인).

블록 스냅샷의 **표본 페이지는 실측 지점을 따라 늘린다** — 1,030쪽 헌법주석은
전 페이지를 뜨면 기준선이 비대해져 표본만 커밋하는데(현재 10쪽), 그 표본이
"한글.app 실물과 대조해 옳다고 확인한 페이지" 목록을 겸한다. 표 셀 각주
귀속(484·485)에 이어 #94가 각주 안 그림·표 페이지(470·894)를 넣었다 — 실물
대조를 마친 페이지를 표본에 남겨야 다음 회귀가 그 지점에서 잡힌다.
#95가 넣은 721·722·723은 성격이 다르다: 조각 단위 각주 귀속의 **회귀 앵커**일 뿐
아직 실물 대조 전이다 (인쇄 711쪽 = 렌더 722에서 한글은 22)–26), 우리는 23)–26)).
표본에 실물 미대조 페이지를 넣을 때는 이렇게 주석으로 갈라 둘 것 — 안 그러면
다음 사람이 그 좌표를 "옳다고 확인된 값"으로 읽는다.

골든 스위트는 macOS 전용이다: iOS 시뮬레이터는 호스트 파일시스템의 폰트를 읽어
같은 기준선이 재현되지 않아 `#if os(macOS)`로 통째로 뺐다 (CI의 iOS 잡에서는
이 스위트가 존재하지 않는다). 반면 **블록 스냅샷·페이지 수에는 그 가드를 두지
않았다** — macOS에서 뜬 기준선이 시뮬레이터에서 그대로 통과함을 실측했고
(2026-07-29, iPhone 17 Pro, `xcodebuild test`), 즉 Menlo에 없는 한글이 타는 OS
캐스케이드가 두 OS에서 스냅샷 반올림(0.1pt) 안으로 일치한다. 러너 시뮬레이터의
폰트 구성은 다를 수 있으니 **첫 push의 iOS 잡을 확인할 것** — 갈리면 임계를
풀지 말고 이 둘도 macOS 전용으로 내리는 쪽이 맞다 (기준선의 의미가 흐려진다).

렌더 경로 최적화(캐시 도입 등)는 **속도는 실측, 등가성은 해시**로 나눠
증명한다: 같은 문서를 최적화 무력화 A/B로 N회 재조판·재드로해 배수를 재고,
같은 PR에서 픽셀 해시가 **양 폰트 모드 모두 무변화**임을 함께 보인다.
캐시는 파이프라인 단계로 층이 갈린다 — 조판 **입력**은 `HwpTextAttributeCache`
(글자 모양별 속성 사전; paginate 1.78x, 1,030쪽 문서 로드 1.42x —
`Sources/HwpKitCore/AGENTS.md`), 조판 **결과**는 `HwpPageLayer` 줄 배치 캐시
(재드로 1.85x/1.53x — `Sources/HwpKitNative/AGENTS.md`). 문서 빌드와 draw로
단계가 갈려 서로 독립이다.

## 문서 편집

`.hwp`와 `.hwpx`를 고쳐 **같은 포맷으로** 저장한다. 층은 넷이다.

| 층 | 자리 | 맡는 일 |
|---|---|---|
| 엔진 | `Sources/CoreHwp/Editing/` (Linux 포함) | 원본 바이트를 문단 단위로 고쳐 쓰기, 실행 취소, 무결성 검사 — `Sources/CoreHwp/AGENTS.md` "문서 편집" |
| 편집기 | `Sources/HwpKitCore/Editing/` | 공개 `HwpDocumentEditor`, 고친 쪽부터 다시 조판, 글자 자리 ↔ 화면 자리 — `Sources/HwpKitCore/AGENTS.md` "문서 편집기" |
| 뷰 | `Sources/HwpKitNative/{macOS,iOS}/HwpDocumentEditor*` | 한글 조합·캐럿·키보드·메뉴·클립보드 — `Sources/HwpKitNative/AGENTS.md` "편집 뷰" |
| SwiftUI | `Sources/HwpKit/Editor/` | `HwpDocumentEditorView`·`HwpEditorToolbar` — `Sources/HwpKit/AGENTS.md` |

어느 층을 고치든 지킬 것:

- **모델에서 파일을 만들지 않는다.** 모델은 해석한 것만 담으므로 그렇게 만든 파일은 내용을 잃는다.
  저장 원본은 언제나 처음 연 바이트이고, 고친 문단의 레코드와 XML 범위만 바꿔 넣는다.
- **화면의 모델은 고친 바이트를 다시 읽어 얻는다.** 모델과 바이트를 따로 고치면 언젠가 갈라진다.
- **원본대로 되쓸 수 없는 문단은 고치지 않는다.** 손상시키는 대신 `HwpEditorError.cannotEdit`로
  거절하고 문서는 그대로 둔다.
- **CoreHwp로 다시 열린다는 것은 한글이 연다는 뜻이 아니다.** 한글은 글자 수·마지막 문단
  비트·컨트롤 마스크·`ID_MAPPINGS` 개수가 어긋난 `.hwp`를 거부한다. 저장 직전에
  `HwpDocumentIntegrity`가 이것을 검사하고, 검사기 자체는 일부러 망가뜨린 파일로 검증한다
  (`Hwp5IntegrityCheckerTests`).
- **줄 캐시는 고친 문단부터 구역 끝까지 지운다.** 남기면 한글이 옛 자리에 글자를 겹쳐 그린다. 셀이면
  셀 끝까지와, 표를 품은 문단부터 구역 끝까지다. 문서를 열 때 미리 지우지는 않는다.
- **입력은 조판을 기다리지 않는다.** 1,030쪽 전체 재조판은 십여 초가 걸린다. 화면은 고친 쪽부터
  바뀌고, 캐럿은 아직 옛 모습인 쪽에서도 제자리를 찾는다.
- 저장 패널·"저장할까요?"·파일 접근 권한은 앱 몫이다 (`Sample/HwpSwiftSample/EditorSession.swift`).

편집하지 않는 것: 표 구조, 그림 삽입, 글상자·각주·머리말·캡션 안의 글자, 변경 추적, 포맷 변환 저장.
ViewText가 있거나 복구하며 문단·구역을 빠뜨린 문서는 `HwpEditorReadOnlyReason`을 달고 읽기 전용으로
열린다.

## 문서 내 검색 (#75)

검색은 **선택과 같은 조판을 공유**한다 — `HwpSearchController.attach(to:)` 가
`HwpSelectionController` 의 지오메트리를 그대로 쓰므로 하이라이트 좌표가
화면과 어긋날 수 없고 단위 캐시가 이중화되지 않는다. 별도 텍스트 인덱스를
만들지 않는다.

- 계층: 엔진·세션은 `HwpKitCore/Search/`, 오버레이·스크롤은 `HwpKitNative`,
  공개 UI (`HwpSearchBar`/`HwpSearchNavigator`) 는 `HwpKit/Search/`.
- 매칭은 `HwpTextUnit.attributedString.string` 의 **UTF-16 오프셋** 위에서
  한다 (`HwpTextPosition.characterOffset` 의 정의). `plainText(for:)` 위에서
  매칭하면 U+FFFC 제거·문단 조각 결합 때문에 하이라이트 좌표계와 어긋난다.
- `.literal` 을 쓰지 않아 한글 NFD/NFC 가 동치로 비교된다. 대가로 **반환
  range 의 길이가 질의의 UTF-16 길이와 다를 수 있다** — 경계·커서 전진은
  반드시 반환된 range 를 그대로 쓴다 (`HwpSearchNormalizationTests` 가 고정).
- **동등성은 그 반대 축이다.** 렌더 모델의 `==` 는 정규 동치가 아니라 **UTF-16
  동일성**이어야 한다 (`HwpTextIdentity` — `AnyHwpBlock` 과
  `HwpLaidOutParagraph` 가 공유). Swift `String ==` 로 두면 정규화 형태만 다른
  재전달이 "같은 내용"으로 접혀 (`isEquivalentRefresh`) 재스캔이 생략되고, 낡은
  오프셋이 **밀린** 새 문자열에 그대로 적용돼 하이라이트가 어긋난다 (실측:
  "가나다" 7 → 분해형 10 UTF-16 단위). `hash` 는 정규 해시 그대로 둔다 —
  동일 ⟹ 정규 동치 ⟹ 같은 해시라 Hashable 계약이 유지된다. 이 결함은
  `setDocument` 의 nil-token 주석과 정면으로 어긋나 있었다: 거기서는 "얕은
  구조 동등성이 내용 차이를 못 잡는다"며 조기 반환을 포기해 놓고, 바로 그
  동등성으로 재스캔 생략을 결정하고 있었다.
- 목록(`matches`)은 반복 표 머리행 클론을 **단위 단위**로 dedup 하고,
  하이라이트(`highlightMatches`)는 클론을 남긴다 — `plainText(for:)` 의 기존
  정책과 같은 의미다. **두 목록의 차이는 클론뿐이다**: 절단 감지용
  프로브(상한+1)는 발행 전에 하이라이트에서도 빠진다. 남기면 탐색할 수 없는
  자리가 칠해지고 append 가 그 접두에서 이어받아 다음 스냅샷까지 따라간다.
  자르는 지점은 **초과 매치**이고 그 뒤에 클론이 올 일은 없다 — 스캔이 초과가
  난 그 단위에서 멈추고 한 단위 안의 매치는 dedup 운명이 같다.
- 프로그레시브 스냅샷은 `HwpGeometryChange.isProgressiveAppend` 로 **증분**
  재스캔한다. 로더 배치가 24 라 1,030쪽이면 스냅샷이 수십 회 온다.
- 그 증분은 `previousPageCount` 가 아니라 **발행된 접두**
  (`publishedPageUpperBound`) 에서 이어받는다. 스냅샷이 스캔 도중 오면 진행 중
  스캔이 취소되는데, 이어받는 쪽은 마지막으로 **발행된** 결과라 아직 안 훑은
  페이지와 스로틀에 걸려 발행되지 않은 페이지의 매치가 통째로 빠진다 (배치 24 >
  양보 간격 16이라 그 창이 배치마다 열린다).
- **동일 개수 스냅샷도 증분이다** (`>=`). 로더는 마지막 부분 스냅샷 뒤에 최종
  스냅샷을 한 번 더 내는데, 총 쪽수가 방출 지점(1·25·49…)에 딱 떨어지면
  (1쪽 문서는 **항상**) 토큰도 쪽수도 같고 `isComplete` 만 다르다. 이때 교체로
  보면 전량 재스캔이 돌며 사용자가 골라 둔 현재 매치가 첫 매치로 되돌아간다 —
  네이티브 `isProgressiveUpdate` 와 **같은 부등호**를 써야 한 사건을 두 층이
  같게 판정한다.
- `.truncated` 는 **빠뜨린 매치를 실제로 봤을 때만**이다. 상한보다 하나 더
  훑어 그 하나가 나왔을 때만 잘렸다고 보고한다 — `count >= 상한` 으로 판정하면
  상한과 총계가 정확히 같은 문서에서 "1 of 1+" 가 뜬다. 그 증거는 **발행
  접두에 남지 않으므로** (발행은 상한까지만 자른다) 상태로 지속해야 한다 —
  append 가 그 접두에서 이어받으니, 안 들고 있으면 뒤 페이지에 매치가 없을 때
  (동일 개수 최종 스냅샷 포함) 절단 표시가 조용히 사라진다. 공개 수치 인자
  (`matchLimit`·`snippetPadding`) 는 `Int.max` 가 들어와도 트랩하면 안 되므로
  포화 덧셈·클램프를 **산술보다 먼저** 한다 (`Sources/HwpKit/AGENTS.md` 의
  바인딩 방어와 같은 기준 — 그쪽은 `Int.min`, 이쪽은 `Int.max` 다).
- **내용이 같은 재전달은 다시 훑지 않는다** (`HwpGeometryChange.isEquivalentRefresh`).
  nil-token 문서는 `setDocument` 의 조기 반환에 걸리지 않아 SwiftUI 업데이트마다
  지오메트리가 새로 만들어지는데, 그때마다 재스캔하면 현재 매치가 첫 매치로
  되돌아가 `currentPage` 바인딩을 쓰는 호스트에서는 **쪽을 넘는 탐색이 불가능**해진다
  (탐색 → 쪽 보고 → 바인딩 쓰기 → 업데이트 → 재전달 → 리셋). `==` 가 블록
  텍스트·payload 까지 비교하므로 좌표계는 그대로고, 달라질 수 있는 렌더 속성은
  rect 재계산이 흡수한다. **그 논증의 축은 좌표계 하나가 아니다** — 검색 결과는
  dedup **분류**에도 달려 있는데 그 입력인 반복 머리행 클론 표식은
  `attributedString` 의 속성이라 문자열 비교에 안 걸린다. 그 플래그만 뒤집힌
  재전달이 "같은 내용"으로 접히면 목록·현재 매치가 옛 분류에 머물므로
  `AnyHwpBlock.==`/`hash` 가 그 표식을 함께 본다 (판정은 선택·검색과 같은 술어).
  **그 층만으로는 프로덕션에서 무동작이다** — 실제 반복 머리행 블록은
  top-level `attributedString` 이 nil 인 `.table` 이고 표식은 페이로드 **안**
  셀 문단·셀 글상자 문단에 붙으므로 (`HwpTableSplitter`), 실효는
  `HwpLaidOutParagraph.==`/`hash` 가 낸다. 합성 top-level 블록으로 짠 가드는
  되돌리기 실험에 빨개져도 **존재하지 않는 경로**를 지킨다 — 이 계열 테스트는
  `HwpTableSplitter.segmentFrame` 산출물로 짤 것 (`HwpRepeatedHeaderCloneTests`).
  표식 전파도 같은 함정이다: 셀 문단·중첩 표만 표식을 받고 **셀 글상자**가
  빠져 있었는데, `HwpSelectableText` 는 그 글상자 문단도 단위로 내므로 반복
  머리행 안 글상자 텍스트만 페이지마다 중복으로 남았다.
- 동등 재전달은 재스캔하지 않지만 **재도색은 알린다**. 지오메트리 객체가
  새것이라 rect 는 다시 계산돼야 하는데 (`==` 는 문자열만 보므로 줄 상자를
  바꾸는 렌더 속성이 달라졌을 수 있다), `attach` 가 선택 컨트롤러의 단일
  지오메트리 콜백을 점유해 커스텀 뷰에는 이것 말고 알 통로가 없다. 그릴 것이
  없으면 통지도 없다 — 이 사건은 nil-token 문서에서 업데이트마다 온다.
- **교체 스캔의 리셋도 발행한다.** 결과를 지우면서 아무도 안 부르면 첫 publish
  까지 오버레이가 옛 질의를 들고 있고, 새 질의에 매치가 없으면 `publish` 가 세
  분기를 모두 빗나가 `onCurrentMatchChanged(nil)` 이 **영영** 오지 않는다
  (콜백 소비자가 사라진 매치를 계속 들고 있다). 빈 질의 가드는 처음부터 이렇게
  하고 있었으니, 갈린 것은 두 분기의 규약이었다.
- 스크롤 API 는 **인자 매치**의 기하로 해석한다 (`rects(for:)`). 네이티브
  `scrollToMatch(_:)` 는 공개 API라 현재 매치가 아닌 매치가 들어올 수 있는데,
  `currentMatchRects(forPage:)` 로 풀면 같은 쪽에서는 엉뚱한 자리로, 다른
  쪽에서는 rect 를 못 찾아 쪽 상단 폴백으로 떨어진다.
- 상한은 **목록(dedup) 기준**이다. 클론까지 세면 나중에 `publish` 가 걷어낼 항목에
  예산을 써, 고유 매치가 상한 안에 들어가는데도 노출되지 않고 빠뜨린 것이 없는데도
  잘렸다고 보고한다. 스캔이 증분 dedup(`appendDeduplicating`)을 들고 다닌다.
- **자르는 지점은 단위 경계뿐이다.** 목록 기준 예산을 페이지 스캔에 raw 상한으로
  넘기면 안 된다 — 한 쪽이 클론으로 시작하면 클론이 그 예산을 채워 스캔이 거기서
  멈추고, **그 쪽의 뒤 단위는 아예 안 훑긴 채** 발행 접두가 그 쪽을 넘어간다.
  dedup 이 클론을 버려 목록은 안 늘고 절단 표시도 안 서므로 고유 매치가 조용히
  빠진 채 `.complete` 로 발행된다. 그래서 멈추는 판정은 목록이 하고 컨트롤러가
  단위 단위로 순회한다 (그 입도가 곧 dedup 입도라 반쪽 그룹으로 판정하는 일도
  없다). 단위별 raw 상한은 남은 예산이 아니라 `probeLimit` 이다 — 한 단위가
  **혼자** 예산 전체를 넘겼을 때만 잘리고, 잘리는 것은 상한 밖 클론
  하이라이트뿐이다.
- **통지는 예외 없이 `revision` 을 올린다.** 그 토큰은 "같은 발행인가"를 O(1)
  로 판정해 중복 오버레이 작업을 건너뛰라고 공개해 둔 것이라, 안 올린 통지는
  규약대로 구현한 커스텀 뷰에서 **없는 것과 같다**. 색 변경만 이 대칭에서
  빠져 있었고, 그 결과 색 변경 통지를 넣어 놓고도 옛 색이 남는 원래 증상이
  그대로였다 (#75 리뷰 12차). 번들 뷰는 콜백에서 무조건 다시 칠해 안 드러난다.
- **`HwpSearchMatch` 는 `Comparable` 이 아니다.** 자연스러운 순서는 `start`
  하나뿐인데 동등성은 다섯 축(선택·paraId·클론 표식·스니펫·문단 열쇠)을 보므로, `<` 를
  start 로만 정의하면 "둘 다 작지 않은데 같지도 않은" 쌍이 생겨 전순서가
  깨진다. 나머지 축까지 tie-break 하면 스니펫 문자열에 의미 없는 순서를
  새기고 `==` 에 필드가 늘 때마다 `<` 도 고쳐야 하는 함정이 남는다 — 문서
  순서는 `start` (`HwpTextPosition` 은 네 필드를 보는 온전한 전순서) 로 잰다.
- **부착 슬롯에는 소유자가 있다** (`HwpSelectionController.geometryObserver`).
  슬롯이 하나뿐이라 나중에 붙은 쪽이 이기는데 **밀려난 쪽은 그것을 모른다** —
  `selection` 참조를 그대로 들고 있어 `isAttached(to:)` 도 계속 true 다. 소유자를
  기록하지 않으면 밀려난 컨트롤러의 `detach()` 가 현재 소유자의 콜백을 지워,
  그쪽은 붙어 있다고 보고하면서 문서 교체·프로그레시브 갱신에 영영 재스캔하지
  않는다. `isAttached` 는 **신원 기준 그대로 둔다**: 밀려난 컨트롤러도 문서를
  붙들고 있으므로 뷰 해체가 그것을 떼어 상주를 끊어야 한다 (소유권 기준으로
  바꾸면 그 경로가 통째로 건너뛴다). **"나중에 붙은 쪽"에는 슬롯에 직접 대입한
  호스트도 든다** — 토큰이 그것을 따라가지 않으면 옛 소유자의 `detach()` 가
  호스트가 방금 건 콜백을 지우고, 토큰이 오히려 그 삭제를 보증해 준다. 그래서
  슬롯의 `didSet` 이 토큰을 비우고, `setGeometryObserver` 는 **슬롯을 먼저**
  대입한다 (순서를 뒤집으면 그 `didSet` 이 방금 기록한 소유자를 지운다).
  같은 이유로 `attach` 의 **멱등은 아직 소유자일 때만**이다 — 밀려난 컨트롤러의
  재-attach 도 "나중에 붙는" 행위라 슬롯을 되찾아야 하는데, 신원만 보면 조용히
  무동작이 된다. 조건이 좁아지기만 하므로 SwiftUI 재배선 루프를 막던 멱등
  계약은 그대로다 (`testReassigningSameControllerIsIdempotent` 로 확인).
- 진행률(`scannedPageCount`)도 **발행 시점에만** 옮긴다. `@Observable` 프로퍼티라
  쪽마다 대입하면 관찰하는 호스트가 1,030쪽 문서에서 쪽마다 무효화를 받아,
  매치 발행을 `publishInterval` 로 묶어 둔 의미가 사라진다.
- 세션 해체(`detach`)와 하이라이트 **색 변경** 통지도 계약이다 — 전자는 뷰가
  사라질 때 문서 상주를 끊고 **결과·단계까지 idle 로 되돌리며** (남기면 검색
  바가 문서를 닫은 뒤에도 카운터와 이전/다음을 그대로 보여 준다), 후자는
  관찰자가 없어 컨트롤러가 직접 낸다 (`Sources/HwpKitNative/AGENTS.md`).
- 스캔 태스크는 **배치마다** 컨트롤러를 다시 얻는다 (`beginScan`/`scanBatch`).
  `await self?.runScan(...)` 처럼 async 메서드를 통째로 부르면 옵셔널 체이닝이
  **호출 전 구간** 강한 참조를 잡아, `detach()` 없이 컨트롤러를 놓아도 스캔이
  끝날 때까지 선택 컨트롤러와 문서 전체가 남는다 (`[weak self]` 는 태스크가
  시작하기 전까지만 돕는다 — 최소 예제로 실측). 배치는 **동기**라 양보 구간에
  강한 참조가 없고, 취소는 **페이지마다** 확인한다 — 배치 경계로 늦추면
  `detach()` 응답이 그만큼 늦어 이 분할의 목적이 사라진다.
- 매치를 화면에 들이는 스크롤은 **세로·가로 두 축**이고, 가로는 매치가 이미
  보이면 건드리지 않는다 (좌우 흔들림 방지 — 규칙은
  `Sources/HwpKitNative/AGENTS.md`).
- UI 경계: 검색 **컴포넌트**는 우리 몫이고 Cmd+F 같은 **전역 단축키와
  chrome** 은 호스트 몫이다. SwiftUI `.searchable` 은 호스트 navigation
  chrome 을 점유하므로 스코프 가드가 계속 막는다.

마지막 결함은 **시뮬레이터 육안 확인**이 잡았다 — 오버레이 부착·색·z-순서·
세로 클램프 단언이 전부 초록인 채로 현재 매치가 화면 밖에 있었다. 위 "렌더
가드 다섯 층"의 넷째 줄과 같은 교훈이다: 가드가 "레이어가 올바른가"만 보면
"사용자 눈에 보이는가"는 아무도 보지 않는다.

## 개요·책갈피 탐색 (#77)

사이드바·목차가 "그 자리로 간다"를 하려면 **쪽**을 알아야 하고 쪽은 조판의
함수다 — 그래서 수집기가 파서가 아니라 `HwpPaginator` 옆에 산다
(`Sources/HwpKitCore/Layout/Paginator/HwpOutlineCollector.swift`, 본체
`HwpPaginator`가 swiftlint `file_length` error 상한(700)을 훨씬 넘겨 새 파일이
필수다).
결과는 `HwpDocumentMetadata.outline: [HwpOutlineItem]`이다.

- **문단 수준은 0-기반 저장값이다** (표 44 bit 25-27,
  `HwpParaShapeProperty1.headingLevelRawValue`). 스펙의 "1수준~7수준"은 의미
  범위 표기일 뿐 기점이 아니고 스펙은 기점을 적지 않는다. 기점은 실측이
  확정했다 — 헌법주석의 `headingType == 1` 문단 1,944개의 비트 분포
  (`0: 280 … 6: 21`)가 **같은 문단들의 `개요 N` 스타일 이름 분포와 개수까지
  일치**한다. 3비트라 담기는 범위는 0...7 = 1수준~**8**수준이다.
- **스타일 이름 폴백은 대안이 아니라 상시 병행 경로다.** 이유는 비트 폭이
  아니다 — `개요 8` 이상 스타일은 문단 머리 모양이 개요로 설정돼 있지 않아
  (헌법주석의 `개요 8`·`개요 9` → paraShape raw `0x180`, `headingType == 0`)
  비트 경로로는 **원리적으로** 잡히지 않는다.
- **개요 수집은 문단 모양의 `numberingOrBulletId`를 보지 않는다.** 실문서 개요
  paraShape의 그 값은 전 픽스처에서 0이다 — 그 값에 걸면 1,944개 중 0개가
  수집되고 사이드바가 조용히 빈다. 옆의 미지원 진단
  (`collectUnsupportedNumberingHeading`)도 #152부터 같은 값에 걸지 않는다:
  개요의 정의는 **구역 정의**의 `numberParaShapeId`가 가리키므로
  `HwpNumberingHeadingReference`가 그쪽을 푼다 (`Sources/HwpKitCore/AGENTS.md`).
- 같은 개요 문단이 **미지원 목록과 탐색 목록에 동시에** 뜨는 것은 의도다 —
  개요를 탐색 대상으로 승격시켜도 생성 라벨을 렌더하게 되는 것은 아니므로
  "번호가 조용히 사라진다"는 신고는 유지되어야 한다. 라벨 문자열 자체는
  #153부터 `HwpParagraphNumbering`(`Sources/HwpKitCore/Numbering/`)이 조판과
  무관하게 만든다 — 탐색 목록의 스타일 이름 폴백(`개요 N`)은 **번호의 규칙이
  아니다**: noori의 표 셀 안 `개요 3` 문단 4개는 머리 종류가 0·3이라 번호가 없다
  (`Sources/HwpKitCore/AGENTS.md` "문단 번호·개요 번호 생성").
- **쪽 기준이 둘이다.** 개요는 문단의 **첫 조각이 놓인** 쪽
  (`currentParagraphFirstPlacedPage`), 책갈피는 **호스트 문단의 배치가 끝난**
  쪽(진단 `walkUnsupported`와 같은 기준). 개요에 배치 후 값을 쓰면 쪽 경계를
  걸친 제목이 뒷쪽으로 밀린다.
  **개요 쪽을 배치 _전_ 값으로 잡아도 안 된다** — 1단은 안 맞는 문단을 통째로
  미루므로(`placeFlowParagraph`의 `false` 반환 → 재시도에서 재계산) 사전 포착이
  맞지만, **다단에는 그 통로가 없다**: `placeMultiColumnParagraph`가 무조건
  성공을 돌려주고 `appendParagraphAcrossColumns`가 마지막 단이 모자라면 스스로
  쪽을 넘긴 뒤 첫 줄을 놓는다. 그래서 사전 포착값은 문단이 시작하지 **않은**
  쪽을 가리킨다 (실측: 2단·40pt 채움 3개에서 제목은 2쪽에 그려지는데 목록은
  1쪽 — `HwpOutlineColumnPageTests`). 기록 지점은 `appendBlock` 하나다: 거기가
  문단의 첫 콘텐츠가 쪽에 놓이는 순간이고 다단·분할 경로도 전부 그것을 지난다.
  텍스트 블록이 없는 문단(개체만 있는 문단)만 사전 포착값으로 폴백한다.
  **진단(`collectUnsupported`)은 종전 값 그대로다** — 같은 낡음이 있지만 보고
  문자열이고 `unsupportedElements`는 픽스처 기대값이 걸린 공개 출력이라 별건이다.
  **책갈피 쪽은 "앵커가 그려진 쪽"의 근사다** — 여러 쪽에 걸친 문단·표나 미주
  안의 앵커는 마지막 조각이 놓인 쪽으로 보고된다 (공개 계약이라
  `HwpOutlineItem.pageNumber` doc-comment에도 적어 두었다). 조각 단위로 정확히
  귀속하려면 #95가 각주에 한해 만든 `controlOrdinalRanges` 급 기계가 컨트롤
  전반에 필요하고 (`Sources/HwpKitCore/AGENTS.md`의 "페이지/단 경계로 분할된
  문단의 컨트롤"), 코퍼스 사례가 0건이라 근사의 옳고 그름을 증명할 수단이 없어
  미룬다. **"앵커가 놓인 쪽"이라는 산문만 보고 조각 단위 약속으로 읽지 말 것** —
  리뷰가 실제로 그렇게 읽었다.
- **두 종류의 스코프가 다르다.** 개요는 **최상위 본문 문단만**이다 — 문서의
  목차는 본문 흐름의 제목 계층이지 개체 안 텍스트가 아니고, 실측도 그쪽이다
  (헌법주석의 개요 1,944개는 전부 최상위 본문; `noori`의 개요 4개는 전부
  표 셀 안이라 목차 항목이 아니다). 책갈피는 앵커라 어디에 놓이든
  목적지이므로 **검색과 같은 스코프**(`role == .body`)로 모은다: 머리말/꼬리말은
  빠지고 각주·표 셀·글상자·중첩 표는 들어온다. 모델을 걷는 것이라 여러 쪽에
  걸친 표에서도 셀은 한 번만 순회된다.
- **깊이 한도는 흐름과 표와 각주가 따로다** (`HwpOutlineCollector.Depth`). 흐름은
  `maximumContainerDepth`, 표는 `HwpTableLayout.maximumNestingDepth`, 각주는
  `HwpFootnoteCoordinator.maximumDepth`를 **각각** 센다. 셀이나 각주 안 개체는 흐름
  방출(`appendNestedControlBlocks`)이 아니라 그 컨테이너가 콘텐츠로
  그리므로 흐름 한도의 적용 대상이 아니다: 함께 세면 표 3겹 안 글상자나 각주 4겹 안
  글상자가 한도에 걸려, **그려진 글상자의 책갈피가 조용히 빠진다** (실측 —
  3겹째 셀 페이로드에 textbox가 있는데 목록은 비었다;
  `HwpOutlineContainerDepthTests`·`HwpOutlineNoteDepthTests`). 흐름에 놓인 표마다 표와 각주의
  깊이는 처음부터 센다. **여기서 진단(`walkUnsupported`)과 갈린다** —
  그쪽은 표에서도 `containerDepth`를 올려 이 글상자를 "중첩 컨테이너 (깊이 초과)"로
  **오탐**한다. 보고 문자열이라 무해하지만 `unsupportedElements`는 공개 출력이라
  픽스처 기대값에 걸리므로 별건으로 둔다. 표 자체의 경계는 두 술어가 그대로
  같다. 하나로 묶으면 조판된
  depth 3 표의 셀 앵커가 **조용히** 빠진다: 중첩 표는 `appendNestedControlBlocks`가
  아니라 `HwpTableLayout`의 자체 재귀가 그리므로 렌더에서 빠진 것이 없고, 그래서
  "중첩 컨테이너 (깊이 초과)" 진단도 뜨지 않는다 (진단이 표를 컨테이너 가드에서
  일부러 빼 둔 이유가 그것이다). 반대쪽 경계도 같은 테스트로 고정한다 —
  조판되지 않는 depth 4 표의 앵커는 계속 빠져야 하고, 그 단언이 없으면 가드를
  통째로 지워도 통과한다 (`testBookmarksInsideTheDeepestRenderedTableAreCollected`).
- **두 한도 모두 경계는 "이 컨트롤이 렌더되는가"이지 "더 내려갈 수 있는가"가
  아니다** — 흐름이 상한에 닿으면 그 개체의 **자식부터** 그려지지 않는 자리로 본다
  (`flowReachesChildren`).
  `appendNestedControlBlocks`는 `depth < 상한`에서 **자식 방출**만 멈추므로 상한
  depth 컨트롤까지는 레이아웃이 도달하고, 그 컨트롤의 **자기 문단**은
  `HwpTextboxLayout`이 그린다. 한 겹 덜 내려가면 그려진 최심 글상자의 문단을 방문하지
  않아 그 안 앵커가 조용히 빠진다 (실측: 글상자 4겹의 가장 안쪽 텍스트는
  렌더되는데 목록은 비었다). **음성 단언만으로는 이 결함을 못 잡는다** — 5겹
  배제 테스트는 그때도 통과하므로 4겹 수집 테스트가 함께 있어야 한다.
- **개체 순회는 렌더되는 컴포넌트만 본다.** `HwpTextboxLayout`은 텍스트를 가진
  **첫** 컴포넌트 하나만 그리는데 `childParagraphs`는 전 컴포넌트를 돌므로,
  그대로 쓰면 그려지지 않은 텍스트의 앵커가 목록에 올라 누르면 아무것도 없는
  자리로 간다 (실측: 컴포넌트 2개 중 첫째만 렌더되는데 목록엔 둘 다). 그래서
  탐색 목록만 `outlineChildParagraphs`로 좁히고 술어는
  `HwpTextboxLayout.renderedTextboxComponent`가 **혼자 소유**한다 — 진단·흐름
  경로는 `childParagraphs` 그대로다 (그쪽은 안 그려지는 것을 보고하는 것이 일).
  근본은 렌더 한계(묶음 개체의 둘째 이후 컴포넌트를 안 그린다)이고 그것은 별건이다.
  **그 범위가 문맥마다 다르다** — 표 셀·각주 **안** 개체는
  `HwpParagraphObjectCollector`가 컴포넌트마다 글상자를 그리므로 **전 컴포넌트**가
  렌더된다 (실측: 셀 안 컴포넌트 2개가 둘 다 그려진다). 그래서 순회는 부모
  컨트롤로 문맥을 판정해 넘긴다 (`rendersContainedObjects` — 표·각주·미주).
  한쪽으로 통일하면 **반드시 다른 쪽이 틀린다**: 흐름 기준으로 좁히면 셀 안 뒤
  컴포넌트 앵커가 조용히 빠지고(실제로 한 번 그렇게 좁혔다), 컨테이너 기준으로
  넓히면 흐름 개체가 없는 자리를 가리킨다. 두 테스트가 짝이고 서로를 대신하지
  못한다 (무력화 실험에서 한쪽만 빨개진다).
  **문맥은 부모만으로 정해지지 않는다** — 수집기가 건너뛰는 컨트롤(수집 대상이
  아닌 종류, OLE를 품은 컴포넌트)은 셀·각주 안에서도 **흐름 경로**가 그리고
  그쪽은 첫 컴포넌트만 본다. 판정을 수집기의 술어(`handledControl`·
  `collectible`)에서 그대로 파생시킬 것 (실측: OLE를 품은 개체를 셀에 넣으면
  렌더는 첫 컴포넌트뿐인데 목록엔 둘 다 올랐다). 그 술어가 갈리면 "소실 또는
  이중 렌더"라는 기존 경고와 같은 부류의 어긋남이 목록에서 재발한다.
  **표 셀과 각주도 같은 문맥이 아니다** (`RenderContext`가 셋인 이유) — 각주는
  `appendNestedControlBlocks`를 부르지 않아 **흐름 폴백이 없다**. 수집기가 건너뛴
  개체를 셀에서는 흐름이 받아 첫 컴포넌트라도 그리지만 각주에서는 아무도 안
  그린다 (실측: 각주 안 OLE 포함 개체의 글상자가 렌더에 없는데 앵커는 있었다).
  **문맥은 축이 둘이다** (`RenderContext`: 컨테이너가 그리는가 · 흐름 폴백이
  있는가) — 케이스로 나열하면 조합이 빠진다. 실제로 빠졌던 것이 **각주 안 표의
  셀**이다: 표는 각주 안에서도 그려져 셀 문맥으로 내려가지만 그 셀에도 폴백은
  없어, 케이스 모델에서는 수집기가 건너뛴 개체의 앵커가 샜다 (실측). 폴백 축은
  자손에게 그대로 물려준다.
  **각주는 그 컷오프의 예외다** — `HwpFootnoteCoordinator`가 어디에 있든 걷어
  그리므로, 안 그려지는 자리 안의 각주도 순회한다 (실측: 각주 안 글상자 속
  각주 텍스트가 렌더에 있는데 목록은 비어 있었다).
  **컨테이너가 그려도 컴포넌트마다 다르다** — `collect(component:)`는 그림이 있으면
  그림만 그리고 반환하므로 그 컴포넌트의 글상자 텍스트는 렌더되지 않는다.
  판정은 `HwpParagraphObjectCollector.drawsTextbox`가 소유한다.
  **그 상태는 자손에게 상속된다** (`.undrawn`) — 각주 안 글상자의 문단에
  또 글상자가 있으면 `HwpTextboxLayout`이 안쪽을 수집하지 않고 흐름 폴백도 없어
  아무도 그리지 않는다. 문맥을 컨트롤 종류만으로 계산하면 `.note`가 `.flow`로
  리셋돼 그 앵커가 샌다 (실측). **표는 그 상속의 예외다** — 각주 안 표는
  `collectsTables: true`로 실제 그려지므로 셀 문맥으로 내려간다. 대조군(같은
  중첩을 표 셀에 둔 경우)이 없으면 "중첩을 통째로 막는다"는 잘못된 구현도
  통과하므로 두 테스트가 짝이다.
- **안 그려지는 컴포넌트는 "자식만" 따라간다.** 흐름 개체의 둘째 이후 컴포넌트는
  텍스트가 안 그려지지만 그 안 중첩 표·글상자는 `appendNestedControlBlocks`가
  전 컴포넌트에서 방출해 **그려진다**. 그래서 순회는 문단마다 `rendersText`를
  들고 다니며 직접 앵커만 건너뛰고 재귀는 이어 간다 — 서브트리를 통째로 자르면
  그려진 중첩 셀의 앵커가 빠지고(실측), 통째로 두면 안 그려진 텍스트의 앵커가
  샌다. 두 방향을 한 테스트가 함께 잠근다
  (`testNestedControlsInLaterComponentsAreStillTraversed`).
- **표는 배치가 받아들인 셀만 순회한다** (`HwpTableLayout.renderedCells`).
  `cellArray`를 그대로 걸으면 선언 격자 밖 주소·occupancy 충돌로 **배치되지 못한**
  셀의 앵커가 목록에 올라 누르면 아무것도 없는 자리로 간다 (실측: 1×1 선언에
  주소 (5,5) 셀을 더하면 렌더에는 없는데 목록엔 있었다). 채택 술어는
  `acceptedCells`가 소유하고 배치(`placeCells`)와 순회가 그것을 공유한다 —
  격자 산출(`grid`)도 같은 이유로 한 곳이다.
  **한도가 하나 더 있다** — 세그먼트 상한(`maximumTableSegments`)에 걸리면 배치가
  받아들인 행도 **방출되지 않는다**. 그 표는 방출된 최대 행을 기록해
  (`truncatedTableRowLimits`) 순회를 거기까지로 자른다. 커서(`cursor`)로 세면
  안 된다 — 세그먼트가 행을 **슬라이스**하면 커서가 그 행을 넘지 않아 실제로
  그려진 행까지 잘린다 (실측: 첫 행 앵커가 통째로 빠졌다).
  **그 기록을 인스턴스 id로 찾으면 안 된다.** 쓰는 쪽은 잘린 표만 담지만 읽는
  쪽은 **모든** 표가 조회하는데, 모델 doc의 "문서 내 각 개체에 대한 고유
  아이디"와 달리 파서는 중복을 거부하지 않고 공개 기본값이 0이다 — 잘린 표가
  남긴 상한이 뒤의 **온전히 렌더된** 표에 적용돼 그려진 행의 책갈피가 조용히
  사라진다 (실측: 잘린 3행 표 뒤 2행 표의 2행이 렌더에는 있는데 목록에만 없다).
  id는 버킷을 좁히는 데만 쓰고 **표 값으로 확정한다** (`truncatedRowLimit(of:)`).
  수명을 문단으로 줄이는 처방으로는 **같은 문단에 나란한 표**를 못 막고, 방출
  순번으로 잡는 처방은 읽는 쪽이 안 그려지는 컴포넌트를 건너뛰어 순서가
  어긋난다 — 값 확정만 두 축 모두에 강건하다. 남는 구멍은 **내용이 완전히 같은
  표 둘이 서로 다른 지점에서 잘리는** 경우이고 (id·값이 같아 첫 기록을 쓴다),
  4,096 세그먼트를 넘긴 병적 표끼리 + 시작 위치 차이로 갈리는 세그먼트 경계
  한 행이라 미뤄 둔다.
  **남은 경계는 행 단위라는 것이다** — 상한이 슬라이스된 행의 아래 조각 전에
  걸리면 그 행은 "방출됨"으로 세어져 **아래 조각에만 있는 문단**의 앵커까지
  통과한다. 조각 단위로 자르려면 분할이 배정하는 것이 `HwpLaidOutParagraph`
  (rect를 가진 조판 결과)인데 수집기는 **모델 문단**을 걷으므로, 표 전반에
  #95의 `controlOrdinalRanges` 급 대응이 필요하다. 싼 근사는 방향만 바꾼다 —
  잘린 행을 통째로 빼면 그 행의 **그려진 윗부분** 앵커가 사라진다. 도달 조건이
  4,096 세그먼트 초과 + 경계에서 잘린 행 + 아래 조각에만 있는 책갈피의 곱이라
  미뤄 둔다.
- **수식으로 그려지는 개체의 글상자는 순회하지 않는다.** EQEDIT 스크립트가 있으면
  `appendEquationBlock`이 성공해 `appendShapeObjectBlocks`(글상자 렌더)를 건너뛰므로
  그 글상자 텍스트는 그려지지 않는다. 판정은 `equationAttributedString` 하나가
  소유하고 렌더 분기와 순회가 공유한다.
- **프로그레시브 중간 스냅샷도 접두를 싣는다** — `unsupportedElements`가 최종
  스냅샷에만 오는 것과 갈리는 지점이다. 사이드바는 로딩 중에 쓰라고 있는
  물건이고, 수집이 append-only라 `ordinal`이 스냅샷 사이에서 움직이지 않아
  목록 신원이 흔들리지 않는다. 두 정책을 각각 테스트로 고정했다
  (`HwpDocumentLoaderProgressiveTests`). **그 접두는 스냅샷이 담은 쪽까지로
  자른다** (`prefix`) — 조판이 배치 도중에도 쪽을 확정할 수 있어 수집기가 액터의
  `pages`보다 앞설 여지가 있고, 그러면 `pageCount`보다 큰 `pageNumber`가 나가
  호스트가 "2 of 1"을 본다. **그 상태는 실재한다** — 여러 쪽에 걸치는 문단에
  책갈피를 달면 배치가 끝난 시점에 마지막 조각이 아직 캐시되지 않은 쪽에 있고,
  책갈피는 그 쪽으로 귀속된다 (`HwpOutlineBoundedOutputTests`가 재현한다:
  2쪽까지 확정된 시점에 개요는 나오고 5쪽 앵커만 빠진다). 앞서 이 자리에
  "재현하지 못했다"고 적어 둔 것은 **틀렸다** — 헌법주석은 목록이 전부 개요라
  (개요는 배치 **전** 값을 쓴다) 안전했고, 합성 시도 두 개가 마침 분할되지 않는
  구성이었을 뿐이다. 그래서 자르기는 **액터가 아니라 `HwpPaginator.outline()`에**
  있다: 그것이 공개 API이고 doc-comment가 "확정된 쪽까지의 접두"를 약속한다
  (액터의 같은 술어는 남겨 둔다 — 두 구성 지점이 같은 불변식을 쓰게).
  `filter`가 아니라 `prefix`인 이유는 발행분이 최종 목록의 접두여야 `ordinal`이
  흔들리지 않기 때문이다.
- 중복 수집을 막는 것은 **페이지네이션이 일회성**이라는 기존 불변식이다
  (`didFinishPagination`을 되돌리지 않고 재조판은 새 paginator를 만든다).
  `collectedUnsupported`가 리셋 없이 성립하는 것과 같은 근거다.
- `HwpParaHeader.paraId`로 사후 복원하는 대안은 성립하지 않는다 —
  doc-comment의 "unique ID"와 달리 헌법주석 문단 14,660개의 distinct `paraId`는
  2,020개뿐이고 `0x80000000` 한 값이 12,580회 나온다.
- **페이지 상한(`maximumPages`) 밖 쪽은 수집하지 않는다.** 상한에 걸린 쪽은
  `cacheCurrentPage`가 거부해 끝내 캐시되지 않는데 문단 배치는 **한 쪽 더**
  진행되므로 (그 시점까지 `page(at:)`의 while 조건이 참이다), 안 막으면
  `pageCount`보다 큰 `pageNumber`를 들고 나가 **누를 수 없는 행**이 된다.
  **자르는 것은 쪽 값마다 따로다** (`collect`의 `maximumPage`): 개요는
  `firstPage`, 책갈피는 배치 후 쪽으로 각각 검사한다. 배치 후 값 하나로 묶으면
  **상한 쪽에서 시작해 다음 쪽으로 걸치는 제목까지 버린다** — 배치 도중
  `cacheCurrentPage`가 이미 상한을 채워 밀려난 것은 책갈피 쪽뿐인데 개요가 함께
  걸린다 (그 제목의 첫 조각은 캐시된 쪽에 실제로 그려져 있다).
  마지막 쪽으로 **클램프하지 않는** 이유는 그 쪽에 없는 내용을 가리키게 되어
  목록이 거짓말을 하기 때문이다 (`maximumItems`·빈 제목을 버리는 정책과 같다).
  같은 산식을 쓰는 진단(`collectUnsupported`)에는 이 가드가 없다 — 그쪽은 탐색
  대상이 아니라 보고 문자열이라 유령 쪽이 무해하다. 가드에는 **대조군이
  필수**다: 상한 없이 조판해 그 문단이 실제로 그 쪽에서 수집됨을 먼저 보이지
  않으면 배치가 그 문단에 닿기도 전에 멈춰 **공허하게 통과한다** (초안이
  그랬다 — 무력화 실험에서 드러났다). 그래서 상한 값은 대조군의 쪽 번호에서
  역산한다 (`testItemsBeyondThePageCapAreNotCollected`).
- **스타일 이름 수준은 상한을 넘으면 거부가 아니라 클램프다**
  (`HwpOutlineItem.maximumLevel` = 10). `개요 12` 같은 사용자 스타일을 거부하면
  그 제목이 목록에서 조용히 사라지는데, 수준은 들여쓰기 힌트일 뿐이고 쪽 번호는
  그대로라 탐색은 성립한다. 덕분에 `level`이 언제나 `1...10`이라 호스트가
  들여쓰기 배수로 곱해도 행이 화면 밖으로 밀려나지 않는다.
  **`Int`를 넘는 자릿수도 클램프다** — 변환 실패를 nil로 두면 그 제목이 사라져
  같은 정책이 깨진다 (앞자리 0은 `Int`가 흡수하므로 대상이 아니다: 실측
  `Int("0…01") == 1`).
- **문자열 두 축에는 크기 상한이 따로 필요하다.** 스타일 이름과 책갈피 이름은
  저장 길이 필드가 WORD라 각각 65,535 UTF-16 단위(≈128KB)까지 온다.
  ① 수준 판정은 `paraStyleId`로 메모한다 (**nil 포함**) — 개요가 아닌 문단은
  두 이름을 모두 trim + 소문자로 복사하므로 문단당 4벌이고 그 nil이 가장 흔한
  경로라, 담지 않으면 작은 파일이 이름 길이 × 문단 수로 증폭한다 (헌법주석
  형상이면 ~6GB 복사). 키가 `UInt8`이라 항목은 최대 256개다.
  ② 책갈피 이름도 제목과 **같은 `titleUnitCeiling`을 지난다** — 표시 상한
  (`titleCharacterLimit` 200자)은 Character 단위라, 기반 문자 하나에 결합 문자를
  붙인 이름은 **1자로 세어져** 128KB가 통째로 metadata에 상주한다 (항목 상한
  20,000과 곱해진다). 자를 때는 `unicodeScalars`로 모아 대리 쌍을 쪼개지 않는다
  — `utf16.prefix`로 자르면 U+FFFD가 붙어 "원문의 접두" 계약이 깨진다.
  **그 "쌍을 안 쪼갠다"를 '상위 대리가 아닐 때까지 미룬다'로 구현하면 천장이
  무력해진다** — 상위 대리만 이어지는 조작 입력에서 조건이 영영 참이 되지 않아
  문단 전체를 훑는다 (실측: 20,000단위 입력이 그대로 통과). 천장에서 끊되
  **짝이 되는 하위 대리일 때만 한 단위** 더 받는다 (`titleUnits`, 상한은
  `titleUnitCeiling + 1`).
- **항목 상한에 걸리면 잘렸다고 알린다** (`HwpDocumentMetadata.isOutlineTruncated`).
  목록만으로는 완전한 것과 구별되지 않고, 책갈피는 이제 `unsupportedElements`에도
  뜨지 않아 이 신호가 없으면 유실이 **어디에도 남지 않는다** (검색이 `.truncated`를
  내는 것과 같은 이유). 상한 검사는 항목을 **실제로 담는 지점**(`append`)에 둔다 —
  앞단(개요 아님·빈 제목)에서 검사하면 담을 것이 없던 문단까지 절단으로 신고한다.
  확정 쪽 접두로 잘린 것은 이 플래그가 아니다 (그쪽은 조판이 끝나면 나온다).
- 목록 **UI는 라이브러리 밖**이다 (검색 결과 목록과 같은 기준 —
  `Sources/HwpKit/AGENTS.md`의 "v1 스코프 밖"). `Sample/HwpSwiftSample/
  OutlineSidebar.swift`가 배선 예다.

## PDF 내보내기 (#74)

출력 경로가 둘이 됐지만 **조판은 하나**다 — `HwpKit.HwpPDFExporter`가
`HwpKitNative.HwpPDFRenderer`를 통해 화면과 **같은 paint list·같은 조판**을
CGPDFContext에 쓴다. `HwpPageLayer.draw(in:)`가 뷰 계층 없이 임의 `CGContext`에
그리는 순수 오프스크린 렌더러라 가능했다 — 레이어가 자기 뷰·화면 스케일·스크롤
상태를 읽게 만드는 변경은 **PDF를 조용히 화면과 갈라놓는다**.

경계는 **"바이트는 우리가, UI는 호스트가"**다. 저장 패널·공유 시트·인쇄
대화상자는 라이브러리에 넣지 않고 `Sample/`이 배선 예를 보인다 (뷰를 직접
인쇄하는 경로는 없다 — 레이어 가상화가 가시 ± 2쪽만 들고 있어 인쇄
페이지네이션과 충돌한다). 이 경계는 이제 문장이 아니라 테스트다 —
`Tests/HwpKitTests/HwpKitScopeGuardTests.swift`가 `Sources/HwpKit/**.swift`의
비-주석 줄에서 호스트 UI 토큰(`fileExporter`·`NSSavePanel`·
`UIPrintInteractionController` 등)을 스캔한다. 그전까지 HwpKit/AGENTS.md는
"테스트로 grep 검증 있음"이라 적고 있었지만 HwpKit 소스를 훑는 테스트는 없었다
(`SourceSafetyTests`는 `Sources/CoreHwp`만 본다).

가드 축도 위 다섯 층과 다르다 — **기준선이 없고 두 경로를 맞대 본다**
(`HwpPDFExporterTests`, CI 상시). 페이지 수·mediaBox·잉크 비영만으로는 **상하
반전이 통과**하므로 (flip 보정이 무분기라 조용히 깨진다), 같은 페이지를 PDF
래스터화와 비트맵 렌더로 각각 그려 잉크 분포를 대조하고 **뒤집은 그리드를
대조군**으로 함께 단언한다. 두 경로가 같은 기기의 같은 폰트를 쓰므로 이 비교는
설치 폰트와 무관하다 — 텍스트 벡터 바이트를 비교하면 그 순간 기기 함수가 되어
CI에서 깨진다.

화면 없는 경로의 이미지는 **확정을 직접 기다린다** (`HwpPageImageProvider`의
`resolveImage`/`predecodeImageReferences` — `requestImage`는 재드로우로 완료를
소비하는 fire-and-forget이라 못 쓴다). 픽스처 렌더 하네스의 폴링 + 2초
타임아웃도 이 API로 대체됐다 — 즉 **렌더 가드가 이제 이 프로덕션 코드를
함께 태운다**. 백프레셔 3겹과 영구 대기 회피 규약은 `Sources/HwpKitNative/AGENTS.md`.

## 쪽 축소판 (#76)

출력 경로가 셋이 됐지만 **조판은 여전히 하나**다. #74가 "레이어를 임의
`CGContext`에 그린다"를 PDF로 보였다면, #76은 그 자리를 **이름 있는 프로덕션
API**로 승격했다 — `HwpKitNative.HwpPageBitmapRenderer`가 종이 배경·레이어
구성·draw와 이미지 확정 계약(`retainOnlyImages` → `predecodeImageReferences` →
`unsettledImageVariants`)을 소유하고, PDF와 축소판이 그것을 함께 쓴다. 갈라
두면 배경·flip·예산 중 하나가 한쪽에서만 바뀐다.

**승격의 진짜 이득은 가드 쪽이다.** 이 자리의 원본은 테스트 유틸
(`FixturePreview.renderImage`)이었고, 이제 그 유틸이 승격본에 위임한다 — 즉
커밋된 렌더 골든이 **테스트 전용 사본이 아니라 출하되는 코드**를 검사한다.
그래서 승격 리팩터는 기준선을 재기록하지 않고 통과해야 했고(통과했다), 그
조건이 설계를 하나 정했다: `sourceRect` 기본값에서 CTM이 **순수 스케일**이어야
해서 이동을 스케일 뒤에 걸어 페이지 단위로 해석시킨다 (장치 단위로 걸면
`pageH × (pxH / pageH) ≠ pxH`라 1e-13pt 이동이 남아 픽셀 해시가 흔들린다).

**호출자마다 갈리는 것은 미확정 이미지 정책 하나뿐이다**
(`HwpUnresolvedImagePolicy`). PDF와 픽스처 하네스는 `.fail` — 산출물이 사용자
파일이거나 커밋된 기준선이라 회색 로딩 사각형이 정답으로 굳으면 안 된다.
축소판은 `.drawPlaceholder` — 보조 표시라 그림 하나 때문에 쪽 전체를 잃는 것이
더 나쁘다. **경계는 PDF와 같다**: 비트맵까지가 우리 몫이고 그리드·목록 UI는
호스트가 만든다 (`Sample/HwpSwiftSample/ThumbnailSidebar.swift`).

**픽셀 수를 문서가 정하는 유일한 경로이기도 하다** (#76 리뷰). 페이지 치수는
`HwpPageGeometry`가 200인치로 **상한만** 막고 하한은 `> 0`이라 1 HWPUNIT =
0.01pt 폭이 통과하는데, 화면 뷰는 그 페이지를 자연 크기로 그려 무사한 반면
축소판은 폭을 208px로 **끌어올려** 높이를 20,800배 증폭한다 (종횡비 상한
1,440,000 → 299,520,000행 ≈ 249GB). 캐시 예산은 이것을 못 막는다 — 할당이
먼저이고 `HwpThumbnailCache`는 방금 넣은 항목이 예산을 넘어도 의도적으로
남긴다. `HwpPageBitmapRenderer.maximumPixelDimension`이 그 축을 묶되 **층마다
답이 다르다**: 크기 헬퍼(`pixelHeight`)는 **클램프**하고(실패하면 그 쪽이
호스트 목록에서 통째로 사라진다 — `HwpOutlineItem` 수준 클램프와 같은 기준)
렌더러(`rasterize`)는 **거부**한다(조용히 줄이면 호출자가 요청하지 않은 크기가
나간다). 같은 상한이 `pixelWidth * 4`와 `Int(CGFloat)`의 오버플로 트랩도 함께
닫는다 — 공개 인자에 `Int.max`가 들어오는 바로 그 경로다.

**호스트도 그 헬퍼에서 셀 자리를 파생시켜야 한다.** 비율을 손으로 계산하면
렌더만 상한에서 접히고 셀은 그대로라 둘이 갈린다 — 0.01×14,400pt 페이지에서
104pt 폭 셀이 149,760,000pt로 예약돼 그리드·스크롤이 무너진다. 클램프를
렌더러에만 넣고 참조 배선을 그대로 두었다가 리뷰에서 잡힌 자리다
(`Sample/HwpSwiftSample/ThumbnailSidebar.swift`).

**축별 상한만으로는 그 축이 안 닫힌다.** 두 축을 다 크게 요구하는 극단이
아니라 **폭 하나짜리 요청**이 1 GiB로 간다 — 세로 페이지는 높이가 상한까지
클램프되므로 폭 16,384 하나면 16,384²가 되고 (A4 실측: 자연 높이 23,185 →
클램프 16,384), `maximumPixelDimension`이 공개 상수라 그 값을 그대로 넘기는
것이 자연스러운 사용이다. `maximumPixelCount`(64 MiB)가 면적을 따로 묶되
축별 상한을 **먼저** 통과시켜 그 곱이 오버플로할 수 없게 한다.

**값싼 검증은 디코드보다 먼저다.** `render`가 공급자를 만들기 전에
`validatedGeometry`로 크기·기하를 확정한다 — 뒤에 두면 확정적으로 실패할
요청이 페이지 그림을 전부 디코드한 뒤에야 거절되고, 더 나쁘게는 `.fail`
정책에서 그 예산 압박이 `.unresolvedImages`를 먼저 던져 **진짜 원인을 가린다**
(`.pageOutOfRange`를 문자열로 접지 않기로 한 것과 같은 기준이다). `rasterize`가
원시 정수가 아니라 검증된 `BitmapGeometry`를 받아 순서를 구조로 강제한다.

가드는 두 구멍을 메운다. (1) 커밋된 골든이 **1쪽을 한 번도 그리지 않는다**
(`FixtureRenderGoldenTests.specs`가 2쪽 이후만 고르고, 1쪽 오라클인 fidelity는
opt-in이다) — 축소판이 가장 먼저 그리는 쪽이 정확히 그 1쪽이라
`HwpPageThumbnailsTests`가 상시 CI에서 그것을 그려 본다. (2) 잉크 비영은
**상하 반전을 통과시키므로** 위·아래 잉크 분포를 함께 단언한다 (PDF 가드가
뒤집은 그리드를 대조군으로 쓰는 것과 같은 이유).

**샘플도 CI에서 빌드한다 (#140)** — `ci.yml`의 다섯 작업 중 `build-sample`이
커밋된 `Sample/HwpSwiftSample.xcodeproj`를 macOS·iOS Simulator 두 목적지로
빌드하고 `xcodegen generate` 결과와의 차이까지 본다. `lint` 작업도 `Sample/`을
함께 검사한다(`.swiftlint.yml`의 `included`).

`Sample/`을 건드리면 여전히 손으로 할 것이 있다. **파일을 추가·삭제했으면
`cd Sample && xcodegen generate` 결과를 같은 커밋에 넣는다** (프로젝트가 파일을 명시
참조하므로, 빠뜨리면 새 파일이 컴파일 대상에서 통째로 빠진 채 로컬 빌드가 성공한다).
그리고 두 가지가 사람 몫으로 남는다. (1) **필수 체크가 아니다** — 브랜치 ruleset의
필수 컨텍스트는 여전히 다섯(macOS·iOS·Linux 5.9/6.3·Lint)이라 이 잡이 빨개져도 병합이
막히지 않는다(아래 "DocC 문서 사이트"). (2) **컴파일까지만 증명한다** — 샘플에는
테스트 타깃이 없어 배선 회귀(최근 문서·드롭·내보내기 같은 실행 시 동작)는 여전히
로컬 실행으로 확인해야 한다.

## 선택 영역 서식 복사 (#118)

복사는 평문 옆에 RTF 표현형을 같은 페이스트보드 항목으로 병기한다. 핵심
계약은 **층 분리**다 — 조립은 HwpKitCore
(`HwpSelectionGeometry.attributedText(for:)` +
`HwpSelectionController.selectedAttributedText()`, 평문과 같은 조각·같은
개행 규칙이라 `.string` 파리티 보장), 정규화·직렬화는 HwpKitNative
(`HwpSelectionRTF`). RTF 직렬화(`data(from:documentAttributes:)`)와 색·문단
스타일 값 타입이 AppKit/UIKit 소속이라 HwpKitCore의 UI 프레임워크 금지
규약에 막히기 때문이고, 변환 표를 한 파일이 소유해야 25종 커스텀 키 중
하나를 놓치는 사고가 구조적으로 안 난다.

변환 표의 요지: 키 이름이 표준과 같은 CT 키(NSFont·NSKern·NSStrokeWidth)는
그대로 두고, CTForegroundColor는 키 개명, 기준선은
`hwp.glyphBaselineOffset`(양수=위 — 글자위치·첨자 합산, NS 규약 일치)만
공급원으로 옮기며 **반대 부호(HWP 원시: 양수=아래)의 CTBaselineOffset은
버린다**(첨자 몫만 담은 `hwp.scriptBaselineOffset`(#179)은 장식선 전용이라
접두사 일괄 제거에 맡긴다 — 이중 적용 없음), kCTParagraphStyle은 **값 재구성**(CTParagraphStyle은
NSParagraphStyle과 toll-free 브리지가 아니다), 밑줄(글자 아래)·취소선은 색과
함께 명시 변환하되 **밑줄 '글자 위'(#136)는 옮기지 않는다**(RTF·
NSAttributedString에 윗줄 속성이 없어 표준 밑줄로 바꾸면 선이 글자 아래로
뒤집힌다 — 한글.app도 이 장식만 클립보드 RTF에서 뺀다, 2026-09-09 실측),
`hwp.hyperlink`(String)는 `.link`(URL) 승격에 실패하면 링크만 버리고,
나머지 `hwp.*`는 **접두사 일괄 제거**로 미래 키까지 방어한다. 전경색은 모든
run에 이미 실려 있으므로(그림자·양각의 from-context run 포함) 장식 키
제거로 잃는 정보가 없다. RTF 직렬화 실패는 평문 복사를 막지 않는다.

## 텍스트 선택 끝점 핸들 (#84)

**끌 수 있는 끝점은 언제나 `focus` 하나다.** 핸들을 잡는 순간
`HwpSelectionController.beginAdjusting(edge:)` 가 잡은 쪽을 focus 로, 반대쪽을
anchor 로 **한 번만** 바꾸고, 그 뒤 이동은 이미 있던 `extend(to:)` 가 그대로
한다. 이 한 줄이 이 기능의 나머지를 거의 다 없앤다 — 뷰에 "지금 어느 끝점을
끄는가" 상태가 필요 없고, 엣지 오토스크롤 틱(늘 focus 를 민다)도 손댈 곳이
없다. 교환을 `.changed` 나 틱마다 부르면 매 프레임 anchor/focus 가 뒤집혀
끌던 끝점이 제자리를 맴돈다. 시작 핸들을 끝 핸들 **너머로** 끌었을 때의 역할
뒤바뀜도 상태가 아니라 `range` 정규화의 결과다.

**끝점 캐럿은 하이라이트 경로의 재사용이 아니다.** 그쪽은 폭 0 을 두 번
버린다 — `highlightRects(pageIndex:selection:)` 의 collapsed 가드와
`highlightRect(in:characterRange:)` 의 빈 범위·폭 가드다. 그래서
`HwpSelectionGeometry.caretRect(at:affinity:)` 가 따로 있고, HwpKitCore 안에
있어야 한다: 캐시된 `drawnLines(pageIndex:unitOrdinal:)` 가 모듈 internal 이라
뷰가 `units(forPage:)` + `HwpDrawnTextLayout.lines` 로 직접 조판하면 FIFO 512
`lineCache` 를 우회해 **드래그 프레임마다** 재조판한다. `HwpCaretAffinity` 는
줄 끝 오프셋과 다음 줄 첫 오프셋이 **같은 값**인 자리에서 어느 줄에 그릴지만
고르는 질의 인자다 — `HwpTextPosition` 에 넣으면 `Comparable` 정규화 규약까지
바뀐다. 캐럿 산식 자체의 계약(하이라이트 폭 클램프·줄 스냅·부분 결과)은
`Sources/HwpKitCore/AGENTS.md` 의 "선택 끝점 캐럿" 절.

**iOS 핸들은 제스처 중재가 아니라 계층 배치로 푼다.** 이 저장소에는 중재
코드가 한 건도 없었다 (`require(toFail:)`·`UIGestureRecognizerDelegate` 0건).
핸들을 `contentView` 가 아니라 **뷰 본체의 서브뷰**(스크롤 뷰의 형제)로 두면
히트 테스트가 거기서 끝나 스크롤 pan·핀치·롱프레스·탭이 그 터치를 아예 보지
못한다 — 특히 탭 핸들러의 첫 분기가 `hasSelection → clear()` 라, 같은 계층에
뒀다면 핸들을 톡 치는 순간 선택이 통째로 사라진다. 덤으로 줌 transform 도 안
물려받아 배율 역보정 산식이 없다. 대가는 둘이다 — ① 스크롤을 따라 움직이지
않으므로 `scrollViewDidScroll` 이 `range != activeVisibleRange` 가드 **앞에서**
위치를 다시 잡아야 하고, ② 두 핸들의 그랩 영역이 겹칠 때 UIKit 이 subview
역순으로만 고르므로 (나중에 붙은 끝 핸들이 늘 이긴다) **그립 거리로 직접
갈라야** 한다 — 안 그러면 끝점이 16.5pt 안으로 가까워지는 짧은 선택에서 시작
끝점을 잡을 수 없다. 자세한 계약은 `Sources/HwpKitNative/AGENTS.md` 의 "선택
끝점 핸들" 절.

**산식은 `#if os(iOS)` 밖에 둔다** (`HwpSelectionHandleGeometry`). iOS CI 잡은
`xcodebuild test` 만 돌고 커버리지를 수집하지 않아 (`--enable-code-coverage`·
codecov 업로드는 macOS 잡 소속) 가드 안의 산식은 codecov patch 에 안 잡힌다.

## 폭 맞춤·쪽 맞춤 배율 (#78)

**모드가 아니라 원샷 명령이다.** 호스트가 `Binding<HwpZoomFit?>` 에 값을 넣으면
뷰가 한 번 맞추고 바인딩을 nil 로 되돌린다 — 창을 리사이즈해도 다시 맞추지
않는다. 지속 모드로 두면 그 사이 사용자가 핀치로 바꾼 배율을 조용히 덮는데,
"사용자가 바꿨는가"를 `zoomScale` 바인딩 echo 와 구분할 수단이 없다. 이 한 줄이
나머지를 거의 다 정한다 — 뷰에 "지금 맞춤 모드인가" 상태가 없고, 결과는
`zoomScale` 로만 돌아오며(그래서 툴바 라벨이 저절로 맞는다), 로딩 중에 맞춘
결과가 낡아도 스스로 고치지 않는다.

**세 모듈로 갈리는 자리가 각각 다른 이유로 정해졌다.** 타입(`HwpZoomFit`)은
HwpKitCore — 뷰·SwiftUI 표면·호스트가 모두 의존하는 가장 낮은 공통 모듈이다.
산식(`HwpDocumentViewSupport.fitZoomScale`)은 HwpKitNative 에 **internal** —
산식을 호스트에 내주려면 뷰포트 크기를 공개해야 하는데, 지오메트리 계층은 가상화
세부가 공개 표면이 되지 않도록 의도적으로 internal 이다. **공개 API 가 값이 아니라
명령인 이유가 바로 그것이다.** 배선은 HwpKit 이 하고 `HwpZoomControls(fitZoom:)` 은
버튼만 세운다 (배율을 미리 건드리면 뷰가 아직 못 맞춘 순간에 라벨이 거짓말한다).

**"맞춘다"의 기준은 쪽이 아니라 스크롤 캔버스다** — 계약이 "가로 스크롤이
사라진다"이므로 실제로 스크롤되는 것에 맞춘다 (메모 패널 포함). 대가로 macOS 의
595pt 캔버스 하한을 그대로 물려받아 그보다 좁은 문서에서 두 플랫폼 배율이 갈린다.
뷰포트를 **현재 배율과 무관하게** 재야 한다는 것이 이 기능에서 가장 미끄러운
지점이다 (macOS 확대는 클립 뷰 bounds 를 줄여 구현되므로 그쪽을 재면 누를 때마다
배율이 흘러간다). 자세한 계약 — 뷰포트 측정 지점·예약 수명·퇴화 입력 — 은
`Sources/HwpKitNative/AGENTS.md` 의 "fit 배율" 절.

**근사인 자리가 둘이고 둘 다 조용하다.** 배율은 네이티브 한계 `0.25...5.0` 으로
클램프되므로 거대한 쪽·좁은 창에서는 최선치일 뿐이고, 로딩이 끝나기 전
(`isComplete == false`)에 맞추면 뒤에 오는 더 넓은 쪽이 캔버스를 넓혀 결과가
낡는다. 둘 다 실패로 보고하지 않는다 — 맞춤은 보조 조작이라 거절보다 근사가 낫고,
다시 누르면 그때의 최선으로 다시 맞춘다. **`.incompleteDocument` 로 거절하는 PDF
내보내기와 갈리는 지점**이고 근거도 같은 축이다: 그쪽 산출물은 사용자가 보관하는
파일이라 조용한 누락이 영구화되지만, 배율은 다음 클릭에 정정된다 (쪽 축소판이
미완성 문서를 받는 것과 같은 판단).

## 문서 접근성 (#79)

문서 본문은 뷰가 아니라 CALayer 라 AX 트리가 없다 — 두 네이티브 뷰가 가시
(±2) 페이지의 텍스트를 합성 접근성 요소로 노출한다. 층 구분은 검색(#75)과
같다: 모델 합성(라벨·rect)은 HwpKitCore 의 `HwpAccessibilityContent`(공개
API — 커스텀 뷰도 같은 재료를 쓴다), 보관·수명·좌표 변환은 HwpKitNative,
툴바 VoiceOver 라벨은 HwpKit.

- **본문 단위는 선택 지오메트리 캐시를 재사용한다** — 합성이 스스로 전개하면
  1,030쪽 문서에서 단위 전개가 두 벌 상주한다.
- **쪽 크롬(머리말/꼬리말/쪽 번호)은 별도 순회다.** 선택·복사·검색이 걷는
  `HwpSelectableText.units` 는 `role == .body` 뿐이라, 그대로 쓰면 크롬이
  VoiceOver 에서 통째로 사라진다. 메모 풍선 패널도 페이지 레이어와 별개
  딕셔너리라 별도로 싣는다.
- **수명은 레이어 가상화·문서 교체와 동기다** — 프로그레시브 스냅샷 포함,
  내용이 바뀌는 모든 didSet 분기가 요소를 전량 무효화한다. stale 라벨이
  남으면 VoiceOver 가 화면에 없는 텍스트를 읽는다.
- 세부 계약(좌표 전략 플랫폼 차이·낭독 순서·헤딩 트레이트)은
  `Sources/HwpKitNative/AGENTS.md`, 합성 규칙(크롬 분할·헤딩 세 갈래 대조·메모
  전개)은 `Sources/HwpKitCore/AGENTS.md`, 라벨 정책은 `Sources/HwpKit/AGENTS.md`.
- **자동화 밖은 낭독 순서와 로터다** — 요소 라벨/rect 합성·가상화 청소·교체
  무효화는 유닛으로 잠겼지만, 실제 낭독은 macOS Accessibility Inspector /
  iOS 시뮬레이터 VoiceOver 육안 확인이 필요하다 (#75 의 "오버레이 단언은
  보이는가를 증명하지 못한다"와 같은 교훈).

## 키보드 페이지 이동·쪽 번호 입력 (#120)

**새 API 표면이 거의 없다** — 키보드 이동은 토글 `Bool` 하나
(`HwpDocumentView(isKeyboardPageNavigationEnabled:)` + 양 네이티브 뷰의 같은
이름 프로퍼티)이고, 쪽 번호 입력은 기존 `currentPage` 바인딩을 그대로 쓴다.
두 표면이 한 이슈인 이유는 같은 동작("그 쪽으로 간다")의 입력 경로가 둘이기
때문이고, 그래서 조판 계층(HwpKitCore)은 한 줄도 바뀌지 않았다 — 아래 "리뷰
대응 체크리스트"의 렌더 무관 변경이라 기준선 재기록 대상이 아니다.

- **가드를 새로 만들지 않는다.** 진입점이 여럿이지만(macOS `keyDown` +
  NSResponder 표준 액션 6종, iOS `UIKeyCommand` 액션 4종) 전부
  `scrollToPage(at:)` 하나로 수렴하고, 유효 범위 클램프와 빈 문서 가드는 그것이
  이미 소유한다 (macOS `#24`·iOS `#4` 주석). 진입점마다 클램프를 두면 사본이
  갈리므로, "문서가 없어도 트랩 없이 무동작"을 양 플랫폼 가드가 잠근다.
- **first responder 한정이 이 기능의 경계 전부다.** 라이브러리는 전역 단축키를
  소유하지 않는다는 규약(README·`Sample/README.md`의 Cmd+F 관례)을 지키는 방법이
  그것이고, 포커스는 사용자 제스처로만 잡는다 (macOS `mouseDown` →
  `makeFirstResponder`, iOS 탭·롱프레스 → `becomeFirstResponder` — 문서 대입·창
  부착에서 스스로 잡는 경로는 없다). 호스트 검색 필드가 포커스를 가진 동안 이
  키들이 죽는 것은 결함이 아니라 규약의 값이다. **코드 가드가 없다** —
  `HwpKitScopeGuardTests`는 호스트 UI 액션·플랫폼 import만 보므로 이 경계는
  문서와 리뷰로만 지켜진다.
- **처리하지 못한 키는 삼키지 않는다.** 토글 꺼짐·수식키 조합·쪽 없는 문서는
  responder 체인(호스트)으로 흘린다. 특히 Shift는 선택 확장 관례가 있는 키라
  삼키면 호스트 기능이 조용히 죽는다.
- **쪽 번호 초안은 파사드의 유일한 `@State` 예외다.** 커밋 전 중간 값("1"을
  거쳐 "12")이 바인딩에 새면 타이핑마다 문서가 스크롤된다. 파사드가 `@State`를
  두지 않는 원래 이유(뷰 인스턴스를 만들어 body 밖 메서드를 직접 부르는
  `HwpToolsTests` 관례)는 판정을 초안 인자로 받는 `commitPageEntry(_:)`로 빼
  그대로 지킨다. 커밋 통로는 Enter 하나이고 **포커스 상실은 커밋이 아니라
  되돌림**이다 — 다른 곳을 탭했을 뿐인데 문서가 스크롤되면 안 된다.
- 세부 계약은 `Sources/HwpKitNative/AGENTS.md`의 "키보드 페이지 이동"(플랫폼별
  진입·비삼킴·토글 배선)과 `Sources/HwpKit/AGENTS.md`의 `HwpPageNavigator`
  항목(클램프·무효 입력·되돌림).
- **자동화 밖은 iOS의 실제 first responder 라우팅이다** — `keyCommands` 노출
  조건과 액션 동작은 유닛으로 잠겼지만, UIKit이 그 명령을 실제로 이 뷰에
  보내는지는 시뮬레이터 QA로 확인한다 (#79의 낭독 순서와 같은 성격).

## 리뷰 대응 체크리스트 (렌더 회귀 방지)

PR 리뷰를 반영하며 렌더링 코드를 수정할 때, 한글 파일 렌더 결과가 조용히
달라지는 것을 막는 절차. 파서·문서 등 렌더 무관 변경은 3·4단계만.

0. **기준선 동결** — 수정 전
   `RECORD_RENDER_HASHES=1 swift test --filter FixtureRenderHash`로 현재
   렌더를 `Snapshots/`에 레코딩. 기준선은 머신 종속(설치 폰트·OS
   래스터라이저)이라 gitignore — 작업할 이 머신에서 매번 새로 뜬다.
   **폰트 모드마다 파일이 갈린다**: 배포 기본값(한컴 폰트 off)은
   `<id>-nohancom.json`, `HWP_HANCOM_FONTS=1`이면 `<id>.json`. 레코딩은
   현재 모드의 기준선만 갱신하므로, 잠글 모드에서 각각 떠 둔다.
1. **코멘트 분류** — 렌더 영향 여부 먼저 판정. 레이아웃·측정·폰트·색·장식
   관련이면 렌더가 의도적으로 바뀔 수 있고(기준선 갱신 예정), 순수
   correctness·리팩터는 렌더 불변이어야 한다(해시가 증명).
2. **수정** — 관심사별 커밋 분리 (로직 / 기계적 포맷).
3. **검증 (계층별)**
   - `swift test` — 환경 의존 2종(렌더 해시·fidelity)은 자동 skip. 커밋된
     기준선을 쓰는 5종(블록 스냅샷·렌더 골든·페이지 수·각주 겹침·HWPX 렌더
     쪽수)은 **여기서 돈다** — 그 실패는 환경 차이가 아니라 진짜 회귀다.
     의도된 변경이면 `RECORD_BLOCK_SNAPSHOTS=1`·`RECORD_RENDER_GOLDENS=1`로
     재기록하고 diff를 리뷰할 것 (레코딩은 의도적으로 실패한다). **레코딩이
     없는 축이 둘이고 손으로 고치는 규율이 서로 다르다**: 각주 겹침은 예산이
     소스 상수라 **낮추는 방향만**이고(올려서 통과시키면 그 스위트가 존재할
     이유가 사라진다 — 유일한 예외는 위 "렌더 가드 다섯 층"의 정합성 수정 사례),
     HWPX 쪽수는 기준선이 픽스처 `manifest.json`의 `pageCount`라 방향 제약은
     없는 대신 **`pageCountSource`에 출처를 다시 적어야 한다**
     (`Tests/CoreHwpTests/HwpxFixtures/README.md`). 그 값을 렌더 실측으로만
     맞추면 HWP 쌍 대조 축까지 함께 움직여 두 축이 같은 회귀를 통과시킨다.
   - 같은 `swift test`에 **측정·렌더 등가 스윕**(`HwpLayoutRenderParitySweep`,
     #80)도 들어 있다 — 위 5종과 축이 다르다. 렌더 산출물을 기준선과 대는 것이
     아니라 **두 조판 경로가 같은 줄바꿈 코어를 쓰는지**를 픽스처 전체에서
     대조한다 (계약은 `Sources/HwpKitCore/AGENTS.md` "측정·렌더 공유 줄바꿈
     코어"). 그래서 실패의 뜻이 둘로 갈린다: 등가 위반 메시지가 뜨면 조판
     회귀이고, **구조 핀**(문단 수·측정 수·컨테이너 수)만 어긋났으면 순회 대상이
     바뀐 것이다 — 픽스처를 더했거나 `HwpPaginator.childParagraphs`에 컨테이너가
     붙은 경우로, 의도한 변경이면 재측정해 소스 상수를 갱신한다 (각주 겹침과
     달리 방향 제약은 없다). 상시 실행은 legacy를 stride 31로 표본하므로,
     측정 입력 계약을 건드렸으면 `HWP_PARITY_SWEEP=1`로 전수를 한 번 돌린다.
   - `HWP_SNAPSHOT_TESTS=1 swift test --filter "FixtureRenderHash|FixturePreviewFidelity"`
     — 렌더 회귀. 실패 시 어느 픽스처의 몇 페이지가 변했는지 출력된다.
     렌더 해시는 폰트 모드별 기준선이라 `HWP_HANCOM_FONTS=1`을 덧붙인
     실행을 한 번 더 해야 양쪽이 다 검증된다 (fidelity는 양 모드
     공용이라 한 번이면 된다). fidelity 임계는 **함초롬체가 설치된
     기기** 기준이라(README "폰트") 미설치 기기의 실패는 렌더 회귀가 아니라
     환경 차이일 수 있다 — 임계를 올려 덮지 말 것.
   - **변경된 페이지만 육안 확인**:
     `HWP_ALLPAGES=<id> HWP_ALLPAGES_DIR=<dir> swift test --filter testDumpAllPages`로
     덤프해 한글.app 실물과 대조. 의도된 개선이면 해당 픽스처만
     `RECORD_RENDER_HASHES=<id> …`로 재레코딩(이전 기준선은 `.json.bak`
     백업), 회귀면 코드 수정. 안 바뀐 페이지는 해시 0건 통과로 증명됨.
   - **수정한 파일에만** `swiftformat` (로컬·CI 버전 일치 확인 — 다르면
     로컬 포맷이 CI에서 되레 실패) + `swiftlint` error 0.
   - Linux는 **amd64 도커만 신뢰** (arm64는 main도 가짜 `fatalError`):
     `docker run --rm --platform linux/amd64 -v $PWD:/src:ro swift:6.3-noble bash -c "cp -r /src /work && cd /work && rm -rf .build Snapshots && swift test -j 1"`.
     `-j 1`을 뺀 기본 병렬도는 Nimble 빌드에서 가짜 `fatalError`를 낸다. 이
     실행은 zlib 압축 해제 경로의 **유일한** 실효 검증이기도 하다 — CI 이미지
     (`swift:5.9-jammy`·`swift:6.3-noble`)에는 `zlib1g-dev`가 이미 들어 있고,
     없는 이미지라면 `apt-get install -y zlib1g-dev`를 선행한다.
     렌더·뷰어 코드를 만졌으면 iOS 빌드도 확인.
4. **커밋·푸시** — 논리/포맷 커밋 분리. `Snapshots/`·`References/`·`docs/`·
   스크래치 파일은 `.gitignore`로 제외됨. 푸시한 뒤 macOS(커버리지 포함)·
   iOS·Linux 5.9/6.3·Lint 작업의 결과를 확인한다. 브랜치의 첫 PR을 열기
   전에는 CI 실행 이력이 없으므로 특히 주의한다.
   `Sources/**`를 건드렸으면 Docs Check(`docs-check.yml`), `Sample/`을
   건드렸으면 Build Sample(`ci.yml`의 `build-sample`) 결과도 확인한다. **두
   검사 모두 필수 체크가 아니어서** 실패해도 병합이 차단되지 않는다(아래
   "DocC 문서 사이트").

원칙: **탐지는 해시, 진단은 블록 스냅샷 diff** (상호보완). 육안 재확인은
바뀐 페이지만. 기준선이 **머신 종속인** 스위트만 기본·CI에서 skip하고 로컬
opt-in — **커밋된** 기준선을 쓰는 스위트는 CI에서 상시 돈다 (위 "렌더 가드 다섯 층").

## DocC 문서 사이트 (#129)

`hwp-swift.sboh.dev`는 0.17.0부터 **네 타깃의 문서를 통합한 DocC 사이트**를
배포한다(종전에는 CoreHwp만 배포했다). 기존 `documentation/corehwp/` 딥 링크는
유지된다. `build-docs-site` 액션의 생성 파일 검사가 배포 전에 네 모듈의
`index.html` 생성 여부를 확인한다.

- **DocC 사이트 CI 빌드 절차의 단일 원본은 `.github/actions/build-docs-site/action.yml`이다.**
  배포(`cd.yml`의 `docs` 작업)과 PR 검증(`docs-check.yml`)은 같은 복합
  액션을 사용한다. 워크플로마다 명령을 따로 적으면 이후 두 경로가 서로 달라질
  수 있어, PR에서 통과한 문서 빌드가 배포 단계에서는 실패할 수 있다.
  `CONTRIBUTING.md`의 로컬 재현 스니펫은 문서 생성 명령과 사이트 첫 화면을
  덮어쓰는 명령의 별도 사본이므로 해당 명령이나 옵션을 바꿀 때 함께 고친다.
- **통합 문서를 생성하려면 Swift 6.0 이상(Xcode 16 이상) 툴체인의 DocC가
  필요하다** (`--enable-experimental-combined-documentation`). 이보다 낮은
  버전에서는 `generate-documentation`이 문서 생성 단계에서 실패한다.
- **진단 단계의 명령은 실패해도 다음 단계가 계속되도록 각각 `|| true`로
  끝난다.** 원인 파악용 진단 단계 때문에 실제 문서 빌드가 실행되기도 전에
  CI 작업이 중단되어서는 안 된다. 첫 Docs Check에서는 `xcrun docc --version`이 종료
  코드 64로 실패해 실제 빌드 단계가 실행되지 않았다. **`--version` 옵션을
  지원하지 않는다고 해서 툴체인이 부족한 것은 아니다.** 같은 러너의
  DocC로도 통합 문서 빌드는 성공한다.
- **`--hosting-base-path`는 사용하지 않는다.** 사이트가 커스텀 도메인의 루트
  경로에서 제공되기 때문이다. 다시 사용하면 DocC 자산 경로가
  `/hwp-swift/...`로 고정되어 페이지가 자산을 불러오지 못한다.
- **Docs Check는 필수 체크가 아니다.** 필수 상태 검사는 macOS, iOS, Linux
  Swift 5.9, Linux Swift 6.3, Lint의 다섯 개다 — `ci.yml`에 작업을 더해도 이
  목록은 자동으로 늘지 않는다(필수 컨텍스트는 GitHub 브랜치 ruleset에 matrix
  값까지 문자열로 박혀 있다). 그래서 **비필수 체크가 둘이다**: Docs Check와
  `build-sample`(#140). 문서 빌드가 실패해도 병합이
  차단되지 않으므로 직접 확인해야 한다. `paths:` 필터도 있어
  `Sources/**`·`Package.swift`·`Package.resolved`·`.github/pages/**`·
  `.github/actions/build-docs-site/**`·`.github/workflows/docs-check.yml`·
  `.github/workflows/cd.yml`을 건드리지 않은
  PR에서는 실행되지 않는다.
- **모듈 시작 페이지와 공개 심볼의 Topics 구성은
  `Sources/<타깃>/<타깃>.docc/<타깃>.md`에서 정의한다.** `## Topics`에 등재하지
  않은 공개 심볼은 오류가 아니라 종류별 자동 생성 그룹으로 목록 맨
  아래에 표시된다. 빌드가 성공하므로 CI에서는 이 누락을 감지하지 못한다.
  따라서 새 공개 진입점이나 대표 모델을 추가할 때 함께 등재해야 한다.
- **목록에 표시되는 요약은 문서 주석의 첫 문단(DocC abstract)이다.** 그래서
  0.17.0에서 주요 진입점과 대표 모델 9종의 첫 문단을 역할과 사용 맥락이
  드러나도록 새로 썼다.
  6종은 문서 주석이 아예 없었고, `HwpDocInfo`("문서 정보")·`HwpSection`("본문")·
  `HwpIdMappings`("아이디 매핑 헤더")는 **한컴 공개 문서의 절 제목 한 줄**뿐이어서
  Topics 목록에서 역할을 알 수 없었다. 절 제목을 한국어로 보존하는 규약과
  충돌하지 않는다. 절 제목과 기존 설명의 의미는 보존하되 첫 문단에 역할과
  사용 맥락을 덧붙인다. 필요한 경우 기존 설명은 다음 문단으로 옮긴다.
  `HwpSection`은 절 제목을 풀어 쓴 예이고, `HwpDocInfo`는 기존 설명을 보존한 예다.
- **미리보기 명령은 통합 문서를 지원하지 않는다.** `preview-documentation`은
  한 번에 한 타깃만 실행할 수 있다. 전체 사이트 모습은 정적 사이트를 생성한 뒤
  `python3 -m http.server`로 확인한다(`CONTRIBUTING.md`의 "문서").

## 의존성 (모두 exact pinning)

- `OLEKit 0.3.1` — OLE compound document 파싱
- `SWCompression 4.9.1` — **테스트 전용**. 압축 해제 바이트 동등성의 기준선(oracle)과 `Deflate.compress` 입력 합성에만 쓴다. 프로덕션(`CoreHwp`)은 #101에서 의존을 끊었다 — 4.9.0의 crash 패치 이후에도 deflate가 아닌 입력에서 throw 대신 프로세스를 중단시키는 경우가 있어(실측: `bookmark`의 `PrvText` 64 byte) 신뢰할 수 없는 문서를 여는 경로에 둘 수 없다. 테스트에서도 임의 바이트를 먹이지 말 것
- **system zlib** — 비-Apple 플랫폼의 raw DEFLATE 해제. `Sources/CHwpZlib`의 SwiftPM `systemLibrary` 타깃(module map + shim 헤더)으로 링크하며, 호스트가 제공하므로 이 항목만 exact pinning 대상이 아니다. Linux 소비자는 빌드에 `zlib1g-dev`(rpm 계열은 `zlib-devel`), 실행에 zlib 런타임이 필요하다. Apple 플랫폼은 `Compression`을 쓰므로 이 타깃에 의존하지 않는다 — 의존 간선을 `.when(platforms:)`로 걸어 **타깃** 기준으로 가른다. 매니페스트의 `#if`는 호스트에서 평가되므로 그쪽으로 가르면 macOS 호스트의 Linux 크로스 컴파일(`--swift-sdk`)에서 모듈이 사라진다
- `Nimble 13.8.0` — 테스트 DSL (testTarget 전용)
- `swift-docc-plugin 1.5.0` — DocC 사이트 빌드. CI 빌드 절차는 `build-docs-site` 액션에 있고 `cd.yml`의 `docs` 작업(배포)과 `docs-check.yml`(PR 검증)이 공유한다. 네 타깃의 문서를 통합한 아카이브이므로 플러그인 버전과는 별도로 **Swift 6.0 이상(Xcode 16 이상) 툴체인의 DocC**가 필요하다

## 노트

- `HwpFile.init()`는 완전 빈 객체가 아니라 빈 `HwpSection` 하나가 들어있는 default 객체를 만든다. `Tests/CoreHwpTests/Blank/Create*Tests.swift`에서 파싱된 픽스처와 비교할 때 이를 사용.
- CoreHwp 모델은 `Codable`을 채택하지 않는다 (#81) — 프로덕션 직렬화 소비처가 없어 테스트 전용이던 표면을 제거했다. 모델에 직렬화가 필요하면 소비자 측 투영 타입으로 해결한다 (선례: `Tests/HwpKitTests`의 블록 스냅샷/렌더 골든 투영 구조체).
