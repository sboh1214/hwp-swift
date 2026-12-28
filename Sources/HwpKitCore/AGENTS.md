# HwpKitCore

Platform-neutral 렌더 코어. **AppKit / UIKit / SwiftUI / CoreAnimation import 금지.** CoreGraphics / CoreText / Foundation / CoreHwp 가 기본이고, 필요에 따라 플랫폼 UI 가 아닌 시스템 모듈을 더 쓴다 (`ImageIO`, `OSLog`, `Observation`). 기준은 "UI 프레임워크인가"이지 목록 자체가 아니다 — `Observation` 은 `HwpSearchController` (#75) 가 호스트 UI 배선 없이 관찰되게 하려고 들어왔다.

`HwpKitCore.docc/HwpKitCore.md`에 모듈 시작 페이지와 Topics 구성을 둔다.
이 타깃의 공개 API는 두 계층으로 나뉘며, 카탈로그도 이를 구분한다.
하나는 호스트 앱이 직접 사용하는 API(문서 모델·검색·선택·폰트·접근성)이고,
다른 하나는 커스텀 렌더러 구현자가 직접 사용하는 조판·페인트 엔진
(`HwpPaginator`·`HwpPaintList`·`*Layout`)이며, 카탈로그의 "고급" 그룹에 둔다. API를
`public`으로 승격할 때는 어느 그룹에 속하는지 정해 등재한다(규약은 루트
AGENTS.md의 "DocC 문서 사이트").

## 파이프라인 (canonical)

```
CoreHwp.HwpFile
  → HwpDocumentActor.buildDocument (HwpKitNative)
     → HwpIndex             # docInfo.idMappings 인덱싱 (charShape/paraShape/…)
     → HwpImageStore        # binItemId(1-based) → BinData 바이트 조인
     → HwpPaginator (actor) # 페이지 lazy 생성 + 문서 단위 HwpTextAttributeCache 소유
        ├─ per paragraph
        │   flushPageBeforeProcessing  # 구역 시작·쪽 나누기 (columnType bit 2) 페이지 확정
        │   applySectionDef / applyColumnDef   # 구역 지오메트리 + 단 밴드 전환
        │   applyNewNumbers   # 새 번호 지정 (nwno, 표 144) → 쪽/각주/미주 카운터 재설정
        │   HwpTextRunBuilder → NSAttributedString
        │     (extended 컨트롤 문자 → U+FFFC + controlIndex attr + run delegate:
        │      treatAsChar 개체는 개체 크기, 그 외 extended는 폭 0 예약.
        │      controlReplacements로 마커를 번호 텍스트로 치환: 본문 각주/미주
        │      참조 (ext17)는 위 첨자, 각주 문단 자동 번호 (ext18 atno)는 "1)" —
        │      번호는 paginator 카운터가 단일 소스, 컨트롤당 1 증가)
        │   HwpParagraphLayout (CTFramesetter) → 라인 + 인라인 앵커
        │     (줄 간격 종류 (표 44/46): 비율%는 글자 크기 × 값/100 강제,
        │      고정/최소는 HWPUNIT, 여백만은 lineSpacingAdjustment)
        │   placeParagraphText   # 1단: 통 배치 / 다단: 캐시 run 단 배분, 폴백 라인 채움
        │   collectFootnotes     # 각주(페이지 하단 몫) / 미주(문서·구역 끝 몫) 분리 수집
        │   collectUnsupported / collectOutline
        │                        # 진단(미지원 요소) + 탐색 목록(개요·책갈피, #77)
        │                        # 둘 다 문단 머리는 firstPage, 컨트롤은 배치 후 쪽
        ├─ appendControlBlocks     # 컨트롤 → 실제 레이아웃 엔진
        │   .table  → HwpTableLayout (중첩 표 재귀 depth 3,
        │             row 단위 분할 + 페이지보다 큰 row 슬라이스,
        │             pageBreakMode == .none이면 통째로 새 페이지)
        │   gso/도형 → HwpTextboxLayout / HwpShapeGeometry / 이미지 블록
        │             (treatAsChar + FFFC 앵커 → 줄 위치 인라인 배치,
        │              이미지 crop/밝기/명암/효과 스타일 전달)
        │   .header/.footer/.pageNumberPosition/.pageHide
        │           → 활성 상태/감춤 마스크로 등록 (표 141/147/145)
        └─ per page (cacheCurrentPage)
            활성 머리말/꼬리말 밴드 반복 방출 (짝/홀 우선, pageHide 0x01/0x02 억제,
              자동 쪽 번호 (atno kind 0) 밴드는 논리 쪽 번호 치환 + 캐시 제외)
            쪽 번호 방출 (표 147/148 위치·모양·장식, 장식 없으면 줄표 필드(4번째
              WCHAR `unused`)가 0이 아닐 때만 "- N -", pageHide 0x20 억제 — #138;
              영문 이름 "Page Number" 스타일의 글자 모양(없으면 함초롬돋움 10pt), 기본 크기
              상자를 꼬리말 영역 바닥·머리말 영역 위(여백 0이면 아래·위 여백 가운데, 위로
              제책이면 제본 뒤)에 붙이고 베이스라인은 바닥 − 조판 글꼴 descent — #193)
            HwpFootnoteLayout.place  # 각주 하단 배치 — 절대 캐시 모드는 본문 아래 자리에 한글 규칙으로 싣고 넘침은 줄 캐시 분할 지점에서 나눠 다음 쪽에 이어 싣는다 (#165)
            HwpPaintListBuilder → HwpPaintList
        └─ 문서/구역 끝: HwpFootnoteLayout.placeFlow  # 미주 (표 134 bits 8-9)
           문서 끝 미주는 새 쪽에서 시작 (한글.app 실측 2026-07-06); 구역 끝 미주의 "남은 자리에 안 들어가면 새 쪽" 판정은 배치와 같은 높이(첫 문단이 미주의 끝이면 줄 간격 제외·미주 모양·미주 단위 개체 판정)로 (#165 리뷰)
  → HwpDocument { pages: [HwpPage(blocks, paintList)], imageStore }
```

### Paginator/ 서브컴포넌트

`HwpPaginator`는 문단 루프·페이지 확정·블록 방출만 남기고 계산·상태 뭉치를
`Layout/Paginator/`의 컴포넌트 7개에 위임한다 — 전부 actor가 소유하는
내부 struct/enum (별도 actor 없음), 기존 호출부는 위임 계산 프로퍼티로 유지:

- `HwpPageChromeBuilder` — 머리말/꼬리말/쪽 번호 크롬 블록. 활성 컨트롤·감춤 마스크 상태 소유.
  쪽 번호 글자 모양 id는 색인이 불변이라 init에서 한 번 푼다 (쪽마다 스타일을 다시 찾지 않는다)
- `HwpFootnoteCoordinator` — 각주/미주 수집·측정·예약. 카운터·pending·예약 높이·측정 캐시 소유
- `HwpTableSplitter` — 표 페이지 분할 플랜 (row 세그먼트·절단 기하). 상태 없는 순수 enum.
  '나눔' 표가 쪽 끝에서 행을 자르는 규칙(`fillToPageEnd`)은 `HwpTablePageEndCut.swift`에, 칸 하나를
  두 조각으로 가르는 일은 `HwpTableCellPieces.swift`에(셀 단위 강제 절단은 `HwpTableCellForcedCut.swift`), 칸의 개체를 두 조각에 나누는 일은
  `HwpTableCellObjects.swift`에 있다. 조각을 내며 줄어드는 남은 행은 `HwpTableRows`가 든다
- `HwpFloatingTableCarry` — 쪽 끝을 넘는 글 앞·뒤로 표 하나의 남은 행과 다음 조각 만들기. 어느
  쪽·단에 언제 놓을지는 `HwpPaginator`가 정한다 (아래 "앵커 규칙"의 "쪽 끝에 걸린 표")
- `HwpAbsoluteCachePlacer` — 절대 라인 캐시 배치 산식 + 모드·마지막 loc·stale 보정 상태.
  run별 컨트롤 서수 범위 (`controlOrdinalRanges`) 도 여기서 나온다 — 조각 단위 각주 귀속의 입력 (#95).
  `runAttributedSlice`는 조각 텍스트와 **조각 기준 줄 프레임**(`fragmentLineFrames`)을 함께 낸다 —
  조각별 글자처럼 취급 개체 배치의 앵커 문맥 (#164)
- `HwpOutlineCollector` — 개요·책갈피 탐색 목록 수집 (#77). 문단 수준 비트 →
  스타일 이름 폴백 2단, 제목 정규화, 본문 한정 책갈피 순회. 근거와 함정은 루트
  `AGENTS.md`의 "개요·책갈피 탐색 (#77)"
- `HwpColumnBandController` — 다단 밴드 상태 (단 정의/프레임/index/사용량/균형 재배치 입력),
  밴드 리셋 단일화 (`open`)와 균형 재배치 플랜 산출 (`rebalancePlan` → paginator 적용)

공유 흐름 상태 (`contentHeightUsed`·`paragraphAnchorTop`)와 `currentBlocks`
재작성 적용은 paginator에 남는다.

**문단 루프는 넷으로 갈린다** (#73): `computeNextPage`는 `nextParagraph()` 순회와
`ParagraphOutcome`(`.advance` / `.yieldToCaller`) 분기만 들고, 문단 하나의 처리는
`processParagraph`, 측정 메모 재사용은 `measuredParagraph`, 문서 끝 밴드 닫기와
각주·미주 드레인은 `finishPagination`이 맡는다. 동작은 종전과 같다.

**양보와 취소 관찰은 별개 축이다** (#73). `Task.yield()`는 문단마다가 아니라
`yieldBatchSize`(16) 문단마다 한 번이다 — 문단 단위 양보 두 자리(문단 배치 뒤·
측정 진입)가 `yieldPeriodically`를 지난다 (`computeNextPage` 진입의 양보는 호출당
한 번이라 배칭 대상이 아니다). 20,000문단이면 최대 40,000회이던 스케줄러 왕복이
2,500회가 된다. **취소 응답은 이 배칭에 영향받지 않는다** — `processParagraph`가
문단마다 `Task.checkCancellation()`을 그대로 부르고, 각주·미주 드레인 루프는
페이지마다 부른다. 표를 놓을 자리를 찾아 쪽을 넘기는 반복도 쪽마다 본다
(`stopsAdvancing`) — 이어진 각주가 길면 문단 하나 안에서 몇천 쪽을 넘긴다. **문단 하나를 놓다가 취소를
보면 그 조판은 거기서 끝이다**(`stopsForCancellation`) — 이어 가면 남은 표가 문서에서 사라지거나 놓은 몫이 두
번 그려진다. 문단의 컨트롤 사이(`appendControlBlocks`)와, 쪽을 확정하며 기다리는 글 앞·뒤로 표 사이
(`takeCarriedTableFragments` — 끊긴 쪽은 확정하지 않는다)에서도 묻는다: 글 앞·뒤로 표는 놓을 때마다 조판해서, 안 물으면
버려질 표를 모두 조판한다(PR 리뷰). 표를 놓거나 재다가 끊긴 문단은 글도 각주도 조판하지 않는다(`isCutShort` — `processParagraph`·`measuredParagraph`).
저장된 줄 자리대로 여러 쪽에 나눠 놓는 문단도 쪽을 확정한 뒤마다 이것을 본다(`placeAbsoluteCachedParagraph`).
표의 끝까지 미뤄 둔 칸 각주도 그 뒤로는 싣지 않고(`collectTableCellFootnotes`), 몇 행이 들어가는지 보려고 미리
재지도 않는다(`anticipatedTableCellFootnoteHeight`) — 버려질 쪽을 위해 수천 개를 재게 된다. 미지원 진단도 적지 않는다(`reportUnsupported`): 끊긴 쪽에 적은 진단이 다시 조판한 결과와
합쳐지며 틀린 쪽 번호로 남는다. 취소되지 않은 뒤 요청은 처음부터 다시 조판해 답하고(`restarted`), 그때까지 확정한 쪽은 그대로 쓴다.
다시 하는 조판(`retry`)은 언제나 하나뿐이다 — 그것도 취소로 끊기면 확정한 것만 `earlier`에 합치고 놓는다(`retire`).
취소마다 사슬로 이으면 쪽과 paint list가 취소 횟수만큼 쌓인다. **한 번 알린 것은 줄지 않는다**: 쪽·진행률·개요
접두(잘림 표시까지)·미지원 목록은 둘 가운데 더 나아간 쪽을 낸다(`HwpPaginatorConfirmed.merged`).
배칭이 늦추는 것은 다른 Task에게 실행을 넘기는 시점뿐이다.
취소 검사를 배칭에 합치거나 배치 크기를 키우면 그만큼 취소 응답이 늦어진다.
가드는 `HwpPaginatorCancellationTests` — paginator 자체의 취소 관찰을 재는 저장소
최초의 스위트다 (종전에는 HwpKitNative의 액터 스모크뿐이라, 배칭이 취소를 문서
끝까지 밀어 버려도 아무것도 빨개지지 않았다).

**개체 앵커 산식은 `Layout/HwpObjectAnchorGeometry.swift`가 단일 소유한다** (#73).
페이지 흐름 경로(`HwpPaginator`)와 컨테이너 안 수집 경로
(`HwpParagraphObjectCollector`)가 같은 식을 각자 구현하고 "같은 산식"이라는
주석으로만 묶여 있던 것을 합쳤다 — 정렬 반영 좌표(`aligned`)와 글자처럼 취급
개체의 줄 앵커 좌표(`inlineAnchorOrigin`) 둘이다. 한쪽만 고치면 조용히 갈라지던
자리이므로 **새 개체 배치 산식도 두 경로가 공유하면 여기 둔다.**
반면 컨테이너 경로의 `origin(commonProperty:size:placement:cursorX:)`은 페이지
경로 `anchoredObjectFrame`의 **문단 rect 근사**라 같은 함수가 아니다 — 합치지 말 것.
가드는 `HwpObjectAnchorGeometryTests`의 정렬 분기 전수다. 픽스처가 닿는 분기는
`topOrLeft`/nil뿐이라 나머지는 어느 게이트도 잡지 못했다 — `.center`를 1pt 틀어도
블록 스냅샷과 렌더 해시가 모두 초록이었다. 합치는 김에 그 구멍을 닫았다.

**부분 복구 placeholder 진단** (#65): `recoverPartialContent`가 남긴 손상
문단·구역 placeholder를 `unsupportedElements()`에 `kind: .placeholder`로 내보내
복구가 내용을 조용히 숨기지 않게 한다 (렌더는 placeholder의 빈 텍스트를 그리지
않으므로 이 보고가 유일한 흔적). 문단·구역 placeholder는 `parseFailure` 필드로
바로 잡히지만 **메모 placeholder는 호스트 문단이 정상 파싱돼 `parseFailure`로
안 드러나므로** `collectMemoParseFailures`가 메모 그룹과 컨트롤 안 중첩 문단
(표 셀·리스트·글상자)까지 재귀로 훑는다 (재귀는 파스 시점 `maxNestingDepth`로
유한). 복구 자체는 `CoreHwp` 파서에 있다 (루트 `AGENTS.md` "부분 복구") — 여기는
그 진단 노출만 담당한다.

**역할 경계 (#66)**: 이 채널(`HwpUnsupportedDetector`·`unsupportedElements()`)은
"미지원/복구 요소가 **화면에서** placeholder로 보이는가"다 — 대상이 조판된 쪽에
실린 요소로 한정된다. "파서가 무엇을 해석하지 못했는가"(조판 무관, ViewText·
메모·중첩 문단 포함)는 `CoreHwp.HwpFile.parseDiagnostics()`가 맡는다 (루트
`AGENTS.md` "미해석 요소 집계"). 렌더 스택은 그 API를 소비하지 않는다 — 새
뷰어 노출을 붙일 때 두 채널을 합치지 말 것.

**번호 문단 머리 진단** (#152): 개요(문단 머리 종류 1)·번호 매기기(종류 2)의
생성 라벨은 #154가 그리므로 `collectUnsupportedNumberingHeading`은 **라벨이 나오지
못한 문단**만 보고한다 — 참조 없음·댕글링은 그 사실을, 정의에 닿았는데 그 수준의
형식 슬롯 자체가 없으면(확장 형식 없는 5.0 저장본의 8수준 이상 — 번호는 세지만
라벨이 빈다) "(N수준 형식 없음)"을, 정의·슬롯이 있는데도 번호가 없으면(순회 상한·
취소로 `isTruncated`) "(미렌더)"를. 형식 슬롯이 **빈 문자열**인 수준은 빈 라벨이
한글과 같은 결과라 보고하지 않는다. 정의 참조는
`Paginator/HwpNumberingHeadingReference`
가 푼다 — **개요는 문단 모양이 아니라 현재 구역 정의의 `numberParaShapeId`**
(1-based)이고 번호 매기기만 `paraShape.numberingOrBulletId`다. 실문서 개요
paraShape의 그 값은 전부 0이라 (헌법주석 1,944문단) 종전 `> 0` 게이트로는 한
건도 잡히지 않았다. `currentSectionDef`는 `applySectionDef`가 문단 처리 앞에서
세우므로 구역 첫 문단도 자기 구역의 정의를 본다. 참조 0은 "(번호 정의 참조
없음)", 정의 배열 밖은 "(없는 번호 정의 N 참조)"로 문구를 가른다 — 빈 문서
기본값 1을 지어내지 않는다(`sectionDef == nil`이면 참조 없음). 집계 단위는
문단이고 쪽은 문단이 시작한 쪽이다 (헌법주석 1,944건, 첫 건 13쪽 —
`FixtureObjectRenderTests`가 라벨 렌더 뒤 0건을 핀한다; 조판 없는 집계는
`HwpNumberingHeadingFixtureTests` — 개요와 번호 매기기가 서로 다른 정의에 닿는
실물은 한글.app으로 만든 `outline-numbering` 쌍뿐이다).

**문단 번호·개요 번호 라벨 렌더** (#154, `HwpTextRunBuilderNumbering.swift`):
`HwpPaginator.measuredParagraph`가 최상위 문단마다 `currentParagraphNumber`
(`paragraphNumbering`의 위치 열쇠 조회)를 `build(number:)`로 넘기고,
`appendNumberingHeading`이 글머리표 선례(`appendBulletHeading`)처럼 조판 문자열
**앞에** `라벨 + 빈칸`을 전치한다 — 라벨 글자는 본문과 같은 chunk 경로를
**글자마다** 지나(`accumulate`는 호출 단위로 첫 스칼라의 스크립트를 판정하므로
`(나)`를 통째로 넘기면 `(`의 영문 슬롯이 `나`까지 덮는다) 스크립트 슬롯·장평·
자간·장식이 같은 규칙이고, 거리 빈칸은 본문 빈칸과 같은 `.english` 슬롯이다.
라벨 범위에는 `HwpAttributedStringKey.numberingLabel` 표식이 붙는다(복사·낭독·
검색에는 그대로 실린다 — 한글.app도 자동 번호 라벨을 복사 텍스트에 넣는다).
양쪽 정렬의 단어 간격 벌림(`HwpWordJustification`)은 이 표식이 붙은 빈칸을
늘리지 않는다 — 거리는 정의가 정한 값이고, 늘리면 첫 줄 본문 시작이 자동
내어쓰기로 맞춘 둘째 줄보다 오른쪽으로 튄다(글머리표의 빈칸은 표식이 없어
종전대로 늘어난다). 빈칸이 라벨 빈칸뿐인 줄(빈칸 없는 한글 본문)은 CT의 프레임
정렬이 라벨 빈칸까지 늘리므로 본문 글자 사이(결합 문자 단위, 마지막 글자 제외)에
여분을 균등 배분해 줄 폭을 채운다. 접근성(`HwpAccessibilityContent`)은 낭독
문자열에 라벨을 넣되 개요 제목 대조는 라벨을 뗀 본문으로 한다 — 제목 수집
(`HwpOutlineCollector.titleUnits`)은 PARA_TEXT만 담아 라벨이 없다. 표 39 문단 머리
정보의 해석은 한컴 도움말과 한글.app 12.30 실측(2026-09-06)이다:
- **글자 모양**: 정의 `charShapeId`가 실재하면 그것, -1이면 **문단 맨 마지막
  글자의 글자 모양**(도움말 "개요 번호의 글자 모양은 개요 문단의 맨 마지막
  글자의 글자 모양을 따라갑니다") — 스펙 주석의 "바탕글"이 아니다. 헌법주석
  개요 1,944문단은 바탕글(휴먼명조 10pt)과 달리 수준별 굵은 글꼴이라 두 해석이
  갈리고, 실물 13쪽의 제목 띠는 라벨이 제목과 같은 12pt 굵은 글꼴이다.
- **번호 너비**: 자릿수 맞춤(`useInstWidth`)이면 라벨 실제 폭 + 너비 보정값,
  해제면 **글자 크기 × 1.5 + 너비 보정값**(라벨이 더 넓으면 라벨 폭;
  `NumberingHeadingMetrics.fixedWidthEmRatio`) — `outline-numbering` 1수준(오른쪽
  정렬·보정 2pt)의 라벨이 10pt에서 여백 안쪽 10.8pt, 20pt에서 20.0pt에 놓여
  글자 크기에 비례하고 보정값은 그대로 더해진다.
- **정렬**: 번호 너비 안 왼쪽·가운데·오른쪽. 라벨 뒤 남은 폭은 거리 빈칸의
  kern에, **앞 남은 폭은 첫 줄 들여쓰기**(`numberingFirstLineInset`)에 더한다 —
  글자를 넣으면 복사 텍스트가 빈칸으로 시작한다.
- **본문과의 거리**: 비율이면 라벨 글자 크기의 %(헌법주석·기본 정의 전부 50% =
  0.5em), HWPUNIT이면 절대값(`outline-numbering` 1수준 10pt). 빈칸 한 자의 kern으로
  낸다 — 빈칸 폭 패스(`applySpaceWidths`, #249)는 라벨 표식이 붙은 이 빈칸을 건너뛰므로 이
  kern이 유일한 폭 근거다.
- **자동 내어쓰기**(`autoIndent`): 라벨 + 실제로 방출한 거리 빈칸 폭(`gapSpaceWidth`
  = max(0, 뒤 여백 + 거리) — 음수 너비 보정값이 거리를 삼키면 0)을
  `numberingHeadIndent`로 실어 `ParagraphMetrics`가 둘째 줄부터의 `headIndent`를 첫 줄
  본문 시작에 맞춘다(실측: 3수준 두 줄 문단의 둘째 줄이 본문 시작과 같은 x). 해제면
  둘째 줄은 문단 왼쪽 여백에 남는다(실측: 1수준). **이어지는 조각**(쪽·단 경계 뒤
  부분 문자열 — `HwpPaginator`의 쪽 분할·단 run·`HwpAbsoluteCachePlacer`·
  `HwpColumnBandController`·`HwpTableSplitter`)은 독립 CT 프레임으로 다시 조판되므로
  `HwpParagraphLayout.continuationFragment`가 문단 스타일의 `firstLineHeadIndent`를
  `headIndent`로 바꿔 단다 — 한글은 이어지는 쪽의 첫 줄을 문단 첫 줄로 취급하지 않고,
  측정은 문단 전체를 한 프레임으로 재 그 줄들을 이미 `headIndent`에 두었다(들여쓰기
  문단 전반에 걸친 규칙이라 번호 문단만의 것이 아니다). 바꾸는 범위는 조각의 **첫
  CT 문단**(첫 문단 구분자까지)뿐이고 조각이 문단 구분자 바로 뒤에서 시작하면 첫
  줄도 그대로다 — 한 줄 끝(코드 10, `\n`)이나 본문 U+2029 뒤는 측정에서도 CT 문단이
  새로 시작해 `firstLineHeadIndent`에 놓이므로, 조각 전체를 바꾸면 그 뒤 줄들이
  측정과 다른 폭으로 접혀 줄 수가 갈린다(측정·렌더 공유 줄바꿈 규약). 경계는
  `NSString.getParagraphStart`의 문단 정의(LF·CR·CRLF·U+2029)로 CoreText와 같게
  찾는다 — U+2028·U+0085는 CT가 줄 구분자로만 봐 첫 줄 들여쓰기가 다시 걸리지 않는다.
실물 대조는 `outline-numbering`(7줄 전부 라벨·본문 x가 한글.app과 0.5pt 이내)과
헌법주석 13쪽(`1.` 라벨·본문 0.2pt 이내, 제목 띠 가운데 정렬 동일)이고, 가드는
`HwpNumberingHeadingRenderTests`(합성)·`FixtureNumberingLabelRenderTests`(실물 —
`numbering-sequence` 쌍 20개 라벨(표 셀 2개 포함), 복사 텍스트, 헌법주석의 "라벨로
줄이 느는 문단" 핀)다. 라벨이 절대 캐시 한 줄 문단을 slight-overflow 허용폭(6%)
밖으로 밀면 두 줄로 접혀 다음 문단과 겹치는데 쪽 수는 캐시 y로 정해져 1,030쪽
핀이 못 잡는다 — 실폰트(시스템·한컴) 모드 0건, Menlo 결정론 폰트 1건(`(나) Keyishian
v. Board of Regents…`)을 핀했다.

**컨테이너 안 문단의 라벨** (#158, `Numbering/HwpNumberingScope.swift`): 표 셀·
글상자·각주·미주·머리말/꼬리말 안 문단도 같은 `build(number:)`로 라벨을 받는다.
번호는 #153의 표를 그대로 읽고, 열쇠는 `HwpNumberingScope`(번호 표 + 문단의
위치 경로) → `container(controlIndex:)`(컨트롤이 품은 자식 문단들의 열쇠) →
`paragraph(childIndex:)`로 한 겹씩 내려간다. **자식 서수는 번호 생성기가 쓴
`childParagraphSequence(of:)`의 평면 서수**인데 컨테이너 레이아웃은 셀·개체 요소·
리스트 단위로 문단을 열므로 접두 합으로 복원한다 — 표는 `TableCells`(`cellArray`
서수별 앞선 셀들의 문단 수, `acceptedCells`가 그 서수를 함께 돌려준다), 개체는
`textboxChildOffset`(앞선 요소들의 글상자 문단 수 — 셀 안 개체는 수집기가 요소를
하나씩 넘기므로 `childOffset`으로 더한다), 리스트는 펼친 서수. 두 순회가 같은
경로를 내는지는 `HwpNumberingScopeTests`가 컨테이너 종류마다 잠근다. 자식 서수는
컨트롤 없는 문단도 차지하므로 `where nested.ctrlHeaderArray != nil` 필터는 항상
`enumerated()` **뒤**에 둔다(`appendNestedControlBlocks`·`walkUnsupported`·각주
수집·예약 네 곳). 최상위 열쇠는 `HwpPaginator.currentParagraphScope`(문단 커서라
`advanceParagraph()` 앞에서만 유효)이고, `appendControlBlocks`·`walkUnsupported`·
`collectFootnotes`·`anticipatedFootnoteHeight`·`pageChrome.register`가 거기서
출발한다. 공개 진입점(`HwpTableLayout.layout`·`HwpTextboxLayout.layout`·
`HwpFootnoteLayout.Input.init`)은 열쇠 없이(라벨 없이) 조판하고 모듈 내부
오버로드만 열쇠를 받는다 — 새 공개 심볼은 두지 않았다.
- **측정 ≡ 배치**: 라벨은 첫 줄 폭을 바꾸므로 한쪽에만 붙으면 줄바꿈·높이가
  갈린다. 표 셀은 `measuredCellContents`가 붙여 잰 번호를 `PlacedCellContent.
  numbering`에 실어 `laidOutContents`의 둘째 build와 개체 수집기(글상자·중첩 표)가
  같은 것을 쓴다(캐시 높이를 쓰는 셀은 라벨과 무관하게 저작 높이 그대로). 각주는
  `HwpFootnoteLayout.Input.numbering`을 수집 시점에 실어 예약(`measuredFootnoteHeight`
  — `FootnoteHeightKey.numberingPath`가 키, 같은 문단 값이 다른 자리에서 다른
  번호를 받을 수 있어 문단 값만으로는 못 가른다)과 배치(`measureNote`)가 같은
  라벨을 붙이고, 미룬 컨테이너 각주(`DeferredNote.numbering`)도 같다. 머리말/
  꼬리말은 등록 시점에 문단별 번호를 `Band.numbers`로 풀어 두고 쪽마다 같은
  값을 전치하며 `BandBlocksKey.numbers`가 캐시 키에 든다(값이 같은 두 컨트롤이
  다른 자리에서 다른 번호를 받을 수 있다). 번호 표(20,000항목 사전)를 키에
  넣지 않는다 — 경로·번호 값만 해시한다.
- **이어지는 조각**: 표가 쪽을 넘어 셀 문단이 잘리면 `HwpTableSplitter`의
  `continuationFragment`가 라벨 접두를 첫 조각에만 남긴다(가드
  `HwpContainerNumberingRenderTests`).
- **진단**: `collectUnsupportedNumberingHeading(from:page:number:)`을
  `walkUnsupported`가 컨테이너 안 문단마다 경로로 찾은 번호와 함께 부른다 —
  참조 없음·댕글링·수준 형식 없음·순회 상한을 최상위와 같은 문구로 가른다.
  쪽은 최상위 문단과 달리 "문단이 시작한 쪽"이 아니라 컨트롤 진단과 같은
  **컨테이너를 배치한 뒤의 현재 쪽**이다(컨테이너 문단엔 시작 쪽 기록이 없다).
  깊이 상한에 걸려 `continue`하는 컨테이너(중첩 표 3 초과·컨테이너 3 초과)의
  문단은 그 컨테이너 진단이 대신한다.
- **실측(한글.app 12.30, 2026-09-07, `numbering-sequence` 사본 3쪽)**: 셀 테두리
  기준 `9.`·`10.` 라벨 잉크와 `Cell` 본문 시작이 0.2pt 이내로 같다(한컴 폰트
  모드, `screencapture -l` + 잉크 투영). **같은 대조에서 드러난 기존 격차 2건**
  (번호와 무관, main도 동일): ① 이 표의 셀 저작 높이가 282 HWPUNIT(2.82pt)인데
  `resolvedRowHeights`가 캐시 셀의 저작 높이를 그대로 믿어 행이 2.82pt로 접혀
  셀 글자가 다음 문단과 겹친다 — 한글은 줄 높이 10pt + 안쪽 여백 1.41×2 =
  12.82pt(표 공통 속성 height 1282)로 그린다 (**#160에서 수정** — 아래 "캐시 높이
  우선" 절 참조). ② 자리 차지(위·아래 배치) 표를 품은 문단의 본문 줄을 한글은 표
  **아래**에 두는데 우리는 문단 줄 뒤에 표를 방출했다 (**#161에서 수정** — 위
  "앵커 규칙 (표 70)"의 띠 배치 절 참조. 남았던 표 x의 바깥 왼쪽 여백 2.83pt는 #254에서
  해소 — 같은 절의 "넓은 표·흐름 표의 가로 자리").
  글상자·각주·미주·머리말/꼬리말의 번호 문단은 실물 픽스처가 없어 합성 입력으로만
  잠갔다.

**문단 번호·개요 번호 생성** (#153, `Numbering/`): `HwpParagraphNumbering.generate`
가 구역 배열을 **조판과 무관하게** 한 번 훑어 문단마다 `HwpParagraphNumber`(종류·
1수준부터의 번호(개수가 수준)·조립한 라벨)를 만들고, `HwpPaginator`가 init에서
그 표를 만들어 `paragraphNumbering`(불변 `Sendable`이라 `nonisolated let` — actor
밖 동기 코드가 읽는다)으로 낸다. 조판이 문단을 재측정·재배치해도 카운터가 한
번만 느는 것은 이 분리가 보장한다(#154의 라벨 렌더가 문단마다 읽는다). 조회
열쇠는 `HwpParagraphPath` — 최상위는 `HwpParagraphKey`, 컨테이너 안 문단은
컨트롤 서수 + `childParagraphs(of:)` 서수를 이어 붙인 경로다(`paraId`는 비고유).
정의 해석은 위 진단과 같은 `HwpNumberingHeadingReference`이고 현재 구역 정의는
조판과 같이 문서의 첫 구역 정의에서 시작한다(그 정의 문단보다 앞선 문단도 같은
구역).

카운터 규칙은 **한글.app 12.30 실측**(2026-09-06, `numbering-sequence` 픽스처 쌍 —
같은 세션에서 모두 선택·복사하기로 받은 라벨 텍스트가 오라클)이다:
- **정의마다 목록이 하나다** (`HwpNumberingCounter`의 정의별 상태). 같은 정의의
  문단은 사이에 본문·다른 정의의 목록·구역 경계·표가 끼어도 자기 번호를 잇는다
  (정의 3의 `3.`→구역 경계→`4.`·`5.`→표 셀의 정의 6 `9.`·`10.`→`6.`, 그 뒤 정의 6이
  `11.`). 개요와 번호 매기기는 종류별로 따로 센다 — 한글은 문단 번호 적용에 새
  정의(id 2)를 만들어 개요 정의(id 1)와 공유하지 않으므로 같은 정의를 공유하는
  실물은 없다.
- **정의의 첫 문단에서만** 시작 번호 방식을 본다: CoreHwp `HwpNumbering.
  continuesPreviousList`(정의 전체 시작 번호 0)면 같은 종류에서 직전에 쓰인
  정의의 번호를 **물려받고**(구역 나누기가 만든 정의 4가 앞 구역의 `가.`·`1.`
  뒤를 `나.`·`2.`로 이었다 — 개요 "앞 구역의 개요 번호에 이어서"), 1 이상이면
  `startingNumber(forLevel:)`에서 새로 센다(새 번호로 시작 7 → 정의 5 `7.`). 값은
  번호가 아니라 방식이다 — 정의 3은 `start=5`인데 수준별 배열이 [1…]이라 `1.`
  부터 셌다: **수준별 배열이 있으면 배열이 이기고**, 배열이 없는 5.0.2.5 미만
  저장본(헌법주석)에서만 정의 전체 값이 1수준 시작 번호다(0은 1). 새 번호 N은
  두 자리에 함께 적힌다(정의 5·6). 값은 65,535로 접는다.
- **출력 크기 상한이 둘이다** — 시작 번호를 접는 것만으로는 폭주가 막히지 않는다.
  형식 문자열은 표 38 WORD 길이(65,535 단위)까지라 `^1`을 3만 번 적은 정의 하나로
  문단마다 수 MB 라벨이 생기고, `HwpPaginator`가 문서를 여는 즉시 전 문단의 라벨을
  만들어 보관한다(리뷰 실측: 21KB HWPX, 번호 문단 50개가 112MB·9.8초). 그래서
  라벨은 `HwpParagraphNumber.textUnitCeiling`(512 UTF-16 단위)에서 **만드는 도중**
  스칼라 경계로 끊고(`HwpNumberingLabelFormatter`의 `BoundedBuilder` — 다 만든 뒤
  자르면 이미 늦다), 문서 전체는 `HwpParagraphNumbering.maximumDocumentEntries`
  (20,000 — 탐색 목록과 같은 헌법주석 10배)에서 순회를 멈추고 `isTruncated`로
  알린다. 두 상한이 함께 걸려도 표는 약 20MB다.
- **입력 쪽 일도 유계다.** 형식 분해는 문단마다 하되 **출력 천장까지만** 한다
  (`HwpNumberingFormat.pattern(unitCeiling:)` — 토큰은 적어도 1단위, 문자 조각은
  스칼라 폭만큼을 보장하므로 보장 단위가 천장에 닿는 접두에서 멈춘다). 전체를
  분해하면 65,535단위 형식 × 20,000 문단 ≈ 13억 스칼라이고, 정의·수준마다 전체
  토큰 배열을 메모하면 DocInfo 입력 상한 안에서도 배열만 GB 단위라 둘 다 안 된다
  — 천장까지만 분해하면 일도 저장도 형식 길이와 무관하다. 그 분해는 스칼라 뷰를
  **배열로 펼치지 않고** 인덱스로 한 칸 앞을 본다 — `Array(unicodeScalars)`는 천장이
  있어도 호출마다 형식 전체를 복사·디코드한다(가드 `NumberingPerformanceTests`).
  순회는 `HwpPaginator.init`의 동기 경로라 조판의 쪽 단위 지연·문단 단위 취소
  관찰 밖이다 — 그래서 걸음 수(문단 **과 컨트롤** 각 한 걸음)에
  `maximumVisitedNodes`(500,000 — 항목 상한은 번호 문단에서만 줄어들어 번호 없는
  문단 수백만 개나 책갈피 수백만 개를 품은 문단 하나는 막지 못한다)를 두고,
  256걸음마다 `Task.isCancelled`를 봐 취소된 로드는 걷다 만다(둘 다
  `isTruncated`). 컨테이너 자식은 `childParagraphSequence(of:)`(게으른 원본 —
  `childParagraphs(of:)`는 그것을 펼친 배열)로 열어 상한·취소에서 멈추면 그 뒤
  문단을 꺼내지 않는다 — 배열로 펼치면 셀 수십만 개를 상한을 보기 전에 복사한다.
  구역 정의 탐색도 예산 안이다 — 최상위 문단의 컨트롤을 첫 구역 정의까지 걸음으로
  세며 보고(자식 순회는 그만큼 다시 깎지 않는다), init의 첫 구역 정의 사전 탐색은
  같은 상한·취소 관찰을 따로 센다(순회가 같은 노드를 다시 밟으므로 합치면 두 번
  깎인다). 조판의 `sectionDef(in:)`는 첫 구역 정의에서 멈추는 루프라 중간 배열이
  없다.
  init에 두는 이유는 #154의 조판 문자열 조립·복사·접근성이 actor 밖 동기 코드라
  `nonisolated let`으로 읽어야 해서다 — 옮기려면 그 동기 접근부터 다시 설계해야
  한다. HWPX `hh:heading@level`이 3비트 밖(9·10수준)이면 매퍼가 머리 종류 없음으로
  접고 진단으로 남기므로(`Sources/CoreHwp/Hwpx/AGENTS.md`) 여기까지 오지 않는다.
- 개요는 **구역 시작**에서 구역 정의의 정의를 활성화하고(같은 정의를 두 구역이
  가리키면 잇는다 — 실물은 없고 정의별 목록 규칙의 귀결), 번호 매기기는 구역
  시작을 보지 않는다.
- 상위 수준을 매기면 하위는 비워지고, **건너뛴 상위 수준은 시작 번호로 매겨진
  것으로 친다** — 1수준 뒤 바로 3수준이 오면 2수준은 시작 번호가 되고 다음
  2수준 문단은 그다음 번호다(`1.`→3수준 `1)`→2수준 `나.`). 비워진 하위 수준을
  형식이 참조하면 시작 번호를 보인다(대화상자 미리보기 규약, 실물 없음).
- 컨테이너(표 셀·글상자·각주·미주·머리말/꼬리말) 안 문단은 품은 문단 **뒤에**
  문서 순서로 같은 종류의 카운터를 쓴다 — 표를 품은 빈 문단이 `5.`, 셀이 `9.`·
  `10.`(셀은 자기 정의), 표 뒤 문단이 `6.`. 머리말/꼬리말 안 번호 문단은 실물이
  없다(같은 규칙으로 센다).
- `^n`·`^N`은 1수준부터 그 수준까지를 각 수준의 번호 모양으로 잇는다
  (`HwpNumberingLabelFormatter` — `outline-numbering` 둘째 정의의 9·10수준으로
  한글.app 실측 문자열 `I.가.1.가.1.가.①.㉮.ㄱ)`·`ㄱ.I0)`을 핀).

오라클 셋: 헌법주석의 **생성 목차**(구역 0 문단 50-377, 1수준 표제 280개의 `I.`…
가 조문(구역)마다 다시 시작 — 41개 구역 정의 중 첫 것만 시작 번호 0이고 40개가
1; 2-7수준 1,664개는 외부 근거 없이 스냅샷으로만 잠근다), 한글.app 저장본
`outline-numbering`의 PrvImage 라벨과 `numbering-sequence`의 복사 텍스트 라벨,
1,944개 전체의 커밋 스냅샷 `Tests/HwpKitCoreTests/ParagraphNumberingSnapshots/`
(`RECORD_NUMBERING_SNAPSHOTS=1`). **남은 것**: 도움말의 셋째 방식 "이전 번호 목록에
이어"의 저장 형식(대화상자에서 비활성이라 만들지 못했다 — 정의별 목록 규칙이 그
동작을 이미 낸다), 같은 정의를 두 구역이 가리키는 실물, 머리말 안 번호 문단.

라인 세그먼트 캐시 (PARA_LINE_SEG)의 `lineLocation`은 페이지 내 절대 y다.
**실제 줄 전진량 = lineHeight + lineSpacing (per-line 캐시 필드)** — 실측:
연속 세그먼트의 lineLocation 델타와 일치 (헌법주석 30,345/30,348, noori 전부;
저장 세대와 무관). `height(for:)` = `max(loc + advance) − 첫 loc` + 문단 간격.

**베이스라인은 줄 상자 상단 + `baselineDistance`다** (#178). 같은 캐시가 그 값을
직접 적어 두며 `baselineDistance = 0.85 × lineHeight`이고, `lineHeight`(= `vertsize`)
는 그 줄의 **상대크기 적용 전 기본 글자 크기**다 (키 큰 글자처럼 취급 개체가 있으면
그 개체 높이). 즉 비율 160%의 여분 6pt는 상자 **아래** `lineSpacing`으로 가고 상자
자체는 1em이다. 한글.app 12.30 (2026-09-12) 이 저장한 합성 스윕 34줄 (크기 8종 ×
줄 간격 종류 4종 × 글꼴 3종 × 상대크기 2종) 이 전부 0.85였고, 같은 문서의 PDF 벡터
베이스라인이 `lineLocation + baselineDistance`와 최대 0.10pt (한글 PDF의 0.12pt 장치
양자화) 차이였다.

**baseline은 앵커가 정하고, 상자 상단은 전진량이 정한다** (#178·#180). 렌더
(`HwpDrawnTextLayout.lines`)와 측정(`HwpParagraphLayout.layout`)이 둘 다 줄바꿈 뒤
`HwpLineAdvance.advanceParts(of:in:)`(`Text/HwpLineAdvance.swift` — 측정은 그 합 `advances`)로 줄마다 전진량을 받아 상자
상단을 쌓고, baseline은 자기 상자 상단 + `baselineAnchor(of:)`(0.85 × 상자 높이,
`HwpDrawnTextLayoutAnchor.swift`)다. 줄에서 읽는 **지표 한 벌**은
`HwpDrawnTextLayoutMetrics.swift`가 소유한다 (`LineMetrics`: `textBoxHeight`·`delegateAscent`·
`boxHeight`) — 앵커·전진량·줄 단위 밑줄의 기준(`underlineReference`, #226)이 그것을 공유한다. **CT 줄 origin의 y·슬롯·글꼴
지표(ascent·descent·leading)는 세로 배치에 쓰지 않는다** — `FrameChunk.origins`는 x(들여쓰기·
정렬)만 쓴다.

**줄 상자는 줄마다 그 줄의 상대크기 적용 전 기본 글자 크기 최댓값**(run의
`hwp.baseFontSize`, 없으면 조판 글꼴 크기)이고, 줄 공간을 예약한 글자처럼 취급 개체(run
delegate)가 더 크면 개체 높이다. 한 문단이 크기 섞여 줄바꿈되면 한글 캐시의 `vertsize`도 줄별로
다르다 (2026-09-12 실측: 10pt 45자 + 40pt 12자 문단이 1000·4000·4000) — 문단 최대가 아니다.

**마커 run도 자기 글자 모양을 싣는다** (`appendControlMarker`) — 그 크기가 어디에 드는지는 마커가
**줄 공간을 예약했는지**(delegate ascent > 0)가 가른다 (#217, 폭이 아니다). 예약하지 않은 마커(책갈피·
필드 표식·메모 앵커·자리 차지 개체 앵커 — 높이 0 delegate)는 글자처럼 상자에 든다: 마커만 있는
줄의 상자가 0이 되지 않고(noori 1쪽 자리 차지 그림 문단), 한글도 10pt 글에 든 40pt 책갈피·자리 차지
그림 마커로 상자를 40pt로 잡는다. **예약한 개체 마커의 글자 모양은 줄 상자·베이스라인에 들지 않고
비율 여분의 기준에만 든다** (`LineMetrics.objectMarkerBaseFontSize` → `textBoxHeight`). 한글 12.30
실측(2026-09-24, `inline-object-marker-size` 픽스처 쌍 — 함초롬바탕 10pt 글·160%): 40pt 마커의 20pt
그림 줄 `vertsize` 2000·`baseline` 1700·`spacing` 2400, 8pt 그림 1000·850·2400, 20pt 마커의 8pt 그림
1000·850·1200, 표·바깥 여백(20 + 7 + 3 → 3000)·상대 크기 50% 마커·셀 안도 같고(도형은 픽스처 밖
합성 문서의 `.hwp` 저장본으로 확인 — HWPX 매퍼가 `hp:rect`를 아직 승격하지 않는다) 줄 간격 고정 30 →
`spacing` 1000·여백만 5 → 500·최소 12 → 200(상자 10)이다. 개체만 남은 가운데 줄(8pt 그림 7개)은 마커가
40pt든 10pt든 800·680이고 여분만 마커 기준(2400·600)이다. 문단 끝 글자(CR)는 개체 마커 run에 실려도
CR 자신의 글자 모양이라 상자에 든다 — 40pt 마커의 8pt 그림만 있는 문단은 CR이 10pt면 1000, 40pt면
4000. 이 구분이 없던 동안(#178 규칙의 과적용) 개체 마커가 글자보다 크면 상자가 마커 크기로 부풀어
그 줄의 글자와 개체가 함께 내려갔고(베이스라인 K3 17pt·K7 25.5pt), 뒤 문단은 줄 상자 차이(K3 20pt·
K7 30pt)씩 밀렸다 — 한글이 저장한 캐시보다 높게 잰 줄이 낡은 캐시로 판정돼 버려지므로 저장본도
누적됐다. 같은 규칙을 쓰는 곳이 둘 더 있다: 절대 캐시의 낡음 판정(`cacheIsStale`)은 예약 높이를
실은 마커의 글꼴 크기를 보지 않고(보면 한글이 막 저장한 캐시가 낡은 것이 된다) 문단 끝 글자 크기는
본다(아래 "stale 캐시 보정"), 단 구분선 끝의 마지막 줄 줄 간격(`measuredTrailingSpacing`)은
블록을 그려지는 폭으로 조판한 **실제 마지막 줄**의 지표로 잰다 — 끝 글자만 보던 근사는 끝 글자가
개체 마커면 마커 크기를, 앞에 더 큰 글자가 있으면 그 글자를 놓쳤다(PR 리뷰: 30pt 글 + 40pt 마커의
8pt 그림 줄을 10으로 봐 고정·최소 줄 간격에서 구분선이 그 줄 안에서 끝났다). MS 워드 호환 문서는 원래 마커 글꼴을 상자에서 뺐다 (#194, `msWordSpacingBase`).

**문단의 마지막 줄에는 접힌 문단 끝 글자(CR, 코드 13)의 글자 모양 크기도 든다** (#206). CR은
조판 문자열에 없지만(#137) 한글은 그 글자 모양의 기본 크기를 마지막 줄의 글자 상자에 넣는다 —
줄 상자(`vertsize`)와 비율 여분의 기준 둘 다. 조판(`HwpTextRunBuilder.attachParagraphEndBaseFontSize`)
이 `paraCharShape.shapeId.last`의 기본 크기를 잘리지 않은 문단 문자열 **전체**에
`hwp.paragraphEndBaseFontSize`로 싣고(마지막 글자 하나에 얹으면 속성 경계가 글리프 조합을 가른다
— MS 워드 끝 상자와 같은 이유), `LineMetrics`가 `endsParagraph`인 줄에서만 `baseFontSize`에
합친다 — 그래서 결합 문자열의 문단마다, 쪽·단에 걸친 조각은 진짜 마지막 조각에서만 든다.
한글 12.30 실측(2026-09-21, `paragraph-end-char-size` 픽스처 쌍 — 함초롬바탕 본문 + 빈 꼬리
run으로 CR 글자 모양을 준 합성 HWPX의 재저장 줄 캐시·PDF, 우리 재조판 116줄 전부 0.10pt 안):
10pt 본문 + 16pt CR 한 줄 `vertsize` 1600·`baseline` 1360·160% `spacing` 960, 여러 줄은 마지막
줄만(앞 줄 1000·850·600), 16pt 본문 + 10pt CR 1600(최댓값), 10 + 40pt CR 4000·3400·2400, 고정
30 → 30·여백만 5 → 21·최소 12/20 → 16/20, 상대 크기 50%의 CR도 1600(기본 크기), Apple SD도
1600(글꼴 무관), 표 마커 10pt + 30pt 표 + 16pt CR(`noori` 2번째 문단 꼴, 170%) 3000·2550·1120,
8pt 표 + 16pt CR 1600(CR이 상자를 정한다), 20pt 표 + 16pt CR 2000·1700·960(여분 기준은 CR 16),
표 셀 안도 같다. **한 줄 끝(코드 10)으로 나뉜 앞 줄에는 들지 않는다** — 10pt run의 한 줄 끝 +
16pt CR 문단의 첫 줄은 `baseline` 850·`spacing` 600(전진량 16, PDF 베이스라인도 8.5)이고 빈
마지막 줄(앵커)만 1600·1360·960; 한 줄 끝이 16pt run에 있으면 그 글자 자신의 크기로 첫 줄도
1600(`hwp.lineBreak` run의 `baseFontSize`가 이미 그렇다). 그 첫 줄의 캐시 `vertsize`만 1600이고
`textheight`·`baseline`·`spacing`은 10pt 기준이라 배치는 10pt 상자다 — 코퍼스 캐시 14,659문단은
`lineHeight` = `textHeight`이고 이 한 줄 끝 꼴만 갈린다. 빈 문단 앵커(#145)에도 싣는다(앵커는
첫 글자 모양으로 서므로 하이픈(24)만 있는 문단의 CR이 더 크면 CR 쪽이 상자). 상한으로 잘린 문단
(`maxCharacters`)은 문단 끝이 아니라 싣지 않는다. 밑줄 자리(`underlineReference(of:endsParagraph:)`,
#226 — 밑줄은 줄 상자 바닥에 붙는다)·단 구분선 끝(`measuredTrailingSpacing` — 마지막 줄을 조판해 `LineMetrics`로 잰다)도 같은 값을 본다. MS 워드 호환 문서는 이 키 대신 문단 끝
글자의 **글꼴 상자**(`hwp.msWordParagraphEndBox`, #194)를 읽는다. 코퍼스 영향: 헌법주석 각주
3쪽(p319·p434·p893)의 마지막 줄이 0.85pt 내려가 한글 PDF와 0.02pt 안(9pt 본문 + 10pt CR), 나머지
CR이 큰 문단(`noori` 2번째·헌법주석 6각주)은 캐시로 놓여 종전부터 같았다.

**전진량은 그 상자에 표 46 줄 간격 종류를 적용한 값이다** (`HwpLineSpacingRule.advance`):

| 종류 | 값 v | 전진량 (상자 h, 글자 상자 t) |
| --- | --- | --- |
| 비율 | p % | h + t × (p − 100) / 100 |
| 고정 | pt | v — 상자보다 작으면 줄이 겹친다 (한글도 그렇다) |
| 여백만 지정 | pt | h + v |
| 최소 | pt | max(h, v) |

한글 12.30.0 (2026-09-15) 이 저장한 합성 스윕 27문단의 줄 캐시(`vertsize`·`spacing`)와
PDF 벡터 베이스라인이 이 표 그대로다: 10pt 여러 줄 문단이 비율 100/160/300 → 10/16/30,
고정 5/16/30 → 5/16/30, 여백만 0/3/10 → 10/13/20, 최소 5/16/30 → 10/16/30, 비율 80 → 8;
10pt/40pt 혼합 문단(줄별 최대 10/40/10)이 여백만 0 → 10/40/10, 최소 16 → 16/40/16,
**고정 16 → 16/16/16**(40pt 줄의 baseline이 다음 줄 baseline보다 아래 — `spacing` −24), 비율
160 → 16/64/16; 상대크기 250%(실제 25pt) 줄도 상자 10·전진량 10(글리프가 넘친다 — #202의
답); 30pt 글자처럼 취급 표 줄이 비율 160 → **36**(= 30 + 10 × 0.6), 여백만 3 → 33, 최소 16 →
30, 고정 16 → 16. 우리 렌더는 이 문서 55줄 전부 한글 캐시와 0.000pt(한컴 글꼴, 줄바꿈까지
같다)다. **비율의 여분은 글자 상자 기준이다** — 개체가 상자를 정한 줄에서도 `spacing`은 그 줄
글자들의 기본 크기 × (p − 100)/100이다 (실물 캐시: `CCL` 40.87pt 로고 줄 600 = 10 × 0.6,
`noori` 61.34pt 그림 줄 840 = 12 × 0.7 · 627.01pt 표 줄 1052 = 15 × 0.7, `BinData` 199.38pt
그림 줄 600). 고정·최소·여백만 값은 표 43 여백 계열과 같은 **1/2 단위**로 저장된다 (#192 —
대화상자 16pt → 3200; `HwpLineSpacingRule.init(paraShape:)`가 나눈다).

**규칙은 조판 문자열이 나른다** — `HwpAttributedStringKey.lineSpacing`
(`HwpLineSpacingRule.attributeValue`), `HwpParagraphLayout.attachParagraphStyle(to:paraShape:tabStops:)`
가 CT 문단 스타일과 함께 단다 (`HwpTextRunBuilder.attachParagraphStyle`). 문자열을 직접 만드는
호출부(테스트 포함)도 이 함수로 붙여야 측정·렌더가 같은 자리에 줄을 놓는다. 규칙 표식이 없는
문자열(공개 `HwpPaintCommand.drawText` 호출자)은 `HwpLineSpacingRule.fallback`이 CT 스타일을
같은 상자 모델로 읽는다 — `lineHeightMultiple` → 비율, `minimumLineHeight` = `maximumLineHeight`
> 0 → 고정, 하한만 → 최소, `lineSpacingAdjustment` > 0 → 여백만, 없으면 비율 100%. CT 스타일에
남는 줄 높이 지정은 **힌트**다 (`ParagraphMetrics`: 비율 → `lineHeightMultiple`, 고정·최소 →
`minimumLineHeight`, 여백만 → `lineSpacingAdjustment`) — 규칙 표식이 없는 문자열의 폴백에만 쓰이고
(고정과 최소를 가르지 못한다), **상한(`maximumLineHeight`)은 두지 않는다**: CT는 그 높이에 안
들어가는 글자가 있는 줄을 놓지 않아 문단이 통째로 사라졌다 (#202). 서식 복사(`HwpSelectionRTF`)는
힌트가 아니라 **규칙 표식**을 읽어 표준 문단 속성으로 옮긴다 — 비율 → `lineHeightMultiple`, 고정 →
`minimumLineHeight` = `maximumLineHeight`, 최소 → `minimumLineHeight`, 여백만 → `lineSpacing`
(PR 리뷰: 힌트만 옮기던 동안 RTF에서 160%가 기본 줄 간격으로, 고정 5pt가 최소 5pt로 바뀌었다). 종전에는 비율·고정을 문단 최대 글자 크기 × 비율로
min = max 못박고 CT 슬롯을 복원해 상자를 타일했는데 (#178 PR #197의 `placementSlots`·이월
슬롯), 그 길은 글꼴 지표·못박은 높이보다 큰 글자·프레임 첫 슬롯 특례가 전진량에 남았고
(#180·#198) 여백만·최소는 CT 자연 높이로 전진했다.

**문단 사이 간격은 줄이 CT 문단을 끝낼 때만 든다** (`HwpLineAdvance.paragraphGap`) — 마지막
글자가 LF·CR·U+2029이고 `hwp.lineBreak` 표식(한 줄 끝, 코드 10)이 아니면 그 문단의 아래 간격 +
다음 줄 문단의 위 간격(음수는 0). 한 줄 끝은 CT에는 문단 구분자지만 한글에서는 같은 문단의 줄
나눔이라 간격이 없다 (실측: 위/아래 10pt 문단의 한 줄 끝 앞뒤 줄이 16pt 그대로, 진짜 문단
경계는 아래 + 위 = 20). 컨테이너 블록이 문단들을 `\n`으로 이은 문자열
(`HwpCombinedBlockString.combine`)은 문단마다 자기 스타일이 붙어 있으므로 줄 자신의
문단(아래)과 다음 줄의 문단(위)에서 각각 읽는다. 청크 이월은 앞 청크 마지막 줄 상자 상단 +
그 줄 전진량(+ 문단 간격)이 다음 청크 첫 상자 상단이라 예산과 무관하다.

**측정 줄 프레임도 같은 모델이다** — `HwpLineFrame.origin.y`는 줄 상자 상단(문단 첫 줄 기준),
`baseline`은 앵커(0.85 × 상자). 문단 높이 = 위 간격 + 전진량 합(마지막 줄의 줄 간격 몫 포함 —
한글 캐시의 `lineHeight + lineSpacing` 합과 같다) + 아래 간격. 조각(`HwpFragmentLineAdvances`)의
높이는 전진량 합 그대로다 — 원점이 상자 상단이라 종전 CT baseline 원점 모델의 첫 줄 ascent
초과분 보정(#164 `ascentExcess`·`chargedHeight`)이 없다. 글자처럼 취급 개체의 세로 자리
(`HwpObjectAnchorGeometry.inlineAnchorOrigin`)도 이 모델이다 (#195): 개체의 바깥 상자를 **그
높이의 글자 하나**로 보고, 바깥 상자 상단에서 높이 × `HwpLineFrame.objectBaselineRatio` 내려간
자리를 그 줄의 앵커에 맞춘다 — 한글 문서는 글자 상자와 같은 0.85, MS 워드 호환 문서는 1(바깥
상자 바닥이 베이스라인, `LineMetrics.inlineObjectBaselineRatio`). 개체가 상자를 정한 줄(코퍼스의
전부)은 앵커 = 비율 × 개체 높이라 개체 상단 = 상자 상단이고 렌더가 그 줄 글자를 그리는 자리와
같은 기준이다; 상자보다 작은 개체는 베이스라인 위로 0.85 × 높이만 올라간다 (종전의 "바닥을
앵커에"는 한글보다 0.15 × 높이 위였다 — 이슈 #195의 40pt 줄 20pt 그림 −2.99pt). 한글 12.30
실측(2026-09-21, 합성 HWPX → PDF, 0.12pt 안): 함초롬바탕 40pt 줄의 4~50pt 그림 7단·바깥 여백
4종·상대 크기·줄 간격 5종·글꼴·정렬·한 줄의 세 그림·10/20pt 줄·표·사각형·글상자·셀 안·글상자
안·쪽에 걸친 문단 뒤 조각이 전부 0.85, 같은 표본의 MS 워드 호환 문서는 전부 1. 헌법주석 665쪽
(s24/p490)의 인용 표 줄 상자 상단이 한컴 글꼴 모드에서 캐시 그대로 662.41pt다 (수정 전 666.59).
여기서 "개체"는 **바깥 상자**(개체 + 바깥 여백, 표 70 `marginArray`)다 (#193): 줄 예약
(`HwpTextRunBuilder.inlineObjectReservation`)이 폭 + 왼·오른쪽, 높이 + 위·아래 여백을 한
글자로 잡고, 개체 자신은 `HwpObjectAnchorGeometry.inlineObjectOrigin`이 왼쪽·위쪽 여백만큼
들인 자리다 — 페이지 경로(`appendInlineAnchoredTable`·`appendInlineAnchoredBlock`)와 컨테이너
경로(`HwpParagraphObjectCollector.origin`)가 공유한다. 단 폭에 딸린 예약 폭을 다른 단으로
다시 풀 때는 좌우 여백 합(`inlineObjectWidthMargin`)을 다시 더한다. 줄이 자리를 예약하지
않은 앵커(한 축 0 — 예약 생략, delegate ascent 0)는 바깥 상자가 없으니 들이지 않고
(`HwpPaginator.inlineObjectPosition`·`LineAnchor.reservesSpace`), 페이지 경로의 폭 클램프는
개체 원점이 아니라 바깥 상자 원점에서 잰다(줄 시작의 단 폭 그림이 왼쪽 여백만큼 눌리지 않게). 한글 12.30 실측: 30pt 표에
여백 왼 10·오 5·위 7·아래 3pt → 줄 캐시 `vertsize` 40pt, 표가 줄 상단 + 7·앞 글자 끝 + 10pt,
뒤 글자 +15pt. noori 제목 표 `vertsize` 12858 = 12578 + 위·아래 140, 헌법주석 인용 표 세 개는
좌우 56씩이라 나란한 두 표 사이가 1.12pt다(한글 PDF 잉크 간격 87.29 vs 87.33).
**표의 높이는 저작 높이가 아니라 그려지는 높이다** (#214·#218). 표 높이는 셀 내용이 정하는 행의
합이라(#160) 공통 속성(표 69)의 저작 높이와 다를 수 있는데, 한글은 줄 상자·앵커를 그 실제 높이로
잡는다 — 한글 12.30.0(6446) 실측(2026-09-23, 합성 HWPX → PDF·재저장 줄 캐시): 저작 90.24·실제
410.24pt(10pt 셀 문단 32행) 표의 줄이 `vertsize` 41590(= 410.24 + 위·아래 여백 2.83 × 2)·`baseline`
0.85배라 쪽마다 표 하나(13쪽; 종전 우리는 101.90pt 간격으로 겹쳐 3쪽), 10pt 줄의 저작 8·실제 10pt
표는 줄 상단(베이스라인 − 8.5), 공통 높이 30pt가 행 합 12.82pt보다 **큰** 표도 12.82pt(최댓값이
아니다), 한 줄 두 표·40pt 줄·둘째 줄·각주 안 표도 같다. 본문보다 큰 표(769.20pt)는 나누지 않고 새
쪽 머리에 통째로 놓여 쪽 아래로 넘친다(우리 흐름 경로의 진행 보장과 같은 결과). 한글은 저장할 때
공통 높이를 실제 높이로 고쳐 쓰므로(코퍼스의 글자처럼 취급 표 14개가 전부 저작 = 실제) 저장본에서는
드러나지 않고, 합성·다른 도구 문서·저작 뒤 셀 내용이 커진 문서에서만 드러난다. 조판 문자열을 만들 때는
표 레이아웃이 없으므로 **표를 그 자리에 그리는 호출부가 높이를 넘긴다**
(`HwpTextRunBuilder.inlineTableHeights` — 넘긴 표만 저작 높이를 대신하고 폭·바깥 여백은 그대로):
본문은 측정 직전에 문단의 글자처럼 취급 표를 배치와 같은 `layoutTable`로 조판해 블록 높이
(`HwpTableFrame.flowBlockHeight`)를 넘기고(`HwpPaginator.inlineTableHeights(for:)`), 배치가 같은 표를
두 번 조판하지 않게 결과를 문단 단위로 메모한다(`InlineTableFrameMemo` — 열쇠는 문단 경로·서수·단
폭·크기 해석기, 측정 메모와 같은 입력). 각주·미주는 수집기(`HwpParagraphObjectCollector.table`)와 같은
입력으로 외곽 높이를 넘긴다(`HwpTableLayout.inlineTableHeights(in:…)`). 조각이 폭이 다른 단에 놓이면
표 높이도 그 단에서 다시 잡는다(`rescaledInlineTableHeights` — 아래 "비등폭 단" 항목). **표를 실은
줄 캐시가 그 표(+ 위·아래 바깥 여백)보다 낮으면 캐시가 낡았다**(`HwpParagraphLayout.lineCacheIsStale`,
#214 PR 리뷰 — 저장 뒤 셀 내용이 커진 문서): 줄 예약은 그려지는 높이라 CT 줄은 표만큼 커지는데, 캐시
높이로 전진하면 블록은 캐시만큼만 내려가고 표는 실제 높이로 그려져 뒤 문단이 표를 덮는다. 한글도 그런
문서를 열 때 캐시를 버리고 다시 조판한다 — 한글 12.30 실측(2026-09-23): 한글이 저장한 문서의 4행 표
(51.28pt) 셀마다 문단 다섯을 더해 371.28pt로 키운 사본(호스트 줄 캐시 `vertsize` 5694 그대로)에서 한글은
표 줄을 37694로 다시 저장하고 뒤 문단을 320pt 내려 그린다(1단·2단·위 10/아래 5pt 문단 간격·두 단에
걸친 구역 첫 문단 모두 같다). 그래서 본문의 세 캐시 소비처가 같은 술어로 캐시를 버린다: 흐름 배치의
문단 높이(`lineCacheHeightIsUsable` → CT 높이), 비절대 모드 다단 캐시 run 배분(`placeCachedColumnRuns`
→ 줄 단위 배분 — 표 높이는 그 표를 실은 줄의 **단 폭**에서 잰다, `columnRunInlineTableHeights`; 위치를
못 풀면 run 단 폭 가운데 가장 낮은 높이), 절대 캐시의 낡은 캐시 보정(`staleAdjustedHeight` — 블록을
CT **줄 범위**(문단 높이 − 저작 위·아래 간격)로 키우고 뒤 문단을 그 차이만큼 민다; 간격은 캐시 위치에
이미 들어 있어 CT 문단 높이로 밀면 두 간격만큼 더 내려간다 — 같은 실측의 간격 문단에서 한글도 320pt만
밀었다). 밀린 문단이 쪽 아래를 넘으면 쪽을 넘겨 새 쪽 머리에 놓고, 쪽에 걸친(여러 run) 문단은 보정
대상이 아니다 (아래 "stale 캐시 보정" 항목). **신선한 캐시를 버리지 않는 경계가 둘이다** — 판정은 우리
레이아웃을 한글 캐시와 견주므로 그것을 믿을 수 없는 자리에서는 캐시를 따른다: ① 행 병합으로만 덮인 행이
있는 표(`HwpParagraphLayout.rowsHaveOwnCells` 거짓)는 견주지 않는다 — 우리 표 레이아웃이 그 행에
기본 높이를 얹어(`HwpTableLayoutFrames.resolvedRowHeights`) 한글보다 높게 잡으므로(1열 2행 병합 표: 한글
20pt, 우리 22.82pt; 두 행 병합 이름 칸 옆 값 칸 양식 꼴은 차이가 더 크다) 견주면 뒤 문단을 민다. 그 행
높이 결함 자체는 별건이다. ② 흐름 배치는 CT 높이가 캐시보다 클 때만 캐시를 버린다(절대 캐시 보정의
`lineExtent > height`와 같다) — 공통 폭이 0이라 줄이 표를 예약하지 못한 문단은 CT가 더 낮아, 버리면 블록이
줄어 겹침이 커진다. 한글이 저장한 캐시는 표를 담으므로 코퍼스에서는 걸리지
않는다. 가드: `HwpInlineTableStaleLineCacheTests`·`HwpInlineTableStaleLineCachePageTests`·
`HwpInlineTableStaleLineCacheGuardTests`. **표 셀·
글상자·머리말/꼬리말은 넘기지 않는다**: 셀 안 중첩 표는 줄 앵커가 아니라 문단 **아래**에 쌓여
(`HwpTableLayoutFrames.nestedFrames`) 줄 예약과 이미 이중 계산인데 예약을 키우면 빈자리만 커지고,
글상자·머리말 안 표는 그 자리에 그려지지 않는다 — 한글은 셀 안에서도 실제 높이로 줄을 잡고 표를 줄
안에 둔다(같은 실측: 셀 줄 `vertsize` 5128, 바깥 표 7010). 그쪽은 앵커 배치와 함께 고칠 몫이다.

가드: `HwpLineSpacingRuleTests`(규칙 표·1/2 단위·표식 왕복·CT 스타일 폴백),
`HwpLineBoxAdvanceTests`(렌더 기하 — 균일·글꼴 무관·혼합 크기·상대크기·개체·문단 간격·측정 ≡
렌더·청크 예산 불변·한 줄 끝 빈 줄), `HwpParagraphEndCharSizeTests`(문단 끝 글자 크기 — 키
싣기·마지막 줄만·줄 간격 종류·개체 줄·한 줄 끝·이어짐 조각·결합 문자열·`noori` 2번째 문단
68.69/11.20/79.89) + `FixtureParagraphEndCharSizeTests`(`paragraph-end-char-size` 쌍의 줄 캐시를
지운 재조판 ≡ 캐시 배치, `noori` 캐시 없는 첫 쪽의 제목 표 227.00), `HwpOversizedGlyphLineTests`(상자보다 큰 글자·고정값보다
큰 글자에서 줄이 사라지지 않는다 — #202), `HwpBaselineAnchorTests`(앵커·개체 줄),
`HwpLayoutRenderParitySweepTests`(측정 줄 `baseline` = 공유 코어 줄의 앵커),
`FixtureBaselineAnchorTests`(`CCL` 둘째 줄 154.57 = 40.87 + 6.00 아래, 정확),
`FixtureInlineTableFragmentTests`, `HwpParagraphLayoutTests`(고정 3600 → 18pt, 여백만 500 →
2.5pt). 렌더 해시(로컬 기준선)는 이 변경으로 `CCL` 1쪽과 헌법주석 20쪽이 바뀌었다 — 전부
각주 문단의 줄 피치가 CT 정수 분할 드리프트(12.7/10.7pt 혼재)에서 캐시와 같은 11.7pt 균일로
간 것이고 블록 프레임은 그대로다. 1쪽 PrvImage 정합성(MAE)은 두 글꼴 모드 모두 소수 4자리까지
불변.

**남은 격차 (다른 축)**: ① (해결, #206) 문단 끝 글자(CR)의 글자 모양은 조판 문자열에 없지만
한글은 그 크기도 마지막 줄의 글자 상자에 넣는다 (`noori` 2번째 문단: 마커 10pt + CR 16pt 줄의
`spacing`이 1120 = 16 × 0.7인데 종전에는 600) — 위 "문단의 마지막 줄" 항목의 키로 고쳤다. ② (해결, #193) 글상자·표
셀·쪽 번호 안 텍스트가 한글보다 위였던 격차(noori 1쪽 제목 표 −5.35pt·표 셀 −1.3 ~ −2.6pt·
쪽 번호 −31.7pt)는 컨테이너 내용 범위(`HwpContainerContentExtent`)·글자처럼 취급 개체의 바깥
여백·쪽 번호 자리로 고쳤다 — 이제 0.1pt 안이다. ③ (해결, #194) MS Word 호환 문서 (`targetProgram` 2) 는
줄 상자 모델 자체가 다르다 — `track-changes`의 캐시 `vertsize=1692`·`baseline=1266`은 **글꼴 줄 상자**
(`HwpMsWordLineBox`)이고 비율 160%도 그 값에 걸린다. 장식 선의 축 (#187) 과 같은 상자를 세로 배치도
읽는다 (아래 장식 항목의 #194 절). ④ (해결, #195) 상자보다
**작은** 글자처럼 취급 개체의 세로 자리는 바깥 상자를 글자로 보는 위 규칙으로 고쳤다 — 내용이
저작 높이보다 키운 표(한글은 실제 높이의 0.85)는 #214에서 본문·각주를 고쳤고(위 "표의 높이" 항목,
표 셀·글상자·머리말/꼬리말 안은 남았다), **개체를 실은 마커 run의 글자 모양이 본문보다 클 때의 줄
상자**도 해결했다 (#217 — 한글은 줄 공간을 예약한 개체 마커의 크기를 `vertsize`에 넣지 않고 비율
여분 기준에만 넣고, 높이 0 마커(책갈피)의 크기는 `vertsize`에도 넣는다; 위 "마커 run도 자기 글자
모양을 싣는다" 문단). ⑤ 상자보다 큰 글자의 잉크가 블록 프레임 위로 나가는데 최상위 텍스트 블록의 히트 자격에는
세로 여유가 없다 (#196) — 한글도 그 자리에 그리므로 잉크가 아니라 자격을 넓혀야 한다.
⑥ (해결, #207) 1단 본문 문단도 쪽 끝에서 **들어가는 줄까지 남기고** 나머지를 다음 쪽에 잇는다 —
아래 "쪽 끝 줄 단위 분할" 절. (해결, #222) 쪽 끝 적합 판정도 전진량이 아니라 줄 **상자**
하단까지다 — 같은 절. 남은 격차: 첫 줄과 그 각주가 함께 안 들어가면 한글은
줄을 남기고 각주만 이월하지만 우리는 문단을 통째로 옮긴다 (한글 12.30 실측 MB·ME, 미등록).
빈 쪽에서도 같다 — 줄의 각주가 그 줄과 함께 안 들어가면 한글은 줄을 모두 남기고 각주를 본문 아래
남은 자리까지만 싣고 나머지를 다음 쪽에 잇지만(2026-09-24 실측, 20pt·160% 20줄 + 마지막 줄 두 줄
각주 → 20줄 + 각주 첫 줄), 우리는 그 줄을 각주와 함께 다음 쪽으로 넘기고, 진입 분할 게이트를
못 지나는 문단은 문단 높이가 단에 들어가면 통째로 놓아 각주가 본문을 덮는다(#222 이전과 같다);
쪽마다 각주 번호를 새로 시작하는 구역(표 134 numberingMode 2)의 각주 문단은 뒤 조각 참조
번호를 다시 매기는 기계가 흐름 경로에 없어 나누지 않는다.

**페이지 지오메트리** (`HwpPageGeometry`): 본문 프레임은 머리말/꼬리말
영역(표 137)을 예약한다 — 본문 상단 = 위 여백 + 머리말 여백, 하단 =
페이지 − 아래 여백 − 꼬리말 여백 (PrvImage·헌법주석 캐시 실측). `HwpPage.margins`
는 이 본문 콘텐츠 인셋이다 (용지 여백 아님). 용지 방향(표 13 bit 0)은 여백·단
계산 **전에** `orientedPageSize`가 반영하되, 넓게 선언 + 저장 치수가 세로일
때만 축을 바꾼다 — 저장본이 이미 회전을 반영했는지와 무관하게 같은 결과를
내는 멱등 정규화다 (가로 픽스처가 아직 없어 무조건 교환은 이중 회전 위험).
구역 정의(표 130)의 머리말/꼬리말/쪽 번호 감추기는 **구역 첫 쪽에서만** 표 145
마스크와 합쳐 소비된다.

**stale 캐시 보정**: 캐시 줄 높이 (h)보다 큰 글자 크기가 선언된 문단(`cacheIsStale`)과
글자처럼 취급 표를 실은 줄이 그 표보다 낮은 문단(`HwpParagraphLayout.lineCacheIsStale`, #214 PR
리뷰 — 위 "표의 높이는 저작 높이가 아니라" 항목)은 캐시가 저장 당시와 안 맞는 것 — 한글.app도 열 때
재조판한다 (CharShape 실측: 상대크기 170 줄, 표 쪽은 #214 PR 리뷰 실측). 절대 캐시 모드에서 그
문단만 CT **줄 범위**(CT 문단 높이 − 저작 위·아래 간격 — 두 간격은 캐시 위치에 이미 들어 있다)로
넓히고 이후 문단을 페이지-로컬 오프셋으로 민다 (`staleLineExtent`). 두 판정 모두 신선한 캐시(h ≥
글자 크기이고 표를 담는 줄)에서는 발동하지 않는다 — 헌법주석 페이지 절단 유지. 여기서 글자 크기는
줄 공간을 예약한 개체 마커의 글자 모양을 빼고 문단 끝 글자(CR)의 기본 크기를 더한 값이다 (#217 —
한글은 마커 크기를 줄 상자에 넣지 않아 신선한 캐시의 h가 그보다 작고, CR 크기는 마지막 줄 상자에
넣는다(#206). 마커만 빼고 CR을 안 보면 40pt 마커의 8pt 그림 + 40pt CR 문단의 10pt 캐시를 신선하다고
믿어, 그려지는 40pt 줄이 뒤 문단을 덮었다 — PR 리뷰). 캐시의 쪽 절단점은
보정 **전** 자리로 정해졌으므로, 보정으로 밀린 문단의 첫 run 줄 상자가 본문 아래를 넘으면 쪽을
넘기고 그 문단을 새 쪽 머리에 놓는다(`staleShiftOverflows` → `pendingRebaseLocation`: 새 쪽의 보정을
그 문단의 캐시 위치만큼 당긴다 — 캐시 위치는 옛 쪽 기준이다). 같은 쪽의 뒤 캐시 문단은 캐시 간격을
그대로 잇고, 캐시의 다음 쪽 절단점에서 보정이 풀린다 — 그래서 한글이 두 쪽을 합쳐 다시 흘리는 곳에서
우리는 쪽이 하나 늘 수 있지만 글이 종이 밖으로 사라지지는 않는다. 한글 12.30 실측(2026-09-23): 앞
표가 563.28pt로 커진 문서의 뒤 표 문단은 2쪽 머리에, 제 표가 627.28pt로 커져 남은 자리에 안 들어가는
문단은 2쪽 머리에 통째로 놓이고 그 뒤 문단은 3쪽 머리다 — 둘 다 한글 PDF와 0.1pt 안. 여러 run으로
나뉜 문단(쪽에 걸친 문단)은 보정 대상이 아니다 — 조각마다 CT 높이를 다시 배분할 수 없어 그 문단의
커진 표는 뒤 줄을 덮는 종전 동작이다.

**절대 캐시 모드** (`detectAbsoluteCacheMode`: 첫 loc > 0인 캐시 문단이 다수):
1단 문단을 캐시가 준 y에 그대로 배치하고, 세그먼트 loc이 줄어드는 지점
(`cacheRuns`)을 한글의 페이지 절단점으로 사용한다. **같은 loc도 절단점일 수 있다** (#214,
`HwpAbsoluteCachePlacer.isPageBreak`): 앞 세그먼트가 자리를 차지했는데(전진량 lineHeight +
lineSpacing > 0) 같은 위치에서 **새 줄**(표 62 bit 17)이 시작하면 새 쪽이다 — 쪽을 채우는 글자처럼
취급 표를 품은 문단이 잇달면 한글은 문단마다 쪽 머리(0)에 저장하는데, loc만 보면 0 → 0이 절단점으로
안 보여 `inline-table-actual-height`의 32행 표 셋이 한 쪽에 겹쳤다. 예외가 둘이다: 한 줄이 여러
세그먼트로 나뉜 줄(어울림 개체 양옆 — 이어지는 세그먼트는 bit 17이 꺼짐, 각주 줄 캐시
`HwpFootnoteCacheLines.lines`와 같은 규칙)과, 쪽 중간에 새로 열린 단 밴드의 첫 캐시 문단이다. 한글은
밴드마다 loc을 밴드 상단부터 다시 센다(`Column` 쌍의 밴드 첫 문단이 모두 0) — 그래서
`openColumnBand`가 앞 밴드의 loc·전진량 기록(과 낡은 캐시 보정 — 새 밴드 상단이 이미 담았다)을
지우고, 그 밴드의 캐시 문단은 쪽이 넘어갈 때까지 위치에 더해 **자리**로도 쪽 넘김을 판정한다
(`bandStartOverflows`: 첫 run — 한글이 한 쪽에 놓은 줄들 — 의 줄 상자가 캐시 자리에서 본문(각주 예약
제외) 아래를 넘으면 새 쪽). 종전에는 앞 밴드 마지막 줄 loc(> 0)과 견줘 `0 < 19200`으로 쪽을 넘겨,
1단 → 다단 → 1단 밴드가 한 쪽에 있는 한글 저장본(한글 1쪽)이 2쪽이 됐고, 기록을 지우기만 하면 쪽을
채운 문단 뒤의 단 정의 문단(쪽 머리 0)이 같은 쪽에 겹친다(한글 4쪽 → 3쪽) — 두 사례 모두 #214 2차
리뷰가 한글 12.30 저장본으로 확인했다. 첫 줄만 보거나 밴드 첫 문단에서 판정을 끄면, 첫 줄은
들어가도 한글이 문단 보호·외톨이줄 보호로 통째로 옮긴 여러 줄 문단(#207)과 그 뒤 문단들이 위치가
늘기만 해서 본문 아래로 넘친다 (3차 리뷰). 절대 캐시 모드 문서의 문단 사이·문단 안 전이 전수(헌법주석 캐시 문단 11,056개
포함)에서 같은 loc 규칙이 판정을 바꾸는 곳은 그 픽스처의 두 곳뿐이다 (절대 캐시 모드가 아닌 문서의
다단 캐시 run은 스캔하지 않았다 — `section-marks`의 0 → 0은 쪽 나누기 문단이라 무관). 여러 run에 걸친 문단은
run마다 페이지를 확정하고 CT 라인을 비례 배분해 이어 그린다. 마지막 줄의
'줄 간격' 몫이 본문 하단을 넘으면 블록 높이에서 잘라 꼬리말 밴드와 겹치지
않게 한다 (ink는 한글도 경계 안 — noori 실측). 이 모드로 헌법주석 본문
페이지 경계가 한/글 (인쇄본 캐시)과 일치하고, 전체 페이지 수도 1,030으로
한글.app 실측과 같다 (표 셀 각주의 행 페이지 귀속 — 아래 각주 항목).
빈 페이지에도 안 들어가는 흐름 문단은 1단에서도 라인 단위로 분할되고, 캐시
높이가 페이지를 넘는 1줄 (개체 앵커 지배) 문단은 CT 측정 높이로 폴백한다.

**캐시 높이 우선**: 각주 스택 (`HwpFootnoteLayout.measure`/예약)과 표 셀
문단 (`HwpTableLayout.placedCell`)의 높이는 유효한 라인 캐시가 있으면
`HwpParagraphLayout.cachedParagraphHeight` (한글이 계산한 줄 전진량 합)를
CT 측정보다 우선한다 — 폰트 대체로 줄 수가 부풀어 배치가 밀리는 것을 막는다.
같은 각주 컨트롤의 이어지는 문단은 간격 없이 붙는다 (캐시 loc 연속 실측).
셀 문단 전부가 캐시로 측정된 셀은 저작된 셀 높이 (표 80)를 신뢰하되,
**문단 기준으로 떠 있는 개체 높이를 하한으로 얹는다** — 그 개체는 줄 상자에
없어 캐시에도 저작 높이에도 잡히지 않는다 (#91, 아래 "한계·미지원" 참조).
저작 높이가 **캐시 줄 상자를 쌓은 높이 + 위아래 안쪽 여백**(`PlacedCell.cachedCellHeight`,
`HwpTableLayout.cachedLineBoxHeight` — 셀 문단의 측정 높이(캐시 전진량 + 문단 위/아래
간격)를 배치와 같은 순서로 쌓고 마지막 줄의 줄 간격과 마지막 문단의 아래 간격을 뺀 값,
즉 배치가 그리는 마지막 줄 상자의 아래)보다 작으면 그 값으로 올린다 (#160·#193). 한컴오피스 한글 12.30 macOS는
`표 만들기`로 만든 셀의 높이를 내용과 무관하게 **여백 합 282 HWPUNIT**로 저장하므로
(`numbering-sequence` 쌍과 2026-09-07 실측 2×2 표 HWP·HWPX 저장본의 4셀 전부 —
`Sources/CoreHwp/AGENTS.md` 표 80 항목) 그대로 믿으면 행이 2.82pt로 접혀 셀 글자가
다음 문단과 겹친다. 경계는 줄 **간격을 뺀** 줄 상자다 — 줄 간격까지 든
`cachedParagraphHeight`를 경계로 삼으면 저작 높이가 살짝 아래인 정상 셀(헌법주석
25·noori 8)까지 부푼다. 캐시 위치가 아니라 측정 높이를 쌓는 이유는 배치와 같은
산술이어야 하한이 그려진 글자를 실제로 담기 때문이다(첫 문단의 문단 위 간격, 누적이
깨진 캐시) — 실물 셀 문단의 `lineLocation`은 셀 안에서 **문단을 넘어 누적**되고
(헌법주석 s22/p201 5문단 셀 0·1300·…·10400, noori 0·2700·6000·9000, 새 표 2문단 셀
0·1600) 그 범위가 이 합과 같다. 중첩 표는 하한에 세지 않는다. 한글.app 실측(155%
줌, 창 캡처 4.137px/pt): numbering-sequence 3쪽 행 12.81pt(우리 12.82), 새 표 1행 4줄
60.67pt·2행 2문단 29.01pt(우리 60.82·28.82 — 표 공통 속성 height 8964 = 6082 + 2882가
그 합이다). 헌법주석 s24/p490의 글자처럼 취급 표 3개(저작 1000 < 2줄 1108, 표 공통
속성 1108)가 10 → 11.08pt로 바뀌지만 1,030쪽 핀·블록 스냅샷·noori 골든은 그대로다
(레코딩 머신의 렌더 해시 기준선은 origin/main 대비 헌법주석 p666·numbering-sequence
p2 두 쪽만 갈려 재기록했다).

**컨테이너 내용 범위** (#193, `HwpContainerContentExtent`): 표 셀·글상자의 내용은 첫
문단의 위 간격부터 마지막 줄 **상자** 아래까지다 — 마지막 줄의 줄 간격 여분과 마지막
문단의 아래 간격은 범위 밖이다. 세로 정렬(표 89 가운데·아래)의 여유와 내용이 정하는 행
높이(위 캐시 하한과 CT 측정 셀의 `contentHeight`)가 이 범위를 쓴다. 측정
(`HwpParagraphMeasurer.Result.trailingGap`)이 문단 높이 가운데 마지막 줄 상자 아래 몫을
내고(캐시면 `spacedBottom − bottom` + 아래 간격, CT면 프레임 높이 − 위 간격 − 마지막 줄 상자
바닥 — 전진량이 상자보다 작은 비율 100% 미만·작은 고정값이면 음수라 상자 바닥까지 늘어난다),
배치(`laidOutContents`)가 마지막 문단 rect 바닥에서 그만큼 뺀 자리를 내용 끝으로
삼는다(중첩 표가 뒤에 붙으면 그 표 바닥). 글상자는 CT 측정만 쓰며, 문단 위 간격만큼 rect
상단을 내린다(셀과 같은 규약). 한글 12.30 합성 실측(40pt 셀·글상자, 10pt 한 줄): 가운데
정렬 상자 상단이 안쪽 위 + (안쪽 높이 − 10)/2 — 줄 간격 160·300·100%·고정 20pt·아래 간격
10pt 모두 같고, 아래 정렬은 상자 바닥이 안쪽 아래, 위 간격 10pt는 범위에 든다. **기준은
마지막 줄 하나다** — 고정 줄 간격이 앞 줄 상자보다 작아 줄이 겹치면 앞 줄이 더 아래까지
내려가는데, 한글은 그 줄을 컨테이너 밖으로 흘려 보낸다 (2026-09-20 실측: 30pt + 10pt 두 줄·
고정 16pt 셀에서 아래 정렬 30pt 줄이 셀 아래로 4pt 넘고, 저작 282 행이 26 + 2.82 = 28.80pt).
그래서 캐시 경로의 `CachedLineExtent.bottom`도 최댓값이 아니라 **마지막 세그먼트**의 줄 상자
아래다 — 최댓값이면 같은 문서에서 4pt 어긋난다. 행: 저작
282 셀에 아래 간격 10pt 문단 → 12.82pt, 두 문단이 각자 아래 간격 10pt면 38.82pt(첫 문단 몫만).
종전에는 문단 rect 바닥을 내용 끝으로 써서 가운데 정렬이 (여분 + 아래 간격)/2만큼 위였다.
행 분할(`HwpTableSplitter`)은 이 범위를 쓰지 않는다 — 절단선은 줄 **전진량** 경계에 맞추고
셀 문단 rect도 전진량 합이라, 전진량이 상자보다 작은 문단(비율 100% 미만·작은 고정값)은 어느
줄 경계에서 자르든 바로 위 줄 상자가 (상자 − 전진량)만큼 절단선 아래로 내려간다. 절단선이
마지막 줄 상자 안에 들어 그 줄이 통째로 위 조각에 남는 것도 같은 크기의 잔여다 (PR 리뷰 —
마지막 문단 rect를 상자 아래까지 늘려 그 줄을 넘기면 바로 앞 줄이 같은 몫만큼 넘치고 쪽
채움만 준다). 상자를 기준으로 자르는 모델(조각마다 마지막 줄 상자까지 예약)은 한글.app 실측
뒤에 — 미착수 격차.

**셀 안 개체**: 셀 문단의 그림·도형·글상자 컨트롤은 셀 콘텐츠 (표-로컬 rect)로
배치되고 페이지 흐름을 소비하지 않는다 (한글.app 실측: noori 3쪽 — 흐름
방출이면 큰 그림이 페이지를 밀어낸다). row 분할 시 함께 이동.

다단은 "단 밴드" 모델이다: 단 정의 (`cold`)가 나오면 진행 중 밴드를 닫고
마지막 줄의 줄 간격만큼 띄운 뒤 (`bandTrailingLineSpacing` — Column PrvImage
실측) 그 아래에서 `HwpPageGeometry.columnFrames`로 새 밴드를 연다.
밴드를 닫을 자리가 (trailing gap을 더한 실제 시작점 기준) 한 줄도 안 남으면
새 페이지에서 연다 — gap을 빼고 판정하면 퇴화 밴드가 열려 본문이 하단
여백/각주 영역을 침범한다.

**문단 위 간격(beforeGap) 회계**: 조각들은 독립 CT 프레임이라 gap이 렌더되지
않으므로 첫 조각 앞에서 커서로 소비한다. 단을 넘길 때 규칙 세 가지 —
(1) 통째 이동이면 새 단 top에 gap을 **재적용**하고 `paragraphAnchorTop`도 함께
내린다 (`.paragraph` 기준 개체가 stale anchor로 뜨는 것 방지), (2) 이동 전
`markBandUsage`가 렌더되지 않을 gap을 밴드 하단으로 기록하지 않게 **차감**한다,
(3) 빈 단인지 판정은 gap을 더하기 **전** 커서로 한다 — gap 때문에 "점유된" 것으로
보이면 초과 문단이 빈 단을 건너뛴다. 단 이동이 페이지를 넘기면 각주 예약이
바뀌므로 usable 높이는 이동 후 다시 계산한다.

**쪽 끝 줄 단위 분할** (#207): 1단 흐름 배치(`placeFlowParagraph`)는 문단 전체가 남은
자리에 안 들어가면 첫 조각의 줄 수를 `entryFragmentLineCount`로 재어 하나라도 남으면
`appendParagraphAcrossColumns`로 그 줄들을 현재 쪽에 두고 나머지를 다음 쪽에 잇고, 한 줄도
못 남기면 종전대로 쪽을 확정하고 다음 쪽에서 다시 처리한다(`return false` — 재처리가 각주
참조 번호·자동 쪽 번호·진단 쪽을 새 쪽 기준으로 다시 잡으므로 이 경로는 남긴다). 진입 판정과
조각 루프의 첫 반복은 **같은 함수·입력**(`HwpFragmentRemainder.fit(in:policy:columnIsEmpty:
extra:)`)이라 갈리지 않는다. 한글 12.30 실측(2026-09-21, 합성 HWPX → 한글 재저장 줄 캐시,
`probes/207`)의 규칙 — 보호 없음: 들어가는 줄을 그대로 남긴다(74줄 문단도 첫 줄만 남는
자리면 첫 줄을 남긴다); **외톨이줄 보호**(표 44 bit 16, `HwpParagraphSplitPolicy`): 경계 양쪽
최소 두 줄, 남길 줄 = min(k, n − 2)이고 2 미만이면 통째(5줄 k=2 → 2+3, k=3·4 → 3+2, 4줄 k=3
→ 2+2, 3줄·2줄은 통째, 74줄 k=1도 통째 뒤 새 쪽에서 41+33); **문단 보호**(bit 18): 부분 채운
쪽에서는 통째, 빈 쪽보다 길면 새 쪽에서 나뉜다; 문단 위 간격은 첫 줄과 함께 판정하고
(12 + 16 ≤ 33.62 → 첫 줄이 723.2 + 12) 통째로 옮기면 새 쪽 머리에도 든다(99.2 + 12 = 111.2);
저장본 줄 캐시 높이를 따르는 문단은 CT 줄 수 == 캐시 줄 수일 때만 나눈다(다르면 마지막 줄의
전진량이 캐시 잔여 1pt 하한이라 판정이 관대하다). **각주는 참조 줄의 쪽에 실리고 그 줄의 적합
판정에 든다**(`HwpFlowFragmentFootnotes` — 절대 캐시 run 귀속 #95의 흐름판): 줄마다 "그
줄까지 그려진 마지막 컨트롤 서수 + 1"을 두고 커서부터 그 값까지가 조각 범위이며, 예약은
`anticipatedFootnoteHeight(ordinals:collectsNested:)`로 같은 술어(비최종 조각 = 범위 안 직접
각주, 최종 조각 = 범위 밖 컨테이너의 중첩 각주까지)로 잰다 — 남은 49.62에 4줄 문단의 첫 줄 뒤
각주 24.17이 들어가면 1줄 + 각주만 남는다(한글 MA). 마커 ↔ 컨트롤이 어긋난 문단과 쪽별 번호
모드 2는 문맥 nil → 문단 전체 예약 + 문단 단위 수집 + 각주 문단은 통째 이동(종전).

**쪽 끝 적합은 줄 상자까지** (#222): 줄을 쪽·단에 남길지는 그 줄의 **상자 하단**(앞 줄들의
전진량 합 + `HwpFragmentLineAdvances.fitHeight` — 줄 상자 높이)이 남은 자리에 들어가는지로
판정하고, 줄 간격 여분과 문단 아래 간격은 쪽·단 아래로 넘쳐도 된다. 조각의 각주 예약은 그 줄
상자가 아니라 **지금까지 놓은 줄 상자 하단의 최댓값**에 더한다(PR 리뷰 — 고정 줄 간격이 앞 줄
상자보다 작으면 앞 줄이 더 아래로 내려가 뒤 줄의 각주 영역과 겹친다; 각주가 없으면 결과가 같다). 방출 높이(블록 높이·커서
전진)는 그대로 전진량 합이라 판정과 방출이 갈린다 — `fit`의 조건만 상자고 반환 높이는 전진량이다.
한글 12.30 실측(2026-09-21·24, `probes/206` `so206-pagefit`·`probes/222` `so222`·`so222e`·
`so222c`·`so222d`, 줄 캐시 없는 합성 HWPX를 한글이 다시 저장한 `linesegarray`와 PDF — 1단 사례
전부와 2단 `CX`·`CZ`의 대상 줄·`DA` 구분선이 우리 재조판과 일치한다; 2단 문서의 나머지 차이는 이
규칙과 무관한 기존 격차다: 쪽 나누기로 닫히는 밴드를 우리만 균형 재배치하고(`CZA`), 단 나누기(문단
헤더 `columnType` bit 3)를 조판이 읽지 않는다(`DB`·`DC`)): 남은 17.62에 16pt·160% 한 줄(상자 16, 전진량 25.6)은 남고 18pt는 넘어간다;
**상자 하단이 본문 하단과 같으면 넘긴다**(17.62pt 줄 → 넘김, 17.61pt → 남김; 줄 간격 100%로
전진량까지 같아도, 고정 줄 간격 줄·세 줄 문단의 마지막 줄도 같다) — 그래서 판정은 엄격 부등호
(`HwpPageEndFit.fits`, 부동소수 오차는 HWPUNIT의 절반 0.005pt로 흡수); **고정 줄 간격이 상자보다
작은 줄도 상자**다(상자 10·전진량 8인 줄을 남은 9에서 넘긴다 — `min(전진량, 상자)`로 잡으면
틀린다); 문단 아래 간격 20pt도 판정에 안 든다; 문단 보호 세 줄은 상자가 다 들어가면 남고, 외톨이줄
보호도 상자로 센 줄 수에 걸린다(16pt 5줄, 남은 49.62 → 2 + 3); 2단의 단 끝도 같다; 각주가 있는
쪽은 각주 영역 상단(구분선 위 여백까지)이 본문 하단이다. 넘친 여분은 이월하지 않는다 — 쪽·단을
넘기면 커서가 0으로 돌아가 다음 문단이 새 쪽 상단에서 시작한다(한글도 다음 쪽 첫 줄이 본문
상단). 판정 지점은 넷이다 — 1단 문단 전체(`placeFlowParagraph`, `paragraphFitHeight`; **빈 쪽에서도**
각주 예약을 뺀 본문 높이로 판정해, 안 들어가면 조각 루프로 보낸다 — 단 전체 높이와만 견주면 문단
자신의 각주가 마지막 줄을 덮는다, PR 리뷰. 진입 분할 게이트 `canSplitAtEntry`를 못 지나는 문단은
상자가 각주 위에 안 들어가도 기준(#222 이전)이 나누던 자리, 곧 문단 높이가 단보다 클 때만 나눈다 —
조각별 각주 귀속이 없어 더 넓게 나누면 각주가 마지막 조각 쪽으로 가고 문단 전체 예약이 쪽마다
빠진다, PR 리뷰. 상자가 단 자체를 넘으면 게이트와 무관하게 나눈다), 조각 루프·
진입 줄 수(`HwpFragmentRemainder.fit`), 한 줄 문단(`placeSingleLineParagraph`,
`remainingFitHeight`), 통째로 옮긴 새 단 머리의 위 간격 재적용(`firstLineFitHeight`). 상자는
**높이와 같은 출처**다: 저장본 줄 캐시 높이를 쓴 문단은 **마지막 줄**을 캐시의 줄 상자 바닥
(`cachedLineBoxExtent` — `vertsize`, 줄 간격·문단 간격 제외)으로 재고 앞 줄들은 CT 상자로 잰다 —
문단 전체 판정(`paragraphFitHeight`)과 조각 루프(`HwpFragmentFitSource.cachedLastLineBoxBottom`)가
같다. 마지막 줄 전진량이 캐시 잔여라 CT 상자와 출처가 갈리기 때문이고, 앞 줄을 CT로 재는 것은
렌더러가 캐시 높이 블록 안에서도 줄을 **CT 전진량으로 그리기** 때문이다 — CT 줄 상자가 캐시보다
큰 문단(MS 워드 호환 문서의 글꼴 대체, 글자보다 낮은 낡은 캐시)을 캐시 바닥만으로 통째로 두면 뒤
줄이 본문 아래·쪽 밖에 그려진다(PR 리뷰의 "캐시 바닥만 쓰라"는 제안을 이 이유로 받지 않았다). CT 줄
수가 캐시와 다를 때만 캐시 상자 바닥으로 문단 전체를 잰다(#222 리뷰). 빈 문단은 페이지네이터의 `layout`이 줄 프레임을 비우므로 앵커 줄을 한 번 더
조판해 상자를 얻는다(`emptyParagraphLines`). 원점이 비단조인 문단(평균 폴백)과 상자 0인 줄은
전진량으로 잰다. 블록이 본문 아래로 넘친 몫은 `trailingSpacesBelowLineBox`에 기록해(절대 캐시
run 블록 #165와 같은 표) 각주 이어짐의 본문 하한(`footnoteBodyBottom`)과 단 구분선 끝이 상자
바닥에서 잰다. 고정 줄 간격이 상자보다 작아 상자가 블록 아래로 나가면 그 몫은 **음수**다 — 쓰는 쪽이
상자 바닥까지 잰다(PR 리뷰 — 한글 12.30 실측 `so222n`: 12pt·고정 8pt 줄로 끝나는 균형 배분 밴드의
구분선은 전진량 끝이 아니라 상자 바닥 44에서 끝난다; 변경 막대도 그 상자까지 긋고(미실측 — 그려진
글줄 옆에 막대를 두는 규약), 측정 규칙 `measuredTrailingSpacing`도 같이 음수를 낸다). 줄 캐시로 높이를
잡는 블록(절대 캐시 run·단별 캐시 run·캐시 높이 흐름 문단)은 음수 줄 간격을 0으로 잡아
(`HwpAbsoluteCachePlacer.lineAdvance`) 블록이 이미 상자 바닥까지라 몫이 0 이상이다 — 단별 캐시 run
블록은 그래서 음수 간격에도 0 표식을 단다(없으면 음수 측정 규칙이 구분선을 상자 아래로 더 내린다). 균형 재배치가 새로 만든 조각은 원래 블록의 끝을 담았으면 그 기록을 물려받고, 다른
단 폭으로 다시 잰 조각은 다시 잰 줄로 잰다(`RebalancePlan.newBlockLineBoxGaps`, PR 리뷰 — 한글
12.30 실측 `so222r`: 쪽 중간의 단 정의로 닫혀 3 + 3으로 배분된 2단 밴드도 구분선이 마지막 문단의
아래 간격 20pt와 무관하게 줄 상자 바닥에서 끝난다; 기록이 없으면 측정 규칙이 줄 간격만 빼 그 간격만큼
길었다). 변경 추적 막대도 넘친 몫에서 멈춘다 — 본문 하단(각주가 있는 쪽은 각주 영역 상단,
`PendingPlacement.paintedTop` — 구분선 획이 위 여백보다 굵으면 그 획 상단으로 예약 경계와 같다: 쪽 확정이
각주 자리를 막대보다 먼저 잡고 블록은 종전 순서로 붙인다)에서
끊되, 기록된 줄 상자는 자르지 않는다(PR 리뷰 — 각주를 덮는 남은 격차의 문단도 그 줄에 막대가 선다).
같은 실측에서 줄 캐시 없는 각주의 스택도 마지막 줄 상자까지로 바로잡았다
(아래 각주 ③ — 종전에는 CT 각주의 줄 간격 여분 6pt가 영역에 들어 본문이 그만큼 먼저 넘어갔다).

밴드가 비어 있고 라인 캐시가 단별 run (loc 리셋 = 단 경계)을 주면
`placeCachedColumnRuns`가 한글의 단별 텍스트 배분을 그대로 재현한다 —
비등폭 단은 라인 수가 아니라 textStartingIndex 글자 위치 비례 (CT 라인
스냅)로 나뉜다. 비례 환산은 조판 문자열 앞에 전치된 생성 라벨(#154,
`HwpTextRunBuilder.numberingLabelLength`)을 뺀 본문 길이에만 걸고 접두를
더한다 — 라벨은 WCHAR 스트림에 없어 전체 길이로 환산하면 경계가 앞으로 당겨진다. 캐시가 없으면 라인 단위로 단을 채우고, 본문 텍스트가 첫
단에만 있으면 밴드를 닫을 때 라인 단위로 균형 재배치한다. 단이 차면
다음 단, 마지막 단이 차면 새 페이지 (`advanceColumn`).

## 블록 모델 gotchas

- `AnyHwpBlock.attributedString` — CT 페이로드. **immutable copy 필수** (`NSAttributedString(attributedString:)`)
- `AnyHwpBlock.payload` — 종류별 상세 결과: `.table(HwpTableFrame)` / `.textbox` / `.footnote` / `.shape(HwpShapeGeometry)` / `.image(HwpImageBlockInfo)`. payload 내부 좌표는 **블록-로컬** (footnote 의 separator 만 페이지 좌표). 개체를 담는 컨테이너 payload는 셋이고 필드가 대칭이다 — `HwpTableCellFrame`(images/shapes/textboxes/nestedTables), `HwpTextboxFrame`(images/shapes), `HwpFootnoteBlock`(images/shapes/textboxes/nestedTables, #94)
- `AnyHwpBlock.source` — `HwpBlockSource(controlInstanceId/paragraphId)`: 편집 기능이 렌더 결과에서 CoreHwp 모델로 돌아가는 참조
- `AnyHwpBlock.hyperlinkURL` — block-level. `HwpPaginator.hyperlinkURL(in:)` 이 top-level 및 nested paragraph 양쪽에서 추출. **각주도 이 계약을 지킨다** (R59): 층 인식 조회 (R42 #1) 가 **먼저** 이기고, 그것이 실패했을 때만 블록 URL로 폴백한다. 방출은 컨테이너 링크가 하나도 없으면 이 URL을 frame 전체로 내므로 히트에서 폴백을 빼면 밑줄만 그려지고 탭이 안 먹는다 — 반대로 폴백을 앞에 두면 각주 문단 자신의 링크가 블록 URL에 가려진다. **폴백에는 게이트가 있다** (R61): 방출은 안쪽 링크를 하나라도 내면 프레임 전체 블록 링크를 **내지 않으므로** (`appendHyperlinkCommands`의 `!emitted`), 히트도 안쪽 링크가 존재하면 폴백하지 않는다 — 안 그러면 paint list에 없는 URL이 열린다. 판정은 `hasHyperlink` (문단 속성·개체 `wrapperURL` 재귀) 로 **CT 조판 없이** 한다 (R55의 탭 지연 재발 방지); 방출보다 넓게 보고할 수는 있어도 좁게는 못 하므로 어긋나면 양쪽이 함께 침묵한다. **이 계약은 각주 전용이 아니다** (R62): `!emitted`는 payload 종류를 가리지 않으므로 표·글상자 블록도 안쪽 링크가 있으면 블록 링크를 내지 않는다 — 히트만 `block.hyperlinkURL`을 먼저 보면 셀 링크가 블록 URL에 뭉개지고(순서), 링크 없는 자리에서 방출된 적 없는 URL이 열린다(게이트). `blockLevelURL(for:at:)` 하나가 payload 셋의 `hasHyperlink`를 묶어 순서와 게이트를 함께 소유한다. **게이트는 영역이기도 하다** (R63): 방출은 이 폴백을 `block.frame`으로만 내는데 컨테이너 자격은 넘쳐 그린 자손까지 넓으므로(R62), 그 띠에서 폴백하면 방출된 적 없는 URL이 열린다 — 자격을 넓히면서 폴백 영역을 같이 좁히지 않아 난 회귀다. `.text`의 slight-overflow 띠는 반대로 폴백을 **유지**한다: 거기 넘친 것은 다른 개체가 아니라 블록 **자신의 글자**라 그 링크가 열려야 한다 (#4)
- 하이퍼링크 방출은 **스팬 우선**이다: `%hlk` 필드 스팬이 있으면 스팬의 링크 rect(가로 run 진행 폭 × 세로 줄 클릭 띠 — "링크 클릭 띠 (#233)" 절)로만 방출하고, 스팬이 없는 컨테이너(표/글상자/각주) 문단만 문단 rect 폴백으로 담는다. 모델의 `hyperlinkURL`은 스팬 유무와 무관하게 채워지므로 폴백 측에서 `HwpDrawnTextLayout.hyperlinkRegions`로 게이트해야 앞뒤 평문이 링크로 표시되지 않는다 (hit tester의 `spanAwareHyperlinkURL`과 같은 규약). 컨테이너 **안쪽** 컨테이너까지 내려간다 — 각주 안 글상자·표 문단도 대상이라 방출은 `HwpPaintListBuilder.footnoteParagraphGroups` + `emitTable`이, 히트는 `HwpHitTester`의 `.footnote` 케이스가 **같은 깊이**를 걸어야 한다 (#94). 한쪽만 내려가면 밑줄은 그려지는데 탭이 안 먹거나 그 반대가 된다. 깊이만이 아니라 **영역**도 같아야 한다 — 각주 안 표는 블록 폭을 넘어 그려지는데 (한글도 안 자른다) `hit(page:point:)`의 블록 기각이 `block.frame`만 보면 그 띠의 링크가 안 눌린다. `HwpHitTester.hitEligibleFrame`이 각주 개체 rect까지 합집합으로 넓혀 페인트가 그리는 영역과 맞춘다 (R39 #3). 이 넓힘도 **각주 전용이 아니다** (R62) — 표 셀 개체·글상자 자식도 프레임을 넘어 그려지고 방출은 그 개체 rect로 링크를 내므로, `paintedRects(for:)`가 payload 셋을 같은 walker로 훑어 자격을 준다. 그 합집합과 순서는 **손으로 짜지 말고 walker에서 받는다** (R41): 자격 영역은 `walkFootnote` 방문 rect를 그대로 union하되 **walker가 안 주는 자손까지 손으로 더한다** — 글상자 안 문단·그림·도형이 그것이다 (R46 #1). 중첩 표는 walker가 **자기 rect를 준 적이 없어** (셀만 넘긴다) `onNestedTable` 콜백을 더해 받는다 (R64) — 방출은 감싼 링크를 표 rect 전체로 내므로 그 여백 띠도 자격이어야 한다. 자격이 bounding box라 실제로 갈리는 곳은 **셀 bbox 밖으로 나가는 띠**뿐이지만, 그 한 자리가 감싼 링크의 탭을 통째로 막는다. 한 겹이라도 빠지면 그 위의 탭이 `containerHit`에 닿기도 전에 기각돼 뒤쪽 가림 로직이 통째로 무용지물이 된다, 탐색은 **페인트 역순** — 안쪽 표 → 글 앞으로 개체 → 문단 텍스트 → 글 뒤로 개체 순이고 개체 정렬은 `footnoteTextboxesInPaintOrder`가 준다. 순서를 저장 순서로 두면 `.inFrontOfText` 글상자가 덮은 링크가 열린다. 컨테이너 rect로 미리 거르는 `where rect.contains` 게이트도 두지 않는다 — 포함 판정은 자손 rect를 아는 안쪽 함수 몫이다. **각주는 블록 전체 스팬 스캔(`walkText`)을 타지 않고** 그 층 인식 조회에 통째로 위임한다 (R42 #1) — `walkText`는 페인트 정순이라 덮인 문단 스팬을 먼저 잡고, 스팬 경로가 주 경로라 그대로 두면 역순 규약이 사실상 무효가 된다 (층 안에서도 문단마다 `spanAwareHyperlinkURL`이 스팬 우선을 지키므로 규칙은 잃지 않는다). **각주 전용이 아니다** (R64): 표 셀·글상자도 같은 층을 가지므로 payload가 있는 컨테이너 **셋 모두**를 그 조회에 위임한다 — 안 그러면 셀 문단의 덮인 스팬이 위에 그린 개체의 링크를 이긴다. payload가 없는 조각 블록(`.text`·분할된 표/글상자)은 층이 없으니 그대로 스캔을 탄다. **개체를 감싼 링크는 개체 페이로드가 아니라 부모 문단의 스팬에 산다** (R49) — `HwpTextRunBuilder`가 필드 끝에서 `top.start ..< output.length`로 범위를 닫아 그 사이의 U+FFFC run까지 포함하기 때문이다. 그래서 층을 가림으로 접기 **전에** 그 층을 감싼 링크를 살려야 한다 — 안 그러면 개체가 자기 링크를 가린다. 구제는 **`controlIndex`로 한정**한다 (`wrapperHyperlinkURL`, R50 #1): 지점 포함만으로 고르면 그 개체가 **덮고 있을 뿐인** 다른 링크까지 살아나 가림 규약이 깨진다. 열쇠는 **(문단 `paraId`, `HwpAttributedStringKey.controlIndex`) 쌍**이고 수집 페이로드 4종이 둘 다 싣는다 — 서수는 `ctrlHeaderArray.enumerated()`라 **문단마다 0부터 다시** 시작해서, 여러 문단을 가진 셀·글상자에서는 서수만으로 유일하지 않다(앞 문단의 같은 서수 링크가 열린다, R51 #1). 두 값은 **기하 복사 헬퍼**(`withRect`/`withClip`)에서도 보존해야 한다 — 세로 정렬·표 분할이 그 경로를 지나므로 기본값으로 떨어지면 감싼 링크가 매칭에 실패한다 (R51 #2). 중첩 표만 그 헬퍼가 없어 세 곳(`HwpTableCellFrame.offsetBy`·세로 정렬·반복 제목 클론)이 손으로 재구성하며 값을 떨어뜨리고 있었다 — `HwpNestedTableFrame.withRect`/`withTable`을 만들어 관례가 아니라 타입으로 막았다 (R52). 컨테이너 층(표·글상자)의 자손이 `.occluded`를 돌려줘도 **바로 반환하지 말고** 감싼 링크를 먼저 본다 (R50 #2) — 채운 셀을 가진 표를 `%hlk`가 감싼 경우가 그것이다. **셀 안 표도 같은 구제를 받아야 한다** (R52): R48이 그것을 층 정렬에서 빼면서 `layerHit`의 구제 밖으로 나갔으므로 `tableHit`이 같은 규약을 되풀이한다. 각주 한정이 아니다 — `tableHit`은 페이지 표와 공유하므로 일반 표 셀에서도 같은 손실이 났다. 링크 없는 전경 층은 **불투명할 때만** 아래 탐색을 멈춘다 (`ContentLayer.occludes`, R42 #2) — 보이는 개체를 눌렀는데 숨은 링크가 열리면 안 되지만, 오버레이는 겹치는 것이 설계라 속 빈 장식 도형까지 막으면 그 아래 링크가 통째로 죽는다. **불투명 판정은 반드시 페인터를 보고 정한다** (R43): 글상자는 `fillColor`가 없어도 `textboxCommands`가 `.hwpWhite`로 칠하므로 **항상** 불투명하고("채우기 없음 = 투명"이 아니다), 도형은 `shapeCommands`가 `geometry.path`만 칠하므로 **경로 안쪽만** 가리며(바운딩 rect로 보면 타원 모서리의 링크가 죽는다), 표 셀은 `fillColor`가 있을 때 가린다. 그림은 알파를 알 수 없어 채워진 것으로 보되 **`clipRect` 안만** 가린다 (R45 #2 — `cellImageCommands`가 절단면 밖을 안 그린다). 알파 한 가지가 한글.app 실측으로 확정할 몫이다. 가림은 **블록 경계를 넘어서도** 유지된다 (R45 #3): `hit(page:point:)`가 frame 밖 각주를 `String?`로 받아 `.occluded`를 nil로 접으면 아래 블록으로 내려가 그 밑에 숨은 링크가 열린다. **링크도 가림도 없는 `.miss`도 같다** (R53) — 자격 영역은 bounding box라 투명한 틈까지 들지만, **칠해진 자손 위**라면 각주가 claim해야 한다 (`containerHit`은 링크와 불투명 채움만 알아 링크 없는 문단·안 채운 셀에 `.miss`를 준다). frame **안**에서 같은 텍스트가 `.footnote`가 되는 것과 답이 같아야 한다. 다만 **자격과 claim은 정밀도가 다르다** (R54): 자격 영역(`paintedRects` union)은 실제 칠 영역의 **상위집합**이어야 하고 (좁으면 그 위의 탭이 `containerHit`에 닿기도 전에 기각돼 뒤 로직이 통째로 무용지물), claim은 **정밀 커버리지**여야 한다 (거친 rect로 claim하면 클립 밖 그림·속 빈 도형·안 채운 셀의 투명한 자리까지 각주 것으로 가져가 아래 블록의 **보이는** 링크를 막는다). 그래서 커버리지의 소유자는 둘뿐이다 — 층은 `ContentLayer.paints`, 텍스트는 `HwpDrawnTextLayout.textLineRegions` (줄 상자는 선택 하이라이트 `selectionRect`와 **같은 정의**이고, 글자 위치로 옮겨진 run의 잉크 밴드가 더 붙는다 — 아래 "글자 위치" 항목). **층의 영역 축은 셋이고 쓰임이 다르다** (R60): `rect`는 **감싼 링크의 영역** — 방출 (`wrappedObjects`) 이 개체 rect로 링크를 내므로 히트도 그 rect 전체에서 열어야 한다 (속 빈 도형의 투명한 안쪽도 그 개체의 링크다). **rect 밖은 아니다** (R62): 자손이 부모를 넘어 그려 `.occluded`를 돌려줘도 방출은 부모 rect까지만 링크를 내므로, 가림을 이유로 rect 밖에서 부모 URL을 열면 paint list에 없는 링크가 된다 (자손 순회 자체는 그대로 무제한이다). `paints`는 **claim·가림** — 링크가 없으면 칠한 자리만 접고 투명한 안쪽은 아래 블록 몫이다 (R54 ①). 그 "칠한 자리"에는 **테두리 stroke의 바깥쪽 절반**도 든다 (R61): CG는 경로 중앙에 그으므로 (`ctx.stroke(rect)`) 폭의 절반이 rect 밖이다 — `HwpCellImage.paintedRect`·`HwpCellTextbox.paintedRect`가 그 몫을 더하고 자격 union도 같은 폭 (`strokeBounds`) 으로 넓힌다. **도형은 `paints`만 stroke 경로(`strokePaints`)로 보고 자격은 rect에서 멈춰 있었다** (R62) — 자격이 커버리지의 상위집합이 아니면 보이는 선 위의 탭이 `containerHit`에 닿기도 전에 기각되므로 자격도 `max(strokeWidth, 1)`로 같이 넓힌다. **경로 자체도 rect로 클램프되지 않는다** (R63): `HwpShapeGeometry.build`는 세부 레코드 좌표에 렌더 행렬(표 84 — 회전·확대)을 적용할 뿐이고 `shapeCommands`는 클립 없이 그리므로 회전 도형은 축정렬 rect를 넘어 칠한다. `HwpCellShape.paintedRect`가 **경로 bbox ∪ rect ∪ stroke 경로 bbox**를 혼자 소유하고 자격은 그것을 옮겨 쓴다 — 제어점까지 무는 `boundingBox`라 상위집합이 보장된다. **stroke 몫은 폭의 절반이 아니다** (R64): CG의 miter 조인은 팁을 `width/(2·sin(θ/2))`까지, `miterLimit`(10) 상한으로 폭의 **5배**까지 내보내므로 예각 도형에서 `insetBy(-w/2)`는 상위집합이 아니다. 판정(`strokePaints`)과 자격이 `HwpShapeGeometry.strokedPath` **하나**를 공유해야 보이는 팁과 눌리는 팁이 같다. 폭의 소유자도 하나여야 한다 (`HwpTextboxFrame.effectiveBorderWidth`): 페인터는 0.7pt로 끌어올려 긋는데 자격·커버리지가 저작 폭을 보면 0.3pt 테두리의 **보이는** 절반이 빠진다. `occludes`는 **자손 가림 전파**. 순서도 그 뜻대로다: 감싼 링크를 `rect`로 먼저 보고, 없을 때만 `paints`로 접는다. 셋을 하나로 합치면 방출과 갈리거나 (rect만) 투명한 자리를 뺏는다 (paints만). 표도 같다 — **셀의 칠은 채움 ∪ 칸막이**다 (R55): 안 채운 셀도 페인터 (`HwpPaintListBuilder.borderCommands`) 가 셀 모서리에 중심을 둔 테두리 띠 넷을 그리므로 (#191 — 폭의 절반은 셀 밖이다) 그 선 위의 탭은 그 셀·표가 가져가고, 칸 **안**만 아래 블록 몫이다. 판정은 `HwpTableCellFrame.paints` **하나**가 소유하고 `paintsContent`·`ContentLayer.nestedTable`·`tableHit` 셋이 공유한다 — **띠 산식은 페인터와 같아야** 보이는 선과 눌리는 선이 일치한다. 텍스트 커버리지는 **rect 게이트 뒤에서만** CT 조판을 한다 (R55): `tableHit`은 셀 프레임으로 미리 거르지 않으므로 (R44 #2) 게이트가 없으면 탭 한 번이 셀·문단 수만큼 framesetting을 돌려 동기 탭 핸들러가 멈춘다 (600셀 합성 표 실측: 탭당 29.16 → 3.54ms, **8.2x**). 줄 상자는 문단 rect 안이고 가로만 slight-overflow 허용치까지 넘으므로 그 여유를 준 rect가 상위집합이다 — `spanAwareHyperlinkURL`이 링크 **속성이 있을 때만** 조판하는 것과 같은 이유의 게이트다. 그 여유는 **자격 영역도 같이** 받아야 한다 (R56): 자격이 rect 그대로면 게이트의 여유가 도달 불가능해지고, 캐시 높이가 대체 폰트 CT 줄보다 짧을 때 rect **아래**로 그려진 글자 위의 탭이 기각된다. `textBounds` 하나를 자격과 게이트가 공유한다. **세로 여유는 폰트 메트릭에서 온다** (R65): 폭에 비례시키면 넘침의 크기와 무관해 좁은 셀(폭 40pt → 2.4pt)에서 그려진 글자가 자격 밖으로 나가고, 그러면 전경 글자가 claim에 실패해 뒤 층의 감싼 링크가 이기거나 블록 밖 링크가 아예 안 눌린다. 조판 없이 `.font` 속성만 훑어 `ascent+descent+leading`의 최대를 상한으로 쓴다 (CT 조판은 이 게이트 **뒤**라 R55의 탭 지연이 재발하지 않는다). 한 줄 기준이라 여러 줄이 각각 조금씩 짧으면 합이 이보다 클 수 있다 — 남은 근사는 그 하나다. 글자 위치로 옮겨진 글리프는 별개의 축이라 그 **최대 |오프셋|을 더한다** (#200 리뷰 — 아래 "글자 위치" 항목). 자격은 종류가 아니라 **방출 술어**(`HwpBlockContentWalker.plainText`)로 가른다 — payload 없는 `.table`·`.textbox`·`.footnote` 조각도 `plainCommands`가 텍스트로 그리므로 `.text`와 같은 `textBounds`를 받는다. **방출도 같은 깊이여야 한다**: `%hlk`가 감싼 비 treatAsChar 개체는 마커 폭이 0이라 스팬이 rect를 못 내므로 (`visualSegments`가 폭 0 구간을 버린다 — #201 전에는 `hyperlinkRegions`의 `maxX > minX` 가드) `HwpPaintListBuilder`가 (문단, 서수) 열쇠로 **개체 rect** 링크를 따로 낸다 — 히트만 개체로 내려가면 밑줄 없는 자리가 눌리는 그 비대칭이 된다. 조회는 `HwpDrawnTextLayout.wrapperHyperlinkURL` **하나**를 방출과 히트가 공유한다. 방출 쪽은 그 **일괄 형태**(`wrapperHyperlinkIndex`)를 쓴다 (R63): 조회가 문단을 처음부터 훑어 그 서수의 run에서 멈추므로 개체마다 부르면 한 문단 N개체가 O(N²)고 링크가 하나도 없어도 전량 순회한다 (N=3,000 합성 실측: 1.741s → 0.020s, **87x**). 색인은 규칙을 그대로 옮겨야 한다 — 문단 안에서는 그 서수의 **첫** run만 보고, 같은 `paraId` 문단이 여럿이면 **앞 문단이 이긴다**. 둘이 갈리면 방출과 히트가 다른 URL을 여니 동치 테스트로 잠근다. 방출은 컨테이너 **재귀**로 내려간다 (`emitWrappedObjects`) — 각주·표 셀·글상자가 같은 모양이라 호출부마다 손으로 쓰면 한 곳을 빠뜨린다 (실제로 각주 안 글상자가 빠졌다, R57). **(문단, 서수) 열쇠는 표 분할을 못 건넌다** (R58): 셀 단위 강제 절단(`HwpTableCellForcedCut`)이 문단은 rect로 (걸치면 잘라서), 그림은 **양쪽 조각에 복사**, 도형·글상자는 midY, 중첩 표는 minY로 배정하므로 U+FFFC run이 남지 않은 조각이 생긴다. 그래서 `HwpTableCellFrame.resolvingWrapperURLs()`가 **쪼개기 전에** 해석해 개체의 `wrapperURL`에 고정하고, 히트·방출은 `wrapperURL ?? 키 조회` 순으로 본다. 이미 고정된 값은 덮지 않는다 (여러 페이지에 걸친 표는 조각이 다시 쪼개진다). 이 필드도 **복사 헬퍼가 보존해야** 한다 — R51 #2가 터졌던 그 표면이다. 이 결함은 paint list 환원으로 안 풀린다: 분할은 페이지네이션 중이고 paint list는 그 뒤라, 짝이 깨진 뒤에는 어떤 소비자도 복원할 수 없다. 그림은 저작 rect가 아니라 **`HwpCellImage.visibleRect`** (= rect ∩ clipRect) 로 낸다: 그리기는 저작 rect + CG 클립이지만 (rect를 줄이면 스케일 왜곡, R32 #2) 잘려 안 보이는 자리를 링크로 표시하면 안 된다 — 그 교집합은 히트 (`ContentLayer.occludes`) 와 **같은 프로퍼티**를 쓴다. **전경 문단의 글자도 칠해진 것**이라 링크가 없어도 글 뒤로 층보다 **먼저** claim한다 (`containerHit`) — 안 그러면 보이는 글자 위의 탭이 숨은 배경 링크를 열어 역순 규약이 깨진다. 줄 사이 여백과 짧은 줄의 빈 오른쪽은 안 칠했으므로 그대로 뒤 층으로 내려간다. **컨테이너 rect로 미리 거르는 게이트는 어디에도 두지 않는다** — 중첩 표 rect(R41 #2)·셀 프레임(R44 #2)·글상자 rect(R44 #3) 셋 다, 자손이 자기 컨테이너를 넘어 그려질 수 있어 자격 영역은 인정하는데 조회만 막히기 때문이다. rect는 **가림 판정에만** 쓰고, 재귀 결과(`.occluded` 포함)는 **버리지 말고 그대로 전파**한다. 히트의 컨테이너 순회는 `containerHit` **하나**가 각주·표 셀·글상자에 재귀로 쓰인다 — 겹마다 따로 구현하면 다음 겹에서 또 갈린다(R39~R43이 전부 그 사례였다). 그래서 셀 글상자 전용 우회로(R31 #1)도 없앴다: 남겨 두면 가림으로 nil이 된 지점에서 덮인 링크가 되살아난다
- **랜덤 UUID identifier 금지.** equality/hash 는 `frame + kind + text + url + payload + source` 기반. 같은 문서 두 번 로드 시 동일 블록으로 인식되어야 함
- `HwpBlockKind`: `text` / `image` / `shape` / `table` / `textbox` / `footnote` / `placeholder`

## 앵커 규칙 (표 70)

- treatAsChar + 문단 라인에 U+FFFC 앵커 존재: 그 줄 위치에 인라인 배치.
  줄 높이는 HwpTextRunBuilder의 run delegate가 이미 예약 → 흐름 높이 추가 소비 없음.
  **표도 포함** (`appendInlineAnchoredTable` — noori 보도자료 표 실측: 캐시 줄
  높이 = 표 높이 + 위·아래 바깥 여백, 표는 왼쪽·위쪽 여백만큼 안 — #193). 그 표 높이는
  저작 높이가 아니라 **표 레이아웃이 낸 높이**다 (#214 — 줄 예약이 블록과 같은
  `flowBlockHeight`를 쓴다). **개체가 자기
  문단 text 블록과 겹치는 것이 정상** (overlap 검사는 text-text 쌍만)
- treatAsChar (앵커 없음) 또는 textWrap ∈ {square, tight, through, topAndBottom}: 흐름 위치에 배치 + 높이 소비. 앵커 없는 표는 이 경로 (row 분할 유지)
- **자리 차지 표는 문단 글줄 앞 띠가 우선이다** (#161, `appendBandedTableIfNeeded`).
  한글 12.30은 세로 기준이 '문단'인 자리 차지(`topAndBottom`) 표를 그 문단의 글줄
  **위**에 두고 문단 줄을 표 높이 + 위·아래 바깥 여백만큼 내리는데, 그 결정이 줄
  캐시에 남는다 — 문단 진입 시점의 흐름 위치와 `paragraphAnchorTop` 사이가 표 높이 +
  여백 이상이면 그 띠가 표 자리다. 기준점은 `paragraphAnchorTop`이 **아니다**
  (절대 모드에선 캐시 y라 이미 띠 뒤 자리다) — `processParagraph`가 진입 시점 흐름
  위치를 `paragraphEntryFlow`에 잡아 둔다. 게이트는 문서 전체 판정인
  `absoluteCacheMode`가 **아니라 이 문단이 실제로 캐시로 배치됐는지**다
  (`placedFromCache` — 같은 문서에도 캐시 없는 문단이 있고 `placeParagraphText`가
  그것을 흐름 배치한다; 그 문단의 간격은 문단 위 간격이라 띠가 아니다). 한 문단에
  조건을 만족하는 표가 여럿이면 앞 표가 쓴 자리(`bandUsed`) 아래 남은 띠만 본다 —
  안 들어가면 흐름 배치로 돌아간다. 컨테이너 안(글상자 등) 문단의 표는 앵커 문맥이
  없어(`controlIndex == nil`) 아예 대상이 아니다.
  **대상은 `topAndBottom` 하나다** — `consumesFlow`로 게이트하면 어울림(`square`)과
  미지 값(nil)까지 들어오는데, 한글은 어울림 표 **옆**으로 글을 흘리므로 같은 띠
  규칙이 성립하는지 실측한 적이 없다.
  **앞 문단의 아래 간격은 띠가 아니다** — 절대 캐시 배치는 그 여백을 커서로 소비하지
  않고 캐시 줄 위치에 이미 담고 있어서, 빼지 않으면 앞 문단이 의도한 여백에 표가 들어간다
  (한글 12.30 실측 2026-09-16: 앞 문단 아래 간격 20pt는 표 **앞**에 그대로 든다 — 캐시
  60412 → 62412). 띠는 그 간격 **뒤**에서 시작한다(`precedingSpacingBottom`/
  `authoredAfterGap`) — 절대 캐시 블록 높이(`absoluteRunBlockHeight`)는 줄 위치·높이·줄
  간격만으로 만들어져 아래 간격을 담지 않으므로 그 몫이 `entry.top`과 캐시 줄 사이에
  남는다(밴드가 열리면 앞 문단이 다른 밴드의 것이라 0으로 되돌린다). **앞 문단의 몫은 그
  문단이 캐시로 배치됐을 때만 뺀다** — 흐름 배치는 `paragraphHeight`(= `totalHeight`,
  CT가 `paragraphSpacing`으로 담는다)로 커서를 전진시켜 아래 간격을 **이미 소비**했으므로,
  또 빼면 같은 여백이 두 번 빠져 유효한 띠가 좁다고 오판되고 표가 글줄 뒤로 밀려 뒷
  문단을 덮는다(절대 캐시 문서에도 캐시 없는 문단이 있다 — `track-changes` s0p0이
  실물이다). **이 문단 자신의 위 간격은 빼지 않는다** (#190 실측, 1단·2단 모두): 한글은
  자리 차지 표를 품은 문단의 위 간격을 표 앞에도 표와 글줄 사이에도 쓰지 않아(캐시 간격
  4412 = 283 + 3×1282 + 283, 간격 없는 문단과 같다) 캐시 간격이 곧 표 + 여백이고, 빼면
  그런 문단의 띠가 좁다고 오판돼 표가 글줄 뒤로 밀린다(#161 때는 미실측이라 뺐었다).
  **적합성은 방출할 블록 높이로 잰다** — `rowFrame.maxY` 최댓값은 셀 간격
  (표 76 `cellSpacing`)이 있는 표에서 첫 행 앞 간격 한 칸을 더 담는데
  (`HwpTableLayoutFrames`의 `yOffset = spacing`), 방출은 `HwpTableSplitter.segmentFrame`이
  그것을 0으로 정규화한다. 판정과 방출이 갈리면 들어가는 표를 거부해 같은 겹침을 만든다.
  **그 정규화 자체는 별건이다** — 세그먼트 방출은 표 외곽 높이보다 앞뒤 간격 2칸만큼
  짧아서(실측: 외곽 35.66 vs 방출 30.00, `cellSpacing` 283) 같은 표가 글자처럼 취급·
  글 앞뒤로 경로(32.83)와도 높이가 다르고 `.split`·`.none` 분기의 쪽 넘김도 그만큼
  이르다. 한글이 그런 표에 실제로 몇 pt를 예약하는지는 실측 표본이 없어(저장소 표
  17개 전부 `cellSpacing` 0) 미확정이다. 간격이 있는 문단에서 표가 간격 앞·뒤 어디에 놓이는지는
  미실측이고, 실물(`numbering-sequence` s2p1·s2p2, 헌법주석 두 자리)은 위·아래 모두 0이다.
  **앞선 표가 글줄 자리로 갔으면 띠를 닫는다**(`bandClosed`) — 띠에 못 든 표가 흐름으로
  가거나 줄 안 앵커에 놓인 뒤 그 다음 표를 띠로 되감으면, 뒤 표가 앞 표보다 위에
  그려져 문서 순서와 그리는 순서가 뒤집힌다.
  표를 띠에 놓아도 **블록 배열 순서는 문서 순서 그대로**이고(선택·복사 단위 순서)
  흐름 커서는 `max(원래 자리, 표 아래 + 여백)`으로 되돌린다.
  **아래로 내린 표(세로 오프셋 > 0)도 띠에 든다** — 캐시 간격이 표 + 여백 + **오프셋**이면
  한글이 그 자리에 놓은 것이다(공개 문서 `issue_157.hwpx` 2쪽: 간격 13,375 = 12,507 + 566 +
  302). 띠 판정만 그렇게 부르고(`precedesParagraphText(_:atParagraphTop: false)`) 흐름 배치
  (#190)의 대상은 오프셋 0 그대로다.
  **캐시 간격이 0이라고 표가 글줄 뒤라는 뜻은 아니다** — 종전 이 자리에는 "2007 계열은 표를
  글줄 뒤에 둔다(헌법주석 구역 22 문단 201·구역 25 문단 45)"고 적혀 있었는데 틀린 읽기였다. 두
  표는 쪽 끝을 넘어서 뒤 문단의 캐시가 **다음 쪽** 자리를 들고 있을 뿐이고, 한글은 둘 다 문단
  상단에서 시작해 나눈다(아래 "쪽 끝에 걸린 표").
- **쪽 끝에 걸린 표** (한컴오피스 한글 12.30 build 6523 미리보기 실측, 2026-12-25 — 합성 HWPX
  460여 종 + 공개 문서 5종 + 헌법주석 두 자리의 발췌본). 종전에는 네 경로가 각각 표를 다음 쪽으로
  밀어 1쪽을 백지로 만들었다. 원인은 하나가 아니다:
  1. **글자처럼 취급 + 단보다 넓은 표** — 구역·단 정의만 앞선 문단에서 폭 0 표식이 혼자 한 줄을
     만들어 표가 둘째 줄이 됐다. 줄바꿈 코어가 고친다(`joiningControlOnlyLines`, 아래 "측정·렌더
     공유 줄바꿈 코어"). 책갈피·찾아보기 표시·새 번호·쪽 감추기·쪽 번호 위치·머리말·꼬리말·링크 시작·글 앞으로
     표가 하나라도 앞에 있으면 구역 정의 뒤라도 한글도 빈 줄을 남긴다(실측) — 그 표식은 합치지 않는다. 합친 줄은 정렬과 무관하게 줄머리에서 시작하고 뒤 글은 다음 줄에서 새로 나뉜다. 줄
     예산(`maxLineFrames`)이 표식·개체·매달린 공백 사이에서 글자를 끊어도 합친 줄은 온전히 조판한 것과 같다.
  2. **글 앞·뒤로 표** — 본문 하단을 넘으면 흐름째 다음 쪽으로 넘겼다(`restrictedToPageFrame`).
     한글은 앵커 자리에서 시작해 본문 하단(그 쪽 각주 영역 상단) − 아래 바깥 여백까지 채우고
     나머지를 다음 **단**, 다음 쪽 본문 상단 + 위 바깥 여백에서 잇는다(세로
     오프셋은 첫 조각에만, 제목 줄 반복은 조각마다). 가로 기준이 단·문단이면 **옮겨 간 단에서 정렬을 다시
     셈한다** — 폭이 다른 단이면 오른쪽 정렬 표가 단마다 제 오른쪽 끝에 붙는다(실측,
     `HwpFloatingTableCarry.fragmentX(in:)`). 본문은 표를 못 본 듯 앵커 줄에서 이어진다.
     글이 먼저 끝나거나 쪽 나누기·새 구역이 오면 남은 조각을 다 낸 뒤에 간다. 나눔이 없고 쪽
     영역 안으로 제한된(bit 13) 표는 표만 다음 단·쪽 상단으로 가고(빈 쪽보다 커도), 제한이 없거나
     세로 기준이 종이면 그 자리에서 넘친다. 쪽에 들어가는 표는 종전 자리 그대로다 — 들어가는지는 `startFloatingTableCarry`가 한 번만
     정하고, 놓을 때 `restrictedToPageFrame`으로 다시 셈하지 않는다(본문 하단에 꼭 맞는 표가 소수의 끝자리 때문에 본문 흐름을 통째로
     다음 쪽으로 넘겼다, PR 리뷰, 가드 `HwpFloatingTableCarryFitTests`). 적합 판정에는
     위·아래 바깥 여백이 들고(셀 간격이 있는 표는 첫 행 앞과 끝 행 뒤의 간격도 — 한글은 조각마다 둔다, 실측
     `margins(of:)`. 되풀이한 제목과 그 아래 첫 본문 행 사이에도 간격 하나를 둔다, 실측 `headerGap`), 바닥은 **이미 예약된 각주 영역의 상단**이다 — 본문에는 들어가도 먼저
     온 각주에 걸리면 그 위에서 나눈다(실측). 예약은 각주 전체 높이지만 영역은 본문 절반까지(절대 캐시
     배치는 본문 글 아래까지)라 그만큼만 뺀다(`floatingTableBottom`). 본문 글의 바닥은 블록마다 한 번만 잰다(`footnoteBodyBottom` — 표마다
     쪽의 블록을 모두 다시 재면 떠 있는 표 수의 제곱이 들고, 끝 블록만 다시 재도 그것이 큰 표면 칸 수를 곱한 만큼 든다). 각주가 절반 넘게 차지한 단에서는
     안 들어가는 행을 강제로 자르지 않고 뒤 쪽을 기다린다(`isFreshForTables`). 절반이 안 돼도 **다음 쪽에는
     통째로 들어갈** 행·제목 묶음이면 앵커 쪽의 뒤 단에서 자르지 않는다(`Slot.nextPageHeight` — 한글도 각주에
     걸린 행을 자르지 않고 넘긴다, 실측). 다음 쪽에서도 바깥 여백까지는 안 들어가는 묶음은 기다릴 까닭이 없으므로, 여백을
     버리면 들어가는 이 단에 바로 놓는다(PR 리뷰, 실측 2026-12-26 — 단 높이와 여백만큼만 다른 행을 여백 없이 견줘 같은 높이의
     뒤 단을 비워 두었다). 여백만으로 다 찬 단도 같다: 다음 쪽에 여백까지 들어가는 묶음이면 거기로 보내고, 여백이 다했는지는
     이 단·다음 쪽·각주 위에서 같은 셈(`exhaustsMargins`)으로 본다(PR 리뷰 — 다음 쪽을 보기 전에 버려, 각주로 짧아진
     뒤 단에 여백 없이 놓았다. 가드는 `HwpFloatingTableCarryMarginTests`). 이월한 쪽에서는 더 기다리지 않는다(쪽마다 각주가 있는 문서에서 행이 문서
     끝까지 밀린다): 각주만 아니면 통째로 들어갈 묶음은 자르지 않고 **각주에 겹쳐** 놓는다(`Slot.roomOverNotes`). 겹쳐
     놓는 조각에는 뒤 행도 각주가 없을 때처럼 함께 담는다 — 한글은 이월한 조각을 언제나 그렇게 놓는다(실측
     2026-12-28: 150pt 묶음 뒤의 15pt 행 둘도 각주 위에 겹쳐 놓았다, 가드
     `HwpTablePageEndGroupCutTests.testAPieceOverTheNotesIsFilledAsWithoutThem`). **쪽보다 큰 묶음을 가를 때의 첫 병합 칸이나 첫 행도
     묶음과 같은 차례로 자리를 찾는다**(`HwpFloatingTableCarry.trial`, PR 리뷰) — 따로 셈하면 다음 쪽에 여백까지 들어가는 행을
     각주로 짧아진 단에 여백 없이 놓거나, 여백만 버리면 되는 행을 각주에 겹친다. 가드는
     `HwpTablePageEndMovedUnitTests.testTheFirstRowOfATallGroupStartsWhereALoneRowDoes`. 각주 위에 첫 묶음이 들어가면 우리는 그 위까지만 채우는 것이 남은 격차다.
     되풀이한 제목 뒤에 한 줄이라도 들어가면 조각마다 제목을 되풀이한다(실측) — 여백을 버리거나 각주에 겹치거나 강제로 가른
     조각도 같다(PR 리뷰, 실측 2026-12-26: 한글은 이어지는 조각마다 언제나 되풀이한다). 제목 때문에 이 단에 못 놓는 묶음이면 그
     조각만 제목을 뺀다: 한글은 되풀이한 채 단을 넘친다(남은 격차). 강제로 가른 조각에서 제목 아래에 첫 줄도 안 들어갈 때도 같다
     (`forcedPiece`) — 그 줄이 조각 밖의 각주 위에 그려진다. 첫 줄이 들어가는지는 **글자 상자**로 본다(`textFit`, PR 리뷰):
     줄 간격이 글자보다 좁아 줄의 자리만 들어가면 뺀다. 첫 줄의 줄 간격만 조각을 넘으면, 제목을 뺐을 때 그것까지 들어가는 때만
     뺀다. 뒤 줄은 보지 않는다 — 한 줄이라도 들어가면 되풀이하고, 좁은 줄은 제목이 없는 조각에서도 줄 경계에서 갈려 끝 줄의
     글자가 조금 나간다. 가드는 `HwpFloatingTableCarryFitTests`. 줄이 다 나간 행이
     12pt도 안 되는 자리에서 조금씩 줄기만 하는 조각에는 되풀이하지 않는다 — 쪽마다 0.04pt씩 줄어
     쪽이 폭주한다(PR 리뷰).
     **세로 기준이 쪽인 표는 위 정렬만 나뉘고**, 가운데·아래에 맞춘 표는 넘쳐도 그 자리에 통째로
     둔다. 쪽 기준 표의 나머지는 다음 단이 아니라 다음 쪽으로 간다(쪽마다 한 조각). 가로 기준이
     쪽·종이면 다음 단 조각도 같은 x에 겹친다 — 한글도 그렇다.
     조각은 각주 자리를 밀지 않는다: 이 쪽에 뒤늦게 붙은 각주는 조각 위에 겹치고(한글과 같다),
     각주 하한 계산에서 첫 조각을 뺀다(`floatingFragmentIndices`). 앵커 쪽에 조각이 하나도 안 놓이면 그 쪽은 글만의
     쪽이라 단 균형도 표가 없을 때와 같다. 문서 끝 미주도 남은 조각과 같은
     단 상단에서 겹쳐 시작한다.
     남은 조각(`floatingTableCarries`)은 `currentBlocks`에 미리 넣지 않고 쪽을 확정할 때
     (`cacheCurrentPage`, 각주 자리를 잡은 뒤) 블록 배열 **맨 앞**에 얹는다 — 미리 넣으면 빈 쪽
     판정과 각주 자리 계산이 그 조각을 본문으로 센다. 드레인 루프 둘(`flushPageBeforeProcessing`·
     `finishPagination`)은 쪽 상한에서 `didFinishPagination`으로 멈춘다. 조각 상한
     (`maximumTableSegments`)은 낸 조각마다 센다(`remainingFragments`). **이어지는 조각은 문서
     전체에서도 센다**(`HwpTableContinuationBudget`): 이 표들은 같은 쪽에 겹쳐 이어져, 표마다의 상한만으로는
     긴 표 1,000개를 나란히 둔 작은 문서가 조각 100만 개를 만든다(PR 리뷰). 표마다 첫 조각은 그냥 내고 이어지는
     조각은 **실제로 낼 때마다** 문서의 몫에서 뗀다(`nextFragment`). 조각 수만으로는 칸이 많은 행 하나가 조각마다
     통째로 다시 만들어지므로 **앞 조각과 겹치는 칸도 센다**: 되풀이한 제목의 몫이 모자라면 제목만 빼고(글은 첫 제목에
     있다), 이어진 행의 몫이 다하면 조각 수가 다한 것과 같다. 제목은 칸 안의 표·개체까지 되풀이하므로 그것까지
     세고, 글에 건 링크도 쪽마다 영역을 새로 만들므로 그 영역 수만큼 센다(`cellCount`, PR 리뷰 — 문단 하나에 링크 수백 개가
     들어간다). 도형도 쪽마다 경로를 새로 만들어 점 열여섯마다 칸 하나로 센다(`pathPointCount`, PR 리뷰 — 점 하나에 18바이트쯤이라
     점 수만 개짜리 다각형 하나가 칸 수백 개만큼 쓴다). **테두리의 점선·물결은 따로 센다**(`borderPoints`·
     `keepsBorderPatterns`, PR 리뷰): 조각마다 경로를 새로 만드는데 0.1mm 이중 물결은 쪽 높이 한 변에 점이 3만 개다. 칸의 몫에서
     떼면 점선 테두리로 된 긴 표가 도중에 끊기므로, 이 몫이 다하면 표를 그치지 않고 **그 뒤의 조각만 실선으로 긋는다**
     (`HwpTableSplitter.segmentFrame(keepsBorderPatterns:)` — 반복 상한 `maxPatternRepeats`를 넘은 무늬와 같은 처리). 배치가
     달라지지 않아 내다보는 계산은 이 몫을 보지 않는다. 세는 것은 되풀이한 제목(칸 안의 표까지)과 앞에서 이어진 칸이 든 첫
     행뿐이고, 점 수는 경로를 만들지 않고 되풀이 수로 어림한다(`patternPointCount`). 가드는
     `HwpTableBorderPatternBudgetTests`. 이어진 행은 앞 조각에도 그린 칸만 센다(`continuedCellCount` — 쪽이 행 사이에서 끝나면 걸친 병합 칸만이고
     다음 행의 새 칸은 아니다). **쪽보다 커서 조각마다 잘리는 그림도 센다**(`HwpTableCellPieces.slicedObjectCount`, PR 리뷰) —
     칸은 하나여도 그 안에 겹쳐 둔 큰 그림 1,000개가 쪽마다 모두 다시 실린다. 셀 단위 강제 절단도 겹쳐 실린 칸과 그림을
     **직접 센다**(`HwpTableCellForcedCut.divided`) — 두 조각의 개수에서 원래 개수를 빼면, 0.5pt 이하로 보이는 몫을 버리는
     규칙(`clippedImage`) 때문에 어느 쪽에도 안 실린 얇은 그림이 이어진 칸을 지운다. 그런 그림은 가운데가 있는 쪽에
     통째로 둔다. **하나씩 아래로 옮긴 개체도 센다**(열여섯에 칸 하나, `continuedCount`) — 아래 4의 목록은 남은 개체를 한
     차례로 늘어놓아 통째로 넘기는데, 쪽보다 큰 도형이나 앞 문단에 걸고 멀리 내려 놓은 표가 섞이면 그 차례가 막혀 쪽마다
     모두 다시 본다(도형 4,000개에 2분이 넘었다). 음수 간격으로 겹쳐 놓인 문단도 하나씩 옮기므로 함께 센다. 어느 차례로 늘어놓아도 막히는 배치가 있으므로 차례를 더 두지 않고 다시
     본 만큼을 몫에서 뗀다. 문단 곁에 놓인 보통 개체는 통째로 넘어가 몫이 들지 않는다
     (`testObjectsBesideTheirParagraphsSpendNothing`). 행 사이에서 나뉜 조각은 겹치는 칸이 없어 이 몫과 상관없이 간다. **자리 차지 표도 겹치는 칸을
     센다** — 병합 칸 1,000개가 큰 행 하나에 걸치면 쪽마다 그 칸들을 모두 다시 만든다. 몫은 글 앞·뒤로 표들과
     **따로** 든다(`flowTableBudget`): 그쪽 조각은 쪽을 확정할 때 놓여, 몫이 하나면 자리 차지 표가 쪽을 넘기는 사이에
     줄어 방금 정한 것과 어긋난다. 조각 상한과 몫은 `HwpTableSegmentLimits` 하나가 셈하고, 배치 루프와 뒤 단을
     내다보는 `endsOnThisPage`가 그것을 함께 쓴다. 다음 조각의 여백과 제목(되풀이할 수 있는 횟수까지)도 `ContinuationFit.following`
     하나가 정한다 — 내다보는 쪽이 제목의 몫을 깎지 않으면 몫이 다해 제목 없이 끝나는 단을 못 보고, 각주가 앞 단의 조각을
     덮는다(PR 리뷰). 조각 하나가 이어 받는 몫은 열 수가 아니라 한 행을 함께 덮는
     칸들과 그 개체 수로 어림한다 — 배치는 같은 자리에 겹쳐 놓인 칸도 모두 받는다. 조각 수를 미리 모의하면 뒤 본문의
     각주를 몰라 어긋나고, 모의가 배치 규칙의 사본이 된다. 몫이 다하면 남은 표는 거기서 그만두고 뒤 표는 첫
     조각만 놓인다. 그만둔 표는 그 자리에서 목록에서 뺀다(`retireFloatingCarries`) — 남겨 두면 문서 끝의 드레인
     루프가 그릴 것 없는 쪽을 하나 더 만든다. 방금 시작한 표가 그 자리에서 끝나면 목록에 넣지 않고 바로 적는다 — 넣고 거르면 끝난 표마다 기다리는
     표 전부를 훑는다. 이 표의 책갈피·진단 쪽은 호스트 문단의 쪽이다(조각 단위로 귀속하지
     않는다) — 상한에 걸려 안 그린 행의 책갈피도 쪽 번호로는 걸러지지 않으므로, 탐색 목록은 표가 **끝난 뒤에**
     실제로 그린 행까지만 담는다(`settleOutline`, 루트 `AGENTS.md` "개요·책갈피 탐색 (#77)").
  3. **자리 차지 표 + 캐시로 놓인 빈 앵커 문단** — 표가 빈 줄 뒤에서 시작해 그 한 줄 때문에
     통째로 넘어갔다. 한글은 자리 차지 표를 언제나 문단 상단부터 놓고 빈 앵커 줄에 자리를 주지
     않는다(`appendTableFromParagraphTopIfNeeded`). 책갈피·찾아보기 표시·새 번호만 든 앵커도 빈 문단이다(실측,
     `HwpFloatingTableCarry.holdsNoText`). 하이픈(24)·묶음 빈칸(30)·고정폭 빈칸(31)만 든 앵커도 그렇다. 글자가 없어도 **그려지는 것이 있으면** 빈 줄이 아니다: 탭의 점선과,
     빈칸에 씌운 음영·밑줄·취소선이다. 채움은 탭 정의가 아니라 탭이 닿은 자리마다 달라, 줄을 실제로 놓아 렌더러와 같은
     판정으로 본다(`HwpTabLeader.span`·`HwpDrawnLine.drawsDecorations` — 점의 크기와 간격도 `span`이 정해, 점 하나 들어갈
     폭이 없는 탭은 둘 다 그리지 않는 것으로 본다) — 표를 옮기기 직전에만 본다. 문단마다 보면 표 없는 문서도
     빈칸뿐인 문단을 두 번씩 조판한다. 헌법주석 구역 25 문단 45의 뒤 문단 캐시 9274가
     나머지 세 행 87.08pt + 여백 5.66pt와 맞는다(종전 렌더는 그 문단을 28pt 덮었다). **글줄 뒤에
     들어가는 표는 옮기지 않는다** — 한글은 그때도 문단 상단이지만(합성 실측) 근거가 될 실물
     저장본이 없어 별건으로 둔다. 들어가는지는 배치처럼 표의 **칸 각주 자리까지** 비우고 본다 — 표
     높이로만 보면 각주 달린 표가 줄 뒤에서 통째로 밀린다. 보이는 앵커 글이 있는 문단도 종전대로다(한글은 표를 먼저 놓고
     글을 표 꼬리 아래에 둔다). 문단 번호·글머리표도 보이는 글이다 — 그 줄은 이미 그려져 있어 표를
     되감으면 라벨을 덮는다.
  4. **행을 쪽 끝에서 자르지 않았다** — '나눔' 표(표 76 값 2)는 **새 쪽에 들어가는 행도** 그
     자리에서 자른다(`HwpTableSplitter.fillToPageEnd`). 줄이 위 조각에 들어가려면 칸 여백 + 줄
     상자 + 약 141 HWPUNIT이 남아야 하고(한 줄 1350 ✗·1500 ✓, 두 줄 2900 ✗·3100 ✓, 세 줄 4500 ✗ —
     줄 1000 + 간격 600·칸 여백 141씩), 그 행에서 시작하는 칸 하나라도 첫 줄이 못 들어가면 행
     전체가 넘어간다. 글이 다 들어가고 남은 행 높이는 1150 이하면 사라지고 1250 이상이면 빈 조각이
     된다. 빈 문단도 한 줄로 센다. 통째로 넘어간 문단은 **문단 위 간격**을
     다음 조각 맨 위에서도 지키고 앞 문단의 아래 간격은 버린다(실측). 저장본 줄 캐시 높이가 우리 줄들보다
     낮은 문단은 캐시의 마지막 줄 상자까지가 정본이다(`HwpParagraphFrame.trailingGap` — 줄 간격과 문단 아래
     간격은 글이 아니다) — 그 상자가 들어가면 가르지 않고, 가르면 자리를 비율로 줄여 두 조각의
     높이를 양수로 지킨다(`fittingLines`). 우리 줄이 캐시보다 **적은** 문단도 캐시의 마지막 줄 상자까지다: 안
     들어가면 우리 마지막 줄을 넘겨 남은 높이를 다음 조각이 담는다. 다만 칸의 첫 문단이 우리 한 줄뿐이면 그 줄이
     들어가는 한 행을 가른다 — 한글이 보는 것은 첫 줄이다. 캐시를 넘친 문단이라도 줄 안 개체가 **쪽 끝 아래에 그려지면**
     그 상자가 들어가도 우리 줄에서 가른다(`HwpTableCellObjects.drawnLineBottom`) — 저장된 줄 높이가 개체보다 낮아도 한글은
     안 들어가는 그 줄째 다음 단으로 보낸다(실측). 이어진 조각의 세로 정렬도 그 개체를 조각 밖으로 내리지 않는다. 행이 남은
     자리에 통째로 들어가면 가를 일이 없으므로 넘친 개체가 행 아래로 나가는 것은 `main`부터의 동작 그대로다. 그런 문단의 **줄 안 개체**는 문단 상자 밖에 그려질 수 있고 줄 간격이
     글자보다 좁으면 줄끼리도 겹치므로, 그려진 자리가 아니라 제 문단·제 줄로 소속을 정하고
     (`HwpTableCellContentPlacement.linePosition(of:)`) 아래 조각에서는 줄과 같은 만큼 올린다. 소속표는 남은
     조각들이 함께 쓰고 두고 온 줄 수만 센다 — 조각마다 고쳐 적으면 긴 칸에서 크기가 제곱으로 는다. 그 문단이 줄보다 더
     올라가는 만큼도 개체마다 옮기지 않고 거리만 적어 꺼낼 때 더한다(`HwpTableCellLineLift`). 남은 **문단과 개체**(중첩 표·그림·도형·글상자)도 베끼거나
     옮기지 않고 원래 칸의 배열을 함께 쓰며 옮긴 거리만 적는다(`HwpTableCellContentList`) — 쪽에 실리는 조각만 제
     내용을 배열로 편다. **줄도 같다**: 갈린 문단의 아래 조각은 원래 문단과 한 번 잰 줄 자리를 함께 쓰고 몇째
     줄부터인지만 적는다(`HwpParagraphRemainder`) — 글자열과 줄 배열은 쪽에 실릴 때 만든다(`settled`). 조각마다
     만들면 아주 긴 문단 하나가 쪽 수 × 줄 수만큼 든다. 갈라 보려고 미리 재는 문단도 자를 높이 위의 것만 따로 든다
     (`measuringLines(above:)`) — 원래 배열에 적으면 조각마다 배열을 통째로 베낀다. 문단이 차례대로 놓이지 않은 칸은 차례를 볼 때(`checkingOrder`) 모두 재어 원래 배열에 둔다(PR 리뷰). 남은 줄에는 `frame`·`attributedString`을 묻지 말고
     `lineCount`·`trailingGap`·`lastLineBottom`을 쓴다. 개체는 그려진 자리가 문단 순서와 다를 수 있어, 칸을 처음 가를 때 **줄에 딸린 것과 그려진 상단으로 가르는 것을 따로**
     아래로 가는 차례로 늘어놓고(`HwpTableCellObjectList`) 자리마다 그 뒤를 한데 본 값(`HwpTableCellObjectExtent` — 가장 높은
     앵커·가장 앞 줄·가장 낮은 바닥, 첫 문단의 줄 안 개체는 따로)을 셈해 둔다: 위에 남는 개체만 하나씩 보고 나머지는 이
     값으로 통째로 넘긴다. 원래 순서대로 두면 첫 문단에 걸고 칸 바닥까지 내려 놓은 그림들이 목록 앞을 막아 쪽마다 모두
     다시 훑는다(그림 4,000개에 44초). 글이 끝나 개체만 남은 조각도 쪽 끝보다 아래의 개체는 통째로 보낸다. 밖으로는 언제나
     `sourceOrder` 순서로 낸다. **셀 단위 강제 절단도 이 목록들을 함께 쓴다**(`HwpTableCellForcedCut`, PR 리뷰) — 배정 규칙은
     다르지만(그림은 보이는 자리로 자르고 도형·글상자는 가운데, 쌓인 표는 상단) 절단선 가까이만 하나씩 보고 나머지는
     통째로 넘기는 것은 같다. 그 판정에 드는 값(`cutTop`·`freeParagraph`)도 한데 본 값에 있다. **문단이 차례대로 놓이지 않은
     칸**(음수 문단 간격으로 앞 문단에 겹치거나 그보다 위에 놓인 칸, `isInOrder`)은 강제 절단이 문단마다 **제자리로** 가르고
     아래 조각의 문단 번호를 새로 매긴다(`scatterParagraphs`·`renumbered(below:)`, PR 리뷰) — 앞에서부터 통째로 넘기면 절단선
     위에 있는 뒤 문단이 아래 조각의 상단 위에 그려진다. 쪽 끝 자르기(`HwpTableCellPieces`)는 그런 칸도 **내용 차례**로
     가른다: 한글이 그렇다(실측 2026-12-26 — 안 들어가는 문단부터 뒤를 모두 보내고 다시 놓는다). 함께 넘어간 문단들은 서로의
     거리를 지키고, 첫 문단보다 위에 놓인 것이 있으면 그만큼 **묶음째 내려** 조각 안에 담는다(`scatteredExtent`, PR 리뷰) —
     한글은 칸 상단 위로 나간 글을 거기서 자르지만, 그대로 두면 제목 행이나 쪽 밖에 그려지고 자르면 글이 사라진다. 내린 탓에
     첫 문단이 쪽 끝 아래로 가 내용 차례로는 아무것도 못 싣는 병합 칸은 그 조각만 제자리로 가른다(`cutInPlace`) — 빈 조각이
     끝없이 이어지지 않게. **제자리로 가를 때는 한 줄 문단도 절단선에 걸치지 않는다**(`singleLineSpans`, PR 리뷰) — 줄이 하나뿐이면
     줄 사이를 찾지 않고 위에 남기던 종전 규칙은 글을 한 줄 가까이 조각 밖에 그렸다. **문단이 어디서 끝나는지는 상자가 아니라
     `cutBottom`으로 본다**(PR 리뷰) — 보통은 상자의 바닥이지만, 음수 문단 간격이 상자를 마지막 줄의 반도 안 되게 줄였으면 그
     줄 상자의 아래다. 상자의 바닥으로 고르면 절단선에서 시작하는 높이 0의 문단이 위 조각에 남아 글이 통째로 그 밖에 그려진다.
     거꾸로 줄 간격이 글자보다 조금 좁을 뿐인 한 줄 문단들은 상자의 바닥에서 끊는다: 줄 상자로 보면 앞뒤 문단이 모두 서로
     걸쳐 절단선이 칸의 맨 위까지 올라간다. 절단선을 넘겨 위에 남긴 줄의 전진량이 저장본
     줄 캐시의 문단 높이보다 크면 그 비율로 줄여(`compressed`) 아래 조각의 높이를 양수로 지킨다. 가드는
     `HwpTableForcedCutExtentTests`.
     **첫 줄이 조각보다 크면** 줄 사이에서 자르기를 포기하므로 줄 하나가 절단선에 걸치는데, 그 줄은 **베이스라인이 있는
     조각**에 둔다(`HwpTableForcedCutLines`, PR 리뷰): 고정 줄 간격이 단보다 크면 글이 줄 자리의 맨 위에 있어 제자리 그대로 아래로 보내면 조각
     위로 나가 사라지고, 큰 개체가 든 줄은 글이 맨 아래에 있어 거꾸로다(줄이 하나뿐인 문단도). 그 글자까지 절단선에 걸치면
     글자의 위나 베이스라인으로 조금 올려 **글자가 가장 적게 걸치는 자리**에서 자른다(`leastCrossingCut`, PR 리뷰).
     **줄 간격이 줄 안 개체보다 좁으면** 전진량이 절단선 위에서 끝나는 줄도 글은 그 아래에 그려진다(문단 바닥보다 아래일
     수도 있다 — `reaches(below:)`; 저장본 줄 캐시보다 줄이 많아 넘친 줄은 원래 뒤 내용과 겹쳐 있으므로 보지 않는다). 그런 줄도 글이 놓인 조각으로 보내되(PR 리뷰), 줄은 차례대로만 나눌 수 있으므로 개체 위에
     겹쳐 놓인 뒤 줄의 글까지 잃게 되면 위에 둔다. 글꼴보다 조금 좁을 뿐인 줄은 줄마다 조금씩 나가므로 종전대로 줄 경계에서
     자른다. 몇 줄을 위에 두는지는 절단선을 고를 때와 문단을 나눌 때가 같은 셈(`division(at:)`)이어야 한다 — 갈리면 안 걸친다고
     본 자리에서 글이 조각 밖으로 나간다. 쪽 끝에서 그림을 자른 줄 옆에 좁게 놓인 뒤 문단은 그림의 나머지보다 위에서 시작할
     수 있으므로 아래 조각은 그 문단부터 담는다. 가드는 `HwpTableForcedTightLineTests`.
     **칸마다 줄이 어긋나 모든 칸의 줄 사이를 지나는 자리가 없을 때도 같다**: 한 칸에 맞추고 옆 칸에 맞추기를 되풀이하면
     절단선이 칸의 맨 위 가까이까지 올라가 한 줄도 안 되는 조각이 쪽마다 이어지므로, 걸친 줄을 처음 피한 자리의 반도 못 담으면
     맞추기를 포기한다(`lineBoundaryCut`). 포기해도 겹쳐 그리는 표는 가르지 않는다. 칸의 맨 위에 선 개체 없는 한 줄 문단은
     종전대로 위에 남는다. 이때 칸 여백만 담은 조각은 내지 않는다(`contentTop`). 가드는 `HwpTableForcedSplitLineTests`.
     **이어진 조각을 한 줄도 안 되는 띠(`droppedRowRemainder` 이하)로 끝내는 것은** 걸친 줄이 다음 조각에 온전히 들어갈 때뿐이다
     (PR 리뷰): 이어진 조각은 이미 단의 맨 위에서 시작하므로, 단보다 큰 그림이나 칸마다 엇갈린 줄은 넘겨도 갈리고 쪽만 비운다.
     가드는 `HwpTableContinuedPieceTests`.
     **쪽 끝에서 갈리는 이어진 병합 칸도 같다**(PR 리뷰): 쪽보다 큰 줄 안 개체나 문단 위 간격이 첫 줄의 글을 쪽 끝 아래로
     밀어내면(`startsBelow`) 내용 차례 대신 강제 절단과 같은 함수로 제자리에서 가르고(`cutInPlace`), 남은 것은 절단선과의
     거리를 지켜 그 줄이 놓일 조각까지 잇는다. 줄째 위에 두면 글이 쪽 밖에 그려져 사라진다. **행 경계에서 끝나는 짧은 조각에
     첫 줄이 안 들어가도 단에는 온전히 들어가면** 가르지 않고 통째로 다음 조각에 보낸다(`fitsNextColumn`, PR 리뷰) — 그 자리에
     두면 도형이 조각 밖으로 나가고 한 줄의 글과 갈린다. 단에 안 들어가는 줄도 위에 남는 것이 없으면 다음 조각의 맨 위에서
     시작한다(거리를 지키면 큰 글이 조각 위로 올라간다). 가드는 `HwpTableContinuedPieceTests`. 온통 절단선 아래에 놓인 줄 안
     개체(바깥 여백이 쪽보다 큰 그림)도 줄이 위에 남아도 아래로 보내고, 자를 수 없는 단보다 큰 도형·글상자는 더 많이 보이는
     조각에 둔다(`Divider.columnHeight` — 하나씩 볼 때와 뒤를 한데 볼 때가 같은 셈(`isBelowCut`)을 쓴다, PR 리뷰: 어림이 갈리면 줄
     간격이 좁아 단의 맨 위 가까이에서 시작한 뒤 줄의 개체까지 함께 내려가 윗부분이 잘린다. 가드는
     `HwpTableForcedOversizedObjectTests`). **칸 여백이 이어진 조각을 다 차지하면**(첫 줄도 안 들어가면) 그 조각에서만 여백을
     버린다(`droppingExhaustedMargins`, PR 리뷰): 조각마다 여백을 되살리면 글은 하나도 안 나가고 빈 쪽이 조각 상한까지
     이어진다. 한 줄이라도 들어가면 한글처럼 조각마다 지킨다 — 한글은 안 들어가면 그 글을 그리지 않는다(실측 2026-12-26,
     두 단 문서 12종). 가드는 `HwpTableForcedSpanLineTests`. **강제 절단의 아래 조각은 위 여백을 앞 조각에 두고 온다**
     (`HwpTableCellContentPlacement.remainingTopMargin`, PR 리뷰): 내용 위에 실제로 남은 높이만 여백으로 친다(`leadingMargin`) —
     온전히 있는 것으로 치면 행 경계에서 다시 갈리는 병합 칸의 글과 그림이 여백만큼 조각 위로 올라가고, 없는 것으로 치면 여백
     몫만 담은 빈 조각이 생긴다. **몇 pt뿐인 행 나머지**(`droppedRowRemainder` 이하)에서도 그 행이 끝나는 조각이면 큰 그림과 한
     줄에 놓인 글을 베이스라인이 있는 조각으로 보낸다(`columnEnd`). 가드는 `HwpTableForcedCutMarginTests`.
     칸의 내용을 모두 훑는 일(감싼 링크·문단 차례·개체 차례)과 갈릴 문단의 줄 자리·조각 링크를 재는 일(`measuredForCuts`)은
     처음 가를 때 한 번이다: 이어진 각주가 물러나기를 기다리는 표는 쪽마다 같은 행을 다시 갈라 보므로 미리 갖춘 행으로
     묻는다(`HwpTableRows.preparingCuts` — 문단 1만 개 칸이 250쪽을 기다리는 데 7.4초가 2.3초, `TableNoteWaitPerformanceTests`).
     글 앞·뒤로 표도 같다(`HwpFloatingTableCarry.prepareToWait` — 각주가 단의 절반을 넘게 차지한 쪽마다 다시 묻는다). 앵커가
     쪽 바닥이면 첫 자리의 높이가 0이므로 **단 높이까지** 갖춘다(PR 리뷰). 칸이 많은 행은 **막은 칸부터** 본다
     (`HwpTableSplitter.notingBlockingCell`, PR 리뷰): 앞에서부터 가르면 뒤쪽 칸 하나가 막을 때마다 앞 칸들의 두 조각을
     만들고 버린다. 막은 칸은 자리의 높이가 아니라 **채워 보다 못 담은 높이**에서 찾는다(`blockedRoom`, PR 리뷰) — 바깥 여백이나
     되풀이할 제목 때문에만 안 들어가는 칸은 자리의 높이로는 막지 않아, 쪽마다 모두 훑고도 적어 두지 못한다. 적어 둔 칸은 차례만 바꾼다 — 그 칸이 더는 안 막으면 처음부터 다시 본다. 빈 쪽이면 시작하는지도 쪽의
     높이마다 한 번만 채워 본다(칸 4,000개 행이 200쪽을 기다리는 데 22.5초가 3.5초). 행이 차지하는 바닥(뒤 행까지 뻗은
     병합 칸 포함)은 행이 들고 있다(`HwpTableRowFrame.extent`, PR 리뷰): 묶어서 옮길 제목·병합 묶음의 높이를 쪽마다
     묻는데, 물을 때마다 칸을 훑으면 쪽 수 × 칸 수가 든다. 가드는 `TableHeaderWaitPerformanceTests`.
     쪽 끝 자르기가 걸친 개체로 막히면 하나를 찾은 데서 나누기를 그친다 — 그 조각은 버리고 다른 방법으로 다시 가르므로, 다
     나누면 버릴 내용을 쪽마다 모두 훑는다. 우리가 잰 문단은 반대다 — 줄 간격이 글자보다 좁아 줄 상자가
     문단 바닥 아래로 나가면 그 상자가 정본이고, 글자 크기가 섞여 큰 줄의 상자가 뒤 줄보다 낮게 내려오면 큰 줄을
     본다(`fittingLines`, 실측). 캐시와 줄 수가 갈렸는지는 문단 높이가 아니라 **캐시의 마지막 줄 상자**와 견준다 —
     문단 높이에는 문단 아래 간격이 들어 있어 넘친 줄이 그 안에 숨는다(`overrunsCache`). 그 간격이 음수면 여러 줄 문단의
     높이가 0일 수 있으므로 줄 자리는 높이와 상관없이 줄마다 하나씩 낸다(`lineAdvances`). 조각마다 세로 정렬을
     다시 하되(`HwpTableCellContentPlacement`가 그 입력 — 글이 앞 조각에 남아 개체뿐인 조각도 정렬한다, 실측) 정렬은 표를 놓을 때처럼 **마지막 줄** 상자에
     맞춘다(`lastLineBottom`, #193) — 가를 수 있는지를 보는 가장 낮은 상자와 다르다. 셀 단위 나눔(값 1)은 종전대로 행 사이에서만 나뉘고, **병합 칸이 서로 엇갈려 이어진
     행들은 한 묶음**이다(`mergedGroupHeight`): 다 안 들어가면 묶음 앞에서 끝내고 통째로 다음 단에서 시작한다
     (실측, 자리 차지·글 앞으로). 첫 병합 칸만 보면 이어진 칸이 조각 밖으로 나가고 다음 조각에서 사라진다. 빈
     쪽보다 큰 묶음을 한글은 다음 단에서 통째로 넘치게 두는데(실측), 우리는 들어가는 마지막 행 경계에서 병합 칸을 갈라 글을
     지킨다(행은 자르지 않는다. `fillWholeRows` — 자리 차지 표와 글 앞·뒤로 표, 각주를 미리 보는 계산이 모두 이것을 쓴다). **빈 단에 놓인** 묶음만은
     들어가는데 제 각주까지는 안 들어갈 때도 같다 — 안 가르면 병합 칸이 각주를 덮는다. 그 경계는 앞에 담긴 행들의
     각주만 보고 고르고, 첫 행이 제 각주까지는 안 들어갈 때만 그 행을 가른다. **병합 칸들이 다 덮어 시작하는 칸이 없는 행은
     앞 행과 한 행이다**(`HwpTableRows.unitEnd(at:)`, PR 리뷰): 레이아웃은 그 앞 행을 1pt로 두기도 해서, 거기서 가르면 빈 띠와 각주만
     남고 글은 다음 쪽으로 간다. 첫 행의 병합 칸이 한 줄도 못 보이거나 떠 있는 개체가 걸치는 경계도 고르지 않고(`lastRowBottom` — 막힌 경계는
     어디에나 있을 수 있어 아래부터 하나씩 보되, 막은 칸부터 묻는다), 그런 경계뿐이면 단 끝에서
     가르며 거기 담긴 행들의 각주를 다 비운다. 가드는 `HwpTableCoveredRowTests`. **넘길지도
     같은 단위로 본다** — 묶음이 빈 쪽에 안 들어가면 첫 행의 병합 칸과 제목 행까지, 그것도 안 들어가면 첫 행만(`unsplittableHeight`): 이어진
     각주 때문에만 안 들어가는 그것은 들어갈 쪽까지 넘기고, 글 앞·뒤로 표는 보통 묶음처럼 여백을 버리거나 각주에
     겹쳐 놓는다(`HwpFloatingTableCarry.trial`). **넘긴 자리에서 여백과 제목을 맞추는 높이도 그것이다** — 첫 행만 맞추면
     통째로 두려고 넘긴 칸이 여백이나 되풀이한 제목 때문에 거기서 갈린다. 함께 두려고 넘긴 제목 행들 안에서 시작하는 묶음
     앞에서도 끝내지 않는다(`fillWholeRows`의 `headerRowCount`). 가드는 `HwpTablePageEndMovedUnitTests`.
     되풀이할 제목과 함께는 안 들어가고
     제목 없이는 들어가는 묶음이면 그 조각의 제목만 뺀다(`ContinuationFit.refitted`) — 행 하나일 때의 종전 규칙과
     같다. **빈 단이면 뒤 단이라도 그 자리에서 뺀다**: 다음 쪽으로 넘겨도 제목을 되풀이할 수 없어 빈 단만 남는다. 한글은 제목을 언제나 되풀이하고 묶음을 단 아래로 넘치게 둔다(실측, 행 하나여도 같다). 들어가는지는
     묻는 쪽과 채우는 쪽이 같은 여유(`HwpTableSplitter.fits`, 0.01pt)로 본다. **묶음은 높이로만 옮긴다**: 남은
     자리보다 큰 묶음은 각주가 얼마든 통째로 다음 단에서 시작한다(실측 2026-12-26 — 표의 첫 묶음도 앞에 행이 있는 묶음도,
     자리 차지도 글 앞으로도 같다). 제 각주 때문에 거기서 갈릴 묶음이라고 이 단에서 먼저 가르지 않는다. 높이는 들어가는데 제 각주까지는
     안 들어가면 한글은 거기 두고 각주만 나누는데, 우리는 각주와 함께 빈 쪽에 들어가는 묶음이면 옮기고 아니면
     그 자리에서 가른다(`groupFate`). 병합 칸 하나로 묶였든 엇갈려 이어진 칸들로 묶였든, 앞 행과 이어졌든 따로 시작하든 같다. 빈 쪽보다 큰
     묶음이 따로 시작하면 종전대로 다음 단에 맡긴다.
     가드는 `HwpTablePageEndGroupCutTests`. **빈 쪽에 드는 각주 자리는 빈 쪽의 것으로 잰다**(`onFreshPage`): 쪽의 첫 각주에는 구분선의
     몫이 붙으므로, 이 쪽의 각주에 이어 놓는 높이로 재면 넘긴 쪽에서 묶음이 제 각주를 덮는다. 번호도 거기서 받을 것으로
     잰다 — `9)`와 `10)`은 라벨 폭이 달라 줄 수가 갈린다: '쪽마다 새로 시작'이면 시작 번호고(`numberOnFreshPage` — 쪽을
     확정할 때와 같은 함수), 이어 매기면 먼저 실릴 앞 행의 각주 다음 번호다(`earlierRows`, 가드 `HwpTablePageEndNoteNumberTests`). 넘기는 동안 지나는 단마다는
     지금 쪽의 상태로 다시 잰다(`advanceColumn(fitting:)`). 제 각주까지는 빈 쪽에도 안 들어가는 '나누지 않음' 표도 표가 들어가면
     앞에서 이어진 각주가 끝난 쪽까지 보낸다 — 이어진 각주 옆에 놓으면 더 많이 덮는다. 빈 쪽에서보다 더 덮지 않는 빈 단이면
     거기 놓는다: 건너뛰면 단과 쪽이 빈다. 가드는 `HwpTablePageEndNoteGroupTests`. **마지막이 아닌 조각을 낸 단은 언제나
     닫는다**(`closedColumn`, 나눔 방식 무관): 덜 채운 까닭이 각주 자리든 병합 묶음이든 셀 간격이든, 새 조각은 앞
     간격을 지우고 제 각주만 다시 재므로 같은 단에 또 물으면 방금 거절된 행이 붙는다. 빈 쪽에서도 자를 자리가 없으면
     이 조각만 제목 반복을 빼고, 그다음 제목 묶음을 풀어 보통 행처럼 가르고, 병합 칸이 시작하지 못해서면(쪽보다
     높은 줄 안 개체) 그 칸의 위 조각을 비운 채 가르고(`forcedPageEndFill` — 한글도 빈 칸을 쪽 끝까지 세우고 개체를
     다음 단에 놓는다, 실측), 막은 것이 **떠 있는 개체**면 글을 위 조각에 두고 개체만 다음 조각의 맨 위로 보내고
     (실측, 자리 차지·글 앞으로 표와 개체가 같다. 그 병합 칸이 쪽 끝에 걸린 행에서 시작하면 옆의 막힌 보통 칸도 함께 그런다 —
     보통 칸만 막힌 행은 종전대로 그 자리에서 자른다, 남은 격차. 이미 이어진 조각의 맨 위에 있으면 또 보내지 않고 그림은 (줄에 놓였어도) 잘라 잇는다 —
     `HwpTableCellObjectDivider`. 겹쳐 놓은 중첩 표는 앵커가 아니라 그려진 자리로 보고, 문단 아래에 쌓인 중첩 표는
     앵커 글을 남기고 표만 보낸다: 문단째 보내면 행이 끝날 때까지 빈 칸만 이어진다. 남은 글이 없는 조각에 쌓인 표가
     여럿이면 표마다 한 조각씩 간다. 쌓인 표가 어느 문단의 것인지는 자리가 아니라 문단 번호로 안다
     (`HwpNestedTableFrame.stackedParagraph`, PR 리뷰) — 제 문단의 모든 줄보다 뒤, 다음 문단보다 앞이다(`LinePosition.stackedTable`).
     뒤 문단이 음수 문단 간격으로 표만큼 올라오면 상단만으로는 뒤 문단의 것이 되어 앵커 글만 앞 쪽에 남는다), 그래도 안 되면 `fillSegment`의 강제 절단으로 진행한다 — 앞의 단계들이 없으면 병합
     칸이 조각 밖으로 넘치고 나머지는 어디에도 안 그려진다.
     **병합 칸**은 쪽 끝에서 갈린다. 다음 행이 이 쪽에서 시작하지 못해도 그렇고, 그때는 위 조각의
     마지막 행이 쪽 끝까지 늘어난다. 병합 칸의 첫 줄이 안 들어가면 그 칸이 시작한 행부터 함께
     넘어간다 — 끝을 앞으로 물리면 그 자리에 걸친 칸이 새로 생기므로 바닥이 낮은 칸부터 한 번씩만 본다(`openSpans`,
     물릴 때마다 다시 훑으면 엇갈린 칸 4,000행에 18초가 들었다). 아래 조각의 내용이 남은 행들보다 높으면 덮는 마지막 행이 늘어나고(칸 높이 상한
     `HwpTableLayout.maximumCellHeight`까지), 줄이 남아 있으면
     남은 행 높이가 1150 이하라도 버리지 않는다. 그런 칸은 조각마다 또 늘어날 수 있으므로 사이의 행들을 옮겨 만들지
     않고 바뀐 첫 행과 늘어난 높이만 적는다(`HwpTableRows` — 행은 꺼낼 때 옮긴다). 병합 칸마다 다른 행을 늘릴 수 있어 늘어난
     높이는 뒤에서부터 더해 두고 찾는다(`HwpTableRowGrowth`). 행의 상자만 볼 때는
     `rowFrame(at:)`을 쓴다.
     시작하는 칸이 없이 병합 칸에 모두 덮인 행도 그 칸과 함께 갈린다(한글은 그런 행이 있는 문서를 열지 못한다 —
     두 조각의 높이 합이 원래 높이와 같게 두는 방어다).
     **칸 안의 떠 있는 개체**는 글 앞·뒤로 두고 쪽 영역 안으로 제한하지 않았거나 쪽·종이에 걸렸으면 조각의
     높이에도, 행을 가를 수 있는지에도 들지 않는다(`floatsFreeOfContainer`) — 한글은 그런 개체를 칸이 아니라
     표에 붙여 앵커 쪽에 넘친 채 둔다(실측). 우리는 앵커 문단과 같은 조각에 둔다 — 세로 오프셋으로 옮겨
     그려진 자리로 가르면 앵커와 다른 쪽에 선다. 앵커는 세로 자리가 아니라 **문단 순번**으로 안다(`freeOverlays`) —
     높이가 0인 문단은 다음 문단과 상단이 같아 자리로는 못 가린다. 셀 단위 표의 큰 행을 강제로
     자를 때도 같다(`HwpTableCellForcedCut`). 제한한 겹침 개체는
     아래 조각을 키운다(실측). 나누지 않은 칸은 그 개체에 맞춰 키우지 않는데(`growsContainer`, 종전부터)
     한글은 키운다 — 남은 격차다.
     **제목 줄 반복이 켜진 제목 행**은 (셀 단위 나눔에서도) 자르지 않고 묶어 옮긴다 — 다 안 들어가면
     표가 통째로 다음 쪽에서 시작하고, 반복은 제목 행이 다 나온 뒤의 조각부터다. **표 전체가 제목 행이어도
     같다**: 되풀이할 조각은 없지만 한글은 보통 행이면 가를 표를 통째로 다음 단에 놓는다(실측, 자리 차지·글
     앞으로 × 나눔 두 방식). 다음 쪽에 들어가는지는 이 쪽의 각주
     예약을 빼지 않은 본문 높이로 보고, 뒤 단이 같은 각주에 걸리면 쪽까지 넘긴다
     (`advanceColumn(fitting:)` — 드는 높이에 바깥 여백과 되풀이할 제목은 넣지 않는다, PR 리뷰: 빈 단에서는 안 들어가면
     버리므로, 넣으면 여백 없이 들어갈 뒤 단을 건너뛰어 쪽을 하나 더 쓴다. '나누지 않음' 표도 같다. 가드는
     `HwpTablePageEndColumnCapacityTests`). **앞 쪽에서 이어진 각주가 있는 쪽은 맨 위여도 빈 쪽이 아니다**(`isOnBlankPage`):
     각주만 아니면 들어갈 제목·병합 묶음과 셀 단위 행은 그 쪽을 비우고 각주가 끝난 쪽에서 시작한다. 한글도 그 단에
     각주만 남기고 다음 단에 통째로 놓는다(실측). 다만 한글은 다음 단에 각주가 더 남아 있어도 표를 먼저 놓고 각주를 표
     아래 남은 자리에 들어가는 만큼만 싣는데, 우리는 각주가 다 끝난 쪽까지 간다(남은 격차). 셀 단위 나눔은 쪽의 마지막 단이면 **제 각주까지** 들어가는 마지막 행에서
     끝난다(`remainingAfterCellNotes` — 이 단의 후보 행들의 각주 칸이 행 차례로 저장되지 않았으면 행을 더 담을 때 예약이 줄 수 있다: 먼저 저장된 뒤 행의
     각주가 저장된 분할 지점에서 갈리면 앞 행의 각주는 다음 쪽으로 가고, 번호를 하나 가져가면 앞 행의 각주는 라벨이 좁아져 줄이
     줄기도 한다(`VIII` → `IX`, PR 리뷰). 그런 단은 마지막 각주 행 `maximumNoteBreaks`개까지 아래부터 하나씩 보고 그 위는 이분
     탐색이다: `TableCellNotes.growsWithRows(through:)`. 마지막 각주 행이 같은 바닥들은 각주를 다시 재지 않고, 남은 자리를 넘은 각주는 더
     재지 않는다 — 담는 행이 많을수록 각주의 자리가 적어, 각주 행이 수백 개인 쪽도 하나씩 보는 값이 작다. 표를 놓기 전에 모든 행의
     각주를 훑어 두지 않는다: '나눔' 표는 쓰지도 않고, 취소를 묻기도 전에 각주를 모두 조판한다. 가드는 `HwpTableStoredOrderNoteTests`·
     `TableStoredOrderNotePerformanceTests`): 들어갈 행 전부의 각주를 비우면 뒤 본문 행의 큰 각주 때문에 빈 쪽에서도 제목이
     갈리고, 남긴 자리에 되풀이한 제목과 다음 행이 또 놓인다. 뒤에 단이 있으면 **이 쪽의 단들에 놓일 행 전부**의
     각주를 비운다(`heightSparingNotes`) — 각주는 쪽 전체 폭이라 앞 단을 덮는다. 이 단에 들어갈 행까지만 세면 뒤 단에서
     시작하는 행이 제 각주 때문에 다음 쪽으로 가고 그 단이 빈다(PR 리뷰). 비우는 만큼 뒤 행이 밀리므로, 뒤 단까지 실제로
     놓아 보아(`wholeRowPiecesOnThisPage`) 제 각주까지 비우고도 놓이는 행까지만 센다: 이 쪽 어디에도 못 놓일 행 때문에 앞
     단을 비우지 않는다(가드는 `HwpTablePageEndNoteReserveTests`). 그 각주는 **조각마다 실리는 차례로** 잰다(`uncollectedRows(through:placing:)`) —
     칸이 저장된 차례는 조각 안에서만 따르므로, 뒤 단의 칸이 먼저 저장된 표를 한꺼번에 재면 번호가 뒤바뀌어 줄 수가 갈린다. 비우면
     단 경계가 당겨져 두 행이 한 조각에 담기기도 하는데, 그중 갈린 각주가 먼저 저장됐으면 비울 자리가 준다 — 경계가 그대로일 때의
     큰 자리만 보면 앞 단을 덜 채우므로, 그런 표는 한 조각에 담거나 갈린 행에서 끊었을 때의 높이도 작은 것부터 본다(PR 리뷰). 그러느라 첫 묶음이 갈리면 마지막 단처럼 제 각주까지만
     본다. **앞 단이 비워 둔 자리보다 큰 각주를 단 행은 같은 쪽의 뒤 단에
     놓지 않고 다음 쪽으로 보낸다**(`TableCellNotes.fragmentBottom`): 같은 표의 앞 단 조각은 언제나 각주 위에 있다.
     병합 칸의 큰 개체 때문에 첫 행과 함께 담기는 뒤 행의 각주도 그렇다(PR 리뷰).
     한글은 각주를 단마다 놓아 이 제약이 없다(각주 다단 배열 미구현 — 남은 격차).
     반복이 꺼진 제목 행은 보통 행이다. 제목이 너무 커서 반복을
     끄는 판정(`headerRows`)은 쪽의 본문 높이로 본다 — 쪽 중간에서 시작한 짧은 단 묶음의 높이로 보면
     제목 묶음까지 풀려 첫 제목이 갈린다. **되풀이할 수 없어도 처음 한 번은 묶어 옮긴다**: 쪽을 꽉 채우는
     묶음도 한글은 가르지 않고 통째로 다음 단에 놓는다(실측). 바깥 여백까지는 안 들어가면 여백을 버리고
     (`ContinuationFit.refitted`), 쪽보다 큰 묶음은 보통 행처럼 가른다(한글은 넘치게 두고 단마다 되풀이한다 — 남은
     격차). **그런 묶음도 한글은 앵커 단에서 시작하지 않는다**(실측 2026-12-26, 자리 차지·글 앞으로 × 나눔 두 방식 —
     첫 행이 들어갈 자리여도 비워 둔다): 글 앞·뒤로 표는 그대로 따라 다음 단에서 시작해 거기서 가르고
     (`HwpFloatingTableCarry.unplacedHeaderRows` — 남은 제목이 들어가는지는 마지막 제목 행부터 본다: 조각마다 다 훑으면
     쪽 수 × 행 수다), 자리 차지 표는 앵커 자리부터 가른다(`headerRows` — 남은 격차). **쪽 맨 위에서** 여백까지는 안 들어가면 한글은 묶음이든 행 하나든 표를 다음 단에 놓아 그 단을
     비운다(실측). 글 앞·뒤로 표는 그대로 따른다 — 여백이 단을 거의 다 차지해도 남은 자리에 행이 하나라도 통째로
     들어가면 여백을 지키고(실측), 아무 행도 안 들어갈 때만 버린다(자투리마다 자르면 쪽이 폭주한다). 자리 차지 표는 종전대로 그 자리에서 여백을 버린다(남은
     격차). 반복 제목의 높이는 제목 행의 병합 칸 바닥까지 센다.
     **칸 각주**는 '나눔' 표면 전부 표의 마지막 조각이 놓인 쪽에 나오고 앞 쪽은 각주 자리를 비우지
     않는다(`nextPageEndFill` — 30줄 각주도 그렇다). 셀 단위 나눔은 행이 실린 쪽이다
     (`nextWholeRowFill`). 마지막 조각과 각주가 한 쪽에 안 들어가면 한글은 표를 그대로 두고 각주를
     남은 자리에 들어가는 만큼 실은 뒤 나머지를 다음 쪽으로 잇는데, 우리는 표의 **마지막 행까지만**
     다음 쪽에 남겨 각주와 함께 싣는다(`closingFill`, 남은 격차).
     표가 각주에 비우는 자리는 **본문의 절반까지**다(`footnoteAreaLimit`, 구분선 획이 영역 위로 나가는 몫은
     더한다 — `ReservationMetrics.separatorOverhang`) — 흐름 배치의 각주 영역이
     거기서 멈추고 절대 캐시 배치는 본문 아래 남은 자리만 쓰며, 넘치는 각주는 다음 쪽으로 이어진다.
     각주 전체 높이만큼 비우면 쪽보다 큰 각주 앞에서 행이 1pt씩 썰린다(PR 리뷰: 6행 + 16줄 각주가
     50쪽을 넘겼다). 표가 읽는 단 높이(`tableContentHeight`)는 앞서 예약된 각주도 같은 상한까지만 뺀다 — 본문
     글의 `effectiveContentHeight`는 다 빼므로, 그것을 읽으면 앞 쪽에서 이어진 긴 각주 옆에서 단이 1pt가 된다.
     뒤 단을 내다볼 때도 같은 함수를 쓴다. 각주가 있는지는 예약 높이가 아니라 문단으로 본다(`holdsNotes`) — 앞 각주가 갈라져
     새 각주를 못 싣는 쪽에서는 예약이 0이다. 각주를 잴 때는 각주가 있는 칸만 지나간다(`TableCellNotes.notedCellsByRow`) — 단마다
     뒤 단을 내다보며 재므로, 모든 칸을 지나가면 단이 많은 쪽에서 단 수의 세제곱이 든다. **쪽 상한·조각 상한·문서의 몫은
     안전판이라, 걸리면 거기서 그칠 뿐 남은 행을 더 그리려고 배치를 바꾸지 않는다**: 기본값이 만 쪽·표마다 4,096조각이라 병적인
     문서만 닿고, 앱이 낮추는 길도 없다. 마지막 쪽이라고 묶음을 가르거나 제목을 풀거나 각주를 당겨 실으면 규칙이 한 벌 더 생기는데,
     그렇게 해도 문서는 어차피 거기서 끊긴다(그 규칙을 두었다가 PR 리뷰 끝에 걷어 냈다). 그래서 쪽 상한에 걸린 문서는 상한이 없을 때의
     앞쪽 쪽들 그대로고, 넘겨 둔 행과 표가 끝나는 쪽에 실을 각주는 상한 뒤에 있어 문서에 없다. 조각의 한도에서 그친 '나눔' 표의 각주는
     그린 행의 것만 **다음 쪽**에 싣는다 — 그 조각들은 각주 자리를 비우지 않았다. 한도에 이 쪽에서 걸릴 수 있으면(`mayStop`) 표가 여기서
     끝난다고 내다보지 않고 끝을 다음 쪽에 남긴다(`heldPage`): 뒤 단에서 끝내며 각주를 실으면 앞 단의 조각을 덮는다. 상한을 확정한
     뒤의 조각은 만들지 않고, 만들어 보느라 각주를 재지도 않는다(`dropsNextPiece` — 첫 조각만 낸다: 표가 놓인 쪽을 알려야 한다). 가드는 `HwpTableLimitTests`.
     어느 행까지의 각주 자리는 그때마다 그 범위를 **싣는 차례로** 다시 잰다(`notesHeight`) —
     번호는 칸이 저장된 차례라, 행 차례로 이어 재면 행이 섞여 저장된 표에서 번호 폭과 줄 수가 실제와 달라진다. 뒤 단은 실제 배치와 같은 순서로 본다: 못 시작하면 다음 쪽에서
     시작할 때만 그 단을 건너뛰고, 아니면 제목 반복을 빼거나 강제로 자른다(`forcedFill`). 한 조각에서 버린 바깥
     여백은 뒤 조각에서도 버린 채다 — 되살리면 끝날 표를 안 끝난다고 보아 각주 자리를 비우지 않는다.
     **뒤 단에 오는 본문 각주는 앞 단의 표를 밀지 않는다** — 한글은 2단에서도 앞 단의 표를 바닥까지 채우고
     각주를 참조가 있는 단에만 놓는다(실측). 우리는 각주를 쪽 전체 폭에 놓아 앞 단의 바닥을 덮는데, 앞 단에 글만
     있어도 같은 `main`부터의 격차다(각주 다단 배열 미구현). 고칠 곳은 표를 자르는 자리가 아니라 각주 배치다.
  5. **칸 안 글 앞·뒤로 중첩 표** — 문단 기준 + 쪽 영역 제한이면 문단 상단에서 오프셋 + 바깥
     여백만큼 들어가 겹쳐 놓이고 뒤 글을 밀지 않으며, 칸은 표 바닥 + 아래 바깥 여백까지 자란다
     (`HwpTableLayout.NestedOverlay`). 문단 상단은 글의 상단이 아니라 **문단 위 간격을 두기 전**의 자리다(PR 리뷰; 한글 12.30 실측
     2026-12-26: 위 간격 20pt면 표가 글보다 20pt 위, −16pt면 16pt 아래). **음수 세로 오프셋은 0으로 본다**(한글 12.30 실측
     2026-12-28: −5·−20·−40·−80pt, 위 바깥 여백 0·15pt, 글 앞·뒤로 모두 오프셋 0과 같은 자리) — 그대로 올리면 앵커가 다음
     조각의 맨 위에 갈 때 표가 쪽 밖에 그려진다(PR 리뷰). 본문의 떠 있는 표도 한글은 같은데(같은 날 실측) 우리는
     올려 그린다(`main`부터의 격차). 음수 문단 간격이 줄들보다 커서 문단의 높이가 0보다
     작아도 표와 글은 제자리다 — 칸·글상자 문단의 상자는 `HwpContainerContentExtent.lineBox` 하나가 만들고 높이를 0에서
     멈춘다. `CGRect`는 음수 높이를 뒤집어 읽어 `minY`가 글이 그려지는 원점보다 위가 된다(가드 `HwpNegativeParagraphHeightTests`). 그리는 순서와 히트는 다른 떠 있는 개체와 같은 평면·zOrder를
     따른다. 가로는 바깥 여백까지의 상자를 정렬한다(`NestedOverlay.originX`, PR 리뷰; 한글 12.30 실측 2026-12-26): 기준은
     단·쪽이면 칸 여백 안쪽, 문단이면 거기서 문단 좌우 여백을 뺀 폭, 종이면 칸 여백까지 든 칸 전체다. 오프셋은 오른쪽·바깥쪽
     정렬에서만 왼쪽으로 가고, 칸보다 넓은 표는 정렬한 그대로 넘친다. 가드는 `HwpTableNestedOverlayAlignmentTests`. 본문의
     오른쪽 정렬 표도 한글은 오프셋만큼 왼쪽에 놓는데(같은 날 실측) 우리는 오른쪽으로 옮긴다(`tableOriginX` — `main`부터의
     격차). 쪽 끝에서 가를 때는 앵커 문단과 함께 움직인다(`HwpNestedTableFrame.Overlay.paragraph`, 문단 순번 — 오프셋
     때문에 표가 뒤 문단보다 아래에 있을 수 있다). 단보다 큰 행의 강제 절단도 같다: 표가 절단선에 걸치거나 그
     아래면 절단선을 앵커 문단 위로 올린다(`lineAlignedCut`). 앵커의 위 간격 때문에 표가 글보다 위에서 시작하면 표 위로 올린다 —
     앵커가 절단선 아래여도, 절단선이 앵커의 첫 줄 베이스라인 위를 지나도 그렇다: 글을 따라 내려간 표가 아래 조각의 상단 위에 그려진다(PR 리뷰). 앵커가 칸의 첫 문단이면 위에 남길 것이 없어 앵커는
     두고 표만 그려진 자리의 조각에 둔다 — 위 간격 안에서 잘려 앵커 글이 통째로 아래로 갈 때도 같다(`Divider.isTied`, PR 리뷰). 제한이 없는 표를 한글은 바깥 표의 왼쪽 위에 놓고 칸을 키우지 않는데, 한 문서로만 재서
     종전대로 쌓는다.
  **범위 밖(실측했으나 그대로 둔 것)**: 나눔 없는 자리 차지 표가 안 들어갈 때 한글은 앵커 글과 뒤
  본문을 이 쪽에 남긴다 · 쪽에 들어가는 글 앞·뒤로 표의 바깥 여백 · 칸 안 자리 차지 표는 문단 글
  앞에 놓인다 · 떠 있는 그림·도형이 본문 하단을 넘을 때(미실측, 종전대로 흐름째 넘긴다) · 칸 안
  글 앞·뒤로 중첩 표도 한글은 행 단위로 나누는데 우리는 가르지 않는다 · 그 중첩 표가 쪽 끝에 걸리면 한글은
  앵커 줄을 앞 조각에 두고 표만 다음 조각 맨 위로 보내는데 우리는 앵커 문단째 옮긴다 · 셀 단위 나눔에서 단보다
  큰 행을 한글은 가르지 않고 다음 단에서 넘치게 두는데 우리는 잘라 진행한다(종전부터) · 쪽 영역 안으로 제한한 떠 있는
  도형이 쪽 끝에 걸리면 한글은 글을 줄 단위로 나누고 도형만 다음 조각 맨 위로 보내는데 우리는 행째 넘긴다 · 글 앞·뒤로 표의 칸 각주는
  수집하지 않는다(한글은 앵커 쪽 하단에 낸다 — 종전부터의 격차) · 이월한 단에 뒤늦게 각주가 오면 한글은
  조각을 각주 위에 겹쳐 두는데 우리는 각주 영역 위까지만 놓는다 · 저작한 행 높이가 내용보다 작으면 한글은 위
  조각의 상자를 쪽 끝이 아니라 마지막 줄 아래(저작 높이가 더 크면 그 높이)에서 닫는데 우리는 언제나 쪽 끝까지
  채운다(한 줄 이내의 차이 — 자르는 코드가 저작 높이를 모른다) · 자리 차지 표는 제목 + 첫 행이 빈
  단에 다 안 들어가면 그 조각의 제목을 되풀이하지 않는데(`ContinuationFit.refitted`, 종전부터) 한글은
  한 줄이라도 들어가면 되풀이한다 · 반복 제목의 병합 칸이 본문 행까지
  내려오면 한글은 덮는 행까지 되풀이한다 · 헌법주석 485쪽 조각은 한글보다 약 17pt 짧다(표 위 캡션을
  첫 칸에 겹쳐 그리는 별건).
- **흐름 배치 문단의 자리 차지 표는 글줄 앞에 흘린다** (#190, `appendTablesPrecedingText`).
  다단 밴드는 절대 캐시 모드라도 흐름 배치(`appendParagraphAcrossColumns`)를 타고 캐시
  없는 문단도 그렇다 — 그런 문단에는 띠(캐시 간격)가 없으므로 판정이 아니라 **순서**가
  답이다: `processParagraph`가 `placeParagraphText` **앞**에서 `precedesParagraphText`
  (띠 판정과 같은 술어 — 자리 차지·세로 기준 문단·오프셋 0·바깥 여백 넷)에 맞는 표를
  `appendTableSegments`로 먼저 흘리고 글줄이 그 뒤를 따른다. 두 경로의 갈림은
  `absoluteCacheRuns(for:)` 하나가 소유한다 (배치와 판정이 같은 술어). 놓은 서수는
  `tablesPlacedBeforeText`(열쇠는 그 문단의 `HwpParagraphPath`)에 남겨 문단 단위 방출과
  진단(`controlsPlacedBeforeParagraphEnd`)이 건너뛴다 — 진단 쪽은 표의 첫 조각이 **실제로
  놓인** 쪽(`appendTableSegments`의 반환값)이다(조각을 내기 전에 쪽을 넘길 수 있어 놓기 전
  값은 한 쪽 이르다). **측정 앞에 놓는다**: 표가 단·쪽을 넘기면 글줄은 그 단 폭으로 재야
  하고(비등폭 단), 표 셀 각주가 번호를 먼저 가져가므로 본문 각주 참조 미리보기도 그 뒤
  카운터로 구워야 참조와 각주가 같은 번호를 쓴다(PR 리뷰 — 뒤에 놓으면 참조 1)·각주 2)).
  글줄이 표 뒤에서 쪽에 안 들어가면 종전대로 문단을 다음 쪽에서 다시 처리하되
  `appendTablesPrecedingText`가 같은 문단이면 건너뛰어 표가 두 번 놓이지 않고, 글줄은 그
  쪽의 쪽 번호·각주 카운터로 다시 재어진다. **그 재시도는 문단 진입 처리 — 구역 시작·쪽
  나누기 확정(`flushPageBeforeProcessing`), 구역·단 정의, 새 번호 지정 — 를 되풀이하지
  않는다**(`isRetryingParagraphWithPlacedTables`) — 첫 시도에서 이미 적용됐고 표가 그 상태로
  쪽을 넘겼다. 되풀이하면 구역 시작 번호가 다시 놓여 쪽 번호가 7·7이 되고(구역 첫 문단의
  표가 쪽을 채운 경우 — 종전엔 구역 첫 문단이 빈 쪽에서 재시도될 일이 없었다), 새 번호 7을
  셀 각주가 쓴 뒤 본문 각주가 다시 7)을 받으며, 구역 시작의 미주 확정이 표 셀의 미주를 새
  쪽 머리에 낸다(PR 리뷰 2·3차). 표를 놓지 않은 문단의 재시도는 종전대로 되풀이한다(아직
  아무 번호도 소비되지 않아 무해하고, 쪽마다 새로 시작하는 문서는 `cacheCurrentPage`의 리셋
  뒤 다시 적용돼야 한다). **새 쪽 번호 지정의 보류 리셋은 문단의 첫 콘텐츠가 쪽에 놓이는
  지점에서 확정한다**(`applyPendingPageNumberReset` — 글줄 `appendBlock`과 표 조각
  `appendTableSegmentBlock`이 같은 지점) — 표가 먼저 놓이는 문단은 표의 첫 조각이 실린
  쪽부터 새 번호가 이어진다(PR 리뷰 3차: 새 쪽 번호 9 + 두 쪽 표 → 9·10·11, 글줄에서만
  확정하면 1·2·9). **표보다 앞선 쪽 장식(머리말·꼬리말·쪽 번호 위치·감추기)은 표의
  첫 조각이 놓이는 순간 등록한다**(`pendingChromeRegistration` → `appendTableSegmentBlock`의
  `registerPageChromePreceding` → `chromeRegisteredBeforeText`, 글줄 뒤 방출은 그 서수를
  건너뛴다) — 종전 순서(서수 순 등록 뒤 표 흐름)를 지켜 표가 실제로 시작하는 쪽부터 장식이
  실린다(PR 리뷰: 쪽 번호 컨트롤 뒤 10행 표에서 첫 쪽 번호가 빠지고 둘째 쪽이 `- 2 -`).
  놓기 **전**에 등록하면 첫 행이 안 들어가 쪽을 넘길 때 문단이 없는 앞 쪽이 그 장식으로
  확정된다(PR #212 리뷰: 쪽 끝 문단의 번호 컨트롤 + 표가 다음 쪽으로 가는데 앞 쪽에 `- 1 -`).
  표 뒤의 장식은 종전대로 글줄 뒤 방출이 등록한다. **개요의 시작 쪽도 같은 지점**이다 —
  `appendTableSegmentBlock`이 `currentParagraphFirstPlacedPage`를 잡고 재시도에서 지우지
  않으므로 제목 문단의 표가 1쪽부터면 목록도 1쪽이다(글줄의 3쪽이 아니라; 루트 AGENTS
  "쪽 기준이 둘이다"). **조각을 하나도 안 낸 표(행 없는 표)는 놓인 것이 아니다** —
  `appendTableSegments`가 nil을 돌려주면 서수를 기록하지 않아 문단 위 간격을 걷지 않고 띠도
  닫지 않는다(종전 경로가 그대로 처리한다). **여백이 빈 단마저 소진하면 여백을
  버린다**(`TableFlowMargins.fitting`: 첫 행 + 위·아래 여백 > 용량) — 제목 행 반복을 끄는
  #13과 같은 폴백으로, 그대로 두면 가용 높이가 음수가 돼 splitter가 0 높이 조각을 상한까지
  낸다(PR 리뷰: 본문 200.8pt·행 30pt·여백 110 + 110pt → 4,098쪽). 용량은 진입 때
  **빈 단 높이**(`currentColumnFrame.height`, 이 쪽의 각주 예약을 빼지 않은 값)이고 —
  `effectiveContentHeight`로 재면 앞 문단의 각주 예약 때문에 다음 쪽에 정상적으로 들어갈
  여백까지 잃는다(PR 리뷰 3차: 각주 80pt 뒤 행 100pt + 여백 30·30) — 조각 루프가 단·쪽을
  넘긴 뒤에는 **넘긴 쪽의 예약을 뺀 용량**으로 여백과 남은 높이를 다시 잰다(종전엔 앞 쪽의
  `freshPage`를 그대로 써 앞 문단 각주만큼 덜 채웠고, 여백과 만나면 들어갈 행을 잘랐다).
  이월한 쪽의 예약이 여백까지 못 담으면 남은 조각은 여백 없이 흘린다. **나누지 않는 표
  (`appendWholeTable`)는 원자 단위가 표 전체**라 첫 행 기준 폴백을 지나도 표 + 여백이 목적지에
  안 들어갈 수 있다 — 넘긴 뒤 목적지 용량으로 다시 재어 여백만 버린다(PR #212 리뷰: 190pt 표
  + 여백 10·10이 위 여백만큼 아래 여백·각주 자리로 넘쳤다). 그 높이는 띠 판정과 같이 **방출할
  블록**(`HwpTableSplitter.segmentFrame`)으로 잰다 — `rowFrame.maxY` 최댓값은 셀 간격 표에서
  첫 행 앞 간격을 더 담아(32.83 vs 30) 딱 들어가는 여백을 버리거나 이르게 넘긴다(PR #212
  리뷰 4차). 반면 본문 각주 예측(`anticipatedFootnoteHeight`)은 `.table`을 건너뛰므로 글줄 앞
  표의 셀 각주가 `effectiveContentHeight`와 예측에 **이중 계상되지 않는다**(같은 라운드의
  지적은 이 술어를 놓친 것 — 프로브로 반증). 그 판정은 **이 표 자신의 셀 각주
  예약**(`notesHeight(_:through:)`, 분할 경로의 `remainingAfterCellNotes`와 같은 시산)도
  미리 넣는다 — 수집이 놓기 직전이라 그 뒤에 재면 예약 전엔 들어가고 예약 뒤엔 안 들어가는
  표가 각주 자리로 넘친다(PR #212 리뷰 2차: 2행 표 + 셀 각주 48pt + 여백 30·30이 17pt 겹쳤다).
  **여백과 제목 행 반복(표 76 bit 2)의 판정도 쪽마다다** — 진입 때는 빈 쪽의 단 높이
  (`currentPageGeometry.contentFrame.height`)로 폭주(#13)만 막고(쪽 중간에서 시작한 짧은 단 묶음의 높이로 재면 다음 쪽으로 간
  표가 여백을 잃는다, 가드 `HwpTablePageEndColumnCapacityTests`), 단·쪽을 넘긴 조각은
  `refitContinuation`(`ContinuationFit` — 표의 여백 + 이 조각의 제목 행 반복)이 넘긴 쪽의
  예약을 뺀 용량으로 제목 행 → 여백 순으로 다시 재어 안 들어가는 것만 그 조각에서 뺀다 — 되풀이하지 못한
  제목의 몫까지 빼고 여백을 견주면 들어가는 여백까지 잃는다. 제 각주 때문에 어차피 갈리는 병합 묶음은 그 높이가 아니라
  지킬 첫 행에 맞춘다(`firstGroup`, 가드 `HwpTablePageEndRefitTests`, PR 리뷰). 진입
  쪽의 `tableContentHeight`로 표 전체의 반복을 끄면 앞 문단의 큰 각주가 남은 쪽에서
  시작한 표는 첫 조각이 바로 넘어가는데도 뒤 쪽의 제목이 전부 사라진다(PR #212 리뷰 2차).
  다시 잴 때는 언제나 조각이 들고 온 값에서 시작한다 — 각주로 좁은
  단에서 버린 여백·제목을 넓은 다음 쪽이 물려받으면 안 된다. **빈 단이면 첫 조각도 같은 재평가를
  거친다**: 쪽 맨 위의 표만 빼놓으면 여백을 든 채 제목·병합 묶음을 가른다.
  **넘김 경로는 둘이고 둘 다 같은 재평가를 거친다** — 조각 루프의 넘김과 셀 각주 예약의 넘김
  (`remainingAfterCellNotes`, 그 조각의 예약을 `reserved`로 뺀 용량). 후자만 낡은 여백을
  들면 여백만 버리면 통째로 들어갈 행을 잘라 조각과 쪽이 는다(PR #212 리뷰 3차: 행 100 +
  예약 78 + 여백 30 → 92.6 + 7.4). 진단(`collectUnsupported`)의 쪽은 종전대로 문단이
  **들어선** 쪽(`paragraphFirstPage`, 표를 놓기 전에 포착)이고 표의 첫 조각 쪽을 따르는 것은
  개요뿐이다(루트 AGENTS "쪽 기준이 둘이다"). `appendTablesPrecedingText`의 표 순회는 취소를
  보고(`where !Task.isCancelled`) 앞선 장식 훑기는 `chromeScannedBefore`부터 이어 O(N)이다.
  **바깥 여백은 조각마다 든다** (`TableFlowMargins`): 조각은 위 여백 뒤에서 시작하고 아래
  여백을 남기며 — 이어지는 단·쪽의 조각도 단 상단 + 위 여백에서 선다 — 아래 여백은 적합
  판정에도 든다. 글줄 뒤 흐름 배치(종전 경로·어울림 등)는 여백을 실측하지 않아 `none`이다.
  **글줄 앞에 표를 놓은 문단은 저작 문단 위 간격을 쓰지 않는다** — 표 앞에도, 표와 글줄
  사이에도 없다(`placeFlowParagraph`가 `paragraphHeight`와 측정 프레임에서 함께 걷어
  `heightIsMeasured` 판정이 그대로다). 블록 배열 순서는 표 → 글줄이다(2단 실물의 컨트롤
  문자가 글줄 앞에 있다).
  **실측**(한글 12.30, `line-shapes` 2단 HWP/HWPX + 합성 변이 7종의 PDF, 2026-09-16):
  1단 마지막 줄 끝 659.20 → 표 662.03(위 여백 2.83)부터 7행 89.74 → 2단 상단 99.20 +
  2.83 = 102.03부터 10행 128.20 → 글줄 233.06(= 캐시 `vertpos` 13386 = 283 + 12820 +
  283). 아래 여백 600(6pt)이면 7행째(남은 5.05pt)가 다음 단으로 가고, 위 여백 1000이면
  2단 조각이 109.20에서 서며(여백 값 자체가 되풀이된다), 문단 위 간격 20pt는 표에도
  글줄에도 나타나지 않았다(같은 간격을 준 보통 문단은 20pt 내려간다). 고치기 전에는
  글줄을 1단 659.20에 먼저 놓고 표를 6행/11행으로 갈랐다(fidelity 0.0067).
  **범위 밖**: 어울림(`square`)·오프셋 있는 표·비표 개체(그림·도형)는 종전대로 글줄 뒤
  흐름이다. 표 x(#161부터 남은 바깥 왼쪽 여백 2.83pt)는 #254에서 앵커 규칙의 가로 자리로
  바뀌었다 (아래 "넓은 표·흐름 표의 가로 자리").
  **실측**(한글.app 12.30이 저장한 PDF, `numbering-sequence` 3쪽, 쪽 상단 기준 pt):
  표 잉크 133.88~147.12(테두리 stroke 포함) — 우리 블록 134.03~146.85, `5.` 줄
  151.12~158.50(우리 줄 상자 149.68~165.68), `6.` 166.88~174.38(165.68~181.68).
  고치기 전에는 표를 165.68에 방출해 `6.`과 12.82pt 통째로 겹쳤다.
  **가로**: 같은 PDF에서 표 잉크 x는 87.75~507.75이고 우리는 #254 전까지 85.04~504.58
  이었다 — 차이 2.83pt = 바깥 **왼쪽** 여백(283 HWPUNIT)을 흐름 표 배치가 반영하지 않았다.
  #254부터 87.87~507.41(테두리 중심 기준 — 잉크는 획 폭만큼 더 넓다)
- textWrap ∈ {behindText, inFrontOfText}: 기준(쪽/단/문단) + 오프셋 위치에 배치, 흐름 소비 없음 — **text 블록과 겹칠 수 있음**. 본문 하단을 넘는 표는 나눠 잇는다 (위 "쪽 끝에 걸린 표")
- 오프셋은 `Int32(bitPattern:)` 으로 읽는다 (음수 허용; `points(fromHwpUnitU:)` 금지)
- **넓은 표·흐름 표의 가로 자리** (#254). 한컴오피스 한글 12.30(build 6523)이 내보낸 PDF로
  확정한 규칙이다 (2026-10-05, 합성 HWPX 9종 · 표본 132개 — 로컬 `probes/254`, 회귀 핀은
  픽스처 쌍 `wide-tables`의 `FixtureWideTableTests`).
  - **표는 놓이는 자리의 폭으로 줄이지 않는다** — 본문·단·문단·셀·각주·글상자보다 넓은 표를
    저작 폭 그대로 그려 넘긴다(종이 밖까지). 표 폭은 **칸 폭 합**(+ 셀 간격)이고 공통 속성의
    저작 폭은 보지 않는다(한글은 다시 저장할 때 그 값을 칸 합으로 고친다). 크기 기준이
    상대값이면 저장값과 무관하게 **기준 폭 100%**이고 차이는 첫 칸이 흡수한다 — 한글이 다시
    저장한 파일은 그 폭을 HWPUNIT 절대값(문단 기준·42520)으로 싣고 기준은 그대로 두므로
    퍼센트로 읽으면 기준 폭의 4.25배다. 칸 폭은 **배치가 받아들인 셀**(`acceptedCells`)에서
    배치된 칸으로 읽는다 — 셀 배열의 주소를 그대로 읽으면 배치가 버리거나 다른 칸으로 옮긴
    셀의 폭이 표 폭을 정한다(#254 PR 리뷰). 칸 하나라도 1pt 하한에 걸려 칸 합이 선언 폭을 넘으면
    바깥 폭이 그린 칸을 덮는다(`coveringWidth` — 비례 배분·빈 칸 채우기·셀 간격을 뺀 안쪽 폭의
    하한 모두, 한글 미실측). 규칙의 소유자는 `HwpTableLayout.resolvedWidths`이고
    줄 예약(`HwpTextRunBuilder.inlineObjectReservation` → `HwpTableLayout.reservedWidth`)이
    같은 값을 쓴다 — 한글은 예약한 폭 그대로 그린다(종전에는 예약 450·그림 425.2pt였다).
    상대 기준 표의 예약 열쇠는 저장값 대신 100%(`fullBasisWidthRaw`)를 실어 다른 단으로 다시
    풀어도 그 단 폭이 된다. 다만 그 단에서 칸이 1pt 하한에 걸리면 표는 기준 폭보다 넓게
    그려지므로, 조각이 다른 단으로 이월될 때는 `HwpPaginator.rescaledInlineTableHeights`가 그 단에서
    다시 조판한 바깥 폭으로 예약 폭도 고친다(높이와 함께 — #254 PR 리뷰).
  - **줄보다 넓은 줄은 문단 정렬과 무관하게 줄 시작**(문단 왼쪽 여백 + 첫 줄 들여쓰기)에서
    시작해 오른쪽으로만 넘친다 — 가운데·오른쪽·양쪽·배분 정렬 모두. 글자처럼 취급 표에서
    확인했고 사각형 같은 다른 개체도 같다(한글은 개체 뒤 글자를 다음 줄로 보내고 그 줄은
    정렬대로 놓는다). **개체 줄에 한정한 규칙이 아니다** — 나눌 수 없는 글자 하나가 줄보다 넓은
    글줄(문단 폭 125.2pt의 150pt '가', 칸 폭 40pt 셀의 60pt '다')도 한글은 세 정렬 모두 줄
    시작에 둔다(#254 PR 리뷰 실측 — 리뷰는 개체 줄로 좁히자고 했으나 그러면 CT 정렬 오프셋대로
    가운데 −10.2·−9.1pt, 오른쪽 −20.3·−18.2pt 어긋난다). 공유 줄바꿈 코어
    (`HwpLineBreaker.overflowStartAligned`)가 CT의 음수 정렬 오프셋을 줄 시작으로 고치므로
    측정(줄 앵커)·렌더(글리프·선택)가 함께 따른다. 개체가 넘치게 한 줄은 slight-overflow 한 줄
    허용(`HwpDrawnTextLayout.slightOverflowLineMetrics`)에서도 빠진다 — 그 허용은 글꼴 차로 살짝
    넓어진 **글줄**의 것이고, 개체 예약 폭의 합이 첫 줄 가용 폭(컨테이너 폭 − 줄 시작 − 오른쪽
    여백)을 넘으면 nil이다. 개체가 가용 폭 안에 들어도 **글자 몫만 허용 배율로 잰다** — 글자 몫(자연
    폭 − 개체 폭)이 개체가 남긴 폭(가용 폭 − 개체 폭)의 1.06배를 넘으면 nil이다(#254 PR 리뷰). 줄
    전체로 재면 가용 폭을 다 채운 표 뒤 짧은 글자가 남은 폭 0에도 한 줄로 접혀 표 오른쪽 밖에 그려졌다
    — 한글은 단·문단 기준 100% 표와 절대 425.2pt 표 뒤 '뒤', 420pt 표 뒤 '뒤뒤'를 다음 줄(왼쪽 정렬
    85.08pt, 가운데 정렬은 다음 줄 가운데 292.8pt)에, 415pt 표 뒤 '뒤'만 같은 줄 500.04pt에 둔다
    (`probes/254/review` so254-suffix). **글자 하나가 넓은
    글줄은 아직 그 허용에 걸린다(남은 차이)** — 개행 없는
    한 줄 문단에서 글자 하나가 컨테이너 폭을 6%(`slightOverflowWidthRatio`) 이내로 넘으면 공유
    코어가 아니라 그 허용이 맡아 CT 정렬 오프셋을 받고 문단 왼쪽 여백을 잃는다. 한글은 그 띠도
    줄 시작이다(#254 PR 리뷰 후속 실측 `probes/254/review` so254-glyph2: 칸 폭 40pt 셀의 42pt
    '다'(40.74pt) 세 정렬 모두 85.08pt — 우리 가운데 −0.37·오른쪽 −0.74pt, 본문 425.2pt의 440pt
    '가'(426.8pt)는 85.08pt — 우리 −0.8·−1.6pt, 왼쪽 여백 20pt면 105.12pt — 우리 85.04pt). 고치려면
    그 허용이 나눌 수 없는 글자 묶음이 가용 폭보다 넓은 줄을 공유 코어로 보내야 한다(미착수).
  - **자리 차지·어울림 표는 앵커 규칙의 가로 자리다** (`HwpPaginator.flowTableOriginX`) — 가로
    기준(종이·쪽·단·문단 — 문단은 단 + 문단 왼쪽 여백, 폭은 문단 폭)·정렬·오프셋으로 놓고,
    정렬은 바깥 상자(표 + 좌우 바깥 여백)로 하며 표는 왼쪽 여백만큼 들어간다. 기준보다 넓으면
    정렬대로 넘친다 — 가운데는 양쪽, 오른쪽은 왼쪽으로(700pt 표 오른쪽 정렬 −189.72pt). 종전에는
    정렬·오프셋·여백과 무관하게 단 왼쪽이었다(#161부터 남은 2.83pt가 그 여백이다). 쪽·단을
    넘긴 조각은 그 단에서 다시 잰다. **최상위 문단의 표만**이다 — 글상자 안 문단의 표는 그
    글상자 기하를 모르는 채 본문 흐름에 놓이므로(기존 격차) 종전대로 단 왼쪽이고, 줄 앵커를 못
    얻은 글자처럼 취급 표도 단 왼쪽이다. 각주·미주 안 표는 수집기(`HwpParagraphObjectCollector.
    table`)가 같은 바깥 상자 규칙을 문단 rect에 쓴다.
  - **범위 밖(기존 격차)**: ① 한글은 셀·글상자 안 표의 칸 가운데 그 컨테이너의 오른쪽 경계
    **밖에서 시작하는** 칸을 그리지 않는다(시험 칸은 경계를 넘겨 그리고 기준 칸은 통째로 없다) —
    우리는 그린다. ② 셀 안 표는 종전대로 문단 아래 셀 왼쪽에 쌓는다(한글은 글자처럼 취급이면
    줄 안, 자리 차지면 정렬 자리 — #214 초안의 셀 안 표 쌓임과 같은 축). ③ 글상자 안 표는 본문
    흐름에 놓인다. ④ 단 나누기(문단 머리 bit 3)를 따르지 않는다. ⑤ 쪽을 넘는 자리 차지 표
    (절대 캐시 문단의 40행 표)가 다음 쪽에서 시작하던 것은 빈 앵커 문단에 한해 고쳤다(위 "쪽 끝에
    걸린 표" 3) — 앵커 글이 보이는 문단은 글줄 뒤에서 시작한다. ⑥ 각주 번호(`6)`) 뒤 같은 줄에 놓인 글자처럼 취급 표는 시작 자리가 한글과
    1.0~1.1pt(한컴 글꼴)·3.8pt(결정론 글꼴) 다르다 — 각주 번호 폭의 별건이고 수정 전후 같다.

## Paint list

- `HwpPaintCommand` = `@unchecked Sendable` enum. CF/NS 참조 타입을 담기 때문에 자동 Sendable 불가. enum case는 가로챌 init이 없어 **소유권 경계에서 동결**한다 — `HwpLaidOutParagraph.init`이 `NSAttributedString`을, `HwpShapeGeometry.init`·`HwpBorderSet.Edge.geometry`(셀 테두리 경로, #191)가 `CGPath`를 복사본으로 저장한다 (mutable 서브클래스를 그대로 retain하면 Hashable 불변성·actor 경계 안전성이 깨진다). 새 참조 타입 payload를 추가하면 그 생산 지점에서 같은 복사를 해야 한다. 소유권 경계를 거치지 않고 **painter가 `.drawText`를 직접 만드는 경로도 마찬가지** — `HwpMemoPanelPainter`는 헤더를 `NSMutableAttributedString`으로 조립한 뒤 `NSAttributedString(attributedString:)`로 동결해 싣는다. 이제 actor 안전성 말고 **소비자**도 생겼다: HwpKitNative의 줄 배치 캐시가 문자열 신원 (`===`)으로 조판 결과를 재사용하므로 "신원이 같으면 내용도 같다"가 전 생산 경로에서 성립해야 한다 (깨지면 조용한 오조판)
- 케이스: `fillRect` / `strokeRect` / `drawText` / `drawPath` / `drawImage` / `drawImageReference(binItemId:rect:)` / `drawPlaceholder` / `hyperlink`
- `drawImageReference` 는 비트맵을 운반하지 않는다 — HwpKitNative 의 `HwpPageImageProvider` 가 `HwpImageStore` + `HwpImageCache` + `HwpImageAdapter` 로 지연 디코딩
- **`HwpPage.==` / `hash` 에 `paintList` 는 들어가지 않는다** (#72) — size·margins·blocks·pageNumber 와 메모 패널 기하 (width·contentHeight) 로만 판정한다. 본문 paint 커맨드는 blocks 의 파생값이고, CF payload 는 Equatable 이 아니라 개수 말고는 비교할 수단도 없었다. 렌더 결과 비교용으로 쓰지 말 것 — 여기서 같다는 것은 조판 구조가 같다는 뜻이다. 이 동등성은 렌더 갱신뿐 아니라 **선택 지오메트리 재생성과 검색 재스캔 생략** (`HwpSelectionController` → `HwpSearchController.isEquivalentRefresh`) 의 입력이기도 하다. 가드는 `HwpPageEqualityContractTests` — paint 항이 빠졌다는 것뿐 아니라 **남은 항이 여전히 판별한다**는 것 (blocks·pageNumber·메모 패널 기하) 과 위 두 소비자에 닿는 것까지 함께 잠근다. 종전 `paintList.commands.count` 항을 잠그는 테스트는 저장소 전체에 0건이라 그 항은 빼도 넣어도 아무것도 빨개지지 않았다
- **메모 (댓글) 풍선**: `HwpPage.memoPanel` (`HwpMemoPanel` — 폭 + 패널 로컬
  paintList)에 분리 저장 — 종이 밖 오른쪽 패널이라 페이지 paintList/PrvImage
  정합에 영향 없음. 내용은 CoreHwp `HwpParagraph.memoParagraphArray` (MEMO_LIST
  뒤 문단 자식), 작성자/시각은 memo 필드 `HwpMemoFieldParameter` (fields[2]/[3] =
  FILETIME low/high — `HwpPaginator.memoDateText`). 풍선 그리기는
  `HwpMemoPanelPainter` (연녹색 풍선 + 작성자·시각·"댓글" 헤더 + 본문 + 점선
  연결선 — 한글.app 편집 뷰 실측). 앵커 텍스트는 run builder가
  `memoAnchorRanges` (필드 시작 extended ~ 필드 끝 inline 4)로 연녹색 음영
  (  `HwpAttributedStringKey.shadeColor`). 네이티브 뷰가 페이지 오른쪽에 투명
  `HwpPageLayer`로 그린다 (`memoPanelLayers`)

## 링크 클릭 띠 (#233)

`hyperlinkRegions`가 내는 링크 rect의 **세로 범위는 글꼴 지표가 아니라 한글의 줄 클릭 띠**다
(`HwpDrawnTextLayout.ClickBand`) — 줄 상자 상단(베이스라인 − 앵커)부터 그 줄의 **줄 전진량**
(`HwpLineAdvance.advanceParts`의 `line` — 문단 사이 간격 제외)까지, 곧 다음 줄 상자 상단까지다. 가로는
종전 그대로 run 진행 폭 구간이다 (#201). 종전의 CT `ascent`·`descent` 상자는 10pt 링크와 한 줄인
40pt 문단 끝 글자·책갈피를 몰라(CT 줄을 안 키운다) 줄 상자 바닥에 붙는 밑줄(#226)과 글자·밑줄
사이 빈칸이 영역 밖이었고, 40pt 그림 줄은 위로만 커졌다.

- **오라클은 한글 편집 화면의 클릭이다** (12.30.0 6446, 2026-09-26, 155%). 링크를 한 줄씩 번갈아
  왼쪽·오른쪽 칸에 둔 합성 HWPX를 칸마다 위→아래로 이분 탐색했다(±0.25pt) — 링크가 있는 줄과
  그 칸이 평문인 이웃 줄이 맞닿으므로 열림→안 열림 전이가 곧 띠 경계다. 로컬 URL이면 연결 실패
  대화상자에 URL이 찍혀 어느 링크가 열렸는지 읽힌다(다른 도메인은 URL 없는 보안 대화상자다).
  결과: 줄 사이 경계 = 다음 줄 상자 상단(10pt 160% 상자 바닥 +6.0 — 실측 +5.8…+6.1, 40pt 문단 끝
  글자·책갈피·글자 줄 +24.0 — 실측 +23.9…+24.1, 40pt 그림 줄 +6.0 — 실측 +6.3, 여분은 글자 상자
  기준), 문단 아래·위 간격 띠는 **어느 링크도 아니다**, 100%면 경계 = 상자 바닥(밑줄은 다음 줄
  몫), 고정 8pt(상자 10)면 다음 줄 상단(상자 바닥 2pt도 다음 줄 몫), **표 셀·글상자·각주·쪽·
  문서의 마지막 줄은 상자 바닥에서 끝난다**(밑줄도 안 열린다 — 셀 높이 100pt로 아래가 비어
  있어도). 다음 줄 글자가 제 상자 위로 솟아도(상대 크기 200%·150%) 경계는 그대로다 — 한글은 줄
  띠로만 판정한다. 손 모양 커서는 줄 상자까지뿐인데 우리에겐 호버 커서가 없어 클릭 띠만 맞춘다.
  한글 PDF의 링크 주석은 글꼴 지표 상자라 오라클이 아니다(#201과 같은 이유).
- **줄 뒤에 무엇이 오는지가 띠 하단을 정한다** (`HwpDrawnTextLayout.ListEnd`, 문자열의 마지막
  줄에만 적용 — 앞 줄들은 늘 `.followed`): `.followed`(같은 목록의 다음 문단이 잇는다 — 셀·글상자의
  가운데 문단, 같은 각주의 앞 문단) = 전진량, `.end`(셀·글상자·각주 배열의 마지막) = 줄 상자,
  `.unknown`(본문 문단 블록과 공개 `hyperlinkRegions(attributedString:origin:lineWidth:)`) = 둘 중 큰
  값. **각주는 배열이 아니라 블록이 답한다** — 각주 영역은 문단마다 블록 하나라 배열 인덱스로 보면
  두 문단 각주의 첫 문단까지 목록 끝이 된다. 스택이 아는 "이 쪽에 놓인 그 각주의 마지막 항목"을
  `HwpFootnoteBlock.isNoteEnd`로 실어 배열 판정과 AND 한다 — 이어짐 스태커(`StackEntry.isNoteEnd`,
  쪽 끝에서 나뉜 앞 몫도 참)와 흐름 스태커(`HwpFootnoteLayout.stackBlocks` — 넘쳐 다음 쪽으로 간
  문단 앞의 같은 각주 블록을 끝으로 뒤집는다)가 같은 뜻이다. 히트
  (`HwpHitTester.spanAwareHyperlinkURL`)는 배열 인덱스로, 방출(`HwpPaintListBuilder.appendHyperlinkCommands`)은
  목록 끝을 넷째 인자로 넘기는 순회(`HwpBlockContentWalker.walkListedText` — 공개 `walkText`·
  `walkTable`·`walkFootnote`·`walkParagraphs`가 그 본체를 감싼다)로 같은 판정을 받는다 — 방출 ≡ 히트.
  길이 0 문단은 방문하지 않지만 목록 끝 판정에는 든다(배열 끝이 빈 문단이면 그 앞 문단은 끝이
  아니다).
- **본문 블록의 마지막 줄은 한글과 다르게 줄 간격 몫까지 둔다** (`.unknown`): 문단 블록은 자기가
  쪽·단의 끝인지 모른다. 그 몫은 블록 프레임(= 전진량 합 + 아래 간격) 안의 빈 자리라 다른 블록을
  가리지 않는다. 줄 간격 몫이 음수(고정 < 상자, 비율 < 100%)면 상자까지다 — 전진량만 쓰면 쪽 끝
  줄의 베이스라인·밑줄이 띠 밖이 된다(80% 한 줄 문단의 베이스라인 탭이 `.text`로 떨어졌다). 다음
  블록이 이으면 그 블록이 먼저 히트되므로 겹친 몫은 한글처럼 다음 줄 것이다. 컨테이너 문단은
  반대다 — 몫을 두면 셀 높이(마지막 줄 간격 제외, #160) 밖 다음 행 셀까지 넘쳐 그 칸의 빈자리를
  누르면 윗 셀 링크가 열리므로 한글대로 뺀다.
- **뒤 블록의 프레임 위 글자 claim은 앞 블록 링크에 진다** (`HwpHitTester.textClaim`·`footnoteClaim`):
  문단마다 블록이고 뒤 블록이 먼저 히트되는데, 프레임 밖 글자 claim(R53의 텍스트 축 — 첫 줄 잉크가
  글꼴 ascent − 0.85 × 기본 크기만큼 프레임 위로 샌다)이 방출된 앞 줄 띠의 아래를 가져갔다. 결정론
  글꼴(Menlo) 10pt 0.78pt, 함초롬바탕 10pt 2.2pt, 40pt 줄 아래는 8.8pt라 **밑줄 위 탭까지** 안 열렸다
  — 이 이슈의 증상이 다른 길로 남아 있었다(#233 리뷰, 픽스처 `r08`). 양보는 **위쪽만·글자만**이다:
  아래로 옮겨지거나 옆으로 넘친 글자는 뒤 블록 쪽이라 종전대로 claim하고(그쪽은 페인트 순서가
  뒤집힌 겹침이다), 각주의 개체·셀 칠이 덮은 자리는 문단을 뺀 같은 층 판정
  (`footnoteLayersClaim`)으로 가려 그대로 claim한다. 앞 블록에 링크가 없으면 claim 그대로다. #200의
  `testTallRelativeSizeGlyphAboveTheFrameClaimsTheTap`은 반대(큰 글자가 앞 문단 링크를 이긴다)를
  단언하고 있었는데 한글 실측과 어긋나 뒤집었다. **아래 블록은 `hit`의 같은 순회가 이어서
  판정한다**: 양보하는 claim은 `BlockAnswer.yielding`으로 돌아와 순회가 들고 내려가고, 처음 나온
  확정 답(`.final`)이 링크면 그 링크가, 그 밖이면 가장 위의 글자 claim이 이긴다(`resolve`). 링크·
  프레임만 따로 보던 첫 형태는 중간 블록의 **프레임 밖** claim을 지나쳤다 — 각주 도형이 제 프레임
  밖으로 넘쳐 그 자리를 덮으면 링크 조회는 그 가림을 nil로 접고 프레임 검사는 밖이라 통과시켜, 이
  글자가 없을 때 `.footnote`이던 자리가 글자를 더하자 도형 밑에 가려진 링크로 바뀌었다(#233 리뷰
  P2). 표 칸막이 바깥 절반·아래로 옮겨진 글자도 같은 구멍이었다. 중간 블록의 프레임 위 글자 claim도
  양보하므로 가려지지 않은 링크 띠는 그대로 열린다. **재귀로 짜지 않는다** — 둘째 형태
  (`textClaim`이 아래 블록을 다시 훑음)는 같은 자리에 쌓인 글자 claim 수만큼 호출이 깊어져, 1pt 줄
  수천 개에 거대한 글자를 얹은 조작 문서가 탭 한 번에 잡을 수 없는 스택 오버플로를 냈다(8MB 스레드
  3,000겹, iOS 1MB 스레드 500겹 — `maxNestingDepth`가 막는 것과 같은 결함 부류). 순회가 claim을
  들고 내려가 깊이가 0이고 블록마다 한 번 판정된다.
- **CT 상자와 합집합으로 두지 않는다**: 함초롬바탕 10pt의 CT ascent(10.7)가 상자 상단(8.5)보다 높아
  합집합이면 앞 줄의 줄 간격 띠(한글은 앞 줄 몫)를 이 링크가 가져간다 — 뒤 블록이 먼저 히트되고
  링크는 양보하지 않으므로 앞 링크가 진다. 첫 줄 상자 상단 = 블록 상단이라 띠가 프레임 위로 나가지
  않는 것도 이 선택의 값이다. 줄 상자가 0인 줄(잴 run이 없음)만 CT 상자로 폴백한다 — 글꼴 속성이
  없는 문자열도 CT가 기본 글꼴(Helvetica 12)을 달아 그 크기의 상자다.
- **밴드(글자 위치로 옮겨진 run)는 띠가 아니라 CT 줄 상자를 옮긴 잉크 범위**다 — 칠 커버리지
  (`paintedRects`)와 같은 정의라 아래 "글자 위치" 항목의 밴드 ≡ 칠이 그대로다. 줄 rect만 칠
  커버리지보다 넓어졌고(줄 간격 몫) claim(`textLineRegions`)은 그대로 CT 상자라 R54의 정밀 커버리지
  규약은 바뀌지 않는다 — 같은 블록 안에서는 링크 판정이 claim보다 먼저라 넓어진 띠가 막히지 않는다.
- **띠는 줄을 놓은 기하 그대로다** — `lines`가 `lineGeometries`에서 받은 줄 상자 상단·높이·줄 몫
  전진량(`HwpLineAdvance.advanceParts`의 `line`)을 `HwpDrawnLine`(`boxTop`·`boxHeight`·`lineAdvance`,
  internal)에 실어 두고 `clickBand`는 다시 재지 않는다. 그래서 문단 안 줄의 띠 하단이 다음 줄 상자
  상단과 비트 단위로 같고, 양쪽 정렬 재조판본(0-기준 부분 복사본)에서 CTLine 범위로 문단 끝을 잘못
  짚는 함정(`lineMetrics(of:in:)`)도 없다. 처음 형태처럼 링크 줄마다 `lineMetrics`를 다시 재면
  `hyperlinkRegions`가 23% 느렸다(디버그, 40스팬 ~14줄 1.69 → 2.08ms) — 지금은 종전과 같다(1.62ms).
- 가드: `HwpHyperlinkClickBandTests`(합성 11건 — 이슈의 세 표본·줄 경계·문단 간격·고정/100%·음수
  줄 간격 몫·목록 끝·셀·각주 방출·흐름 스태커의 각주 끝), `HwpHyperlinkClickBandClaimTests`(합성
  9건 — 뒤 블록의 프레임 위 글자 claim: 상대 크기·Menlo ascent·각주 문단, 개체 칠은 claim 유지;
  양보 탐색은 중간 블록의 각주 도형·표 칸막이·옮겨진 글자에서 멈추고, 중간 글자 claim은 다시
  양보하며, 칠하지 않은 자격 영역은 지나친다; 그 밖에 글자 claim 1,000겹을 256KB 스레드에서
  히트해 스택 깊이를 잠근다),
  `HwpHyperlinkClickBandTextboxTests`(합성 4건 — 최상위·셀·각주 글상자의 목록 끝, 배열 끝 길이 0
  문단; 목록 끝이 실리는 자리(방출 순회의 글상자 갈래·히트의 글상자 `containerHit`)를 하나씩 끄면
  각각 빨개진다),
  `FixtureHyperlinkClickBandTests`(`hyperlink-click-band` 쌍 — 표본 29개의 띠를 문서 자신의 줄 캐시
  값으로, 히트를 한글 실측으로, 1쪽 링크 줄 22개의 베이스라인 자리를 줄 캐시 `vertpos + baseline`으로;
  HWPX 쌍은 링크 필드가 아직 강등 컨트롤이라 링크가 0개임을 따로 핀). 무력화 실측: CT 상자로
  되돌리면 합성 11건 중 10건(흐름 스태커 판정만 남음)·claim 6건(멈춤 3건은 CT 상자에서도 성립)·
  픽스처 2건 전부, 목록 끝을 무시하면(`.end` = 전진량) 합성 4건·픽스처 2건, `.unknown`을 전진량만으로
  두면 합성 1건·픽스처 띠 1건, claim 양보를 끄면 claim 6건·픽스처 히트·#200 테스트, 양보 탐색을
  링크·프레임만 보는 첫 형태로 되돌리면 멈춤 3건, 재귀 형태로 되돌리면 천 겹 테스트가(신호 10으로
  죽는다) 빨개진다.

## 선택 끝점 캐럿 (#84)

핸들이 왜 이 계층을 쓰는지(캐시)와 `HwpCaretAffinity`를 `HwpTextPosition`에
넣지 않는 이유는 루트 `AGENTS.md`의 "텍스트 선택 끝점 핸들 (#84)"에 있다.
여기 적는 것은 코어가 **혼자 소유하는** 산식뿐이다.

- **캐럿 x는 줄의 `selectionRect`로 클램프한다** (`caretRect(in:offset:)`).
  줄바꿈으로 끊긴 줄은 후행 공백이 CT 타이포그래픽 폭에 남아 있고
  `selectionRect`는 그것을 빼므로, 클램프 없이 `CTLineGetOffsetForStringIndex`
  값을 그대로 쓰면 **끝 핸들만 하이라이트 오른쪽 끝 밖에 떠 있다**. 캐럿과
  하이라이트가 같은 폭 정의를 공유해야 한다는 뜻이다 — `selectionRect`를
  바꾸면 두 곳이 함께 움직인다.
- **어느 줄 범위에도 없는 오프셋은 가장 가까운 줄로 스냅한다**
  (`caretLine`의 `lineDistance` 폴백). 조판이 잘린 단위에서 nil로 떨어뜨리면
  그 끝점의 핸들이 통째로 사라져 선택을 다시 못 잡는다. 줄 경계에서 후보가
  둘인 것만 affinity가 가른다 (`downstream` = 뒷줄 첫 줄, `upstream` = 앞줄 끝).
  **이 폴백은 공개 경로로 도달할 수 없다** — 진입하려면 줄이 오프셋을 안 덮는
  단위가 필요한데 `caretRect(at:)`가 오프셋을 단위 길이로 먼저 클램프한다.
  그래서 가드는 `caretLine`·`lineDistance`를 **직접 부른다** (둘 다 internal
  static이라 `@testable`로 닿는다). 덮어 두는 값이 있다 — 이 14줄이 비면
  `codecov/patch`가 실제로 빨개진다 (#84 게시 실측: 92.25% / 목표 93.52%).
  **폴백 발동 가드는 단일 줄 픽스처로 따로 둔다**: 최근접 선택은 조판이
  줄바꿈을 만들어야 성립해 `XCTSkipIf`가 걸리는데, 둘을 한 테스트로 합치면
  줄바꿈이 안 생기는 폰트 환경에서 그 커버리지가 통째로 사라진다.
- **`selectionCarets()`는 부분 결과를 낸다** — 한쪽 끝점의 캐럿을 못 구해도
  나머지 하나는 그대로 내보낸다. affinity 짝은 고정이다 (`.start` →
  `downstream`, `.end` → `upstream`).
- **`beginAdjusting(edge:)`는 이미 그 방향이면 통지하지 않는다** — 범위가
  그대로인 재도색을 아낀다. 선택이 없거나 collapsed면 `false`를 돌려주므로
  호출부가 "조정할 것이 있었나"를 그 값으로 판정한다.
- `HwpSelectionEdge`는 **문서 순서**(`start`/`end`)이지 `anchor`/`focus`가
  아니다. 역방향 드래그도 `HwpTextSelection.range`가 정규화하므로 화면의 두
  핸들은 언제나 이 둘이다.
- 점 → 위치(`position(nearest:pageIndex:)`)는 겹친 단위 가운데 **그 자리에 보이는** 것을 고른다(`topmostText`, PR 리뷰).
  위에 그려진 블록부터(누름 판정과 같은 `AnyHwpBlock.paintOrdered` 순서) 그 블록의 **그리기 명령**을 훑어, 이 자리에 글줄을
  그렸으면 그 글이고 채운 칸·글상자·그림으로 덮었으면 그 블록의 글이다. 아무도 칠하지 않은 빈자리는 맨 위 블록의 것이다.
  블록 배열은 문서 순서라, 쪽을 넘어온 글 앞으로 표의 조각은 배열 맨 앞에 있으면서 본문을 덮는다: 배열의 마지막 것을 고르면
  보이는 표를 눌러도 가려진 본문이 선택된다. 단위의 상자만 견주어도 틀린다 — 상자는 단 폭 전체라 짧은 줄의 상자가 옆에
  보이는 다른 글을 덮는다. 글줄의 자리는 하이라이트(`selectionRect`)가 아니라 글자가 칠해진 곳(`HwpDrawnLineInk`)이다 — 글자
  위치·첨자로 옮겨진 글자는 옮겨진 자리와 삐친 획에서 고르고 떠난 자리는 음영·밑줄이 남지
  않았으면 빈자리다(탭의 점선은 글자를 따라가지 않고 제자리에 그려진다). 높이는 **줄이 아니라 글자마다** 제 글꼴의 것이다(PR 리뷰) — 큰 개체나 큰 글자가 키운 줄에서 작은 글자 위는
  빈자리다. 글꼴의 높이가 **줄 상자**보다 크면 줄 상자까지다 — 줄 간격 100%의 잇닿은 문단에서는 뒤 문단의 글꼴이 제 상자 위로 넘쳐,
  그 빈자리까지 제 것으로 하면 앞 문단의 보이는 글자를 눌러도 뒤 문단이 골라진다(가드 `HwpSelectionTightSpacingTests`). 옮겨진 글자와 그림자·양각의 사본은
  **옮긴 자리에서** 줄 상자까지다: 자른 띠를 옮기면 위 첨자의 빈 윗부분이 앞 문단을 덮는다(PR 리뷰). 쌓인 결합 부호나 상자 밖으로 옮겨진 글자처럼
  획이 그 높이를 넘으면 **그 글자의 획의 상자**를 따로 센다 — 띠까지 늘리면 획 아래의 빈자리가 앞 문단을 덮는다(PR 리뷰). 글자가 아닌 칠(밑줄·취소선·음영·메모 괄호·점선·강조점·그림자와 양각의 사본)의 자리는
  렌더러와 **같은 함수**에서 받는다(`HwpRunDecorationLines`·`HwpGlyphAdornments`·`HwpTabLeader`, PR 리뷰) — 밑줄은 줄 안 개체와 문단 끝 글자까지 든 줄
  상자의 가장자리에 그어지고 원형 점선·물결은 글자의 폭을 조금 넘으므로, 글꼴만 보고 어림하면 보이는 선을 눌러도 뒤의 글이 골라진다. 큰 개체나
  큰 글자 옆에서는 선이 작은 글자에서 멀리 그어진다: 글자와 선 사이는 빈자리다(PR 리뷰, 가드 `HwpSelectionDecorationGapTests`). 줄 안에서도 채움 없는 탭(좁아도)과 글자 높이보다 길게 늘어놓은 빈칸은 빈자리이고, 밑줄·음영·점선이
  칠해진 빈칸과 낱말 사이의 빈칸은 그 줄의 것이다. 줄 안 개체의 표식(U+FFFC)도 빈자리다: 개체의 자리는 개체의 그리기 명령이
  칠한다. 다만 표식에 걸린 음영은 렌더러가 글자 크기만큼(글꼴의 높이가 아니라 기준선 아래 0.15배까지) 칠하므로 그 띠는 이 줄의 것이고, 밑줄·취소선은 그은 선만 그렇다(PR 리뷰). 본문의 그림처럼 **글이 없는 블록**도, 표·글상자가 **제 상자 밖에** 그린 개체도(`paintedBounds`) 이 자리를 덮으면 그
  뒤의 글자는 보이지 않으므로, 위아래에서 처음 만나는 글의 상자를 고른다(PR 리뷰). 각주 구분선은 상자 밖에 그어지고, 나눠 쓰는 선은 처음 그려지는 각주만 긋는다 — 렌더러와 같은 `HwpPaintListBuilder.drawnSeparators`로 센다(가드 `HwpSelectionCoverTests`, PR 리뷰). 비쳐 보이는 칠(alpha < 1)은 가리지
  않고, 투명도가 있는 그림도 통째로 가리지 않는다(`HwpImageAdapter.mayBeTransparent` — 풀지 않고 머리 정보만 읽는다). 불투명한 화소가 덮은 글까지 골라지는 것은 알고 둔 것이다: 어느 화소가 비치는지 보려면 글을 끄는 동안 UI 스레드에서 그림을 풀고 그 결과를 들고 있어야 해서, 화소마다 재던 것을 걷어 냈다. 투명도가 없거나 못 읽는 그림은 온통 가린다(가드 `HwpSelectionTransparentImageTests`, PR 리뷰). 불투명한 선은 그은 자리만 가려 속이 비친다(`HwpPaintCover` — 굵기·선 끝은 렌더러와 같다: 누름을 받으려고 1pt로 넓힌 자리로 재면 가는 선 옆에 보이는 글이 가려진 것이 된다, PR 리뷰). 글자의 폭은 진행 폭과 획을
  합친 것이다: 자간이 좁으면 획이 진행 폭 밖에 있고, 진행 폭이 0 이하면 온통 밖에 있다(PR 리뷰). 글자는 제 상자
  밖에도 그려지므로 후보는 상자와 **놓인 줄들**을 합친 자리로 추린다(`PaintedPage.reaches`, PR 리뷰) — 상자와 글꼴만 보고
  어림하면 줄이 그보다 멀리 놓일 때마다 보이는 글을 놓친다: 나눌 수 없는 큰 글자 하나(장평 200%의 60pt 등), 글꼴보다 높은 줄 안
  개체, 저장된 높이가 줄마다 조금씩 짧은 문단이 그렇다. 글꼴로 어림하지도 않는다: 보통 글은 줄째로 얻은 획의 자리(`HwpDrawnLine.glyphBounds`)를
  더하고, 글자를 옮기거나 장식·강조점·그림자를 덧그리는 글(`HwpDrawnLine.isAdorned`)은 칠한 자리를 모두 재어 더한다(PR 리뷰) — 덧그리는
  것마다 후보를 따로 셈하면 새 칠이 늘 때마다 빠진다. 새로 덧그리는 속성을 더하면 `isAdorned`의 목록에도 넣는다(가드
  `HwpSelectionReachTests`). 거기에 누름 판정과 같은 여유(`HwpHitTester.textBounds`)와 줄 상자
  밖으로 삐친 획의 몫(`includingOverhang`)을 더한다. 쪽을 처음 누를 때 그 쪽의 글을 한 번 조판하는 값이다. 고른 단위의 줄을 글자의 획으로 찾는 것은 옮겨진
  글자가 있거나(그림자·밑줄처럼 덧그린 것도 그렇다, PR 리뷰) 겹친 글을 칠한 자리로 고른 때뿐이다(`topmostText`의 `line`) — 다음 줄의 빈자리로 내려온 그림자를 누르면 높이가 아니라 그 그림자의 줄이고, 옆으로 밀린 거리(`PaintedLine.shift`)를 되돌려 그것을 드리운 글자를 고른다. 겹친 칠은 렌더러가 그리는 차례(음영 → run마다 사본·글자 → 밑줄·취소선·강조점·탭의 점선)로 위에 있는 것을 고른다(`HwpDrawnLineInk`) — 그림자 위에 그은 선을 누르면 선을 그은 자리의 글자다. 옮기거나 덧그린 글인지는 쪽을 처음 누를 때 단위마다 한 번만 보아 적어 두고(`adornedUnits`), 겹치지 않은 보통 글은 재지 않고 높이로 고른다: 긴 문단의 획을 모두 재면 누름이 느리다. 옮기거나 덧그린 글은 글이 하나뿐이어도 그리기 명령을 훑는다 — 앞 그림이 그 글자를 덮었을 수 있다(PR 리뷰). 글을 끄는 동안 점마다 묻으므로
  그리기 목록과 글이 닿는 자리는 쪽마다 한 번만 만든다(`PaintedPage`) — 최근 8쪽만 들고 있고 단위 캐시와 함께 덜어 낸다(`evictUnits`). 칸의 빈 자리처럼 표의 글 단위가 없는 곳은 종전대로 아래 본문이다. 가드는
  `HwpSelectionPaintOrderTests`·`HwpSelectionCoverTests`·`HwpSelectionInkTests`·`HwpSelectionTallLineInkTests`·`HwpSelectionOverflowInkTests`·`HwpSelectionDecorationInkTests`,
  렌더러와의 대조는 `HwpSelectionInkRenderTests`(HwpKitNativeTests — 칠해진 화소가 모두 이 자리 안에 있다).
- 캐럿·검색·복사 질의는 **확장 파일로 나눈다**
  (`+Caret`/`+Search`/`+Attributed`/`+Paint`). 본체 `HwpSelectionGeometry` 클래스 본문이
  SwiftLint `type_body_length` **경고** 구간이라 (2026-08-26 실측 318줄 /
  경고 300·에러 400) 새 질의를 본체에 넣으면 에러 임계로 걸어간다. #118은
  조립(`attributedText`)만 확장으로 냈고 **공유 조각 수집**(`fragments`·
  `joinsWithPrevious`)은 본체에 남겼다 — 두 조립 경로가 같은 것을 봐야 하기
  때문이고, 그래서 본문이 315 → 318로 늘었다. 같은 임계의 **에러** 쪽에 닿아
  있는 것은 `HwpDocumentUIView`이고 그쪽은 상태를 값 타입으로 접어 대응했다 —
  **그 실측값은 저쪽 문서만 든다** (`Sources/HwpKitNative/AGENTS.md`). 여기에
  사본을 두었더니 399 대 389로 갈려 있었다 (#118 정리에서 확인).
- 가드: `HwpSelectionCaretTests`(10종 — 폭 0·줄 높이, 하이라이트 경계 일치와
  폭 클램프, 줄바꿈 경계에서 affinity가 갈리고 줄 안에서는 무관, 단위 밖
  오프셋 클램프, 단위를 못 찾으면 nil, 그리고 위 스냅 폴백 3종[폴백 발동·
  최근접 선택·거리 산식 세 갈래]) + `HwpSelectionControllerTests`(10종 —
  collapsed 거부, 끝점 교환이 범위를 안 바꾸는 것·역방향 정규화·같은 끝점
  재호출 시 무통지·반대쪽 너머 역할 뒤바뀜, 캐럿의 문서 순서·쪽 인덱스·
  부분 결과·`selectAll` 추종).

## 선택 복사 속성 문자열 (#118)

- `attributedText(for:)`는 `plainText(for:)`와 **같은 조각**(`fragments(for:)`)·
  **같은 개행 술어**(`joinsWithPrevious`)로 조립한다 — `.string` 파리티가
  계약이고 `HwpSelectionGeometryAttributedTests`가 잠근다. 조각 수집을
  복제하면 반복 제목 행 dedup(#8)·문단 연속(#7·#9) 정책이 조용히 갈라진다.
- 속성은 조판 그대로다 (CT 키 + `hwp.*`). 표준 키 정규화·RTF 직렬화는
  HwpKitNative `HwpSelectionRTF` 몫이다 — `data(from:documentAttributes:)`와
  색·문단 스타일 값 타입(NSColor/UIColor·NSParagraphStyle)이 Foundation이
  아니라 AppKit/UIKit 소속이라 이 모듈의 첫머리 규약(UI 프레임워크 import
  금지)에 막힌다.
- 복사에서 빠지는 것은 **둘**이다: U+FFFC 마커 run
  (`strippingControlMarkerRuns`)과 조판 전용 빈 줄 앵커
  (`droppingEmptyLineAnchor`, #137 — 빈 문단 앵커(#145)도 같은 표식이라 같은
  자리에서 떨어진다). 마커 제거는 마커 **사이** 구간을 새 버퍼에
  옮겨 담아 글자마다 한 번만 복사한다 — 마커를 가로지르던 속성 범위(감싼
  하이퍼링크)는 양옆이 같은 값으로 이어 붙어 `longestEffectiveRange`에서 하나로
  보이므로 범위 재계산이 없다. 앵커 제거는 조각의 **마지막 글자 하나**만 본다
  (앵커는 언제나 문단 끝이라 조각에 실렸다면 그 자리다). 앵커는 글자가 빈칸이라
  사용자 입력 공백과 구별되지 않으므로 판정은 **표식**
  (`HwpAttributedStringKey.emptyLineAnchor`)으로만 한다 — 꼬리 문자열로
  판정하면 `가 + LF + 빈칸 + CR`의 진짜 빈칸까지 함께 떨어진다. 두 제거는
  `plainText`·`attributedText`가 **같은 순서로** 적용해야 `.string` 파리티가
  유지된다.
- **제자리 삭제로 되돌리면 이차가 된다** (#118 리뷰). 마커마다
  `deleteCharacters`를 부르면 남은 접미가 매번 밀려 마커 수의 제곱이고, 복사는
  `@MainActor`에서 도므로 그대로 화면이 멈춘다 (실측: 한 문단 5,000개 1.48초 ·
  10,000개 5.90초 — 배가 될 때마다 4배). `mutableString.replaceOccurrences`도
  같은 제자리 삭제라 상수만 215배 작을 뿐 4배씩 는다. 평문 판
  (`replacingOccurrences`)은 처음부터 선형이었으니, **`.string` 파리티 계약은
  복잡도까지 함께 지켜야 한다**. 비용이 조각마다 드는 Σ(마커ᵢ²)이라 한 문단에
  수천 개가 몰려야 닿는다 — #95가 고친 "컨트롤 10,000개 조작 문서"와 같은
  계급이다. 가드는 `testMarkerStrippingStaysLinear`.
- 조각 사이 개행은 직전 글자에서 **문단 스타일과 폰트만** 상속한다 — 속성 없는
  개행은 RTF에서 앞 문단의 스타일을 잃고, 전체를 상속하면 하이퍼링크·밑줄 같은
  글자 속성이 원문에 없던 개행까지 번진다.
- **개행이 상속하는 출처는 누적 결과가 아니라 직전 조각이다** (#124 리뷰).
  개체만 있는 문단은 마커를 지운 기여가 비어, 누적 결과에서 읽으면 선두는 아무
  속성도 못 얻고 중간은 **그 앞 문단**의 정렬·들여쓰기·폰트를 가져간다 — 그
  개행은 마커 전용 문단의 종결자이므로 RTF에서 그 빈 문단이 `\qc`·`\li`·`\fs`를
  통째로 잃는다 (실측: 28pt 문단이 12pt로 나가 줄 높이까지 달라진다). 기여가
  비면 원본 조각을 꼬리로 넘긴다 — 마커 run이 문단 스타일·폰트를 그대로 들고
  있다. 가드 `testNewlineAfterMarkerOnlyParagraphCarriesThatParagraphStyle`은
  폴백을 지우면 3건이 빨개진다 (무력화 실험 확인).
- **조각은 비어 있을 수 있다** (PR 리뷰 P2). 선택 끝점이 단위 시작이거나 시작점이
  단위 끝이면 글자 0개의 조각을 싣는다 — 문단 부호가 조판 문자열에 없으므로(#137)
  선택이 지난 문단 경계는 조각 **사이** 개행으로만 남고, 그 개행은 양옆 조각이
  있어야 나온다. 종전의 배타 규칙(끝점이 단위 시작이면 제외)은 A 시작→B 시작을
  `A`로, 문단 부호만 고른 선택을 빈 문자열로 만들었다. 한글.app 실측은 `A\r\n`·
  `\r\n`·(A 끝→B 중간) `\r\nB…`다 — `HwpParagraphBoundaryCopyTests`. 빈 조각은
  dedup의 출처로 세지 않고, 그 개행의 속성은 조각이 아니라 **단위의 조판 문자열**
  (`Fragment.unitText`)에서 온다. 그래서 `newlineAttributes`의 `tail.length > 0`
  가드는 여전히 방어로만 남는다 — 단위 문자열은 비지 않는다.
- **빈 문단은 빈 문단 앵커로 단위가 된다** (#145). 글자가 없는 문단의 조판
  문자열은 빈 줄 앵커와 같은 표식이 붙은 빈칸 1자다
  (`HwpTextRunBuilder.emptyParagraphAnchor`) — 워커·조각·캐럿·히트는 무수정으로
  빈 줄을 다루고, 복사는 `droppingEmptyLineAnchor`가 글자를 떼되 기여가 비면
  #124 폴백이 앵커 run(글꼴·문단 스타일·줄 간격 규칙)을 꼬리로 넘겨 그 문단을 종결하는
  개행이 서식을 입는다 (`newlineAttributes`의 상속 목록 — `hwp.lineSpacing`이 빠지면
  `HwpSelectionRTF`가 CT 힌트로 떨어져 고정이 최소로 나간다, #180 PR 리뷰). 빈 문단은 캐럿 자리가 하나라 선택이 **닿기만 하면**
  통째로 싣는다(`fragments`의 `isEmptyParagraph` 갈래) — 'A에서 빈 줄까지'는
  `A\n`, '빈 줄에서 B까지'는 `\nB`, 빈 줄만 고르면 빈 결과다. 비어 있지 않은
  단위도 닿으면 빈 조각으로 실리므로(위 항목) 'A 시작에서 빈 줄 뒤 B 시작까지'는
  부호 둘을 지나 `A\n\n`이다.
  검색은 앵커 전용 단위를 거르고(`HwpTextSearcher`), 낭독은 공백 라벨 필터로
  뺀다 — 그래서 앵커는 반드시 **빈칸(U+0020)**이어야 한다. 측정 셋
  (`HwpParagraphMeasurer`·`HwpPaginator.layout`·`HwpPageChromeBuilder`)은 앵커
  문단의 높이만 취하고 줄 프레임은 비워 페이지네이션을 접기 전과 같게 둔다.
- **조각 접합의 identity는 위치 열쇠다** (#145). `paraId`는 한글.app 저장본에서
  0·0x80000000이 되풀이돼(noori 65문단 중 고유 값 2개) 문단을 가르지 못하고,
  종전의 "같은 paraId면 잇는다" 갈래는 서로 다른 본문 문단·같은 셀의 문단들을
  한 줄로 붙였다(noori 21블록 → 12줄). 본문 블록은 `HwpPaginator.appendBlock`이
  `HwpBlockSource.sectionIndex`/`paragraphIndex`를 채우고 `HwpSelectableText`가
  `HwpTextUnit.paragraphKey`로 싣는다 — 열/쪽 조각·다단 재분배 블록이 같은
  열쇠를 물려받아 표식 없이도 이어진다. 열쇠가 없는 컨테이너 문단은 '이어짐'
  표식이 있고 paraId가 다르지 않을 때만 잇는다 (#7). 표 칸의 문단은 거기에 더해 **다른 블록의 같은 칸, 같은 순번의
  문단**이어야 한다(`HwpTextUnit.cellKey` — 표의 출현 자리 `HwpTableOccurrence`와 행·열, 원본 표의 몇 번째 칸인가
  (`HwpTableCellContentPlacement.cellIndex` — 저장본의 칸 둘이 같은 주소를 쓸 수 있다), 나누기 전 칸에서 몇 번째
  문단인가인 `HwpLaidOutParagraph.cellOrdinal`. 표 id는 겹칠 수 있어 그것만으로는 한 문단에 나란한 두 표의 조각이 이어
  붙는다): 쪽 끝에서 갈린 행은 옆 칸들의 위 조각이 연달아 오고 그 paraId가 모두 0이라, 표식만 보면 옆 칸 글이 개행 없이
  붙고, 겹쳐 놓인 두 문단이 함께 갈리면 뒤 문단의 앞 조각에 앞 문단의 나머지가 붙는다(PR 리뷰). 한쪽만 열쇠가 있으면 본문과 컨테이너라 잇지
  않는다. `paraId`는 반복 머리행
  클론 dedup의 출처 식별에만 남는다 — 그쪽은 비유일 id 오탐을 안고 간다.
- **평문 쪽 회귀 그물은 #118이 새로 깔았다.** 공통 순회로 접기 전 main에는
  복사 경로의 반복 제목 행 dedup(#8) 테스트가 **한 건도 없었고**
  (`repeatedTableHeaderClone`을 보는 스위트가 검색·블록 동등성뿐이었다)
  `joinsWithPrevious`의 **참** 갈래도 마찬가지였다 (기존 두 테스트가 모두 개행을
  기대하는 거짓 갈래다). 즉 두 조립을 한 순회로 접는 리팩터가 그 분기를 조용히
  뒤집어도 아무것도 빨개지지 않았다 — 위 파리티 계약은 **두 경로가 서로 같다**만
  보므로 둘이 **함께** 틀리면 침묵한다. 그 축은 평문 쪽 단독 가드가 진다.

## 접근성 요소 합성 (#79)

문서 본문은 뷰가 아니라 CALayer 라 AX 트리가 없다 — 뷰가 노출할 (라벨, rect)
모델을 `Accessibility/HwpAccessibilityContent.swift` 가 합성한다. 순수 함수라
플랫폼 뷰 없이 검증되고, 플랫폼 요소로 감싸는 일은 HwpKitNative 몫이다.

- **본문 단위는 인자로 받는다** (`pageUnits(page:bodyUnits:headingTitles:)`) —
  뷰는 `HwpSelectionGeometry.units(forPage:)` 캐시를 그대로 넘긴다. 합성이
  스스로 전개하면 1,030쪽 문서에서 단위 전개가 두 벌 상주한다 (검색 #75 가
  캐시를 공유하는 것과 같은 이유).
- **쪽 크롬은 별도 순회다.** `HwpSelectableText.units` 는 `role == .body` 만
  걷으므로 (선택·복사·검색 스코프), 그대로 쓰면 머리말/꼬리말/쪽 번호가
  VoiceOver 에서 통째로 사라진다. 크롬 블록을 같은
  `HwpBlockContentWalker.walkText` 로 걷되 페이지 세로 중앙을 경계로 상단
  (머리말) / 하단 (꼬리말·쪽 번호) 을 갈라 낭독 순서를
  상단 크롬 → 본문 (문서 순서) → 하단 크롬으로 둔다.
- **메모 패널은 paint list 를 전개한다** (`memoPanelUnits(panel:)`).
  `HwpMemoPanel` 모델이 paintList 만 보유하므로 `.drawText` 를 걷고, rect
  높이는 렌더·선택과 같은 `HwpDrawnTextLayout` 줄 상자 합집합으로 잡는다 —
  좌표는 패널 로컬이라 뷰가 패널 레이어 frame 으로 옮긴다.
- **헤딩 판정은 개요 제목과의 세 갈래 대조다** (`isHeading`). 라벨을 제목
  수집 (`HwpOutlineCollector.titleUnits` + `collapsedWhitespace`) 과 같은
  정규화에 통과시킨 뒤 ① 동등 (안 잘린 제목 = 문단 평문 전체) ② 200자
  상한에 닿은 제목만 접두 대조 ③ 분할 제목의 첫 조각만 역방향 접두 대조.
  무조건 `hasPrefix` 로 두면 같은 쪽에서 접두가 겹치는 일반 문단("요약하면…"
  vs 제목 "요약")이 전부 헤딩으로 오탐되고, 동등만 두면 쪽/단 경계로 쪼개진
  제목 조각이 로터에서 통째로 빠진다. **정규화 재현에 접힘만으로는 부족하다** —
  조판 문자열은 묶음 빈칸(30)·고정폭 빈칸(31)을 원문 코드로 담는데 이 둘은
  유니코드 공백이 아니라 `isWhitespace` 접힘에 안 걸린다. `collapsedForTitleMatch`
  가 수집처럼 30/31 → 공백, 그 밖의 <32 비공백 코드는 제거로 맞춘다.
  대상은 그 쪽의 `.heading` 항목뿐이다 — 다른 쪽 제목이 새면 오탐이 는다.
- 라벨은 U+FFFC 마커를 지운 평문 (`strippingControlMarkers` 재사용) 이고,
  지운 뒤 공백만 남는 단위는 버린다 — 읽을 것이 없는 요소는 VoiceOver 탐색만
  늘린다.
- 가드는 `Tests/HwpKitCoreTests/HwpAccessibilityContentTests.swift` (11종 —
  라벨·순서·크롬 분할·헤딩 접두·메모 전개).

## 컨벤션

- **HwpKitNative와 HwpKit이 함께 쓰는 순수 값 타입은 여기에 둔다** — 구현이 브릿지에 있어도 공개 API가 SwiftUI 쪽이면 타입은 코어 몫이다. `Model/HwpPDFExportProgress.swift`가 그 예: 렌더러는 `HwpKitNative.HwpPDFRenderer`, 공개 표면은 `HwpKit.HwpPDFExporter`인데, 진행률 콜백을 쓰려고 호스트 앱이 `import HwpKitNative`를 하게 만들 이유가 없다. `Model/HwpZoomFit.swift`(#78)가 두 번째 사례이고 기준을 한 겹 더 분명히 한다 — HwpKitNative도 프로덕트로 선언돼 있어 호스트가 그 타입의 이름을 부를 수는 **있다**. 실질 경계는 접근 가능성이 아니라 **호스트가 링크하는 것은 `HwpKit`·`HwpKitCore` 둘뿐이라는 관례**다 (`Sample/project.yml`). 그 관례 밖 모듈의 타입이 공개 시그니처에 나타나면 호스트는 직접 쓰지도 않는 모듈을 링크해야 한다
- **HWPUNIT canonical**: 변환은 `Utils/HwpUnits.swift` 에서만 (1 pt = 100 HWPUNIT). `pt` / `px` / `HWPUNIT` 혼용 금지
- **번들 폰트 금지** (라이브러리에 폰트 동봉 금지 — `.gitignore`와 pre-commit
  훅이 폰트 확장자를 차단한다). 이 기기에 한컴오피스가 설치되어 있으면 그 앱
  번들 TTF (`Hnc/Shared/TTF/`)를 `HwpInstalledHancomFonts`가 파일 descriptor로
  인덱싱해 쓸 수 있지만 **기본은 off**다 — 그 디렉터리엔 한컴이 자사 오피스
  안에서 쓰라고 라이선스받은 타 파운드리 폰트가 섞여 있다 (2026-07-27 실측:
  187개 / OS/2 achVendID 18종, Monotype `arial`·`malgun`·`Calibri` 포함).
  `HWP_HANCOM_FONTS=1` 또는 `HwpFontResolver(usesInstalledHancomFonts: true)`로
  opt-in하면 HY헤드라인M 등이 한글.app과 같은 글리프로 렌더된다. macOS 경로만
  보므로 iOS 기기에서는 인덱스가 항상 비고 이 스위치도 무효다.
  **스위트를 폰트 모드로 가르지 않는다** (`skipUnlessOptedIn`에 폰트 인자 없음)
  — 한쪽 모드에서 영영 실행되지 않는 스위트가 생긴다. 모드 축을 감당하는 방법은
  스위트마다 다르다: 렌더 해시는 모드별 기준선 파일 (opt-in `<id>.json` / 기본
  `<id>-nohancom.json`)로 양쪽을 각각 잠그고, fidelity는 양 모드에서 성립하는
  임계를 쓰며, **커밋된 기준선을 쓰는 계열** (블록 스냅샷·렌더 골든·페이지 수)은
  `testDeterministic`으로 로드해 모드 축 자체를 없앤다 (#69).
  전역 등록은 하지 않는다 (결정론 테스트 조회 오염 방지; `testDeterministic`은
  이 인덱스 자체를 끔). 이름 매칭은 name table 기본 + 로컬라이즈 이름 (한글) 둘 다.
  `HwpFontResolver.resolve` 는 매칭 결과를 (faceName, alternatives, script, size)
  키로 캐시. 해석 순서: 원문 이름 → `HwpFontMap.candidates(forFaceName:)` 폴백
  (원문 이름 → 정규화 이름 (`-`/`#` 접두 제거 + 공백 제거) 순) → 문서가 선언한
  대체/기반 글꼴 (아래 항목) → script 폴백. 각 후보는 시스템 → (opt-in 일 때만)
  한컴 번들 순으로 조회하되, 시스템 조회도 `usesSystemFontLookup` 게이트를
  지나므로 결정론 resolver에서는 이 단계가 통째로 빠진다 (아래 항목).
  명조 계열은 AppleMyungjo, 고딕 계열은
  Apple SD Gothic Neo 를 최종 후보로 유지할 것 (시스템 기본 설치 폰트)
- **한컴 인덱스를 resolver 밖에서 직접 조회 금지** — `HwpInstalledHancomFonts`
  를 보는 코드는 반드시 `HwpFontResolver.usesInstalledHancomFonts` 를 함께
  확인해야 한다 (`serifLatinFallback` 이 인자로 받는 이유). 무조건 조회하면
  ① opt-in 을 껐는데도 앱 번들 폰트 파일을 열거하고 ② 결과가 한컴오피스 설치
  여부에 좌우돼 **배포 기본 경로의 렌더가 기기 의존**이 된다
- **문서가 적어 둔 대체 글꼴을 후보로 쓴다** — `HwpFaceName` 의
  `alternativeFaceName` (대체 글꼴)·`defaultFaceName` (기반 글꼴)을
  `resolve(faceName:alternatives:script:size:)` 로 넘긴다. 큐레이션한 `fontMap`
  을 **다 쓴 뒤** script 폴백 직전에 시도한다 — 맵에 있는 face 는 검증된 해석을
  그대로 두고 (렌더 기준선 보존), 맵에 없는 face 만 구제한다. 맵은 ~50개인데
  실제 문서의 face 는 그보다 훨씬 많다. 각 대체명은 그 자체로 다시 map 을
  거친다 (대체명도 HWP face 이름이라 시스템 폰트명이 아니다 — "Myeongjo" 의
  대체는 "명조"). 캐시 키에 대체명이 들어가야 문서 간 오염이 없다
- **매핑 없는 face 는 script 폴백 (한글 슬롯 = 고딕) 으로 떨어진다** — 명조
  계열이 고딕으로 렌더되는 계열 오분류가 여기서 나온다. 로마자 표기 변형
  (`Myeongjo`, `HY Sinmyeongjo`) 과 고정폭 변형 (`굴림체`) 은 `normalize` 로도
  안 잡히니 `HwpFontMap` 에 개별 항목으로 넣을 것. 이름만 보고 계열을 단정하지
  말고 face 이름이 실제로 무엇의 별칭인지 확인한다 — `한컴바탕확장` 은 한글
  바탕이 아니라 한자용 송체이고 (문서의 `FaceName.defaultFaceName` 이
  `FZSong_Superfont` 로 못박는다), `Apple SD 산돌고딕 Neo` 는 시스템 폰트의
  한글 표시명이라 매핑이 없으면 로마자 슬롯이 Helvetica 로 대체된다
- **face 이름이 없는 텍스트는 `fallbackFont(for:size:)` 로 script 안전망을 직접
  얻는다** (#125) — 이미지 플레이스홀더 라벨처럼 문서 글꼴과 무관한 UI 텍스트가
  그것이다. 그 자리에 `CTFontCreateWithName("Helvetica")` 같은 리터럴을 두면
  한국어 라벨 ("[이미지]") 이 **한글 글리프가 없는 폰트**로 잡혀 CoreText
  캐스케이드 폴백에만 기대는데, 배포 resolver 는 `fallbackCascade` 가 비어 있어
  (위 항목) 그 선택이 통째로 기기 몫이 된다. 이 API 는 `resolve` 가 후보를 다
  소진했을 때 내려가는 것과 **같은 `scriptFallbacks` 테이블·같은 캐스케이드**라
  새 분기가 아니다 — 두 경로가 갈리면 라벨만 다른 폰트로 그려진다. 소비자는
  `HwpPageLayer.placeholderFont` (`Sources/HwpKitNative/AGENTS.md`). 가드는
  `testKoreanFallbackFontCoversHangulGlyphsDirectly` — 글리프 커버리지를 직접
  재므로 캐스케이드 의존으로 되돌리면 잡힌다
- **글자 모양 속성 캐시** (`HwpTextAttributeCache`) — `HwpTextRunBuilder.attributes`
  는 `index`·`fontResolver` 가 고정이면 `(shapeId, script)` 의 순수 함수라
  (장평·이탤릭 근사 매트릭스·라틴 세리프 폴백·장식이 전부 charShape 에서만
  나온다) 텍스트 조각마다 하던 재계산을 메모한다. 문단마다 달라지는 값
  (변경추적 표시·메모 앵커·controlIndex·run delegate·첨자 치환)은 전부 **반환
  뒤** 사전 사본에 붙으므로 키에서 구조적으로 빠져 있다. 지켜야 할 것 셋:
  ① **돌려받은 사전을 제자리에서 변형 금지** — 공유 인스턴스라 값
  (CTFont/CGColor/NSNumber)을 바꾸면 다른 호출부까지 오염된다. `var` 사본에
  키 추가·치환만 한다. `attributes` 에 가변 NSObject (NSShadow·
  NSMutableParagraphStyle 등)를 새로 넣으면 이 계약이 조용히 깨진다.
  ② **소유는 문서 단위** (`HwpPaginator` 가 하나 만들어 표/글상자/각주/크롬에
  주입) — `shapeId` 의 의미가 `HwpIndex` 마다 다르고 `usesInstalledHancomFonts`
  는 resolver 별 값이라, 전역·resolver 소유면 문서·폰트 모드가 섞인다.
  ③ 그 규약을 타입으로 강제할 수 없어 **캐시 타입과 캐시를 받는 init 은 전부
  internal** 이다. public init 은 캐시 없는 기존 시그니처를 유지한다.
  탭 스톱도 같은 캐시에 있다 (`textTabs(for:index:)` — `HwpIndex.textTabs` 는
  호출마다 `CTTextTab` 을 새로 만드는데 문단마다 측정·렌더로 불린다). 키가
  `tabDefId` **하나뿐**이라, `HwpIndex.textTabs(for:)` 가 paraShape 의 다른
  필드를 보게 되면 조용히 틀린 탭을 준다 (실측 확인: 현재는 `tabDefId` 만
  읽는다). 속성 키도 같은 성질이지만 그쪽은 타입이 막는다 — `resolvedShape` 가
  shape 와 캐시 키를 `ResolvedShape` 한 값으로 묶어 주고 `attributes(for:script:)`
  가 그 타입만 받아, 어긋난 짝을 넘길 길이 없다.
  **`index` 에 없는 id 는 캐시 키가 `nil` 로 접힌다** — 폴백 (`resolvedShape`) 이
  문단과 무관한 상수라 결과 사전이 전부 같은데, 원본 id 로 키를 잡으면 조작
  문서가 문자마다 다른 id 를 흘려 내용이 같은 항목을 문서 수명 내내 쌓는다.
  저장소별 항목 상한 (`maximumStoredEntries` 65,536)은 **축출이 아니라 삽입
  중단**이다 — 조판이 문서를 순서대로 훑으므로 FIFO 축출은 워킹셋이 상한보다
  클 때 히트율 0% 가 된다 (`HwpPageLayer` 줄 배치 캐시와 같은 이유). 미스가
  `create` 폴백이라 삽입을 멈춰도 결과는 같다.
  주입 경로는 ②의 넷 말고 `HwpParagraphMeasurer` · `HwpParagraphObjectCollector`
  까지다 (컨테이너 안 글상자가 자체 `HwpTextboxLayout` 을 만드는 경로) —
  **새 레이아웃 컴포넌트는 캐시를 함께 실을 것**.
  안 실어도 결과는 같고 (nil 이면 매번 재계산) 조용히 느려질 뿐이라 테스트로
  안 잡힌다. 동기화는 `NSLock` 으로 저장소 접근만 감싸고 `create` 는 lock
  밖이다 (`HwpFontResolver.FontCache` 와 같은 절충 — 경합하면 같은 키를 두 번
  만들 수 있지만 순수 함수라 결과가 같다).
  실측 (로컬 macOS, 3회 median, 캐시 무력화 A/B): paginate N=20,000 (589쪽)
  10.95 → 6.17s (**1.78x**), legacy 1,030쪽 문서 로드 26.37 → 18.53s
  (**1.42x**). 등가성은 렌더 픽셀 해시 전 픽스처 × 전 페이지 0건 (양 폰트
  모드). 회귀 가드는 `HwpTextRunBuilderTests` 의 캐시 7종 (캐시/무캐시 문자열
  동치, 히트·미스 카운트, script 키 분리, 변경추적 마크 비오염, 탭 스톱
  재사용, 미해결 id 64개 → 항목 1개, 상한 초과 시 삽입 중단 + 결과 불변) —
  캐시를 건드리면 `hitCount`/`missCount`/`entryCount` (테스트 전용 관측점) 로
  단언할 것
- **한 줄 끝(코드 10)은 글리프 없는 표식 run이다** (#146,
  `HwpTextRunBuilderLineBreak`). U+000A는 CoreText의 하드 개행이자 복사 문자열의
  줄 나눔이라 문단 끝(13)처럼 접을 수 없는데, 그 글자가 `HwpScript.detect` 기본값
  (영문)으로 **라틴 슬롯 폰트**에 조판되면 두 폐해가 난다: ① 한컴 번들의 HY 계열
  (HY울릉도M·HYnamM 등)은 U+000A에 잉크 있는 글리프(진행 폭 1em)를 가져 Shift+Enter
  자리마다 조판 부호가 보이고, ② 본문과 다른 폰트가 줄에 섞여 CTLine ascent가 그
  폰트 기준으로 바뀐다 (#137이 문단 끝에서 겪은 축 — 한글은 한 줄 끝을 아예 그리지
  않으며 줄 높이도 폰트가 아니라 글자 크기로 정한다: 2026-09-09 실측, 여백만 지정
  0에서도 모든 줄이 `vertsize=1500`·`baseline=1275`). 그래서 `accumulate`가 이
  글자를 `splitLineBreak`로 갈라 (a) `HwpAttributedStringKey.lineBreak` 표식을 달고
  렌더러(`HwpPageLayer.drawRun`)가 그 run의 글리프를 건너뛰며, (b) 글꼴은 **직전
  run의 스크립트 슬롯**을 물려받아 (없으면 한글 슬롯 — 빈 문단 앵커와 같은 선택)
  줄에 새 폰트를 들이지 않고, (c) 속성은 허용 목록(글꼴·`baseFontSize`·글자 색)으로
  깎아 밑줄·취소선·음영·변경 추적 표시가 run 폭에 그려지지 않게 한다. 투명 글자색으로
  감추지 않는 이유는 그 색이 복사 RTF와 PDF에 그대로 실리기 때문이다. 글자 자체는
  U+000A 그대로라 복사·낭독·검색·캐럿은 표식과 무관하게 종전과 같다. CoreText는 개행
  글리프를 줄 폭(`CTLineGetTypographicBounds`)에 넣지 않으므로 어느 폰트에서도 줄
  나눔·정렬은 그대로다. 남는 것은 **폰트 구성이 다른 줄 사이의 ±1pt 피치 드리프트**
  (CT가 min=max 줄 높이 안에서 ascent/descent를 정수로 나누는 방식이 폰트마다 달라
  17/7·18/6으로 갈린다)인데, 이것은 한 줄 끝이 없는 줄에서도 같은 크기로 나는
  기존 축이다 — 한 줄 끝 run이 물려받기를 하므로 그 줄은 이제 한 줄 끝이 없는 줄과
  정확히 같은 구성이 된다. 가드는 `HwpTextRunBuilderControlCharacterTests`의
  `testLineBreak*` 4종과 `HwpPageLayerLineBreakTests` (렌더러 skip · 한컴 폰트 opt-in
  실물 재현)
- **빈칸 폭은 조판 문자열이 완성된 뒤 빈칸마다 준다** (#249, `HwpTextRunBuilderSpaces`).
  조판은 빈칸(U+0020)을 라틴 chunk로 그리지만(한글은 앞 글자 항목의 글꼴로 그린다) 한글은 폭을
  라틴 슬롯에서 정하지 않는다 — '글꼴에 어울리는 빈칸'(표 35 bit 25)이 꺼지면 **한글 슬롯** 크기
  × 0.5 × 한글 장평(`fixedSpaceEmRatio`), 켜지면 라틴 글꼴 빈칸 em × **앞 글자 슬롯**의 크기·장평이고,
  MS 워드 호환 문서는 꺼져 있어도 앞뒤가 모두 라틴 부류(Word의 글자별 라틴/동아시아 글꼴 규칙,
  `isMsWordLatinNeighbor`)인 빈칸만 글꼴 폭이다. 한글 2007 호환 문서는 한글 문서와 같다 — 종전에는
  호환 문서 전체(`isCompatibilityDocument`)를 글꼴 폭으로 돌려 이 갈래가 틀렸다(그 값은 이제 조판이
  읽지 않는다). 묶음 빈칸(30)은 고정 폭, 고정폭 빈칸(31)은 그 절반(`fixedWidthSpaceEmRatio` — 이름과
  달리 0.25)이고 둘 다 U+00A0이라 고정폭 빈칸은 chunk 표식(`HwpAttributedStringKey.fixedWidthSpace`,
  내부 키)으로 가른다. 규칙과 실측 수치의 정본은 `HwpSpaceWidthMetrics`의 doc-comment다.
  - **chunk(`append`)에서 정할 수 없다** — 빈칸은 늘 라틴 chunk에 들어가는데 배정 슬롯은 **앞**
    chunk의 마지막 글자가, MS 워드 글꼴 폭 여부는 **뒤** chunk의 첫 글자가 정한다. 그래서 패스는
    `build`의 마무리(`finishBuild(bodyStart:)`)·번호 라벨 문자열·`standaloneRun`·쪽 번호 폴백에서
    한 번 돈다. 범위 밖 글자는 이웃이 아니다 — 문단 머리 뒤 본문 첫 빈칸은 줄 시작과 같다.
  - **패스는 속성 run 단위로 돈다** — 글꼴·글자 모양 값·빈칸 글리프 폭을 run마다 한 번 구하고(글자
    모양 값은 id별 캐시), kern은 바뀌는 빈칸에만 쓴다. 빈칸마다 속성 사전을 꺼내던 첫 구현은 글꼴 폭
    판정이 도는 문서(MS 워드 호환·글꼴 빈칸)의 라틴 본문 조판을 1.6~1.9배로 늘렸고, 폭이 같은데도
    부동소수 잔차 kern을 써 run을 쪼갰다 (run 단위로 바꾼 뒤 라틴 문단 2,000개 build는 main 대비 MS
    워드 +5%·글꼴 빈칸 +13%, 한글 문서는 0.74 → 0.52초 — 릴리스 빌드 실측). 연속 빈칸의 배정은 직전 빈칸의 것을 물려받아(`AssignedSlotMemo`)
    빈칸 N개짜리 문단이 O(N²)이 되지 않는다. 한 문자열에 kern을 쓰는 비용 자체는 NSAttributedString의
    run 배열 삽입이라 run이 수만 개인 문단에서는 여전히 선형보다 무겁다(실측 10만 run 1.5초 — 실문서
    문단은 수천 run 이하).
  - **이웃의 두 정의가 다르다** (실측): MS 워드 글꼴 폭 판정은 글자 모양 run 경계를 넘어 실제로
    맞닿은 글자를 보지만(`ab` + ` cd`의 빈칸도 고유 폭), '글꼴에 어울리는 빈칸'의 배정은 **같은
    글자 모양 run 안의** 앞 글자만 본다(`가나` + ` ab`의 빈칸은 라틴). 한 줄 끝·묶음/고정폭 빈칸은
    어느 쪽에서도 글자가 아니다(한글에서 코드 32 미만 제어 문자 — 실측). 탭·U+FFFC도 같은 부류로
    두었다(탭 표본은 앞 글자가 라틴이라 구별되지 않았다). 컨트롤 치환 run(각주 번호 `1)` 등)의 글자는
    글자로 본다 — 한글이 그 자리를 어떻게 보는지는 재지 않았다.
  - **건너뛰는 빈칸**: 빈 줄 앵커, 번호 라벨 거리 빈칸(정의가 정한 폭을 kern으로 실었다), 컨트롤
    치환 run(각주 번호 등), 빈칸 글리프가 없는 글꼴(CoreText 대체로 진행 폭을 알 수 없다 — 종전
    `fixedSpaceKern`과 같은 처분). 글머리표 머리의 `"□ "`는 범위 밖이라 종전대로 글꼴 폭이다.
  - **빈칸의 자간은 빈칸 폭의 %다** (#260) — 보통 빈칸(고정 폭·글꼴 폭)과 고정폭 빈칸은 라틴 항목 자간을
    폭에 곱해 더하고(`HwpSpaceWidthMetrics.advance(of:fontWidth:)`), 묶음 빈칸은 받지 않으며, 한글 항목
    자간은 어느 빈칸에도 닿지 않는다. 글자 자간과 한 모델이다 (아래 "자간은 글자마다" 항목). #249는 빈칸만
    이 모델로 바꾸면 음수 자간 문서에서 줄이 짧아져(`noori` 2쪽 −7% 줄) 종전 동작을 남겨 두었다.
  - **언어 항목과 뒤 빈칸의 배정은 따로 판정한다** (#261, 한글 12.30.0 build 6523,
    2026-10-13 PDF 실측). `HwpScript.detect`는 Unicode Script 속성이 아니다. 그리스·키릴·
    시리아·타나·인도계·태국 문자, 전각/반각(반각 자모 포함), 도형·통화·괄호 문자는 기호다.
    히브리·아랍과 그 표현형은 외국어다. CJK 기호/호환 문자 안의 일어 예외는
    `HwpScript+Detect.swift`에 명시한다 (`〓` 외 반복 기호·일부 괄호 약자·가타카나 단위 등).
    noori의 `□`를 PrvImage 폭만으로 라틴이라고 판단했던 근거는 폐기했다 — 그 문서는
    언어별 상대 크기·장평이 같아 폰트 대체와 분류를 구분할 수 없었다.
    기본 `HwpFontMap`의 한양신명조 **기호 항목만** 함초롬바탕 대체를 먼저 쓴다. 원본
    폰트와 사용자 맵은 우선하며 다른 항목은 그대로다. 한글 PDF의 noori □ 네 개는 HCRBatang
    15pt(잉크 11.6×11.4pt)인데 일반 명조 대체 AppleMyungjo는 6.8×6.7pt여서 작아졌다.
    헌법주석의 바탕 기호 항목은 원본 Batang 다음에 한컴바탕(opt-in)·함초롬바탕을 쓴다.
    분류만 옮기면 종전 라틴 대체를 잃어 「」·①·Ⅰ 등 384자가 AppleMyungjo로 바뀌지만,
    한글 PDF는 Haansoft-Batang이었다. `HwpFontSymbolFallbackTests`가 두 원본 이름의
    대체 범위·원본 우선·실제 잉크 크기와 전진량을 잠근다.
    최종 실문서 대조에서 `noori`는 두 폰트 모드 모두 3쪽의 추출 텍스트·144dpi 픽셀이
    수정 전과 같고, 헌법주석은 한글 PDF와 같은 1,030쪽을 유지하며 위 384자 전부를 복원했다.
    헌법주석의 글꼴이 바뀐 비공백 중 같은 문자·20pt 이내 원점으로 대응 가능한 724자만
    보면 한글 글꼴 일치가 0 → 724다 (전체 1,781건의 글꼴 변경에 대한 비율이 아니다).
    추출 문자 수 1,479,589는 같고 17개 인접 쪽 경계(34쪽)에서 1–4자가 옮겨 갔다.
    별도 3쪽의 추출 `·` → `∙`는 PDF 글리프 별칭 차이이며 원본 HWP는 U+2219다.
    경계 이동은 한글과 가까워지는 경우와 멀어지는 경우가 함께 있다 — 기호 글꼴의
    정정이 기존 줄 맞춤 격차까지 해결했다는 뜻이 아니며, 남은 줄 맞춤 차이는 유지한다.
  - **히브리·아랍 등의 뒤 빈칸은 문자별 라틴 배정표를 쓴다** (`fontWidthSlot(after:)`).
    `.etc` 전체나 RTL 전체가 아니다 — 시리아 U+072C/072D도 서로 다르다. 연속 빈칸은 이
    배정을 이어받는다. 표현형은 MS 워드 호환 모드에서 라틴 이웃이 아니므로, '글꼴에 어울리는
    빈칸'이 꺼져 있으면 고정 폭이다. 실제 측정값에 없는 Unicode/Word 일반론으로 넓히지 않는다.
  - **실측한 결합 부호는 자기 글자 항목을 쓴다** (`HwpTextRunBuilderScripts`). U+0300–036F·U+0483–0489,
    히브리·아랍·인도계·태국 결합 부호, CJK 성조/한글 방점은 앞 글자에 붙어도 자기 슬롯의
    크기를 쓴다. `가◌́`·`가〮`의 마크와 뒤 빈칸은 기호다. 다만 라틴 빈칸 배정표에 있는 RTL
    글자에 붙은 결합열(`א◌ְ`·`א◌́`)의 뒤 빈칸은 라틴 배정을 유지한다. 형식 문자·변이 선택자와
    미측정 마크는 종전 상속을 유지해 이모지 ZWJ/변이 시퀀스를 보존한다.
    CoreText가 라틴 `a`와 별도 크기의 acute를 큰 `á` 하나로 합치지 않도록, 서로 다른
    슬롯·글꼴의 보이는 마크에만 `CTGlyphInfo`를 준다. 같은 슬롯의 복합 문자, U+034F(CGJ),
    직접 글리프가 없는 대체 경로는 건드리지 않는다. `HwpTextRunBuilderMarkGlyphTests`는
    속성 사전뿐 아니라 실제 CTLine의 마크 글리프·글꼴 크기를 검사한다.
  - **측정 근거**: 원 이슈의 285행(비교 가능 284행·281자)을 두 모드로 다시 내보냈고,
    `ExpandedHWP201XU1`(193쪽)·`ExpandedMSWORDU0`(324쪽)는 각각 5,194행을 담는다.
    글리프 부재·식별 불가 557행을 제외한 4,637행(4,603자)의 글자 항목은 두 모드가 같다.
    이는 한글의 두 모드 사이 비교이며, hwp-swift PDF와의 글자 크기 대조에서는 글리프
    부재·매핑 차이로 24행을 더 제외한 4,613행(총 제외 581행) 전부가 일치한다.
    `MarkContext*`(각 124행)·`CombiningMarksHWP201XU1`(147행)로 히브리 표현형 46자와
    결합 부호 U+0300–036F 112자, 결합 문맥·연속 빈칸을 보강했다. 슬롯은 기본 20pt에
    상대 크기 50/100/70/60/90/80/110%를 주어 PDF 글자 크기로 구별하며, 빈칸은 별도로
    시작 좌표 간격을 잰다. 측정하지 못한 글리프를 통과 건수에 넣지 않는다. 가드는
    `HwpScriptDetectionTests`·`HwpScriptMeasuredRangeTests`·`HwpScriptSpaceWidthTests`다.
  - **남은 격차**: ① '글꼴에 어울리는 빈칸' 문서의 줄 맞춤 — 한글은 꽉 찬 줄에서 글꼴 폭
    빈칸(Menlo 12.04pt → 9.6pt)과 글자 전진량(17.28 → 17.04pt)을 줄여 더 담고, 마지막 줄은 그대로다.
    기하로는 들어가는 글자 앞에서 줄을 나누는 줄도 있다. 조판은 줄 안 자리는 같고 줄바꿈이 갈린다
    (#263). ② 보통 빈칸 없이 묶음·고정폭 빈칸으로만 이어진 한 줄보다 긴 한글 음절열에서 한글은 줄 끝
    고정폭 빈칸 **뒤**, 줄에 안 들어가는 묶음 빈칸 **앞**에서 나누는데, 조판은 둘 다 U+00A0이라 그 앞
    음절 사이에서 한 음절 먼저 나눈다. 고정폭 빈칸이 한글에서 줄 나눔 기회인지는 그 표본으로 가를 수
    없었다 (#262).
  - 가드: `HwpSpaceWidthTests`(폭 모델·MS 워드 이웃 분류표 + 조판 경로 — 글머리표 범위·번호 라벨·
    결합 부호·대리 쌍·연속 빈칸 메모·글꼴 폭 자간)·`HwpTextRunBuilderControlCharacterTests`(묶음/
    고정폭 빈칸)·`FixtureSpaceWidthTests`(`space-width`·`ms-word-space-width` 쌍, 한글 PDF 글자 원점
    0.25pt 안)
- **자간은 글자마다 그 글자 전진량의 %다** (#260, `HwpTextRunBuilderLetterSpacing`). 한글은 글자 모양
  자간(표 33)을 글자 크기가 아니라 **그 글자의 전진량**(상대 크기·장평을 적용한 뒤, 자간을 더하기 전)의
  %로 더한다 — 한컴오피스 한글 12.30.0 build 6523 실측(2026-10-08, 합성 HWPX 20pt → PDF 글자 원점,
  `probes/260`): 함초롬바탕 `a` 11.40pt가 +20%에 13.68·−20%에 9.12pt(글자 크기의 %라면 15.40·7.40),
  장평 50%·+20%의 `a`가 5.70 × 1.2 = 6.84pt(장평 전 전진량의 %라면 7.98), ±50%(최대)·한글·한자·일어·기호
  항목·MS 워드 호환·한글 2007 호환 문서 모두 같다. 폭 0 글자(결합 부호·U+200B)는 자간도 0이고 대리 쌍
  글자는 한 글자로 받는다. 종전 조판은 `attributes(for:script:)`가 chunk 전체에 `자간 × 글자 크기`
  kern을 실어, #249 합성 문서의 자간 표본 282줄 중 220줄이 0.25pt 넘게 어긋났다 (이제 0줄; 자간 없는
  표본의 불일치 120줄은 그대로다).
  - **운반 속성은 글자마다 kern이거나 tracking이다** (`HwpLetterSpacing.Carrier`). 둘 다 글자 묶음마다 한 번
    더해지는 가산이지만(Hancom·Apple SD·Menlo·Times·SF·이모지·수학 글꼴, 결합 부호·대리 쌍·이모지 변이
    선택자 묶음까지 실측으로 같다) 셋에서 갈린다.
    ① **짝 커닝**: CoreText는 kern이 정확히 0인 글자에서 커닝을 끄고, 이웃한 **두 글자가 모두** kern ≠ 0이면
    값이 달라도 짝 커닝을 건다(실측: Times New Roman·함초롬바탕·Arial 20pt `xAVx` — A·V 중 하나만 kern이면
    커닝 없음; `AV`는 kern 0에서 14.44pt, kern 2에서 13.87pt). 한글은 짝 커닝을 쓰지 않는다(`AVAWaw` +20%가
    커닝 없는 전진량 × 1.2 — 자간을 모두 kern에 실으면 8.4pt 좁았다). tracking은 kern 0과 함께 실려 커닝을
    켜지 않는다. ② **양수의 줄 끝**: 줄의 마지막 글자에 실린 양수 tracking은 CoreText가 줄 끝 공백처럼 빼고
    재고(`CTLineGetTrailingWhitespaceWidth`), 양수 kern은 넣고 잰다(Menlo 20pt +2.4pt `aaaaa`의 줄 나눔 경계
    tracking 322.6pt·kern 325.0pt). 한글은 마지막 글자 자간을 빼므로 양수는 tracking이다. 음수는 둘 다 넣고
    잰다(같은 경계). ③ **속도**: tracking run은 조판(`CTTypesetterCreate`)이 kern run보다 약 3배, 글자마다
    값이 다른 라틴 글자열은 약 7배 느리다(2,300자 문단 20회 kern 51ms·tracking 127ms·글자마다 tracking 411ms).
    `kCTLigatureAttributeName` 0도 같은 느린 경로다(kern 28ms → kern + 합자 0 65ms). 그래서 **음수 자간은
    짝 커닝·치환이 닿지 않는 글리프면 kern**이고(`HwpLetterSpacing.segments`), 양수·커닝 관여 글리프·여러
    단위 묶음(결합 부호 — Times `Жx́·`의 부호 자리를 kern 기능의 문맥 룩업이 kern에서만 1.52pt 옮겼다)·
    커닝 집합 빈칸 뒤 글자(빈칸 폭 패스가 빈칸에 kern을 주므로 Times·Arial처럼 빈칸이 짝 커닝 첫 글리프인
    글꼴에서는 뒤 글자와 짝이 된다 — chunk 첫 글자는 앞 글자를 `Preceding`으로 본다)는 kern 0 + tracking이다.
    - **커닝 집합**(`HwpKerningCoverage`)은 보수적 상위집합이다: `kern` 표 형식 0 왼쪽 글리프 + GPOS 모든
      단일·짝·필기체 연결 룩업(1·2·3, 확장 9 풀이)의 커버리지 + GSUB 합자·문맥·역문맥 룩업(4·5·6·8, 확장 7
      풀이)의 시작 글리프 + GSUB 단일·다중·대체 치환(1·2·3)의 입력 중 **결과가 이 집합에 드는** 글리프(사슬은
      고정점까지, `closeOverSubstitutions` — 결과 → 규칙 역색인을 집합 글리프에서 거꾸로 따라 결과마다 한 번만 본다.
      패스마다 모든 규칙의 결과를 다시 훑으면 사슬 길이 × 결과 수라, 결과 6만 5천 개짜리 다중 치환 15개와 고리
      1,000개 사슬을 섞은 2MB 조작 표가 규칙 수만 세는 예산 안에서 결과를 약 10억 번 검사했다 — 디버그 137초,
      역색인 0.4초; 예산은 규칙 + 결과 수를 한 번 센다, #260 PR 리뷰). 마지막 항은 #260 리뷰가 잡았다 — 커버리지는 **치환 뒤** 글리프를
      가리키는데 운반 속성은 **치환 전** 글리프로 고르므로, NotoNastaliqUrdu-Bold의 `ل`처럼 어두 형태로 바뀐
      뒤에야 필기체 연결 커버리지에 드는 글자가 kern으로 실려 `لمْ`의 글리프 y가 tracking만 쓴 조판과 11.88pt
      갈렸다(함초롬바탕·돋움의 아랍 문자열은 글리프 수까지 갈렸다). 입력을 **전부** 넣어도 결과는 같지만 Apple SD
      산돌고딕 Neo의 `가`·`이`·`하`·`다` 같은 흔한 음절 78자(결과가 집합 밖인 단일 치환)와 라틴 전체가 tracking으로
      가므로 결과가 집합에 드는 입력만 넣는다 — 한글 글꼴 넷 모두 한글 음절이 하나도 늘지 않았고 해석은 글꼴마다
      최대 2.6ms(릴리스, PingFang SC — 설치 글꼴 798종 합 0.12초, 전역 캐시라 글꼴당 한 번)다. AAT `kerx`·`morx`/`mort`나 해석 못 하는 형식이면 모든 글리프다(Menlo·Helvetica는
      `morx`라 전부 tracking — 결정론 resolver의 라틴은 tracking이다). GSUB를 넣는 이유는 tracking이 선택 합자
      (`ff`·`fi`)와 일부 문맥 형태를 끄는데 kern은 끄지 않기 때문이다 — 한글은 자간이 0이어도 `fi`·`ffi`를
      낱글자로 그린다(chars 실측). 한글 음절·한자는 한글 글꼴에서 거의 들지 않는다(함초롬바탕 679글리프 —
      라틴 13·나머지 데바나가리 등, Apple SD 산돌고딕 Neo 252 — 라틴 66·`〃`·`dlig` 첫 음절 `주`, Times New
      Roman·Arial 라틴 19자; 예외로 일본어 글꼴 Hiragino Sans는 `palt` 계열 단일 조정으로 한자 164자가 든다 —
      그런 글리프는 tracking으로 실려 느릴 뿐 결과는 같다). 해석은 이미 본 룩업·부분표·커버리지를 다시 보지
      않고 항목 2^20개를 넘으면 포기한다(nil = 전체) — OpenType은 부분표 공유를 허용해 조작된 표가 같은 자리를
      수만 번 가리킬 수 있다(리뷰 실측: 154바이트 GPOS 0.1초, 128KB면 수십 시간). 해석기는
      설치 글꼴 934종에서 fontTools와 집합이 같고(치환 입력을 더한 집합은 1,715면 — 이름 있는 인스턴스 포함 —
      에서 같다, 2026-10-09), 설치 글꼴 671종 × 무작위 문자열 6개(4,026줄)에서 혼용 조판의
      글리프·자리·줄 나눔이 전부 tracking으로 실은 조판과 같다(LastResort 1줄 제외 — 빠진 글리프 전용 글꼴; 아랍
      문자 글꼴 19종 × 13문자열 × 3비율 741건은 치환 입력을 더한 뒤 0건, 전에는 12건이 갈렸다).
      표 해석은 글꼴(PostScript 이름 + 파일 경로)별 전역 캐시이고, chunk마다의 조회는 문서 캐시
      (`HwpTextAttributeCache.kerningCoverage`)가 글꼴 인스턴스로 받는다.
    - **tracking이 (0이라도) 붙은 글자는 CoreText가 그 글자의 kern을 무시한다** — 그래서 자간이 0인
      묶음(빈칸·폭 0 글자)에는 tracking을 달지 않고, 빈칸 폭 패스가 kern으로 폭을 준다. 양쪽 정렬의 글자 사이
      벌림(`HwpWordJustification`)도 tracking이 있는 글자에는 tracking에 더한다.
    - **자간 표식**(`HwpAttributedStringKey.letterSpacing` — 자간 비율)은 chunk 기본 사전에 한 번만 싣는다. 자간을
      실은 kern이 빈칸 폭·컨트롤 치환의 kern과 구별되지 않아 줄 끝 자간을 읽는 쪽(`lineEnd`)이 이 표식이
      있는 글자에서만 tracking(없으면 kern)을 읽는다. 묶음마다 속성을 둘 이상 고치면 조판 문자열 생성·속성
      열거가 그만큼 느려지므로(아래 성능) 묶음마다는 운반 속성 하나만 더하고, 묶음이 하나뿐인 chunk(한글
      낱말)는 가변 문자열을 거치지 않는다.
    - **성능** (헌법주석 1,030쪽 로드, 릴리스, 3회 중앙값을 main과 번갈아 2–5라운드): 기본 글꼴 모드 main
      19.5초 → 22.4초(약 +15%), 결정론 resolver 23.5 → 26.7초(+13%), 한컴 글꼴 모드 19.1 → 21.0초(+10%)
      (2026-10-08 최종 코드 — 같은 날 앞선 측정은 18.5 → 21.2·21.8 → 25.0·18.1 → 20.3초로 같은 비율이고, 리뷰
      반영 전후 바이너리를 번갈아 재도 22.0 대 22.1초로 차이가 없다). 전부 tracking이던 첫 구현은 27.7·
      30.6·24.5초(+36·+29·+17%)였다. 남은 몫의 대부분(1.7초)은 라틴·숫자·문장부호가 글자마다 전진량이 달라
      run이 글자 단위로 갈리는 비용이다 — 모델 자체의 비용이다(같은 chunk에 첫 값 하나만 실으면 19.8초).
      자간 표식 키 0.4초, 나머지(분할 계산·줄 끝 재조판·tracking 글자) 0.9초. 결정론 resolver(Menlo)는 한글
      음절을 전부 대체 글꼴로 그리므로 묶음마다 `CTFontCreateForString`을 부르던 4초를 문서 캐시
      (`HwpTextAttributeCache.fallback`)가 없앤다.
  - **묶음 단위로 쓰고 같은 값은 한 범위다.** 대리 쌍 사이에 속성 경계가 생기면 CoreText가 두 반쪽을
    LastResort 글리프로 그리고, 결합 부호를 기저와 다른 값으로 가르면 부호가 기저에서 떨어진다 —
    `HwpLetterSpacing.segments`가 묶음(흔한 글자는 대리 쌍만 보고, 결합 가능한 다음 단위에서만
    `rangeOfComposedCharacterSequence`)마다 첫 글자 전진량 × 자간을 내고 같은 값을 합친다(한글 음절처럼
    전진량이 같은 글자는 run을 쪼개지 않는다). 글리프가 없는 글자는 CoreText가 그 글자만 놓고 고르는
    대체 글꼴(`CTFontCreateForString` — 그 묶음이 제 범위를 가지면 CoreText의 선택과 같다)의 전진량을
    쓰고, 대체 글꼴이 다른 이웃과는 값이 같아도 합치지 않는다(경계가 없으면 CoreText는 앞 대체 글꼴을
    이어 쓴다). 라틴 글자열은 글자마다 전진량이 달라 글자마다 run이 된다 — 렌더러가 run마다 그리던
    실선·음영의 이음매와 메모 앵커 괄호는 `Sources/HwpKitNative/AGENTS.md`의 "음영·실선 장식은 줄 단위로 채운다".
    **첫 글자는 글꼴에 있고 뒤 단위만 없는 묶음**(이모지 변이 선택자 U+FE0F·키캡 U+20E3)은 CoreText가 묶음째
    대체 글꼴로 그린다(Menlo `#️⃣`·`☺️`가 Apple Color Emoji 23pt — Menlo `#`은 12.04pt). 그 묶음은
    `CTFontCreateForString`도 run 글꼴과 갈리므로(Menlo `❤︎`는 Menlo로 그려지는데 조회는 Zapf Dingbats) 묶음만
    조판한 첫 run의 글꼴·폭을 쓴다(`missesTrailingGlyph`·`shapedFallback`). 대체 글꼴 캐시의 열쇠는 묶음의
    **UTF-16 단위열**이다 — `String ==`은 정준 동치라 U+2329·U+3008처럼 글리프가 다를 수 있는 글자를 한 항목으로
    접는다.
  - **줄의 마지막 글자는 자간을 받지 않는다** (`HwpLetterSpacing.lineEnd`·`lineEndExcess`). 한글은 줄 맞춤·
    오른쪽·가운데·양쪽·배분 정렬을 모두 마지막 내용 글자(뒤 공백 제외)를 자간 없는 전진량으로 잰다
    (실측: Menlo 20pt `abcd` 라틴 ±20% 오른쪽 정렬의 `d`가 오른쪽 끝 − 12.00pt; 왼쪽 여백으로 줄 폭을 바꾼 낱말
    줄 표본(`probes/260` fitL·fitJ·fitD — 왼쪽·양쪽·배분 정렬이 같은 결과)의 줄 나눔이 43표본 중 42개 이 모델과
    같다 — Menlo `aaaaa` −20%·+20%(0.5pt 간격 21표본)와 Apple SD 산돌고딕 Neo 낱말 −20%(12표본)는 전부, −5%(0.25pt
    간격 10표본)는 9개다. 남는 하나는 한글이 6낱말을 싣기 시작하는 줄 폭이 표본 간격 하나(0.25pt) 좁은 것으로,
    바로 옆 표본의 6낱말 첫 줄 글자 원점 폭이 한글보다 0.02pt 넓다 — 아래 남은 격차의 HWPUNIT 처리로 보이는
    크기다(원인은 확정하지 않았다). 음수 자간 줄 끝 재조판을 끈 중간 빌드는 36개; #249 `lines`
    문서 24문단의 줄 나눔이 이 모델로 전부 한글과 같다 — main 18문단이 달랐고, 생략을 끄면 2문단이 다르다). **한글 음절도 같다** — 빈칸 없는 음절 열을 줄 폭 0.1–
    0.5pt 간격으로 R1 창 안팎에 둔 57표본(Apple SD 산돌고딕 Neo 20pt −20%·함초롬바탕 20pt −20%·헌법주석 각주와
    같은 함초롬바탕 9pt 장평 95% −5%, `probes/260` hfit)의 첫 줄 음절 수가 전부 이 모델과 같다(생략 없이 재면
    33/57). 양수 자간은 tracking이라 CoreText가 줄 끝에서 매달리는 공백
    처럼 빼고 재므로 이미 같고, CoreText가 줄 폭에 **넣고 잰** 몫(`lineEndExcess` — 음수, 그리고 뒤에 폭 0 컨트롤
    표식이 있어 매달지 못한 양수)만 손을 쓴다: 줄바꿈 코어(`HwpLineBreaker.lineEndSpacingRefit`)가
    음수 몫을 빼고 재면 넘치는 줄을 다시 나누고(이 절의 "측정·렌더 공유 줄바꿈 코어" 계약 5), 오른쪽·
    가운데 정렬 origin(`lineEndSpacingAligned`)과 양쪽 정렬 자연 폭(`HwpWordJustification`)이 그 몫을
    뺀다. **줄 끝의 폭 0 컨트롤 표식(필드 끝·책갈피 등)은 정렬과 음수 자간 줄 나눔에서 없는 것으로 본다** (#260
    리뷰 실측, 한글 12.30 build 6523: 라틴 ±20% 오른쪽 정렬 `abcd` 뒤에 하이퍼링크 끝·책갈피를 둬도 `d`가 표식 없는
    문단과 같은 498.24pt, 줄 폭 387.5pt의 −20% `aaaaa` 줄 나눔도 링크 유무와 같은 6단어 — 2026-10-09 재실측: −20%
    104.0–107.0pt에서 문단 끝 링크·낱말 뒤 링크 모두 평문과 같은 줄 나눔) — 그 앞 글자가 마지막 글자다.
    **양수 자간 줄 나눔에서는 없는 것이 아니다** (#260 PR 리뷰 기각, 같은 build 실측: Menlo 20pt +20%
    `aaaaa aaaaa aaaaa aaaaa`를 마지막 글자 자간을 넣으면 넘치고 빼면 들어가는 줄 폭 154.2–156.0pt에 둠) — 평문은
    2줄인데 표식이 붙으면 앞 글자의 양수 자간이 줄 폭에 들어 줄이 넘친다: 문단 끝 책갈피는 책갈피만 있는 **빈 셋째
    줄**(문단 끝 → 다음 문단 간격이 줄 피치 32pt만큼 길다 — 글자 있는 줄만 세면 놓친다), 문단 전체 링크는
    `aaaaa aaaaa ` / `aaaaa aaaa` / `a`, 둘째 낱말 뒤 책갈피 + 빈칸은 `aaaaa aaaaa` / ` aaaaa ` / `aaaaa`의 3줄. CoreText도
    표식 뒤 tracking을 줄 끝 공백처럼 매달지 못해 표식 앞에서 줄을 나누므로 줄 수·문단 높이가 한글과 같다 —
    리뷰는 줄 경계의 표식을 앞 줄로 되돌리라고 했지만 그러면 한글 3줄 문단이 2줄이 된다
    (`testPositiveSpacingMarkersBreakTheLineLikeHangul`). 남은 차이는 링크 끝 하나다: 한글은 필드 끝 앞 글자도
    함께 다음 줄로 보내는데(낱말을 쪼갠다) 우리는 필드 끝만 보낸다. 실측 키트는 `probes/260/fieldend/`(저장소 밖).
    (`isZeroWidthControlMarker` — 빌더 마커 표식(`hwp.controlMarker`)이 있고 `inlineObjectHeight`가 없는 U+FFFC;
    글자처럼 취급 개체는 내용 글자다). **판별 열쇠는 빌더가 직접 다는 표식이다** (#260 PR 리뷰 두 건).
    ① `controlIndex`로 가르면 안 된다 — extended 컨트롤(필드 시작·책갈피 등)에만 있고 필드 끝(하이퍼링크 끝 포함)은
    inline 코드 4라 없다. 처음엔 그렇게 해 실측한 바로 그 링크 끝을 놓쳤는데(줄 끝 자간 0 — 오른쪽 정렬 `d`
    500.61·495.79pt, −20% 줄 나눔 7단어), 합성 표식 테스트가 실제 필드 끝에 없는 `controlIndex`를 달고 있어
    초록이었다 — 회귀 테스트는 실제 빌더로 만든 링크 문단(`HwpLineEndFieldEndTests`)이다. ② run delegate 유무로
    가르면 안 된다 — 공개 `HwpDrawnTextLayout.lines`로 들어온 호스트 문자열이 조판 문자열 뒤에 자기 delegate
    첨부(폭 있는 U+FFFC)를 이어 붙이면 그 첨부까지 표식으로 읽어 앞 글자의 자간을 빼고 정렬·줄을 나눈다(리뷰
    워크플로 실측: 오른쪽 정렬 첨부 끝 198.56·201.44pt, 여백 200pt). delegate의 refcon(`HwpInlineObjectMetrics`)으로
    폭을 읽는 것도 안 된다 — 호스트 delegate는 refcon 타입이 달라 크래시한다(같은 실측, SIGSEGV). 그래서
    `HwpInlineObjectReservation.attachMarkerDelegate`가 마커에 delegate를 달 때 표식을 함께 달고(delegate를 못 만들면
    둘 다 없다 — 그 U+FFFC는 글리프 폭을 가진다), 판별은 그 표식을 본다. 문서 본문의 U+FFFC 글자도 표식이 없어
    내용 글자다. 개체 마커도 표식을 지니므로 예약 높이로 가른다 — 예약(`inlineObjectReservation`)은 폭·높이가 모두
    양수일 때만 나와 그때만 delegate에 폭과 예약 높이를 주므로 예약 높이 없는 빌더 마커는 폭 0이다(같은 테스트가
    빌더 출력으로 핀한다). 예약 높이는 값이 아니라 **유무**로 본다(`withReservedHeights`가 0을 다시 쓸 여지).
    판별을 넓히면 inline 코드 5–8(8 = 제목 차례 표시)·19·20 마커도 줄 끝에서 투명해지는데 같은 폭 0 무형 문자라
    같은 규칙으로 본다 — 한글 실측은 하이퍼링크 끝·책갈피뿐이다.
    양수 자간은 그 표식에 막혀 CoreText가 매달지 못하므로 그 몫도 정렬·양쪽 정렬이 뺀다.
    **CoreText는 10,240 UTF-16 단위를 넘는 문자열의 kern·tracking을 통째로 무시한다** (실측 — 10,240자는
    적용, 10,241자부터 글자마다·일정 kern·tracking 모두 0; `coreTextSpacingLengthLimit`). 그런 문단은 자간 없이
    그려지므로 줄 끝 보정도 하지 않는다 — 하면 적용되지 않은 자간을 빼서 들어가는 줄을 나눈다. 그런 문단이
    자간을 잃는 것 자체는 main부터의 별건이다. 한 줄 허용(`HwpDrawnTextLayout.slightOverflowLineMetrics`)의
    **정렬 오프셋**은 CoreText가 보통 줄을 정렬하는 **내용 폭**(`HwpLineBreaker.contentWidth` — 줄 끝 공백과
    매달린 양수 tracking을 뺀 폭)에서 줄 끝 자간 몫(`lineEndExcess`)을 뺀 폭으로 잰다(그 몫을 뺀 폭이 줄에 들 때만 —
    보통 줄의 `lineEndSpacingAligned`와 같은 조건이라, 글꼴 차로 정말 넘치는 줄은 그대로다) — 종전 typographic 폭은
    그 몫의 절반(가운데)·전부(오른쪽)만큼 줄을 왼쪽으로 밀었다(헌법주석 렌더 484·485쪽 표 셀의 가운데 정렬 줄:
    `(헌법제3호)`의 잉크 중심이 한글 PDF보다 2.42pt 왼쪽 → 0.42pt), 줄 끝 자간 몫을 빼지 않으면 줄 끝 빈칸
    하나로 이 경로에 들어온 줄이 보통 줄보다 자간만큼 튀었다(#260 리뷰). **판정**은
    typographic 폭 그대로다 — 내용 폭(또는 마지막 글자의 음수 자간을 되돌린 폭)으로 바꾸면 허용 창에 드나드는
    문단이 생기는데, 헌법주석에서 한글이 한 줄인 387쪽 각주는 맞게 되고 한글이 두 줄인 918·971쪽 각주는
    틀리게 되어(main은 387쪽을 두 줄로 겹쳐 그리고 971쪽을 한 줄로 접는다) 순효과가 없었다. 그 판정에 필요한
    것은 폭이 아니라 한글의 줄 캐시(문단의 줄 수)다 — 접힌 줄은 어느 판정이든 한 줄이라 정렬만 고치면 된다.
    빈칸이 없어 CoreText 프레임 정렬을 그대로 쓰는 양쪽 정렬 줄
    (한글·한자 연속)은 CoreText가 마지막 글자의 음수 자간을 넣고 폭을 맞춰 그 글자가 오른쪽 끝을 자간만큼
    넘으므로(Apple SD 산돌고딕 Neo 20pt −3.46pt 줄의 마지막 글자 끝 203.46/200pt) 그만큼 좁은 폭으로 다시
    맞춘다(`lineEndSpacingJustified`, 문단 마지막 줄은 CoreText도 맞추지 않으므로 제외 — 마지막 줄 판정은 LF만이
    아니라 CoreText가 문단을 끝내는 LF·CR·U+2029다: LF만 보면 U+2029로 끝나는 줄을 끝까지 벌렸다, #260 리뷰
    실측 23.12 → 198.56pt). 다시 조판하는 줄은 **프레임 안 줄 머리 자리**(`lineOriginX` — 렌더는 CT 프레임
    원점, 공개 진입점은 문단 들여쓰기)에서 조판한다 — CoreText는 탭 자리를 프레임 왼쪽 끝 기준으로 잡아, 부분
    문자열을 0에서 조판하면 들여쓴 문단의 탭 뒤 글자가 들여쓰기만큼 앞 탭 자리로 당겨진다(리뷰 실측: 왼쪽 여백
    20pt 줄의 `bb` 56 → 48pt). 빈칸 벌림 경로의 자연 폭도 같은 함정이었다(main부터) — 헌법주석 렌더 29쪽(인쇄
    17쪽)의 줄 머리 탭 줄이 자연 폭을 0에서 재 0.43pt 더 벌려 마지막 글자가 오른쪽 끝을 넘었는데(`독` 493.63,
    한글 PDF 493.20) 이제 493.20이다(양 글꼴 모드 렌더 해시가 그 쪽만 바뀐다). 빈칸이 있는 줄도
    남는 폭이 0.25pt 이하이면 종전에는 CoreText 프레임 줄을 그대로 그려 마지막 글자가 자간만큼 넘쳤다(#260 리뷰
    실측: −5–−50% 줄의 1.2–1.7%) — 줄 끝 자간 몫이 있으면 작은 여분이라도 빈칸에 나눈다. 양쪽 정렬이 재는
    줄 끝 자간 몫은 그 줄의 부분 문자열에서 잰다 — 다시 그리는 줄이 그것이라 긴 문단에서도 자간이 실린다.
    줄 끝 공백 판정
    (`isLineEndWhitespace`)은 CoreText가 매다는 집합과 같다 — 탭·줄 나눔·문단 구분과 유니코드 공백(Zs: 묶음
    빈칸 U+00A0·전각 빈칸 U+3000·U+2009 등). 묶음 빈칸을 내용 글자로 보면 빈칸 폭 kern을 자간으로 읽었다.
  - **문단 머리·컨트롤 글자는 측정한 대로 갈린다** (같은 실측): 문단 번호 라벨은 자간을 받되 **라벨의
    마지막 글자는 받지 않는다**(`1.`·`10.`의 숫자는 받고 `.`은 자간 없는 전진량에 거리가 붙는다 — 줄 끝과 같은
    규칙, `removeLastCharacterSpacing`), 글머리표 기호는 받지 않는다(kern 0), 각주·미주 번호(본문 참조·내용
    앞 자동 번호 — 표 142를 못 읽어 각주·미주 번호로 치환되는 자동 번호 포함)는 받지 않는다(kern 0,
    `isNoteNumber`). 글자처럼 취급 개체·탭은 자간에 닿지 않는다(표 앞뒤
    간격이 표 폭 그대로, 탭 뒤 글자가 탭 자리 그대로 — 둘 다 종전 kern도 CoreText가 무시했다). 쪽 번호 등
    다른 컨트롤 치환은 재지 않아 종전(글자 크기 × 자간 kern)대로다.
  - **실문서 줄 대조에는 글꼴 대체와 미구현 줄 나눔 설정이 섞인다.** 헌법주석·`noori`의 한글 음절 줄 대조
    (#249 `hanlines`, 쪽별)는 main 22,349/32,819·47/56 → 22,478·44다. `noori`의 −3줄은 글꼴에서 온다 — 숫자·빈칸이
    한글 전용 HFT 글꼴 HCI Poppy라 우리는 함초롬바탕으로 그리는데 그 전진량이 넓다(`약 6,300여명`의 빈칸 +
    `6,300`: 한글 39.0pt, main 40.1, 이 수정 43.2pt). 종전 "글자 크기의 %" 규칙이 넓은 글리프에서 자간을 더 빼
    우연히 상쇄했다. HCI Poppy를 양쪽 모두 가진 함초롬바탕으로 바꾸고 줄 캐시를 지운 문서를 한글.app으로
    다시 출력하면(문서 전체 줄 묶음 대조, `probes/260` fontsub·`globallines.py`) main 42/49 → 이 수정 45/49이고, 그
    `…여명 / 의국민이` 줄은 한글도 이 수정과 같이 나눈다. 헌법주석도 모든 글꼴을 함초롬바탕으로 바꾸면 main
    24,674/31,176(79.1%) → 25,978(83.3%)이다. 다만 그 조건에서도 2026-10-08 중간 빌드(25,973)에서 줄 끝 자간
    생략(R1)을 끄면 26,112(83.8%)로 139줄 더 맞는다 — 통제 실험(위 57표본·낱말 줄 43표본 중 42·`noori` 같은 글꼴 45 vs 42)과 반대인 이 차이는 R1이 아니라
    조판이 아직 읽지 않는 문단 설정(한글 줄 나눔 단위 `breakNonLatinWord`·최소 공백 `condense` — `Sources/
    CoreHwp/Hwpx/AGENTS.md`) 탓으로 본다: 분석한 줄(각주 `남북관계`)은 한글 줄 내용이 0.42pt 좁아 마지막 글자의
    자간 없는 오른쪽 끝이 본문 오른쪽 끝과 일치했고(R1과 모순 없음), 생략하지 않는 모델의 여분(마지막 글자
    자간 0.41pt)이 우리 쪽의 넓이를 가렸다. 최소 공백을 0으로 바꾼 문서는 한글 출력이 거의 같아(PDF 142바이트
    차) 원인에서 빠졌고, 빈칸 있는 한글 낱말 줄은 한글이 `BREAK_WORD` 문단에서도 낱말 경계에서 나눠 우리
    (음절 사이) 나눔과 갈렸다(`probes/260` wfit) — 줄 나눔 단위는 별건이다.
  - **남은 격차**: HWPUNIT 버림 — 한글은 자간을 0.01pt 단위로 0 쪽으로 버리는 것으로 보인다(Menlo 20pt `a`
    ∓20%의 간격이 9.6417·14.440pt, 정확값은 9.6328·14.449pt). 조판은 정확값이라 긴 줄에서 글자당 0.01pt 미만씩
    쌓인다(`letter-spacing` 8번 문단 24번째 글자에서 0.21pt). 자간만 버리면 한글 음절 줄 맞춤 경계 57표본 중
    2개가 어긋나(함초롬바탕 9pt 장평 95% −5%의 문턱 378.60 → 378.82pt, 한글은 378.58–378.68 사이) 글자 전진량도
    함께 버리는 모델이어야 맞는데(829.35 → 829HU), 그것은 자간과 무관한 글자 폭 전반의 변경이다. MS 워드 호환
    문서에서 줄이 닫는 부호(`)`·`.`)로 끝나면 그 앞 글자도 자간을 잃는 것(#260 `lines` 실측 3줄 — 줄 맞춤에
    드는지 미확인), 글머리표 기호와 본문 사이 거리(한글은 정의의 본문과의 거리 50% = 10pt, 우리는 기호 뒤
    빈칸 글꼴 폭), **글자처럼 취급 개체가 그려지는 자리**(#276, 이 수정 전부터) — 개체 앵커 x(`inlineAnchors`)가
    마커 run의 자리가 아니라 `CTLineGetOffsetForStringIndex`(캐럿)인데, CoreText는 앞 글자에 kern이 있으면 그
    캐럿을 마커 run에서 kern의 **절반**만큼 떨어진 곳에 둔다(양수면 왼쪽, 음수면 오른쪽). tracking은 글꼴마다
    다르다 — 함초롬바탕·Times New Roman·Helvetica는 0, Menlo·Apple SD 산돌고딕 Neo는 kern과 같다(마커에 남은
    kern과는 무관, `probes/260/caret`). 그래서 개체가 그 몫만큼 옆에 그려지고 뒤 글자는 마커 run 폭 뒤에 놓여
    제자리다. 자간만의 문제가 아니다 — 빈칸 폭 패스(#249)가 빈칸에 kern을 주므로 **빈칸 뒤 개체**가 가장 흔하다
    (`inline-object-baseline`의 그림 18개가 main·이 수정 모두 한글보다 1.2–4.0pt 왼쪽 — 40pt 줄 빈칸 kern +8 →
    −4). 자간 쪽은 so260-misc 글자처럼 취급 표 앞 글자 −20%에서 셀 글자가 마커 run보다 `b` −2.388pt의 절반
    1.19pt·`가` −3.88pt의 절반 1.94pt 오른쪽(main은 kern ±4pt의 절반 2.0pt — 양수 자간에서도), 이 수정의 양수
    자간은 함초롬바탕에서 tracking이라 어긋나지 않는다.
  - 가드: `HwpLetterSpacingTests`(묶음·대체 글꼴·운반 속성 선택·앞 빈칸·혼용 = tracking 등가(macOS·iOS 공통
    글꼴)·줄 끝 자간·라벨(한글 마지막 글자의 kern 운반 속성)·글머리표·각주 번호·문서 캐시의 커닝 집합 1회
    조회)·`HwpLineEndFieldEndTests`(실제 빌더로 만든 링크 끝 — 줄 끝 자간·왼쪽·오른쪽·가운데 정렬의 평문과 글자
    자리 동일·겹친 필드 끝·링크 끝 뒤 빈칸·−20% 줄 나눔과 측정 ≡ 렌더·+20% 표식 줄 나눔이 한글 줄 수와 같음·개체와 본문
    U+FFFC는 내용 글자·호스트 delegate 첨부는 내용 글자(오른쪽 정렬 끝 200pt)·빌더 표식 폭 0 불변식)·`HwpLetterSpacingEdgeCaseTests`(표식 판별 진리표·줄 끝 Zs 공백·컨트롤 표식(extended·inline)·10,240자 상한·캐시 열쇠·뒤 단위만 없는 묶음·방점·
    첫가끝 초성 묶음·치환 글리프의 혼용 = tracking(NotoNastaliqUrdu))·`HwpKerningCoverageTests`(kern·GPOS·GSUB 합성
    표·치환 입력 고정점(델타·배열·다중·대체·확장·사슬, 조작 표의 결과 1회 방문)·공유 오프셋 조작 표(중복 방문 시 예산 초과)·
    넓은 범위의 낱말 단위 예산·유형이 다른 룩업의 공유 부분표·시스템 글꼴)·`HwpLineEndSpacingTests`(줄 끝
    재조판·들여쓴 탭 줄의 줄 머리 자리(줄바꿈·양쪽 정렬 재조판·공개 진입점)·문단 구분자 LF·CR·U+2029로 끝나는
    양쪽 정렬 줄·창 단위 재조판·예산 절단·정렬·빈칸 없는/여분 작은 양쪽 정렬·한 줄 허용)·`HwpSpaceWidthTests`(빈칸 자간)·`FixtureLetterSpacingTests`
    (`letter-spacing` 쌍, 한글 PDF 글자 원점 0.25pt + 글자당 0.01pt 안 + 줄 맞춤 두 문단의 줄 나눔)·
    `HwpSelectionRTFTests`
    (RTF 복사가 tracking을 kern으로 옮긴다)
- 실측 튜닝 상수는 `Tuning/HwpRenderTuning.swift` 에 근거 주석과 함께 —
  값 변경은 fidelity 전수 + 블록 스냅샷 + 실물 대조 필수 (값 핀:
  `HwpRenderTuningTests`). 차트 투영 기하 (`HwpChartPainter`)는 예외로 in-place
- **UI 색 리터럴은 실측 튜닝 상수가 아니다** — `Utils/HwpColor+CGColor.swift` 의
  `CGColor` 확장에 둔다 (`hwpBlack`·`hwpWhite`·`hwpTrackChange`). 한글 실물과
  맞춘 수치가 아니라 우리가 고른 색이라 fidelity 게이트의 대상이 아니고, 그래서
  `HwpRenderTuning` 에 넣으면 값 핀·실물 대조 절차가 헛돈다. 변경 추적 표시색은
  `HwpTextRunBuilderMarks` (삽입·삭제 글자) 와 `HwpPaginator.emitTrackChangeBars`
  (문단 왼쪽 변경 막대) 두 곳에 각각 하드코딩돼 있던 것을 #73이 `hwpTrackChange`
  하나로 합쳤다 — 갈리면 같은 변경의 글자와 막대가 다른 빨강으로 그려진다
- borderFill 참조는 **1-based (0 = 없음)**: `resolvedBorderFill` 은 id-1 을 먼저, 원래 id 를 다음에 시도
- Sendable actor: `HwpPaginator`, `HwpImageCache` (HwpKitNative)
- **`HwpFontResolver.testDeterministic`은 폰트 조회 세 축을 모두 닫는다** —
  시스템 등록 폰트 (`usesSystemFontLookup`)·한컴 번들 (`usesInstalledHancomFonts`)·
  문서 대체 글꼴 (`usesDocumentAlternatives`). 모든 face가 Menlo로 떨어져 설치
  폰트와 무관하게 같은 CTFont가 나오고, 그 덕에 **커밋된** 기준선을 쓰는 렌더
  가드 4종이 CI와 기여자 머신에서 함께 돈다 (루트 AGENTS.md "렌더 가드 다섯 층").
  시스템 축이 가장 늦게 닫혔다 (#69) — HWP 원문 face 이름이 그 자체로 시스템
  폰트명일 수 있어 (`굴림`·`바탕`은 MS Office가, `함초롬바탕`은 한글 정식 설치가
  같은 한글 이름으로 등록한다) 나머지 두 축만 닫으면 그 폰트가 깔린 머신에서만
  실폰트로 조판된다. 조회 축을 새로 더하면 **여기서도 함께 닫고**
  `HwpFontResolverTests`에 축별 가드를 추가할 것 — 결정론 쪽만 단언하면 플래그가
  반대로 꽂혀 기본 resolver의 조회까지 꺼져도 통과하므로, 두 resolver가 같은
  이름을 다르게 본다는 것까지 단언한다 (`resolve`는 전 문서 로드의 핫패스다).
  **넷째 축은 대체 폰트다** (`fallbackCascade`, #95): 세 축을 닫아도 Menlo가 못
  가진 글자는 CoreText가 **호스트에 설치된 폰트 목록**에서 고른다. 헌법주석은
  2,054자 중 1,929자(94%)가 Menlo 밖이라 조판 전체가 그 선택에 달려 있었고,
  로마숫자 `Ⅵ`(U+2165)가 이 머신에선 Helvetica-Oblique·CI 러너에선 다른 폰트로
  잡혀 각주 줄 높이가 1pt 갈렸다 (PR #97의 블록 스냅샷 CI 실패). 대체 목록을
  `["Apple SD Gothic Neo", "Hiragino Sans", "Apple Symbols"]`로 명시해 닫았다 —
  셋 다 macOS·iOS 기본 탑재라 러너 구성과 무관하다. 닫은 뒤 두 플랫폼이 같은
  값을 낸다 (각주 겹침 실측 macOS 7,521·iOS 7,541 → **양쪽 7,542**). 배포
  resolver는 캐스케이드를 비워 둔다 (사용자 기기 폰트로 최대한 그리는 것이 맞다).
  가드: `testDeterministicResolverPinsSubstitutionFont`

## 측정·렌더 공유 줄바꿈 코어 (`HwpLineBreaker`, #80)

측정 (`HwpParagraphLayout.layout`)과 렌더 (`HwpDrawnTextLayout.lines`)는
**줄바꿈 결정을 공유한다** — 양쪽이 `Text/HwpLineBreaker.swift`의
`nextFrameChunk`를 불러 같은 `CTFramesetterSuggestFrameSizeWithConstraints`
상자에서 같은 `CTLine` 경계를 얻는다. 공유하는 것은 **줄바꿈 사실**(문자
분할·origin)까지고, 그 뒤 높이 후처리는 목적이 달라 양쪽이 각자 유지한다:
측정의 `trailingSpacing`·`clampedLineHeight`는 전진량·절단 모델, 렌더의 raw
height는 잉크 모델이다.

**코어의 이름이 곧 계약이다.** 공유 멤버 5개(`FrameChunk`·`nextFrameChunk`·
`paragraphStyle(in:at:)`·`paragraphCGFloat`·`availableLineWidth`)만 여기 있고,
`HwpDrawnTextLayout.resumeBaseline`·`fallbackLineAdvance`는 호출자가 `lines()`
뿐이라 렌더 쪽에 남겼다 (측정은 같은 일을 `makeLineFrames`가 origin 델타로
자체 처리한다). 한쪽만 쓰는 멤버를 넣으면 이름이 다시 거짓말을 한다 — 이
분리 전 코어의 이름은 `HwpDrawnTextLayout`이었고, 측정 경로를 따라온 사람에게
그 코어가 왜 거기 있는지 드러나지 않았다. 줄 나눔을 고치는 규칙은 확장 파일에 둔다 — 줄 끝
자간(`HwpLineBreakerLineEnd.swift`)과 **단보다 넓은 개체 앞의 구역·단 정의 표식**
(`HwpLineBreakerOverwideObject.swift`)이고, 둘 다 `nextFrameChunk` 안에서만 불려 두 경로가 함께
받는다. 후자는 CoreText가 폭 0 표식(U+FFFC)도 글자로 세어 넓은 개체 앞에서 줄을 나누는 것을
되돌린다: 정의 표식(`hwp.definitionMarker`)만 든 줄에 뒤 개체와 거기 매달린 공백·줄 나눔까지를 합친다. 개체 뒤에 글이 이어지면
(첫 줄 들여쓰기 때문에만 넘친 개체) 재조판(`lineEndSpacingRefit`)이 그 글을 다음 줄부터 새로 나눈다.
합친 줄은 재조판에서도 매달린 공백을 미리 보기 길이(`joinedObjectProbeLength`)까지만 조판한다.
줄머리에서 조판하므로(`CTTypesetterCreateLineWithOffset`) 매달린 탭도 단의 왼쪽 끝에서 센 탭 자리에서 끝난다(PR 리뷰).
합친 줄의 x는 표식 줄의 것이 아니라 **줄머리**다 — 표식 줄은 폭이 0이라 가운데·오른쪽 정렬에서 줄
한가운데·끝에 서고, 한글은 줄보다 넓은 개체를 정렬과 무관하게 줄머리에 둔다. 개체가 줄에 들면 정렬을 따른다 —
개체 뒤의 닫는 문장 부호·끊지 않는 빈칸이 넘칠 때도 CoreText가 표식을 갈라 놓는다(PR 리뷰). 보이는 글자나 다른 컨트롤이
있거나 저작된 줄 나눔이면 합치지 않는다(한글도 그때는 줄을 나눈다).

계약 다섯 가지 (넷은 여러 라운드가 쌓았는데 문서에 한 글자도 없던 것들이고, 다섯째는 #260이 더했다):

1. **줄 예산 절단.** 문단당 줄 프레임 상한은 `HwpParagraphLayout.maximumLineFrames`
   (100,000) — 좁은 단과 거대 문단의 곱이 페이지 상한 전에 메모리·CPU를 고갈시키는
   것을 막는다. 초과분은 페이지 상한과 같은 **절단** 계약이다 (조용한 손실이 아니라
   상한).
2. **미완 마지막 줄은 커밋하지 않는다.** 문자열 끝 전에 잘린 청크의 마지막 줄은
   `keepCount`에서 빼고 그 줄 **시작**을 `nextStart`로 돌려, 두 경로가 같은 `CTLine`
   경계에서 재개한다. 미완 줄을 커밋하면 다음 청크가 같은 문자를 다시 조판해 측정
   줄 수가 렌더보다 많아진다.
3. **잘린 청크가 한 줄뿐이면 쪼개지 않는다.** 예산보다 긴 한 시각 줄은
   `CTTypesetterSuggestLineBreak`로 실제 끝을 찾아 확장 재프레이밍한다. break 폭은
   `tailIndent`(문단 오른쪽 여백)까지 반영해야 재프레이밍이 여러 줄로 벌어지지
   않는다.
4. **재프레이밍 결과가 여러 줄이 돼도 `keepCount`는 남은 예산이 상한이다.** 3번의
   구제가 `maximumLineFrames`를 우회하는 뒷문이 되지 않게 하는 하드 불변이다.
5. **음수 자간 줄은 마지막 글자의 자간을 빼고 다시 잰다** (#260, `lineEndSpacingRefit`). 한글은 줄의
   마지막 글자에 자간을 주지 않고 줄을 맞추는데 CoreText는 음수 자간(kern·tracking)을 넣고 잰다 — 그렇게 재면
   넘치는 줄을 자간을 뺀 폭으로 다시 나누고, 그 뒤를 새 프레임으로 다시 조판해 **한 청크로** 잇는다.
   청크를 쪼개면 정상 문단이 호출 한 번에 덮인다는 전제(아래 3-way 대조, 측정·렌더 루프의 "단일 청크"
   주석)가 깨진다 — 실제로 첫 구현이 그랬다(측정 19줄 ≠ 공유 코어 6줄). 이어 붙인 줄의 origin은 각
   프레임의 것이다(문단 중간에서 시작하는 프레임도 CoreText가 이어지는 줄 들여쓰기를 준다 — 실측).
   **고친 줄 뒤는 창 단위로 다시 조판한다** (#260 리뷰) — 고친 줄마다 문단의 나머지를 통째로 조판하면 고칠 줄
   수 × 문단 길이라 이차였다(한글 음절 4만 자 −10% 문단 3.2초 대 0.38초, −50%면 거의 모든 줄을 고친다). 고친
   줄 길이의 8배(256…4,096자) 창만 조판해 마지막(창 끝에서 잘렸을 수 있는) 줄을 빼고 잇는다 — CoreText의 줄
   나눔은 줄 시작부터 탐욕적이라 창 안 앞 줄들은 나머지 전체를 조판했을 때와 같다(`testLongParagraphRefitMatchesLineByLine`).
   다시 나눌 길이는 **실제 줄 머리 자리**에서 잰다(`CTTypesetter…WithOffset`) — CoreText의 탭 자리가 프레임
   왼쪽 끝 기준이라, 들여쓴 문단의 탭 줄을 0에서 재면 한 낱말 일찍 나눴다(`testRefitMeasuresIndentedTabLinesAtTheirOffset`).
   예산 절단·미완 줄 이월은 청크 끝에 닿는 창에 같은 규칙으로 건다 — 그 창의 줄이 하나뿐이면 덜 찬 줄이라
   커밋하지 않고 다음 호출로 넘긴다(커밋하면 예산 경계, 곧 낱말 가운데에서 끊긴다;
   `testRefitDoesNotCommitTheBudgetCutLine`). 다시 나눌 길이는 마지막 글자가 바뀔 때마다 자간도 바뀌어 고정점
   반복(4번)으로 찾는데, **반복이 끝나도 넘치면 줄 나눔 자리를 하나씩 앞으로 옮겨**(지금 줄보다 조금 좁은 폭으로
   CoreText에 묻는다) 마지막 글자 자간을 빼고 재도 들어가는 가장 가까운 자리를 찾고, 어느 자리도 들지 않으면 첫
   묶음만 둔다(`fittingBreak`, #260 PR 리뷰) — 들어가는 자리가 있는데 넘치는 줄을 확정하지 않고, 결과가 반복 상한에
   좌우되지 않는다. 첫 묶음은 한글 실측이다(2026-10-09: `가…차` 96·45·21·10·4.7·2.2·1·1·1·1pt −50% 뒤 20pt `하`를
   이은 문단, 첫 글자만으로도 넘치는 76.5–78.0pt에서 첫 줄 `가`; 넷째 반복 후보로 되돌아가던 첫 수정은 77.5pt에서
   `가나`를 확정했다 — `testRefitKeepsOnlyTheFirstCharacterWhenNothingFits`). 반복은 줄 나눔 자리를 한 번에
   하나씩 당기는데, 크기가 급격히 줄어드는 글자열은 작은 끝 글자를 떼면 그 앞 큰 글자의 음수 자간이 되살아나 마지막 글자 자간을 뺀 폭이 오히려 늘어서 들어가는 자리가 네
   자리보다 멀리 있다(실측: Apple SD 산돌고딕 Neo `가나다라마바` 80·40.5·20.5·10.5·5.5·3pt 자간 −50%,
   줄 폭 69.21pt에서 두 글자 줄 69.6325pt가 확정됐다 — 한 글자는 69.2pt; 한글 12.30도 69.42pt에서 `가` 한 글자,
   `testRefitKeepsLookingPastTheFixedPointBudget`·폭 스윕 `testRefitNeverCommitsAnOverflowingLineThatCouldBeShorter`).
   **남은 차이: 한글은 줄을 앞에서부터 탐욕적으로 채운다** — 다음 글자를 놓으면 넘치는 첫 자리에서 나눈다. 우리는
   들어가는 가장 긴 자리를 고른다. 마지막 글자 자간을 빼고 잰 줄 폭은 다음 글자가 앞 글자의 |자간| 비율보다 작을
   때(−50%면 절반 미만) 글자를 더해 줄어들 수 있어 둘이 갈린다 — 같은 문단의 78.5·79.5pt에서 한글은 `가`(둘째 글자를
   더하면 넘친다), 우리는 7·9글자(그 자리는 들어간다). 그런 급격한 크기 변화가 한 줄에 있을 때만이라 고치지 않았다.
   더 짧게 나눌 수 없는 줄은 그대로 둔다. 코드는
   `Text/HwpLineBreakerLineEnd.swift`(타입 본문 길이 한도 때문에 확장으로 갈랐다).

가드는 두 층이다.

**합성 단위** — `HwpParagraphLayoutTests`가 계약별로 겨냥한다:

| 계약 | 가드 |
|---|---|
| 1 줄 예산 절단 | `testLineFrameAccumulationHonorsCap`(측정) · `testDrawnLinesHonorMaxLineFrameCap`(렌더) |
| 2 미완 줄 이월 | `testCappedFramingPreservesLineBoundaries` · `testCappedMeasurementMatchesRenderRanges` · `testCappedBaselineMatchesUncapped`(재개 baseline) |
| 3 한 시각 줄 재프레이밍 | `testWideSingleLineNotSplitAcrossChunks` · `testDrawnLinesFrameEntireWideParagraphBeyondCharCap` |
| 4 `keepCount` 하드 상한 | `testMaxLineFramesBudgetNotExceededWithTailIndent` |

**픽스처 스케일** — `HwpLayoutRenderParitySweepTests`가 실픽스처의 모든 문단을
(컨테이너 문단까지 프로덕션 `HwpPaginator.childParagraphs(of:)`로 재귀해)
측정·렌더·공유 코어 3-way로 대조한다. 상시 CI에서는 legacy를 stride 31로
표본하고, `HWP_PARITY_SWEEP=1`이 전수다 (실측 2026-08-22: 대조 21,436건 위반 0,
127초). **렌더 쪽과는 줄 범위만 대조한다** — 폭·ascent는 양쪽 정렬 재조판이
갈라 놓으므로 재조판 전 프레임 줄인 공유 코어와 맞춘다.

**이 스윕이 무엇인지 오해하지 말 것 — 발견용이 아니라 잠금용이다.** 세 경로가
지금은 같은 코어를 쓰므로 대조는 대체로 항등식이고, 그래서 이 가드가 하는 일은
"계속 같은 코어를 쓴다"를 못박는 것이다. 빨개지는 날은 넷 중 하나다: ① `layout`이
입력을 다시 변형하거나(#80 조각 3 이전 상태로의 회귀), ② 한쪽만 slight-overflow
술어·폭 클램프를 바꾸거나, ③ 네 번째 줄바꿈 구현이 끼어들거나
(`HwpMemoPanelPainter.wrappedLines`가 그 예다 — 메모 본문은 이 스윕 밖이다),
④ 새 컨테이너가 `childParagraphs`에 추가되며 문단 수 핀이 어긋나거나.

**public 승격은 하지 않는다.** internal 유지가 기본값이고, 승격한다면 그 표면은
`breakLines(attributedString:width:)` 같은 폭·문자열 API로 표현할 수 없다 —
7인자와 `keepCount`/`nextStart` 재개 계약이 시그니처에 있어야 한다.

### 측정 입력 계약 (#80 조각 3)

**`HwpParagraphLayout.layout`은 문단 스타일이 이미 부착된 문자열을 받는다.**
정렬·들여쓰기·줄 간격·문서 정의 탭은 전부 그 부착본이 나르고, `layout`은 사본을
뜨지 않고 **그대로** framesetting한다. `paraShape` 인자는 부착본이 나르지 못하는
것에만 쓴다 — 문단 위/아래 간격, 강제 줄 높이 클램프,
`lineHeightAppliedAsSpacing` (`ParagraphMetrics`). 그래서 **스타일을 부착한
paraShape와 같은 값**이어야 한다.

- 부착은 `HwpTextRunBuilder.build` 꼬리의 `attachParagraphStyle`이 한다. 문자열을
  직접 만들어 넘기는 호출부(테스트 포함)는
  `HwpParagraphLayout.paragraphStyle(for:attributedString:tabStops:)`로 같은 부착을
  해야 한다. 안 하면 CT 기본값(natural 정렬·자연 줄 높이)으로 조판돼 렌더와
  어긋난다 — 조용히.
- **`layout`에 닿는 경로는 전부 `paraShapeOrDefault`로 shape를 푼다** — 부착
  (`attachParagraphStyle`) · `HwpParagraphMeasurer` · `HwpPageChromeBuilder` ·
  `HwpPaginator.layout` 넷. 부착이 `paraShape(for:)`(nil 가능)를 쓰던 시절에는
  paraShape 표가 통째로 빈 문서에서 부착만 생략되고 측정은 기본 shape로 조판해
  둘이 갈렸다. 종전에는 `layout`이 스타일을 재생성했으므로 그 갈림이 이론이었지만,
  지금은 **측정 결과 자체**가 달라진다.
  **`paraShape(for:)`의 nil은 표가 통째로 빌 때만 나온다** — id는
  `HwpIndex.makeIndex`가 배열 오프셋으로 매긴 조밀한 값이라 (`paraShapeArray`에
  id 필드가 없다) 표가 비어 있지 않으면 id 0이 반드시 있고 뒤 폴백이 항상 걸린다.
  즉 이 축은 정상 문서가 아니라 **손상·조작 DocInfo**다. 픽스처 35종 중 0개라
  합성 가드로만 잡힌다:
  `HwpMeasurementInputContractTests.testEmptyParaShapeTableStillAppliesDefaultParagraphStyle`
  (부착을 되돌리면 줄 피치가 16.0 → 12.44pt로 떨어져 빨개진다). `HwpPaginator.layout`도
  그 문서에서 종전에는 높이 0으로 조기 반환해 본문 전체가 같은 y에 겹쳐 그려졌다.
- 없앤 것이 사본만은 아니다 — **스타일 출처가 한 함수 안에서 둘로 갈려 있었다.**
  `layout`은 사본을 뜨기 전에 `slightOverflowLineMetrics`를 부르는데 그 술어는
  **부착본** 스타일을 읽고 그 분기에서 바로 반환했고, 그 아래 일반 분기만
  **재생성** 스타일을 읽었다.
- `layout`의 `tabStops:` 인자는 이 계약과 함께 **없앴다**. 탭이 조판에 닿는
  경로가 부착본 하나로 좁혀져, 남겨 두면 조용히 무시되는 인자가 된다.

### 조각의 줄 수 계약 (#166)

**문단을 잰 줄로 높이를 잡아 놓은 조각은 렌더러가 그 줄 수 그대로 그린다.**
조각 문자열 전체에 `HwpAttributedStringKey.measuredLineFragment` 표식이 붙고
(`HwpParagraphLayout.measuredLineFragment(of:range:)` — `continuationFragment` 위에
표식만 더한다), `slightOverflowLineMetrics`는 표식을 보면 nil을 돌려 렌더(`lines`)와
조각 재측정(`layout`) 모두 문단 단위 한 줄 넘침 허용 규칙을 건너뛴다.

- **표식을 다는 경로 = 조각 높이가 측정 줄 전진량만으로 난 경우.** 후보는 셋 — 쪽·단
  경계 흐름 분할 `HwpPaginator.appendLineSliceBlock`, 표 행 분할
  `HwpTableSplitter.paragraphFragment`, 다단 균형 재배치
  `HwpColumnBandController.balancedBlocks` — 이지만 **함수가 아니라 높이 출처로 판정한다**
  (이슈 본문 "수정 방향" 둘째 항목, PR 리뷰). 세 경로 모두 저장본 줄 캐시가 유효하면
  문단 높이가 캐시 값(`height(for:fallback:)`·`preferCachedHeight`)이고 **마지막 줄의
  전진량이 그 잔여**라, 마지막 줄을 담은 조각의 높이는 측정값이 아니다. 그래서
  `HwpLaidOutParagraph.heightIsMeasured`·`bandTextBlocks`의 `heightIsMeasured`·
  `HwpFragmentPlacement.heightIsMeasured`(문단 높이 == `paragraphFrame.totalHeight`)가
  출처를 나르고, `HwpFragmentLineAdvances.heightIsMeasured(endingBefore:)`(마지막 줄 미포함
  이거나 문단 높이가 측정값)·`HwpTableSplitter.fragments`(위 조각 참, 아래 조각은 부모 출처)·
  `bandLineUnits`(원점 델타 단위 참, 잔여·평균 단위는 블록 출처)가 조각마다 판정한다.
  판정과 부착은 `HwpParagraphLayout.measuredLineFragment(_:heightIsMeasured:measuredLineCount:
  measuredWidth:columnWidth:)` **하나**가 맡고 표식이 있던 입력은 먼저 벗긴다(표식 단 블록을
  다시 나누는 경로 — 균형 재배치·표 다중 쪽 분할).
- **한 줄 조각(측정 줄 1개)에는 달지 않는다.** 문단 전체 블록의 한 줄은 한 줄 넘침 규칙으로
  접혀 잰 것일 수 있어 표식이 두 줄로 되돌리고, 문단에서 잘라낸 한 줄은 잰 폭에 들어가
  좁지 않은 단에서는 표식이 렌더를 바꾸지 못한다.
- **폭이 다른 단으로 옮겨진 측정 높이 조각은 그 단 폭으로 다시 잰다** (PR 리뷰 3차 —
  표식은 접힘만 막아, 넓은 단에서는 CT가 줄을 합쳐 잰 높이의 상자 아래가 비고 좁은 단에서는
  줄이 늘어 상자를 넘쳤다). 흐름 분할은 `HwpFragmentRemainder`(나머지 줄·전진량·잰 폭)를
  `remeasureRemainderIfNeeded`가 단이 바뀔 때마다 목적 단 폭으로 다시 재고, 균형 재배치는
  `rebalancedFragment`가 옮겨진 조각을 다시 잰다(`bandTextBlocks`가 문단 모양을 나른다).
  그래서 표식 판정에 오는 측정 높이 조각은 늘 잰 폭 그대로다. 한 줄로 잰 문단을 통째로
  옮기는 갈래(`moveWholeParagraphToNextColumn`)도 같은 헬퍼로 다시 잰다 — 다시 잰
  문자열(목적 단으로 다시 푼 개체 예약)을 그대로 그리고, 여러 줄이 됐으면 통째로 놓지 않고
  조각 루프가 그 단부터 나눈다(PR 리뷰: 목적 단보다 큰 상자는 여백·뒤 내용으로 넘친다).
  세부 규약(리뷰 워크플로가 잡은 것들):
  - **문단 지표는 문단 전체 문자열로** — `layout(metricsReference:)`. 조각 부분 문자열로
    `ParagraphMetrics`를 만들면 비율 줄 간격의 마지막 줄 높이가 조각의 최대 글자 크기로
    잘려(20pt 한 글자로 시작하는 10pt 본문의 나머지 마지막 줄이 32pt가 아니라 16pt) 상자가
    그려지는 줄보다 짧아진다. CT 줄 원점은 부착 스타일(문단 전체)을 따르므로 지표만 갈렸다.
    균형 재배치는 `BandTextBlock.metricsReference`(뒤 조각 블록에 실린 문단 전체 문자열)로
    같은 기준을 지킨다 — 뒤 조각 블록은 쪽의 첫 단위라 오늘의 재배치가 다른 단으로 옮기지
    않지만 지표의 출처를 구조로 잠근다 (PR 리뷰).
  - **조각 첫 줄의 ascent 초과분 보정은 없다** (#180) — 줄 프레임 원점이 줄 상자 상단이라
    조각 상단이 곧 첫 줄 상자 상단이고, 다시 잰 나머지도 전진량 합 그대로다 (종전 CT baseline
    원점 모델에서는 #164 `ascentExcess`·`precedingBaseline`이 그 몫을 앞뒤 조각 사이에서 옮겼다).
  - **문단 아래 간격은 문단 끝을 담은 조각의 몫** — 균형 재배치의 가운데 조각(3단 이상)은
    다시 잰 높이에서 `paragraphSpacing`을 뺀다. 문단 위 간격은 커서가 이미 소비했고 0 하한은
    `authoredBeforeGap`과 같다.
  - **자르지도 다시 재지도 않는 블록은 문자열·높이 그대로** — 쪽·단 경계로 나뉜 문단의 뒤
    조각 블록(줄 목록 없는 단위 하나)이 밴드 닫힘 재배치를 지나며 제자리에 남을 때 표식을 다시
    판정하면 줄 수를 몰라(단위 1개) 벗겨져 #166 증상이 되살아난다 (HEAD의 잔여 결함).
  - **비용 상한** — 다시 재기는 나머지 전체를 복사·조판하므로 단이 바뀔 때마다 하면 (단 수 ×
    나머지 길이)로 이차다. 문단당 `HwpFragmentRemainder.maximumRemeasures`(64)와 줄 예산
    (`maximumLineFrames − 놓은 줄`)을 두어 병적 문서(1pt 폭 단 + 수백만 자)에서도 선형이고
    문단당 줄 상한을 우회하지 못한다. 넘으면 잰 폭의 줄로 두고 표식 판정이 가린다.
- **캐시 높이 문단의 조각만 잰 폭과 다른 단에 온다** — 그 판정은 폭 허용 오차 없는 실제
  줄바꿈이다 (PR 리뷰 2차 — 종전 `sameWidth`의 0.5pt는 앵커 재조판 문턱이지 줄바꿈 판정이
  아니다: 단 폭은 HWPUNIT 단위로 저작돼 0.4pt 좁은 단이 실제로 있고, 잰 폭에 꼭 맞던 31자
  줄은 0.01pt만 좁아져도 다시 나뉜다). 놓이는 단 폭 ≥ 잰 폭이면 CT 줄이 늘 수 없어 그대로
  단다(줄이 합쳐져 아래가 빌 수는 있다 — 캐시 축). 좁으면 렌더러가 그 폭에서 조각을 접을
  때만(자연 폭 ≤ 1.06배) 표식을 단 조각을 실제로 조판해 그려지는 줄 수가 측정 줄 수 이하일
  때 단다 — 넘으면(라틴 "a " / "b×70 " 조각이 0.3pt 좁은 단에서 세 줄) 종전 접힘(가로 6%
  이내 넘침)이 상자를 세로로 넘치는 것보다 낫다. 표식이 붙은 조각의 줄바꿈이 잰 폭과
  달라지므로 **줄 안 개체 앵커 문맥과 예약 재해석도 같은 정확 비교로 재조판한다**
  (`fragmentAnchorLines`·`placedFragment`, "앵커 규칙" 절).
- **달지 않는 경로 = 한글이 저장한 높이를 따르는 조각.** 절대 캐시 run
  (`HwpAbsoluteCachePlacer.runAttributedSlice`)·다단 캐시 run(`placeCachedColumnRuns`)·
  각주 이어짐(`HwpFootnoteFragment`), 그리고 위의 캐시 잔여 조각. 그쪽의 오라클은 캐시
  줄 수라, 폰트 대체로 CT 줄이 캐시보다 많을 때는 접힘이 캐시와 맞는 쪽이고 반대일
  때는 틀리는 쪽이라 종전을 유지한다 — `fragmentLineFramesAsDrawn`의 앵커 접기(#164)는
  이 경로에만 남는다.
- **규칙을 조각에 다시 적용하면 안 되는 이유**: 규칙은 문단 **전체**의 자연 폭 기준이다.
  문단 전체가 접히지 않았다면 측정 줄은 둘 이상이고 조각 높이는 그 줄들의 전진량
  합이다. 조각만 따로 접으면 "측정 2줄 ↔ 렌더 1줄"이 되어 이 규칙이 막으려던 어긋남이
  조각에서 그대로 난다 — 이슈의 재현은 `가` 61자를 `30a + δ` 폭에 놓아 30·30·1자로
  나눈 뒤 뒤 두 줄(31자)을 조각으로 만드는 것이고, 발생 조건은 글자 수가 아니라 조각의
  자연 폭이 단 폭의 1.06배 안인지다 (정렬은 넘치는 방향만 바꾼다).
- **한글 12.30 실측** (2026-09-11, 합성 HWPX): 305pt 폭·함초롬바탕 10pt에 `가` 311자
  (한글도 31자/줄 — 글자 폭 9.77pt = 2000/2048em)를 쪽 높이 152pt에 흘리면 둘째 쪽은
  31자 + 1자 두 줄이고 다음 문단이 그 아래 16pt 피치에 온다(재저장 `linesegarray`
  textpos 295·326·다음 문단 vertpos 3200). 한컴 폰트 모드의 우리 렌더도 둘째 쪽
  조각(32자)을 두 줄로 그려 잉크 띠 3개의 피치가 같다 — 세로 1.5pt 상수 오프셋은
  첫 쪽에도 똑같이 있던 #178 베이스라인 축이고, 그 축은 이제 닫혔다 (위 "라인
  세그먼트 캐시"). 수정 전은 32자를 한 줄로 접어 다음 문단 위에 줄 하나가 비었다.
- 가드: `HwpMeasuredLineFragmentTests` — 술어 단위(왼쪽·가운데·오른쪽 정렬)와 세
  경로 각각의 합성 문서(표식·높이 = 줄 수 × 전진량·렌더 줄 수·마지막 줄이 상자
  마지막 줄 자리, 한 줄 조각 무표식, 0.3pt 좁은 단의 라틴 조각 실제 줄바꿈 판정 — 0.5pt
  허용 오차를 되살리면 빨개진다). `HwpMeasuredLineFragmentCacheTests` — 캐시 세 줄·CT 네 줄
  문단에서 세 경로의 잔여 조각이 무표식·한 줄 접힘을 유지하고 앞 조각은 표식, 0.4pt 좁은
  단(PR 리뷰 재현)으로 옮겨진 한 줄·두 줄 조각이 다시 재어져 두 줄 상자(흐름 분할·균형
  재배치)이고 줄 안 도형이 그려진 마커(둘째 줄 첫머리)에 놓이는지.
  `HwpMeasuredLineFragmentRemeasureTests` — 좁은 단 → 넓은 단(흐름 분할·균형 재배치)에서
  나머지가 다시 재어져 상자 높이 = 그려지는 줄이고 뒤 문단이 바로 아래 오는지, 넓은 단 →
  좁은 단에서 늘어난 줄이 상자에 담기는지, 캐시 높이 문단은 다시 재지 않는지.

## 새 블록 종류 추가

1. `Model/HwpBlock.swift` 의 `HwpBlockKind` + `Model/HwpBlockPayload.swift` 에 payload case 추가
2. `Layout/HwpPaginator.swift`: `childParagraphs(of:)` (모델 문단 순회) 와
   `appendControlBlocks(from:depth:)` (렌더) 양쪽에 추가. 전자는 진단 walk 전용이
   아니다 — 탐색 목록 수집 (#77)·메모 복구 진단·중첩 블록 방출·각주 코디네이터·
   번호 생성(#153)이 모두 그 하나를 쓴다. 새 컨테이너의 레이아웃이 문단을
   평면 순서와 다른 단위로 열면 `HwpNumberingScope`에 그 단위의 접두 합을 더하고
   `HwpNumberingScopeTests`에 대조를 추가한다 (#158). **`nonisolated static`인 이유는 actor 밖 소비자 때문이다**:
   등가 스윕 가드 (`HwpLayoutRenderParitySweepTests`, #80) 가 조판 없이 문단 트리만
   훑으려고 직접 부른다 (분기를 복제하면 새 컨테이너가 추가될 때 그 가드만 조용히
   그것을 못 본다). 그래서 여기에 컨테이너를 더하면 그 스윕의 **구조 핀**
   (`expectedFixtureVisited`·`expectedFixtureMeasured`·`expectedFixtureContainers`·
   `expectedLegacyVisited`) 이 함께 어긋나 빨개진다 — 새 문단이 실제로 순회에
   들어왔다는 신호이므로 재측정해 갱신한다
3. `Paint/HwpPaintListBuilder.swift` 의 `paintCommands(for:)` 에 payload 렌더 추가
4. `Layout/HwpHitTester.swift` 의 `hit(page:point:)` 에 케이스 추가
5. **문단을 품는 payload면** `Selection/HwpBlockContentWalker.swift` 에 순회를 더하고
   3의 렌더를 그 walker로 구현한다 — walker 가 텍스트·개체 방출 **순서의 단일
   소유자**라 페인트·선택 (`HwpSelectableText`)·**히트 (4)** 가 정의상 같은
   순서를 본다. 히트는 그 **역순**이다 (위에 그려진 것이 이긴다).
   3만 채우면 그려지긴 하는데 선택·복사에서 그 텍스트가 빠지고, 순서를 양쪽에
   따로 구현하면 조용히 갈린다 (가드: `HwpSelectableTextPaintParityTests`).
   개체까지 품는 컨테이너면 `walkTable`/`walkFootnote` 와 같은 이벤트 규약을
   따르고 (글 뒤로 개체 → 문단 텍스트 → 나머지 개체 → 안쪽 표 재귀), 정렬은
   공용 `sortedObjects` (zOrder → 원본 순서) 를 쓴다

## 안티 패턴 / 남은 한계

- `HwpPage` 렌더 결과가 다른지 `==` 로 확인 — 안 됨 (`paintList` 가 아예 항에 없다). blocks 배열이나 paintList.commands 를 직접 순회할 것
- 수식 (`eqed`) 은 EQEDIT 스크립트를 한 줄 텍스트로 근사 (`HwpEquationLayout`
  — 기호 토큰 치환 + 관계 연산자 공백, 라틴 문자 이탤릭). 분수/근호 같은
  구조 조판은 없음 — 스크립트 원문이 노출된다
- OLE 내장 차트는 `OOXMLChartContents` XML (CoreHwp `HwpEmbeddedChart`,
  자체 CFB 리더 — OLEKit 은 miniFAT 없는 내장 CFB 를 거부) 을 파싱해
  `HwpChartPainter` 로 렌더. 기하는 한글.app mac 렌더러 실물 캡처 (2026-07-10)
  픽셀 실측 **3D 상자 모델** (`Box`): 앞 축 x=0.140W, 바닥 전면 y=0.824H,
  바닥 앞-오른쪽 x=0.670W, 깊이 벡터 (0.104W, −0.124H), 벽 높이 0.411H —
  눈금별 깊이 세그먼트 + 수평 그리드 뒷벽 + 평행사변형 바닥. 계열은 깊이
  진행률 0.8/(n−1) 간격으로 물러나고 원뿔 폭 = 그룹폭 0.374. 실물 계열색
  (#7682CF/#DA914D/#B2B2B2 — Office accent보다 연함), 미세 좌우 명암 (mac
  렌더러는 거의 평면). **한글.app mac 렌더러의 3D는 소실점 원근이 아니라
  평행 (oblique) 투영** — 실측 근거: 뒷벽 그리드가 양끝에서 y 동일 (수렴 0),
  눈금 간격 좌우 동일 (44.5px), 깊이 세그먼트 전부 평행, 원뿔 폭 전 계열
  동일 (감쇠 없음). 같은 투영 모델이므로 각도 차이 없음. pie/line 등 기타
  차트 종류는 미재현 (전부 세로 막대 취급). 자동 제목은 한컴 기본 "차트 제목" 폴백
- 다단 세부: 캐시 run이 없는 문단의 균형 재배치는 라인 수 기준 근사다(단마다 줄 수를
  같게 나눈다). 비균등 단으로 이월된 텍스트 조각은 draw 시 그 단 폭으로 다시 줄바꿈되는데,
  **측정 높이 문단의 나머지는 흐름 분할(`HwpFragmentRemainder`·`remeasureRemainderIfNeeded`)
  과 균형 재배치(`rebalancedFragment`)가 목적 단 폭으로 다시 재어** 조각 경계·높이·줄 안
  개체 앵커가 그 줄바꿈의 것이다 (#166 PR 리뷰 — 종전엔 조각 높이가 진입 단 폭 기준
  근사라 넓은 단에서는 줄이 합쳐져 상자 아래가 비고 좁은 단에서는 줄이 늘어 글자가 블록
  프레임 아래로 넘쳤다). 문단 머리가 아닌 나머지는 표식을 단 채로 재어 문단 단위 한 줄
  넘침 규칙을 건너뛰고(조각을 접으면 한글의 줄바꿈과 갈린다), 문단 머리부터 통째로 옮긴
  나머지는 문단이라 그 규칙을 따른다. **저장본 줄 캐시 높이를 따르는 문단은 다시 재지
  않는다** — 그 나머지는 잰 폭의 줄과 캐시 잔여로 놓이고, 넓은 단에서는 줄이 합쳐져 상자
  아래가 빌 수 있다(한글이 잰 높이라 우리가 다시 잰 값으로 바꾸지 않는다). 어느 경우든
  줄 안 개체는 자기 글리프가 실제로 그려지는 줄·x에 놓인다 (#164). **개체를 흐름 폴백으로
  되돌리거나 앵커 y를 블록 하단으로 클램프하는 처방은 금지** — 개체가 자기 글자에서 떨어져
  #164로 되돌아간다. 계약 고정: `testWideToNarrowCarryoverKeepsTheObjectOnItsDrawnMarkerLine`·
  `HwpMeasuredLineFragmentRemeasureTests`
- 양쪽 정렬은 draw 시 한글처럼 남는 폭을 공백에만 배분해 재조판한다
  (`Text/HwpWordJustification` — 공백 없는 줄/마지막 줄은 CT 기본, 단 공백 없는 줄의 줄 끝 자간
  몫은 그만큼 좁게 다시 맞춘다 — #260).
  측정 (HwpParagraphLayout)은 CT justified 그대로 — 줄바꿈은 동일하다.
  **측정·렌더가 갈리는 지점은 이 재조판 하나뿐이다** (줄바꿈 코어 자체는
  위 "측정·렌더 공유 줄바꿈 코어" 참조). 그래서 두 경로의 줄 **범위**는
  등가지만 **폭·ascent**는 재조판을 받은 줄에서만 갈린다 — #80 실측: legacy 최대
  10.000pt·noori 최대 7.500pt의 폭 델타가 붙은 7,760줄은 **전부** 재조판
  줄이고, 재조판을 받지 않은 줄의 델타는 정확히 0이다 (ascent는 재조판 줄
  321개에서만 최대 1.78955pt). **정렬 종류로 거르면 안 된다** —
  `HwpParagraphLayout.textAlignment`가 `alignmentRawValue` 0·4·5를 모두
  `.justified`로 접으므로 배분·나눔뿐 아니라 평범한 양쪽 정렬 문단도 재조판을
  받는다.
  문서 정의 탭 스톱 (`HwpIndex.textTabs`)과 slight-overflow 한 줄 규칙
  (`HwpDrawnTextLayout.slightOverflowLineMetrics` 공유 술어)은 측정·렌더가
  같은 입력을 쓴다 — 탭 문단 줄바꿈·한 줄 문단 높이가 정의상 일치
  (가드: HwpParagraphLayoutTests.testTabParagraphMeasurementMatchesDrawnLayout,
  픽스처 스케일은 `HwpLayoutRenderParitySweepTests`). 단 문단을 잰 줄로 놓인
  **조각**은 그 규칙을 건너뛴다 (#166 — 위 "조각의 줄 수 계약").
- **각주/미주도 표 셀·글상자와 같은 컨테이너다** (#94). `HwpFootnoteBlock`이
  `images`/`shapes`/`textboxes`/`nestedTables`를 블록-로컬 rect로 들고,
  `HwpFootnoteLayout.measure`가 `HwpParagraphObjectCollector`로 수집한다
  (`collectsTables: true` — 셀은 `PlacedCellContent.nestedTables`가 따로
  배치하지만 각주에는 그 경로가 없다). 페인트·선택·히트는
  `HwpBlockContentWalker.walkFootnote` 한 지점이 순서를 정의한다 (글 뒤로 개체 →
  문단 텍스트 → 나머지 개체 — `walkTable`과 같은 규약). **표도 그림·도형과 같은
  평면·정렬 키를 갖는다** (R47 #1): `HwpNestedTableFrame`이
  `paintsBehindText`/`zOrder`/`sourceOrder`를 들고 `sortedObjects`에 합류하므로,
  글 뒤로 각주 표는 문단 텍스트 **앞에** 그려진다. 표를 따로 떼어 마지막에 그리면
  글 뒤로 표가 텍스트를 덮고 히트도 그 잘못된 순서를 따른다. 문서 순서
  (`Objects.nextSourceOrder`)도 표를 세야 뒤에 오는 개체의 `sourceOrder`가 표와 겹치지 않는다 —
  수집기가 표를 담지 않는 셀에서도 표마다 한 자리를 비워 두고(`tableSourceOrders`) 셀 생산자가 그
  값을 쓴다.
  **표 셀은 둘로 갈린다** (R48): 문단 아래에 **쌓은** 표는 평면이 없어 셀
  페인터 (`walkTable`) 가 정렬에서 빼고 모든 개체 **뒤에** 그리고, 셀 히트도 그
  순서를 따라 최상단으로 먼저 본다. 문단 상단에 **겹쳐 놓은** 글 앞·뒤로 표
  (`HwpTableLayout.NestedOverlay`, `HwpNestedTableFrame.isOverlay`)는 셀
  생산자가 키 셋을 채우므로 각주 표처럼 정렬에 들고 — 글 뒤로 표는 칸 글
  아래에 깔린다 (한글 12.30 실측) — 히트도 그 순서를 따른다. **감싼 링크 열쇠는
  별개다** (R52): 그것은 페인트 순서가 아니라 링크 귀속용이라 셀 생산자도
  채운다 (`PlacedNestedTable` — `ctrls.enumerated()` 서수 + 문단 `paraId`).
  서수는 표 아닌 컨트롤까지 센 **원본 배열 위치**여야 U+FFFC run의
  `controlIndex` 와 이어진다 (수집기와 같은 산식).
  각주와 셀이 갈리는 기준은 **생산자가 키를 채우느냐**이지 컨테이너 종류가
  아니다. 히트가 두 경로를 공유하므로 (`containerHit`) 한쪽만 바꾸면 다른 쪽이
  페인터와 갈린다 — R47이 각주용으로 표를 정렬에 넣으면서 셀까지 딸려가 셀 표
  링크가 z 큰 개체에 가려졌다. 쌓은 표까지 정렬에 합류시키려면 **생산자·페인터·
  히트를 함께** 고쳐야 한다.
  개체를 **페이지 흐름으로 방출하지 않는다**: 흐름으로 내보내면 각주 영역 밖
  본문 자리에 그려지고 흐름까지 밀어낸다. 그래서 `HwpPaginator`의
  `.footnote/.endnote` 케이스는 형제 케이스와 달리
  `appendNestedControlBlocks`를 부르지 않고, 수집기가 담지 못하는 컨트롤
  (OLE·수식)은 `walkUnsupported`가 각주 문단까지 걸어 (childParagraphs) 진단으로
  보고한다.
  한글.app 실측 (2026-07-30, 헌법주석 `legacy-common-control-property`):
  인쇄 459쪽 (= 렌더 인덱스 470) 각주 38)의 9.6×10.8pt 그림은 "1970년의 씨▨의
  소리사"의 **글자 자리**에 저작 크기 그대로 놓이고 각주는 3줄 그대로다;
  인쇄 883쪽 (= 렌더 인덱스 894) 각주 29)의 4×8/22셀 408×62.52pt 표는 각주 29의
  둘째 문단으로 **각주 영역 안**에 그려지고 그 아래로 각주 30)이 이어지며,
  문단 들여쓰기 (≈17.9pt)에서 시작해 오른쪽 본문 경계를 ~12.6pt 넘어간다
  (한글은 자르지도 줄이지도 않는다 — 그래서 폭은 저작대로 두고 위치만 앵커에
  맞춘다). **표 폭은 어느 배치 방식이든 줄이지 않는다** (#254) — 종전에는 글자처럼
  취급·흐름 표를 문단 폭으로 줄이는 클램프(`clampToAvailableWidth`)가 있었고 883쪽 표는
  저작 폭(408pt)이 문단 폭보다 작아 우연히 걸리지 않았을 뿐이다. 문단 rect 폭은 저작 폭이
  없는 표의 폴백이다 (앵커 규칙의 "넓은 표·흐름 표의 가로 자리"). **쪽 번호 대응**: 이 픽스처는 앞 로마자 12쪽 뒤 본문이
  1로 재시작하므로 렌더 페이지 인덱스 N ↔ 한글 인쇄/상태바 쪽번호 N−12다
  (한글 찾아가기도 인쇄 번호를 쓴다) — 실측 지점을 찾을 때 이 오프셋을 잊지 말 것.
- **각주 블록 높이도 셀과 같은 규약이다** (#94): 갈리는 축은 배치 방식이 아니라
  **줄 앵커 유무**다 (R40 #1). 앵커를 얻은 글자처럼 취급 개체는 run delegate가
  줄 높이로 예약하므로 라인 캐시가 담는 몫이라 하한을 얹지 않고 (883쪽 표는 캐시
  71.32pt, 459쪽 그림은 3줄 36.96pt 안에 들어간다 — 실측 일치), **앵커를 못 얻은
  글자처럼 취급 개체**는 어떤 줄도 자리를 잡아 주지 않아 컨테이너가 직접 담는다
  (루트 "앵커 규칙"의 "treatAsChar (앵커 없음) → 높이 소비"를 컨테이너 높이로
  옮긴 것). 떠 있는 개체와 합쳐 술어는 `raisesContainerFloor`
  (= `growsContainer` ∪ `escapesLineBox`) 하나가 소유하고 표 셀·각주가 공유한다.
  **공통 속성이 없는 개체의 기본값은 배치와 같아야 한다** (R51 #3): `collect`의
  `advancesCursor`가 nil을 `?? true`(글자처럼 취급)로 보고 커서 흐름에 놓는데
  run builder는 그 개체에 줄 공간을 예약하지 않으므로, 술어가 nil을 `?? false`로
  보면 줄도 컨테이너도 안 담아 다음 각주·행 위로 흘러나간다.
  그 기본값은 **앵커가 없을 때만** 소용이 있었다 (R53): run builder는 U+FFFC +
  `controlIndex`를 늘 심고 tofu 글리프를 감추려 폭 0 run delegate를 달므로 예약
  크기를 못 구한 개체도 앵커를 얻어 `anchor == nil` 가드에서 먼저 걸러졌다.
  그래서 앵커는 위치가 아니라 **예약 치수까지** 나른다 (`LineAnchor.reservesSpace`
  — delegate의 width × ascent) — 예약 0인 앵커는 앵커가 없는 것과 같다.
  예약이 **충분한지**도 따로 본다 (R65): 예약은 저작 치수(`inlineObjectReservation` →
  표 69)인데 표·글상자의 실제 높이는 **내용**이 정하므로 더 크게 조판될 수 있고,
  그때 줄은 초과분을 안 담는다. `reservesSpace`(예약 > 0)만 보고 접으면 개체가
  다음 각주·행 위로 흘러나간다 — `noteContainerFloor`가 개체 하단을 예약 상자
  하단과 비교해 **넘친 만큼만** 하한으로 올린다. 줄이 다 담았으면 그대로 캐시를
  믿는다 (얹으면 셀이 저작 높이보다 부풀어 페이지 분할이 한글과 어긋난다).
  `inlineObjectReservation`가 nil이면 (공통 속성 없음 · 비 treatAsChar · 저작 치수 0)
  예약이 0이다. 각주·미주 안 **표**는 #214부터 줄이 그려지는 높이를 예약하므로
  (`HwpTableLayout.inlineTableHeights`) 예약 상자로는 이 하한에 걸리지 않는다 — 하한만으로는
  블록이 표를 담아도 같은 문단의 글줄이 저작 높이 줄에 남아 표와 겹쳤다. 대신 문단 높이가
  **줄 캐시**에서 왔으면 그 캐시가 표보다 짧을 수 있으므로(저작 뒤 셀 내용이 커진 문서) 표는 캐시
  마지막 줄 **상자** 아래(줄 간격 제외 — 각주 끝 블록은 그 줄 간격을 빼고 쌓는다)를 넘친 만큼
  하한을 둔다(`noteContainerFloor`의 `textBottom` ← `objects(tableContainmentBottom:)`, #214 리뷰 —
  없으면 표가 블록 밖 다음 각주 위로 흘러나간다). 하한은 표만 담는다 — 그래서 **표를 실은 캐시
  줄이 그 표(+ 위·아래 바깥 여백)보다 낮으면** 캐시가 낡은 것으로 보고 각주 높이를 캐시가 아니라 CT로
  잰다(`HwpParagraphLayout.lineCacheIsStale`, #214 PR 리뷰 — 본문과 같은 술어, 위 "표의 높이는 저작
  높이가 아니라" 항목): 줄 예약이 그려지는 높이라 표 줄이 커지며 그 아래 글줄이 모두 내려가는데,
  캐시 높이를 믿으면 줄 수가 캐시와 같아도 둘째 줄 이후가 블록 밖
  다음 각주 위에 그려진다(실제 30pt 표 + 10pt 두 줄 캐시: 둘째 줄 베이스라인 24.5 → 44.5pt, 블록 30pt).
  표를 실은 줄은 표 컨트롤의 WCHAR 위치를 덮는 마지막 세그먼트로 찾는다(못 풀면 가장 높은 캐시 줄).
  CT로 잰 개체 각주는 종전 캐시 무효 경로와 같이 마지막 줄 간격을 빼지 않는다. 판정·높이는 예약과
  배치가 공유하는 `measureNote` 안에 있다. 캐시와 CT 줄 수가 다른 문단의 뒤 줄이 블록 밖에 그려지는
  것은 캐시 높이를 믿는 종전 축이다. 한글이 저장한 캐시는 표를 담으므로 코퍼스에서는 걸리지 않는다. 하한은 글상자(내용이 저작 높이를 넘는 개체)와 높이를 넘기지 않는 경로의
  안전망으로도 남는다.
  앵커를 모르는 사전 판정 (`hasFloatingObject`)만 **상위집합**이다 — 좁으면 하한을
  놓치고 넓으면 재수집만 한 번 더 도므로 불일치는 그 방향으로만 안전하다. 예약
  (`HwpFootnoteCoordinator.measuredFootnoteHeight` → 본문 절단점)과 배치
  (`stackBlocks`)는 **같은 함수** `HwpFootnoteLayout.measureNote`를 부른다 —
  산식을 복제하지 않고 호출을 공유해야 앵커 판정까지 일치한다. 예약이 줄 없는
  프레임 (`HwpParagraphFrame(lines: [])`)으로 따로 재던 것이 R40 #1을 막고 있던
  걸림돌이었다 (앵커 있는 개체까지 "앵커 없음"으로 보여 예약만 부풀었다).
  개체 없는 각주는 `hasFloatingObject`로 걸러 라인 캐시 빠른 길을 유지한다.
  축이 하나 더 있다 — **시간**이다 (R44 #1): `HwpPaginator.objectSizeResolver`는
  현재 단·문단 폭을 읽는 **계산 프로퍼티**라 시점마다 값이 다르므로, 예약이 쓴
  해석기를 `HwpFootnoteLayout.Input.sizeResolver`에 실어 배치까지 들고 간다.
  배치 시점에 다시 읽으면 그 사이 단 밴드가 바뀐 문서에서 `.column`·`.paragraph`
  기준 개체가 다른 크기로 재조판된다. 드리프트하는 축은 실제로 `columnWidth`
  하나뿐이라 (`paragraphWidth`는 각주 폭으로 덮이고 종이·쪽은 페이지 안에서
  불변), **각주용 해석기는 `forFootnoteArea(width:)`로 정규화한다** (R46 #2):
  각주는 단으로 나뉘지 않으므로 (표 134 bits 8-9 미구현) 각주 안 '단' 기준
  개체가 참조할 단은 각주 영역 자신이다 — 이 정규화가 드리프트를 값 운반이
  아니라 **구조**로 없앤다. 값 운반(아래)은 구역 전환처럼 페이지 기하 자체가
  바뀌는 축에 여전히 필요하다. **수집 시점 값을 쓰는 지점은 배치와
  재예약 둘 다**다 (R45 #1) — 이월 각주를 새 페이지에서 다시 예약하는
  `reservedFootnoteHeight`도 `input.sizeResolver`로 되돌려 재야 하고, 현재
  environment로 재면 같은 각주를 배치와 다른 기하로 재게 된다 — 예약이 작으면 각주
  스택이 본문을 덮고, 크면 한글에 없는 페이지 절단이 생긴다. 코퍼스에는 떠 있는
  각주 개체가 0건이라 (전 픽스처 스캔: gso 1 + table 1, 둘 다 글자처럼 취급)
  이 하한은 헌법주석 페이지 수 1,030과 렌더 해시를 건드리지 않는다 —
  #94에서 바뀐 페이지는 470·894 **두 장뿐**이다.
  남은 차이 하나: 한글은 각주에서 **「글 앞으로」·「글 뒤로」에도** 영역을
  키우는데 (2026-07-30 합성 실측 — 각주 문단에 떠 있는 도형을 붙이면 구분선이
  위로 밀린다), 우리는 `growsContainer`의 오버레이 제외를 그대로 따른다.
  술어의 소유자는 `HwpParagraphObjectCollector` 한 곳이어야 하고 (표 셀·흐름
  경로가 같은 답을 써야 한다) 오버레이 제외는 #91이 셀 페이지 분할을 지키려
  둔 가드다 — 바꾸려면 표 셀과 **함께** 코퍼스 전체로 검증할 것.
  가드: `HwpFootnoteObjectLayoutTests` (합성 13종 — 종류별 수집, 캐시 높이 불변,
  떠 있는 개체/표 하한, 쪽 기준·오버레이 제외, **예약 ≡ 배치 높이**, 흐름 비방출,
  각주 안 개체 링크 히트) + `HwpFootnotePaintListTests` (페인트 명령·z순서 3종) +
  `FixtureObjectRenderTests`에 #94가 더한 3종 (헌법주석 실픽스처 470·894쪽 —
  그림/표가 각주 블록 프레임 **안**에 있고 흐름 블록으로 새지 않음) +
  `HwpSelectableTextPaintParityTests`
  (선택 단위 9개: 각주 문단 뒤에 각주 글상자·표 셀 텍스트) + 블록 스냅샷 표본
  470·894쪽 (루트 AGENTS.md "렌더 가드 다섯 층").
- **각주 컨테이너에서 갈리기 쉬운 두 값** (R39 — #94 리뷰가 잡은 것):
  ① **문단 rect ≠ 블록 높이**. 문단 rect는 `MeasuredFootnote.textRectHeight`
  (문단 자신의 텍스트 높이)를 쓴다 — 블록 높이(떠 있는 개체 성장분 포함)를
  문단에 주면 문단-레벨 링크 폴백이 개체 아래 **빈 영역까지** 자기 URL로
  claim한다. 코퍼스에 떠 있는 각주 개체가 0건이라 두 값이 늘 같아 되돌려도
  렌더·해시가 무변화다 — `testFloatingObjectGrowsBlockButNotParagraphRect`만이
  가드다. ② **예약 캐시 키는 해석기를 통째로 든다** (`FootnoteHeightKey`).
  상대 크기 개체가 든 문단은 줄 높이가 `HwpObjectSizeResolver` 기하의 함수인데
  폭만 키에 넣으면 종이/쪽 높이·단 폭만 바뀐 재사용이 살아나 예약이 배치와
  갈린다 (배치는 캐시가 없어 늘 현재 기하로 재측정하므로 틀리는 쪽은 예약이다).
  resolver의 `Hashable`이 **합성**이라 기준 축을 더해도 키가 따라간다 —
  손으로 구현하지 말 것. 가드: `testReservationIsNotReusedAcrossResolverGeometries`.
- **페이지에 걸친 문단의 각주는 조각(run)마다 그 페이지에 수집한다** (#95).
  `placeAbsoluteCachedParagraph`가 run을 놓을 때마다 그 조각의 **top-level 컨트롤
  서수 범위**로 `collectFootnotes(ordinals:)`를 부르고, 다음 run 머리의
  `cacheCurrentPage`가 그 페이지를 확정하며 각주를 배치한다. 범위는
  `HwpAbsoluteCachePlacer.controlOrdinalRanges` — **그 조각으로 그린 텍스트**
  (`runAttributedSlice` 결과)에 남은 `controlIndex` 마커를 읽어 `[0, ctrlCount)`를
  빈틈없이 분할한다. 그래서 `placeAbsoluteCachedParagraph`는 조각을 **배치 전에
  한 번에** 자르고 (`absoluteRunSlices`) 그 결과를 귀속·배치가 함께 쓴다.
  **캐시가 더 앞 조각이라 하면 캐시를 따른다** (#165, `earliestOrdinalRanges` —
  `cachedControlOrdinalRanges`가 run 첫 세그먼트의 `textStartingIndex`와 컨트롤 문자의
  WCHAR 위치로 한글의 귀속을 복원한다). 배치는 CT 라인을 세그먼트 수에 비례해 나누므로
  폰트 대체로 CT 줄바꿈이 한글보다 늦으면 마커가 다음 조각으로 밀리는데 (실측: 결정론
  폰트 헌법주석 21건), 그 각주를 그려진 조각에 귀속시키면 한글이 이미 다른 각주로 채운
  다음 쪽을 넘치게 하고 넘침이 각주 이어짐으로 뒤 쪽에 연쇄해 한글에 없는 쪽이 생긴다
  (실측: 8쪽 증가, 한 구역의 각주 140개가 구역 끝까지 밀려 각주 전용 쪽 5장). 그 대가로
  그 쪽엔 **참조 없는 각주**가 뜬다 (마커는 그려진 조각에 남는다) — 연쇄보다 낫다.
  반대 방향(캐시가 더 늦음)은 그려진 조각을 따른다. **번호는 수집이 확정한 값을 들고
  가 뒤 조각의 마커에 적용한다** (`renumberedNoteMarkers(carrying:)`): 재매김은 그 조각의
  서수 범위만 훑는데 앞 조각이 가져간 서수는 어느 조각의 범위에도 없어, 쪽마다 번호를
  새로 시작하는 문서 (표 134 모드 2) 에서 마커가 문단 조판 때 구워진 옛 번호로 남는다.
  마커는 조각 하나에만 있으므로 (걸친 서수는 `ordinalsSpanningSlices`가 뺀다) 누적해도
  같은 마커가 두 번 바뀌지 않고, 자동 쪽 번호는 쪽마다 값이 달라 쌓지 않는다. 캐시
  귀속 계산은 이전 커서부터 이어 훑어 선형이다 (`cachedControlOrdinalRanges` — 처음부터
  훑으면 O(run 수 × 컨트롤 수)라 조작 문서가 첫 쪽 생성 전에 멈춘다).
  마지막 조각이 나머지를 전부 가져가므로 어느 조각에도 안 그려진 컨트롤(마커 없는 컨트롤·CT가 잘라낸 라인)도
  유실되지 않고, 서수가 컨트롤 배열 밖이면 nil이라 **문단 단위 수집으로 폴백**한다
  (유실보다 몰림이 낫다).
  이중 수집은 `collectedFootnotesDuringPlacement` 플래그가 막는다 —
  `placeParagraphText`가 매 호출 초기화하고 절대 캐시 경로만 켠다.
  **조각 단위 수집·번호 재기록은 요청된 서수 범위만 훑는다** — 조각마다 컨트롤
  배열을 전수 순회하면 O(run × 컨트롤)이라, run·컨트롤이 각 10,000인 조작 문서
  (파일은 수백 KB) 가 페이지네이션을 세운다. 중첩을 걷는 마지막 조각만 전수
  순회하고 그건 문단당 한 번이라 이차가 아니다 (실측 200 run × 50,000 컨트롤:
  15.1 → 7.9s, 1.90x).
  **본문 절단점은 흔들리지 않는다**: 수집과 그 다음 `cacheCurrentPage` 사이에
  예약(`footnoteReservedHeight` → `effectiveContentHeight`)을 읽는 코드가 없고,
  절대 캐시 배치는 커서를 캐시 y로 직접 옮긴다. 실측 (2026-08-03, 헌법주석):
  각주 블록 3,502개·번호 다중집합·페이지 수 1,030 **전부 불변**, 귀속만 바뀐다.
  **컨테이너 안 각주는 예외로 마지막 조각이 가져간다** (`collectsNested`) —
  글상자·도형은 `appendControlBlocks`가 모든 조각을 놓은 **뒤** 방출해 마지막
  조각 페이지에 그려지므로, 그 안의 각주를 앞 조각에서 걷으면 각주와 그것을
  그리는 컨테이너가 갈린다. 마지막 조각에서는 서수 범위와 **무관하게** 전체
  컨트롤을 훑는다 — 범위로 자르면 앞 범위 컨테이너의 각주가 유실된다.
  **미루는 것은 배치뿐이고 번호는 아니다** (#95 리뷰): 번호가 곧 수집 순서라
  통째로 미루면 같은 조각에서 **뒤에 오는** 직접 각주가 먼저 카운터를 가져가
  둘이 문서 순서와 뒤바뀐다. 그래서 앞 조각이 컨테이너를 걸어 번호까지
  확정하고 (`deferralSink`) 그 입력을 컨트롤 서수별 버퍼에 담아 두면, 마지막
  조각이 그 서수에서 버퍼를 풀어 배치·예약한다 (`flushDeferredNestedNotes`) —
  풀었으면 다시 걷지 않는다 (걸으면 번호를 두 번 받는다). 예약이 배치와 **함께**
  그 페이지에서 잡히므로 앞 페이지의 본문 절단점은 그대로다. 버퍼 열쇠(서수)는
  문단 안에서만 유일해 문단마다 비운다 (`resetDeferredNestedFootnotes`).
  **"쪽마다 새로 시작" (표 134 numberingMode 2) 은 그 예외다** (#95 리뷰): 그
  모드의 번호는 **그려질 쪽**의 함수인데 run 사이 `cacheCurrentPage`가 카운터를
  시작 번호로 되돌리므로, 앞 조각에서 미리 받은 번호는 그 쪽 첫 직접 각주와
  겹친다 (실측: 게이트 없이 같은 쪽에 `1)`이 둘). 쪽마다 1로 돌아가 보존할 순서
  관계도 없으니 그때는 미루지 않고 마지막 조각이 걷게 둔다 — 번호가 제 쪽
  카운터에서 나온다. **번호의 소유자는 언제나 그 번호가 읽힐 쪽**이라는 규칙이
  연속 번호에서는 "문서 순서", 쪽마다 새로 시작에서는 "그려질 쪽"으로 갈린다.
  **각주 안쪽은 예외의 예외다**: 각주는 이 조각이 곧바로 배치하므로
  (`cacheCurrentPage` → `place`) 안쪽 노트도 같은 조각이 걷는다 (미루면 참조와
  갈리고 번호 순서가 밀린다). 그래서 마지막 조각의 전수 순회는 **각주의 자식을
  건너뛴다** — 안 그러면 앞 조각이 이미 걷은 것을 또 세어 번호가 어긋난다.
  **미주는 이 예외에 안 든다**: 문서·구역 끝 `placeFlow` 몫이라 이 조각이 그리지
  않으므로 자손을 글상자·도형처럼 마지막 조각으로 미룬다. 미주 안 각주가 미주와
  **함께** 가는 것이 옳지만 `pendingFootnotes`가 페이지 단위라 통로가 없다 —
  남은 격차이고, 지금은 본문 어느 쪽엔가 놓인다 (코퍼스 0건).
  가드는 둘로 갈린다: `HwpFootnoteFragmentAttributionTests`(12종 — 실제 paginator로
  본 페이지 단위 귀속. 캐시 좌표가 그려진 조각과 어긋나는 문단이 그중 하나다) 와
  `HwpFootnoteContainerCollectionTests`(5종 — 수집기 규약 단위: 배치를 미루는 것·
  연속 번호에선 번호를 안 미루는 것·쪽마다 새로 시작에선 미리 받지 않는 것·미룬
  몫이 앞 페이지를 예약하지 않는 것·각주 안쪽은 같은 조각이 걷는 것).
  코퍼스에서는 전부 잠재였다 (렌더 해시·겹침 실측 무변화).
- **조각의 참조 마커 번호는 배치 직전에 다시 굽는다** (#95 리뷰 반영).
  마커 번호는 조판 전에 문단 단위로 한 번 구워지는데(`noteReferenceReplacements`),
  "쪽마다 새로 시작"(표 134 numberingMode 2) 구역에서 문단이 페이지에 걸치면 run
  사이 `cacheCurrentPage`가 카운터를 리셋해 뒤 조각의 참조가 2), 각주는 1)이 된다.
  `renumberedNoteMarkers`가 배치 직전 **현재 카운터로 그 조각의 서수 범위만**
  다시 계산해 (`noteReferenceReplacements(ordinals:)` — 범위 밖은 미리보기도
  증가시키지 않는다) `HwpTextRunBuilder.renumberingNoteMarkers`로 마커 run 텍스트를
  바꾼다. 수집은 이 뒤에 오므로 카운터엔 앞 조각 몫까지만 반영돼 있어 두 번호가
  같아진다. 연속 번호 문서에서는 결과가 같아 **원본을 그대로 돌려주므로 렌더가
  불변**이다 (코퍼스 전체가 그렇다). 쪽 번호 필드(atno kind 0)는 같은 낡음이 있지만
  대상이 아니다 — 코퍼스 실측 없이 바꾸면 렌더가 조용히 달라진다.
  **조각에 걸쳐 그려진 마커는 재기록에서 뺀다** (`ordinalsSpanningSlices`) — CT가
  번호 문자열 중간에서 줄을 나누면 각 조각이 마커의 일부만 갖는데, 그 일부를
  완전한 번호로 바꾸면 다음 쪽에 남은 나머지와 합쳐 깨진다. 번호가 그대로여도
  그렇다: 부분 문자열은 완전한 번호와 달라 "안 바뀌면 그대로 둔다" 가드를
  통과한다. 빼면 최악이라도 번호가 옛값일 뿐 문자열은 온전하다.
  **남는 근사**: 조판·슬라이스는 옛 번호로 끝난 뒤라 번호 폭이 바뀌면 (9) → 10))
  조각 **안**의 줄바꿈이 달라질 수 있다 (조각 소속은 문자 범위로 고정이라 텍스트가
  다른 쪽으로 새지는 않는다). 근본 해결은 순환이다 — 번호 ← 실릴 쪽 ← 배치 ←
  조판. 고정점 반복을 새로 들이는 값이 모드 2 문서(코퍼스 0건)에 비해 크다.
  **다만 개체 앵커 축은 닫았다** (PR 리뷰): 재매김이 실제로 편집을 냈으면 배치가
  재매김된 조각을 그 단 폭으로 **다시 조판해** 앵커 줄을 뽑는다
  (`renumberedAnchorLines`) — 안 그러면 옛 번호 폭으로 잰 줄이 남아 마커 **뒤**의
  글자처럼 취급 개체가 옛 x·옛 줄에 놓인다 (모드 2 + 시작 번호 9에서 10) → 9),
  참조 번호 한 자 폭 ≈ 3.8pt). 이 축은 순환이 아니다 — 번호가 그 시점에 이미 정해져
  있어서다. 술어는 **인스턴스 동일성**이라(재기록은 바꿀 게 없으면 입력을 그대로
  돌려준다) 번호가 이어지는 문서에서는 발동하지 않아 렌더가 불변이다
- **절대 캐시 모드의 각주는 본문 아래 자리에 한글의 이어짐 규칙으로 싣는다** (#165,
  `HwpFootnoteContinuation.swift` — 한글 12.30이 내보낸 헌법주석 PDF 1,030쪽의 각주
  번호·이어짐·줄 수를 전수 대조해 확정, 1,027쪽 일치). 규칙: ① 스택은 바닥 정렬이고
  마지막 줄의 **상자** 아래가 본문 하단에 닿는다 (줄 간격은 세지 않는다). 쪽 몫의 높이는
  마지막 줄이 아니라 전진량 끝의 **최댓값**까지다 (PR 리뷰, `HwpFootnoteCacheLines.height`
  — 정본 `cachedLineExtent`와 같은 정의): 고정 피치보다 큰 앞 줄이 마지막 줄 아래까지
  내려오면 그 몫을 빼고 재는 스택 계획이 안 들어가는 각주를 들여 본문 위에 놓는다. 빼는
  줄 간격도 그 몫의 "전진량 끝 최댓값 − 상자 아래 최댓값"이다 (`trailingSpacing`; 줄이
  고르면 마지막 줄의 줄 간격). 코퍼스는 줄이 고르다 (블록 전수 동일). ② 자리 =
  본문 하단 − 본문 마지막 줄 상자 아래 (`HwpPaginator.footnoteBodyBottom`, 캐시 run
  블록은 전진량에서 줄 간격을 뺀다 — 단 **stale 캐시로 CT 줄 범위까지 커진 블록은 뺄 몫이
  0**이다: 커진 몫을 "블록 아래 − 캐시 잉크"로 재면 재조판으로 늘어난 글자 높이까지 빠져
  구분선이 커진 글자 위에 그어진다, PR 리뷰. 표·글상자 등 그 밖의 본문 블록은 프레임이
  아니라 **그려지는 하한**(`HwpHitTester.paintedObjectBounds` — 프레임 ∪ 자손 개체 칠
  영역, 텍스트 여유 제외)이다, PR 리뷰: 오버레이·쪽 기준 자식은 컨테이너를 키우지 않고
  그 아래로 그려지므로 프레임만 보면 각주 스택이 그 개체를 덮는데, 겹침 가드
  `FixtureFootnoteOverlapTests`는 그려지는 범위로 재므로 두 자가 갈리면 가드만 잡는다 —
  같은 함수를 쓴다. **최상위 도형·그림 블록의 자기 칠도 든다** (PR 리뷰): 도형은 경로를
  프레임 원점으로 옮겨 클립 없이 긋고(회전 경로·miter 팁, `HwpShapeGeometry.paintedRect(in:)`
  — 셀 도형과 같은 산식) 그림은 테두리를 프레임 경로 중앙에 그어 절반이 밖이다. 이 자를
  최상위 글상자의 자기 테두리도 든다 (PR 리뷰 — 셀 글상자와 같은 `effectiveBorderWidth` 절반). 이
  자를 대자 헌법주석의 유일한 다각형(162쪽 2.83pt 표시)이 점 개수를 2바이트로 잘못 읽어 쪽을
  가로지르던 선이 각주 34·35를 다음 쪽으로 밀어냈다 — 원인인 CoreHwp 파서(4바이트 개수)를
  고쳐 블록 전수 동일을 지켰다. 개체 기하를 자리에 쓰기 시작하면 기하의 결함이 배치 결함이
  된다. **미주 블록도 본문이다**, PR 리뷰: 미주는 흐름 콘텐츠라 쪽 위부터
  놓이고 쪽 각주는 하한을 잰 **뒤에** 붙으므로 그 시점의 `.footnote` 종류 블록은 전부
  미주다 — 그것을 빼면 문서 끝 미주 쪽에 이월된 각주가 빈 쪽처럼 쪽 전체에 바닥 정렬돼
  진행 보장으로 놓인 미주를 덮는다, 재현: 미주 하단 104.67 위 구분선 92.6pt. 캐시 run
  블록의 뺄 몫은 블록 **인덱스**로 기록되므로 (`trailingSpacesBelowLineBox` — #222부터 흐름
  블록도 기록하고 균형 재배치 조각에 물려준다) 블록 배열을
  다시 쓰는 다단 균형 재배치(`rebalanceColumnBand`)가 열쇠도 함께 옮긴다, PR 리뷰 — 오늘은
  캐시 run이 1단 밴드에만 놓이고 재배치가 꼬리 블록만 갈아 끼워 무동작이지만, 위치 열쇠가
  배열 재작성과 따로 놀면 전제가 바뀔 때 다른 블록의 줄 간격을 뺀다) − 구분선
  위·아래 여백. 선 두께는 안 센다 — 선은
  위 여백 끝에 **가운데** 맞춰 긋고 아래 여백은 선 가운데부터다
  (`HwpFootnoteLayout.separatorLine`, 흐름 모드도 같은 산식). ③ 각주 사이 여백은 앞
  각주 마지막 줄 상자에서 다음 첫 줄까지다 — 마지막 줄의 줄 간격을 **대체**한다. "같은
  각주"의 판정은 표시 번호가 아니라 **식별자**(`Input.noteId`, 리셋 없는 문서 순서
  일련번호, 공개 `Input.init`은 `noteId:` 인자로 지정하고 생략하면 표시 번호를 쓴다)다: 쪽마다 번호를 새로 시작하면 (표 134 모드 2) 이월된 각주와 그 쪽의 새
  각주가 같은 번호를 갖는데, 번호로 묶으면 둘이 한 각주가 돼 사이 여백이 사라지고 앞
  조각의 마지막 줄 간격이 높이에 남으며 하나가 안 들어가면 다른 하나까지 밀린다
  (사이 피치 11.83 = 줄 900 + 여백 283; `NoteMeasurement.stackingHeight(isNoteEnd:)`,
  예약 `measuredFootnoteHeight(isNoteEnd:)`도 같은 산식). CT 높이로 쌓는 각주 — 줄 캐시가
  **없는** 각주(흐름 조판 문서·캐시를 버린 HWPX)와 개체를 담아 낡은·쪽 걸침 캐시 대신 CT 높이를 지키는
  각주 — 도 같다: CT 프레임의 전진량 끝에서 **모든 줄 상자 아래의 최댓값**까지를 뺀다
  (`HwpFootnoteLayout.stackTrailingGap` — 위 캐시 규약과 같은 정의라 줄이 고르면 마지막 줄의 몫이고,
  앞 줄이 더 크면 그 줄 상자가 스택 안에 남는다; 마지막 줄만 보는 컨테이너 규칙 `trailingGap`
  (#193)을 쓰면 30pt 개체 줄 + 10pt 줄·고정 16pt 각주가 26에 잘렸다, PR 리뷰)(#222, 한글 12.30 실측
  `probes/222` FN: 10pt·160% 각주 한 줄의 상자 바닥이 본문 하단에 닿고 영역은 8.5 + 5.67 + 10 =
  24.17). 종전에는 0을 빼 영역이 6pt 커졌고 구분선이 그만큼 위였다. 고정 줄 간격이 상자보다 작아
  상자가 전진량 끝 아래로 나가면 그 몫은 음수라 스택이 상자 바닥까지 자란다(PR 리뷰 — 한글 12.30 실측
  `so222n` NF: 10pt·고정 8pt 두 줄 각주의 마지막 줄 상자 바닥이 본문 하단 756.82에 닿는다; 한글이
  저장한 그런 각주는 캐시 줄 간격이 음수라 `HwpFootnoteCacheLines.lines`가 받지 않아 이 CT 경로다). ④ 통째로 안 들어가는 각주는
  줄 캐시에 분할 지점 (세로 위치 리셋 — `0, 1172, 2344, 0, 1172` 또는 첫 줄만 앞 쪽인
  `0, 0, 1172`) 이 있고 **그 앞 몫 전체가 들어가면** 그 앞 몫만 싣고 나머지를 다음 쪽
  **첫** 각주로 잇는다 (`Input.placedLineCount`, 구분선은 다시 긋고 번호는 반복하지 않으며
  이어지는 줄은 내어쓰기 자리 — `continuationFragment`). 첫 줄만 보고 나누면 안 된다 (PR
  리뷰): 분할 지점까지의 줄이 전부 방출되므로 자리가 캐시가 저작된 자리보다 작을 때
  (stale 보정·그려지는 자손으로 본문 하한이 내려간 쪽) 스택이 자리를 넘고 바닥 정렬이
  그 스택을 본문 위로 올린다 — 앞 몫이 안 들어가면 통째로 다음 쪽이다 (`headEntries`가
  싣기 전에 같은 산식으로 잰다; 진행 보장은 앞 몫에도 같다). 코퍼스는 자리 = 한글의
  자리라 첫 줄 판정과 결과가 같다 (블록 프레임 전수 동일). 앞 조각은 다른 분할 경로(표 셀·다단
  run)와 같은 **이어짐 표식**(`markedAsContinuedFragment`)을 단다 — 컨테이너 문단은 위치
  열쇠가 없어 복사가 이 표식으로 조각을 잇고, 양쪽 정렬은 이 표식으로 조각 끝 줄을
  벌린다 (한글 PDF 750쪽 각주 224의 마지막 줄이 양쪽 정렬돼 있다). 분할 지점이 없으면 통째로 옮기고, 뒤
  각주도 모두 함께 넘어간다. **조각 경계는 언제나 문단 전체 기준 절대 캐시 줄 인덱스로
  잰다** (`NoteMeasurement.absoluteLineRange`·`sourceAttributed`/`sourceLines`) — 이미
  잘린 조각을 남은 줄 기준으로 다시 환산하면 다음 쪽이 원본 기준으로 계산한 경계와
  반올림에서 갈려 (캐시 4줄·CT 5줄을 세 쪽에 나누면) 가운데 줄이 사라지거나 겹친다.
  경계는 **문자 단위로 보존된다** (`Input.placedLength`): 이어지는 조각은 그 쪽의 폭으로
  문단을 다시 조판하므로, 구역이 바뀌어 폭이 달라지면 줄 나눔이 달라져 캐시 줄 비례
  환산이 앞 쪽의 마지막 글자와 다른 자리를 가리킨다 (실측: 451 → 200pt에서 7자 유실).
  앞 쪽이 **실제로 그린** 문자 길이를 이월 입력에 실어 그 위치부터 잇는다 — 폭이 그대로면
  비례 환산 결과가 곧 그 위치라 값이 같다. **각주 모양도 같이 실어 보낸다**
  (`Input.footnoteShape`): 번호 라벨은 구역 각주 모양의 장식 문자·번호 모양을 따르므로
  구역이 바뀐 쪽에서 다시 만들면 라벨 길이가 달라져 조판 문자열이 통째로 밀리고, 폭이
  같아도 `placedLength`가 다른 글자를 가리킨다 (실측: `(1)` → `1`에서 `word45`가 `rd45`로
  잘림). 예약도 그 모양으로 쟀으므로 같은 값을 써야 예약 ≡ 배치가 성립한다 —
  `sizeResolver`(R44 #1)와 같은 규약이고, `measure`가 처음 잰 값을 각인해 나른다.
  각인은 **"아직 안 잼"과 "기본 모양(nil)으로 잼"을 가른다** (`Input.measuredShape` —
  `MeasuredShape?`의 이중 optional): 둘을 같은 nil로 두면 첫 `place`에서 모양을 생략해
  기본 모양으로 잰 이월 입력이 다음 쪽의 모양을 새로 채택해 문자열이 밀린다 (실측: `1` →
  `(1)`에서 앞 조각의 마지막 두 글자 중복). 구분선 여백·길이는 **쪽**의 몫이라 그대로
  현재 구역 모양을 쓴다. 경계가 줄 중간에 떨어지면 그 줄의 앞부분을
  잘라 내되 줄 기하와 앵커는 앞 쪽 폭 기준이라 근사다 (분할 각주는 개체를 안 담으므로
  앵커는 버린다).
  **개체를 담은 각주는 나누지 않는다** (`NoteMeasurement.carriesObjects`): 개체는 앵커
  줄이 아니라 문단에 붙어 문단 **전체** 조판 기준 좌표로 수집되므로, 나누면 뒤 줄의
  그림이 앞 조각에 남아 블록 밖에 그려지고 뒤 조각은 빈다 — 한글이 그런 각주를 어떻게
  나누는지는 **실측이 없어** (코퍼스에 그런 각주 0건) 통째로 옮긴다. 같은 이유로 그런
  각주는 **CT 높이를 그대로 쓴다**: 쪽 몫의 합은 한글이 두 쪽에 나눠 그린 높이인데 우리는
  한 쪽에 통째로 그리므로, 그 합으로 낮추면 블록이 CT 좌표의 개체를 못 담아 다음 각주와
  겹친다 (실측: 블록 44.16pt에 개체 하단 79.35pt). **두 판정의 범위는 각주 단위로 같다**
  (#165 리뷰): 문단 단위로 보면 개체가 뒤 문단에만 있을 때 앞 문단만 캐시 합으로 줄어 그
  문단의 마지막 글줄 위로 뒤 문단의 그림이 올라온다. 판정은 `measure`가 `noteId`별로 한 번
  (`hasCollectibleObject` — 수집기 관문을 되풀이한 술어; 관문 `collectible`은 **요소가 하나도
  없는 컨트롤을 거른다**, PR 리뷰 — 빈 컨트롤은 `objects()`가 아무것도 내지 않는데 공허하게
  참이면 그 각주가 개체를 담은 것으로 판정돼 쪽 끝 분할이 막힌다; 관문을 지난 요소도 **그릴
  것이 있어야** 센다, PR 리뷰 — `emitsObject`가 `collect(component:)`의 관문(그림은 BinData
  참조와 크기, 글상자는 수집 대상, 도형은 **크기**)을 조판 없이 되풀이한다. 도형의 관문은
  세부 레코드가 아니다 (PR 리뷰) — `shape()`가 `resolvedSize`를 먼저 요구하므로 선·사각형
  레코드가 있어도 크기가 0이면 내지 않는데, 레코드만 보고 개체로 세면 그 각주의 분할이
  막힌다. 크기 폴백도 `resolvedSize`처럼 **축마다**다 — 공통 속성의 너비와 요소의 현재
  높이로 서는 도형은 그려지므로 두 축을 한 출처에서 같이 요구하면 술어가 그리는 쪽의
  상위집합조차 아니다. 조판이 있어야 아는 실패는 못 가리므로 그리는 쪽의 상위집합이고,
  넓은 쪽은 나누지 않는 안전한 방향이다) 하고, **예약도 같은 범위를 본다** — 개체를 담은
  각주의 문단은 그 문단에 개체가 없어도 캐시 빠른 길(`measuredFootnoteTextHeight`)로 가지
  않는다 (가면 예약이 캐시 합, 배치가 CT 높이로 갈린다). **술어는 수집 대상 전체다**
  (#165 리뷰): 높이 하한 술어 `hasFloatingObject`는 글 앞으로·글 뒤로 개체(오버레이 —
  흐름을 안 점유하고 줄에도 안 담긴다)를 빼는데 배치는 그 개체를 수집해 CT 높이를
  지키므로, 예약만 하한 술어로 판정하면 같은 각주를 다르게 본다 (실측: 예약 58.36 vs 배치
  78.2pt). `hasFloatingObject`는 표 셀의 하한 재수집 게이트로만 남는다. 여러 문단짜리 각주의 뒤 문단이 0에서 다시 시작하면 그
  문단부터 통째로 다음 쪽이다. 들어맞음 허용 오차는 부동소수 잡음뿐 — 한글은 1 HWPUNIT
  여유에도 싣는다. 진행 보장: 빈 쪽에도 안 들어가는 분할 지점 없는 각주는 그대로 싣는다
  (코퍼스 0건). 결과: 헌법주석 겹침 366쪽 → **0쪽**, 쪽수 1,030 그대로, 이어짐 쪽 64
  (한글 64). 이어지는 조각의 CT 줄 수가 캐시와 다르면 (결정론 폰트) 조각 텍스트는 비례로
  잘리고 블록 높이는 캐시라 조각 끝에 빈 줄이 남을 수 있다 — 본문 조각과 같은 축. 그
  비례 환산은 **양 경로가 같은 원본·같은 절대 인덱스**를 쓰므로 줄을 잃지는 않는다. **줄 단위
  대응이 조각을 비우거나 뒤 몫의 글까지 삼키는 경계만 글자 위치로 보간한다** (PR 리뷰,
  `fragment`): CT 줄이 캐시 줄보다 적으면 짧은 쪽 몫의 양 끝이 같은 CT 줄로 환산돼 빈 조각이
  되고 (앞 조각은 구분선과 빈 자리만 그리고 글은 뒤로 밀린다), 앞 조각의 끝이 마지막 CT 줄로
  올림되면 한글이 다음 쪽에 이어 놓은 줄이 사라진다 — 헌법주석 인쇄 442·799쪽의 이어지는
  조각이 빈 블록이었다. 그때만 캐시 경계 i를 CT 줄 `floor(i·m/N)` 안의 글자 위치(줄 길이 ×
  소수 몫)로 잡는다; 줄 단위 대응이 서는 경계는 그대로라 나머지 조각의 글과 좌표는 불변이다
  (전 경계를 보간하면 같은 줄 수인 문단의 조각까지 줄 중간에서 갈린다). 보간한 UTF-16 위치는
  **합성 문자 경계**로 맞춘다 (`composedBoundary`, PR 리뷰) — 대리 쌍·결합 문자열 가운데서
  가르면 두 쪽에 반쪽씩 그려져 원문이 깨진다 (재현: 이모지 넷을 3몫으로 나누면 `😀����😀`);
  최소 진행도 `start + 1`이 아니라 `start`의 합성 문자 하나다. 그래도 앞 조각이 글을 다
  그렸으면 남은 캐시 줄은 넘기지 않고 (`appendHead` — 빈 블록을 싣지 않는다) 그 조각엔 이어짐
  표식도 달지 않는다 (PR 리뷰 — 캐시 줄이 남았다고 달면 양쪽 정렬이 진짜 마지막 줄을 벌리고
  복사가 다음 문단에 개행 없이 잇는다).
  **이월의 비용은 쪽 수에 비례해야 한다** (PR 리뷰, `HwpFootnoteLayout.SourceLayout`):
  이어지는 조각을 쪽마다 문단 전체를 CT로 다시 조판하고(`measureNote`) 남은 줄을 배열로
  떠서 분할 지점을 훑고(`splitPoint`) 남은 문자열을 미리 잘라 두면(`attributedSubstring`)
  쪽 수 × 줄 수의 일이 돼 리셋 수천 개짜리 문단 하나가 쪽 상한(10,000)까지 시간을 태운다
  (실측, 디버그: 2,000줄·99쪽 29.9s). 이월 입력은 처음 잰 원본 조판·줄 캐시·남은 높이
  누적표(`remainingHeights`)를 나르고 (폭이 같으면 다시 조판하지 않는다 — 구역이 바뀐 쪽만
  다시), 분할 지점은 인덱스로만 훑고(`firstPageBreak(in:after:)`), 조각 문자열은 **실릴 때**
  잘라 낸다(`NoteMeasurement.text`, 지연 — 스택 계획은 높이만 읽는다), 경계 문자를 담은
  줄은 이분 탐색한다. 예약(`measuredFootnoteTextHeight`)도 나른 캐시·누적표를 쓴다. 결과
  0.7s·32,000줄 1,599쪽 10.6s (선형). **후보 각주도 필요할 때만 잰다** (PR 리뷰,
  `MeasuredNotes`): 쪽마다 대기 각주 전부를 재면 독립 각주 N개가 쪽마다 몇 개씩만 실리는
  이월에서 쪽 수 × N의 CT 조판이다 (실측: 55줄 각주 100개·101쪽 41.5s, 200개 165.4s).
  스택 계획·흐름 스택 모두 순서대로 보다 처음 안 들어가는 각주에서 멈추므로 거기까지만
  재고, 재지 않은 각주도 모양을 **각인한** 입력으로 이월된다 (전부 재던 때와 같은 모양).
  절반 상한 배치의 스택 높이도 절반을 넘으면 멈춘다. **대기 각주는 슬라이스로 든다** (PR
  리뷰): 이월을 쪽마다 새 배열로 뜨면 그 복사·retain이 다시 쪽 수 × N이라 페이지네이터의
  `pendingFootnotes`/`pendingEndnotes`는 `ArraySlice`이고 배치는 슬라이스 판
  (`placePending`/`placePendingFlow` → `PendingPlacement`)을 쓰며 공개 경계(`Placement`)에서만
  배열로 만든다. 각주 모양은 **수집 시점에 각인**한다 (`appendPendingFootnote`) — 배치가
  쪽마다 전부에 각인하던 일도 없다. 개체 판정은 그 각주의 **이웃만** 훑고(같은 각주의 문단은
  잇닿아 있다), 이월 예약(`reservedFootnoteHeight(upTo:)`)은 쪽 콘텐츠 높이를 넘으면 멈춘다
  — 읽는 쪽(`effectiveContentHeight`·`usableBottom`)이 거기서 포화해 값이 같다. 프로파일에서
  이 예약이 쪽당 53%였다. **이월 예약은 다음 쪽에 실릴 조각까지다** (PR 리뷰): 분할 지점이
  여러 쪽에 걸친 각주의 남은 전부를 더하면 예약이 쪽 높이를 넘어 `effectiveContentHeight`가
  1pt로 무너지고, 캐시 없는 흐름 문단·표가 자리가 남아도 다음 쪽으로 밀린다 (재현: 다섯 조각
  각주 뒤의 흐름 문단이 셋째 쪽으로) — 배치는 그 쪽에 첫 분할 지점까지의 앞 조각만 싣고 그 뒤
  각주는 넘기므로 예약도 그 조각(`lineLimit`)에서 멈춘다; 한글도 그 쪽에 그 조각만 놓았다
  (분할 지점이 곧 한글의 쪽 경계다). 개체를 담은 각주는 나뉘지 않으므로 그대로다. 분할
  지점은 `splitPoint`와 **같은 둘**이다 (PR 리뷰): 문단 안의 세로 위치 리셋, 그리고 앞 문단의
  남은 마지막 줄보다 위에서 시작하는 뒤 문단 — 그 문단부터 통째로 다음 쪽이라 예약은 앞
  문단까지다 (문단 안 리셋만 보면 문단 경계에서 갈리는 각주가 남은 문단 전부를 예약한다).
  그 판정은 `fragmentShares` **하나**가 하고 (PR 리뷰) 이월 예약과 **수집 시점 예약**
  (`appendPendingFootnote`)이 같이 쓴다 — 참조 쪽에서 새로 수집한 각주도 전부가 아니라 첫
  조각까지만 예약한다 (전부를 더하면 그 쪽의 캐시 없는 흐름 문단이 다음 쪽으로 밀린다; 배치는
  첫 조각만 싣는다). 쪽 끝 문단의 줄 간격 제외도 여기서 정한다: 문단 경계에서 갈리면 **앞
  문단이 쪽 끝**이라 뒤 문단을 먼저 보고 앞 문단을 `endsPage`로 잰다 (사후 보정이 아니라
  선행 판정 — 앞 문단을 줄 간격 포함으로 더한 뒤 멈추면 배치보다 한 줄 간격만큼 크다). 예약이
  분할 지점에서 멈춘 쪽은 `reservationStopsAtSplit`으로 남겨, 그 뒤 같은 쪽에서 수집되는
  각주는 예약을 더하지 않는다 (배치는 나눈 조각 뒤의 각주를 모두 넘긴다). **조각 예약은 절대
  캐시 모드에서만이다** (`Environment.continuesAtCacheBreaks`, PR 리뷰): 흐름 모드의 절반
  상한 배치(`stackBlocks`)는 각주를 통째로 놓으므로 첫 조각만 예약하면 본문이 그 자리를 먹은
  뒤 진행 보장으로 놓인 통째 블록이 본문 위나 쪽 밖으로 나간다 — 페이지네이터가
  `absoluteCacheMode`를 환경에 실어 이월·수집·예측 예약이 같은 판정을 본다. **수집 전
  예측**(`anticipatedFootnoteHeight` — 흐름 폴백 문단·표 셀이 커밋 전에 보는 값)도 같은
  조각·같은 정지 판정이다 (PR 리뷰): 전부를 더하면 첫 조각 옆에 들어가는 문단이 다른 쪽으로
  밀린다; 이미 분할 지점에서 멈춘 쪽의 예측은 0이고 실리는 각주 수(`landed`)로만 사이 여백을
  센다. 멈춘 예측은 **순회도 멈춘다** (PR 리뷰) — 뒤 각주의 개체 술어와 중첩 컨테이너 순회에
  들어가지 않는다; 이어지는 각주 뒤에 흐름 문단·표를 다시 시도하는 쪽마다 그 일이 되풀이돼
  쪽 수 × 문단 수가 된다. 표의 칸 각주도 같고, 각주 영역이 다 찬 쪽에서는 어느 행까지 실을지도 채워 보지 않는다
  (`claimedNotesHeight`, PR 리뷰). **구역이 바뀌면 이월 예약을 새 구역으로 다시 잰다**
  (`applySectionDef`, PR 리뷰): 앞 쪽을 확정하며 잰 예약은 이전 구역의 폭·구분선·쪽 높이
  기준이라 새 구역 첫 쪽의 배치(새 폭·새 구분선)와 갈린다 — 재현: 구분선 위 여백 50pt인 2구역
  첫 쪽에서 옛 예약대로 들어간 흐름 문단이 각주 자리를 먹어 이월 각주가 다음 쪽으로 밀렸다. 결과 200개 3.66s·800개 13.0s·1,600개 25.9s (선형). **각주 하나의
  문단도 필요한 만큼만 잰다** (PR 리뷰): 문단 N개짜리 각주가 문단마다 쪽을 넘기면 통째 판정을
  위해 남은 문단을 전부 재는 `groupHeight`가 쪽 수 × N이다 (실측: 55줄 문단 100개 33.7s·200개
  134s) — 빈 쪽 자리를 넘는 순간 멈추고 (넘은 뒤엔 "안 들어간다"·"빈 쪽에도 안 들어간다"만
  필요하다; 실제로 싣는 진행 보장 분기만 끝까지 잰다), 분할 지점 탐색은 측정을 거치지 않는다
  (`MeasuredNotes.cacheLines(at:)`·`carriesObjects(at:)` — 측정과 같은 출처·같은 답: 수집된
  개체는 모두 그 술어의 관문을 지난 것이다). 결과 100개 1.49s·800개 13.1s (선형). **나뉜
  문단의 이월 입력은 남은 목록의 첫 항목을 대신한다** (`PendingNotes.head`, PR 리뷰) — 꼬리를
  복사해 앞에 붙이면 앞 문단이 여러 쪽에 걸쳐 이어지는 동안 뒤에 남은 각주 수만큼의 복사가
  쪽마다 되풀이된다; 나뉘는 문단은 언제나 남은 목록의 첫 항목이라 머리 하나로 족하다. 절반
  상한 스택 높이의 `where` 필터는 몸통만 건너뛰고 끝까지 훑으므로 `break`다 (PR 리뷰). **각주의
  끝과 개체 유무는 수집 시점에 확정한다** (`Input.noteFacts`, PR 리뷰): 남은 CT 조판이 선형이
  된 뒤에도 묶음의 끝(`groupEnd`)과 개체 술어를 쪽마다 남은 문단을 훑어 다시 알아내면 식별자·
  술어 순회가 쪽 수 × N이다 — 공개 API 입력(사실 없음)만 훑는다. **이월 목록은 처음 본 모양을
  각인한다** (`PendingNotes.stamp`, PR 리뷰): 나뉜 조각만 각인된 입력을 나르고 통째로 넘어간
  각주는 원본 입력을 돌려주면, 공개 `place`로 쪽을 넘기는 호출자가 다음 쪽에 다른 모양을 주었을
  때 잰 뒤 넘어간 각주의 라벨이 그 모양으로 바뀐다 — 항목마다 각인하는 대신 목록 하나가 들고
  읽을 때 입힌다 (페이지네이터 입력은 수집 시점에 각인돼 있어 무동작).
  가드: `HwpFootnoteContinuationSourceLayoutTests` (누적표·분할 탐색 동치, 같은 폭에서만
  원본 재사용, 높이가 문자열 없이 나옴, 큰 앞 줄의 몫, 수집 시점 각인, 실을 문단만 측정,
  머리 대신하기).
  2026-08-03의 "강제 이월 → 1,035쪽" 실험이 실패한 이유는 이어짐이 아니라 **귀속**이다
  (아래 조각 귀속 항목). 가드: `HwpFootnoteContinuationTests` (합성 10종) +
  `FixtureFootnoteContinuationTests` (헌법주석 인쇄 749~752쪽 실측 핀) +
  `FixtureFootnoteOverlapTests` (세 축 전부 0).
- **각주 영역 상단은 본문 상단 아래로 못 내려온다** (#95) — 구분선의 **획**까지다 (PR
  리뷰, `separatorOverhang`): 선은 위 여백 끝에 가운데 맞춰 그어지므로 위 여백이 획 반
  두께보다 좁으면 그만큼 영역 위로 나가는데, 클램프된 쪽에선 그 몫이 머리말·위 여백으로
  샌다 (재현: 굵기 index 15·위 여백 0에서 선 위 64.9 < 본문 상단 72) — 클램프 하한을 그
  몫만큼 내린다 — 그리고 **같은 몫을 자리에서도 뺀다** (PR 리뷰, `areaFloor`): 자리는 그대로
  두고 클램프만 내리면 자리에 꼭 맞게 들어간 스택이 클램프에 밀려 본문 하단 밖으로 나간다
  (재현: 688.87pt 스택이 6.4pt 넘침) — 나눠 넘기거나 옮겨야 할 각주다. **본문이 있는 쪽도
  같다** (PR 리뷰): 자리를 `본문 하한 + 획 몫` 아래에서 재야 본문 하한에 딱 붙은 스택의 선이
  본문 마지막 줄을 긋지 않는다 (재현: 굵기 index 15·위 여백 0에서 선 위 299.94 < 본문 303).
  같은 몫을 **예약도 센다** (`ReservationMetrics.separatorOverhead`, PR 리뷰) — 배치만 빼면
  본문이 그 자리를 먹어 들어갈 조각이 밀린다 (예약 ≡ 배치). 흐름 배치(`placeFlow`,
  `drawSeparator: true`)도 같은 몫을 시작점 아래로 내린다 (PR 리뷰) — 안 그러면 선이 앞
  내용을 긋는다. 상한 없는 배치
  (`limitsAreaToHalfContent: false`)에서 `contentFrame.maxY − 스택 높이`가
  `contentFrame.minY`보다 작아지면 각주 앞부분이 종이 밖으로 잘려 **사라졌다**
  (수정 전 실측: 헌법주석 5쪽, 최악 렌더 인덱스 79의 −217.6pt). 이어짐 (#165) 뒤에는
  진행 보장으로 실린 거대 각주 (빈 쪽에도 안 들어가는 분할 지점 없는 각주, 코퍼스 0건)
  에서만 발동하고, 그때 초과분은 프레임 하단으로 나간다. 절반 상한 모드는
  `areaHeight ≤ 콘텐츠/2`라 무동작이다. 가드: `HwpFootnoteLayoutTests`의 클램프 2종 +
  `FixtureFootnoteOverlapTests` (상단·종이 밖은 불변식 0쪽, 하단 예산 0).
- 표 셀 각주는 소유 문단 페이지가 아니라 그 셀의 행이 실리는 페이지에
  수집·예약한다 (`collectTableCellFootnotes` — 세그먼트 행 범위 기준, 한글
  실측 헌법주석 p485). top-level `collectFootnotes`는 표 셀을 건너뛰고
  (`includeTableCells: false`), 예측 (`anticipatedFootnoteBodyHeight`)도
  동일하게 제외한다. 절대 캐시 모드에서는 각주 스택 면적 상한 (본문 절반)도
  해제 (`limitsAreaToHalfContent: false`) — 이 두 가지로 헌법주석 전체
  페이지 수가 한글.app 실측 1,030과 일치 (2026-07-10). 이어짐 (#165) 뒤에도 1,030이다
  — 2026-08-03의 "각주 영역을 본문 하단에 맞추면 1,035쪽" 실험은 귀속 연쇄 때문이었다
  (위 각주 이어짐 항목).
- **셀 높이는 라인 캐시·저작 높이 위에 "떠 있는 개체" 하한을 얹는다** (#91).
  셀 문단 전부가 캐시로 측정됐을 때(`cachedCellHeight`가 있을 때) 저작된 셀 높이
  (표 80)를 신뢰하는 규약은 **글자처럼
  취급되지 않는 개체에는 성립하지 않는다** — 그런 개체는 줄 상자에 들어가지
  않아 한글 라인 캐시에도, 저작 셀 높이에도 없다. noori 3쪽 붙임 표 실측:
  형상 행 셀의 저작 높이 12.82pt·캐시 줄 높이 16.00pt인데 그 안의 떠 있는
  그림이 455.40pt여서, 그 둘만 믿으면 행이 라벨 한 줄로 접히고 그림이 아래
  행들을 덮으며 표 밖으로 흘러나갔다 (표 총높이 181.6pt = 선언 627.0pt의 29%).
  `HwpTableLayout.floatingObjectHeight`가 배치 (`laidOutContents`)와 **같은
  collector·같은 문단 쌓기**로 셀-로컬 좌표에서 개체 하단을 재수집해
  `여백 + 하단 + 여백`을 하한으로 준다 — 개체 위치가 문단 rect의 아핀
  평행이동이라 셀 원점 없이도 상대 하단이 같다. 형상 행 458.22pt로 표 총높이가
  문서 선언·한글 캐시와 같은 627.01pt가 된다. 글자처럼 취급 개체에는 하한을
  얹지 않는다 — 줄 캐시가 담는 몫이고, 얹으면 캐시 신뢰 규약 (헌법주석 실측)이
  깨진다. **하한은 세로 기준이 '문단'이고 배치 방식이 흐름을 점유하는 개체만**
  얹는다 (`growsContainer` — 축 3개; 앵커를 못 얻은 글자처럼 취급 개체는
  `escapesLineBox`로 따로 더해진다, R40 #1). 쪽/종이 기준 개체의 저작 오프셋은 페이지
  상단 기준 절대 좌표(수백 pt가 정상)인데 컨테이너 안에는 쪽 기하가 없어
  `origin()`이 그 값을 문단 rect에 더하는 근사를 쓰고(R32 #3), 그 근사를 높이
  하한으로 승격시키면 개체 위치 오차가 표 총높이·페이지 분할 오차로 번진다
  (실측: 저작 10pt 셀 + 쪽 기준 오프셋 600pt 개체 → 행 700pt). 한글도 쪽에 걸린
  개체를 담으려고 셀을 키우지 않는다. 같은 꼴로 **글 뒤로·글 앞으로도 뺀다** —
  그 배치 방식은 겹치는 것이 설계라(위 "앵커 규칙") 담으려고 컨테이너를 키우면
  셀 안 워터마크·말풍선 하나가 행을 부풀린다. 술어는
  `HwpParagraphObjectCollector.consumesFlow`가 **단일 소유**하고 페이지 흐름
  경로(`HwpPaginator`)가 그 static 메서드를 직접 부른다 (#73 — 종전의 동명
  위임 래퍼는 제거했다) — 갈리면 흐름에서 자리를 안 주는 개체가 컨테이너만
  키우는 모순이 된다. 여기서 빠져도 셀 콘텐츠로
  그려지는 것은 그대로다 (`paintsBehindText`) — 빠지는 것은 **높이 하한뿐**이고,
  수집에서 빼면 개체 소실 회귀다.
  `objects()`의 기록 조건과 `hasFloatingObject` 사전 판정도 **반드시 같은
  술어**를 써야 한다 — 갈리면 걸러진 셀이 하한을 못 받는다.
  noori 형상 행 개체는 '자리 차지'(`.topAndBottom`)라 이 축을 더해도 #91은
  그대로 성립한다 (실측 — 픽스처 코퍼스에 셀 안 오버레이 개체는 아직 없어
  이 축은 양 폰트 모드 렌더 해시 무변화로 도입됐다).
  가드: `HwpTableFloatingObjectLayoutTests` (셀 높이 전용 스위트 — 폭·분할을
  보는 `HwpTableLayoutTests`와 분리) 의 floating/inline/쪽 기준/오버레이 네 짝 +
  문단 쌓기 (앞 문단·문단 위 간격·중첩 표) 담김 테스트 + noori p3 골든
- 셀 안 그림·도형·글상자는 셀 콘텐츠로 배치된다 (0357d24, R29 #1). 다만 ole
  (내장 차트)를 품은 컴포넌트와 수식 컨트롤은 수집 대상이 아니라 페이지 흐름
  경로가 그린다 (`collectible`·`handledControl` — 흐름 억제 술어
  `rendersInsideContainer`와 반드시 일치해야 한다, 불일치 = 소실 또는 이중 렌더)
- **각주 문단의 좌우 여백이 조판·개체 폭에 반영되지 않는다** (R47 #2, 미해결).
  본문은 '문단' 기준 폭이 `단 폭 − 문단 좌우 여백`인데 (`HwpPaginator.
  currentParagraphWidth`), 각주는 조판(`HwpParagraphMeasurer`에 여백 적용 없음)도
  개체 해석기(`forFootnoteArea`)도 **각주 영역 전체 폭**을 쓴다. 여백이 있는 각주
  문단의 `.문단` 기준 개체는 그만큼 넓게 해석된다. #94가 만든 것이 아니라 각주
  경로에 처음부터 있던 성질이고, 최소한 조판과 해석기가 **서로 일관**한다 —
  해석기만 여백을 빼면 그 일관이 깨져 개체 기준 폭과 실제 조판 폭이 갈린다.
  고치려면 조판·해석기를 **함께** 여백 기준으로 옮겨야 하는데 그러면 각주
  줄바꿈이 바뀌어 헌법주석 각주 전체의 렌더가 움직인다. 착수 전 **한글.app
  실측 필요** (각주 문단 좌우 여백이 실제로 적용되는지) — 확인 뒤 조판·해석기를
  같은 커밋에서 옮기고 각주 골든을 새로 뜬다.
- **컨테이너 안 글상자의 안쪽 컨테이너는 조용히 사라진다** (R40 #2, 미해결).
  `HwpTextboxLayout`은 글상자 안 글상자·표를 수집하지 않고 (`collectsTextboxes:
  false` + `collectsTables` 미지정 — R29 #1의 재귀 차단), 최상위 글상자는 안쪽
  표를 **흐름 경로**가 대신 그린다. 그런데 각주는 흐름 방출이 없어 (위 각주 항목)
  각주 → 글상자 → 표가 페이로드에도 흐름에도 없다. 표는 **지원** 컨트롤이라
  `unsupportedDetector.classify`가 nil을 돌려 진단도 안 뜬다 — OLE·수식만 걸린다.
  #94가 만든 회귀는 아니다 (그 전엔 바깥 글상자조차 안 그려졌다).
  고치려면 `HwpTextboxFrame`에 `textboxes`/`nestedTables`를 셀·각주와 대칭으로
  더하고 walker·페인트·히트를 **함께** 배선해야 한다 (한 곳만 하면 죽은
  페이로드거나 선택↔렌더 불일치). **최상위 글상자에서는 켜면 안 된다** — 흐름
  경로와 이중 렌더가 된다. 착수 전 **한글.app 실측 필요**: 코퍼스에 사례가 0건이라
  해시·골든이 "안 바뀌었다"만 말할 뿐 "맞다"를 증명하지 못한다
- **셀 안 개체는 같은 셀의 후속 문단을 아래로 밀지 않는다** — 측정
  (`floatingObjectHeight`)과 배치 (`laidOutContents`) 모두 문단 쌓기 커서를
  문단 높이만큼 전진시키므로 (`cursorY += content.totalHeight`), 개체보다 낮은
  문단 뒤에 다른 문단·중첩 표가 오면 그 위에 겹쳐 그려진다. 원래부터 있던
  설계이지 #91 하한의 결함이 아니다 — 흐름 비소비를 정하는 지점은
  `HwpParagraphObjectCollector`의 `advancesCursor` (R30 #1: 떠 있는 개체는
  저작 위치라 흐름을 소비하지 않는다) 이고, 하한은 셀이 개체를 담는 높이만
  보장한다. 고칠 때 **`.topAndBottom` (자리 차지) 한정**일 것 — `.square`
  (어울림) 는 한글이 텍스트를 개체 **옆으로** 흘리므로 아래로 밀면 옆자리가
  빈 띠로 남아 없던 오차가 생긴다. 자기 문단과의 겹침은 규약상 정상이라
  (위 "앵커 규칙") 대상이 아니다. 착수 전 **한글.app 실측 필요** (자리 차지
  개체 + 후속 텍스트가 든 셀) — 픽스처 코퍼스에는 사례가 없다 (noori에서
  개체를 가진 셀 3곳이 전부 단일 문단). 측정·배치 중 한쪽만 고치면 위 셀
  높이 항목의 측정 ≡ 배치 일치가 깨진다
- 페이지보다 큰 표 row 슬라이스(셀 단위 나눔 표와 빈 쪽의 강제 절단 — '나눔' 표는
  `fillToPageEnd`가 먼저다)는 문단을 라인 단위로 나눠 이월하지만 (절단선은 라인 경계로 정렬), 라인 캐시 없는 문단·조각 경계의 중첩 표는 위 조각에 통째로 남는다.
  절단선 정렬(`lineAlignedCut`)과 문단 나누기(`HwpTableCellForcedCut`)는 **같은
  셈**(`HwpParagraphRemainder.leading(within:height:)`)을 쓰고 둘 다 첫 미적합 라인에서 멈춘다 — 등분
  근사나 `for...where` 필터를 쓰면 절단선과 조각 경계가 어긋난다. 정렬은
  고정점까지 반복하되 pass 상한(32)을 두고, 초과하면 맞추기를 포기한다(위 `leastCrossingCut`)
  (엇갈린 라인 그리드로 pass당 0.5pt씩만 내려가는 조작 문서의 로드 지연 차단)
- 페이지/단 경계로 분할된 문단의 컨트롤은 마지막 조각 처리 후 방출된다 —
  메모, 앵커 없는 treatAsChar 개체, 자리 차지·글 앞뒤 개체, 쪽 크롬이 그것이다.
  **예외 둘**: 직접 각주는 조각 단위 귀속을 받고 (#95, 위 각주 항목 — 절대 캐시 run
  경로와 흐름 분할(#207, `HwpFlowFragmentFootnotes`: 조각 문자열의 마커
  `hwp.controlIndex` 속성으로 줄별 서수 끝을 잡는다 — 원본 WCHAR 위치로 되돌리는 환산이
  필요 없다) 둘 다; 컨테이너 안 각주는 그 컨트롤과 함께 마지막 조각으로 간다; 다단 캐시
  run(`placeCachedColumnRuns`)은 아직 문단 단위),
  **줄 앵커가 있는 treatAsChar 개체는 그 조각의 쪽·단에 조각과 함께 놓인다** (#164
  — 절대 캐시 run·흐름 분할·다단 캐시 run 세 경로 모두). 근본 원인: 컨트롤 수집
  (collectMemos/appendControlBlocks)이 placeParagraphText 뒤에 오는데 앞 조각
  페이지는 cacheCurrentPage에서 paintList까지 확정돼 사후 귀속이 불가능하다.
  그래서 문단 머리에 묶인 채 문단 단위로 나오는 것(자리 차지·글 앞뒤 개체는
  `paragraphAnchorTop` 기준, 자동 쪽 번호는 진입 쪽 번호로 구워진 문자열, 글줄 앞에
  **실제로 놓이지 않은** 비인라인 표 — 글 앞뒤·어울림·쪽 기준·오프셋 있는 표)이 있는 문단은
  진입 쪽에서 나누지 않는다 (`canSplitAtEntry`·`hasParagraphBoundControls`, #207). 쪽 장식
  (머리말·꼬리말·쪽 번호 위치·감추기)은 예외 — 그려진 조각의 쪽에 등록한다
  (`registerPageChromeForCurrentFragment`, 세 조각 경로 모두; 글줄 앞 표의 첫 조각 등록과 같은
  기록). 흐름 배치 문단의 자리
  차지 표는 이제 글줄 **앞**에 흘려(#190, 위 "앵커 규칙") 조각 단위 방출이 필요 없고,
  절대 캐시 run 문단의 자리 차지 표는 띠(#161)가 자리다 — 한글 12.30 저장본에서 그
  표는 문단 첫 줄 앞에 있으므로 뒤 조각에 실릴 일이 없다
- **조각의 줄 앵커** (#164): 조각 블록은 `appendBlock(anchorLines:)`로 **조각 기준**
  줄 프레임(`HwpParagraphLayout.fragmentLineFrames` — 문자열 범위는 조각 문자열
  기준, 원점 y는 조각 첫 줄 기준 델타)을 받아 `currentParagraphContext`가 되고,
  `bandTextBlocks`(다단 균형 재배치)에는 종전대로 빈 줄 목록을 준다 — 재배치
  단위를 바꾸지 않기 위해서다. 조각을 놓은 직후 (쪽·단을 넘기기 **전**)
  `appendInlineControlBlocksForCurrentFragment`가 그 조각의 앵커 맵에 있는
  treatAsChar 컨트롤만 놓고 서수를 `inlineControlsPlacedPerFragment`에 남기며,
  배치 뒤 `appendControlBlocks(skipping:)`이 그 서수의 개체는 건너뛰고 **그 안
  문단의 중첩 컨트롤 흐름 폴백(`appendNestedControlBlocks`)만 종전 시점에 낸다**.
  조각에서 내는 것은 `appendInlineControlBlock`의 **줄 안 블록뿐**이다 — 표
  레이아웃 실패·데이터 없는 그림의 자리표시자, 중첩 컨트롤 흐름 방출처럼 흐름
  커서를 움직이는 폴백은 조각 사이에서 쪽·단을 넘겨 절대 캐시 run 루프가 다음
  반복 머리에서 거의 빈 쪽을 확정하므로 false로 마지막 조각 뒤에 맡긴다.
  **진단 쪽(`walkUnsupported`)도 같은 갈래를 탄다** (PR 리뷰): 조각과 함께 놓인 개체는
  기록해 둔 조각의 쪽(`inlineControlsPlacedPerFragment`)으로 보고하지만, 그 쪽을
  물려받는 것은 **컨테이너가 콘텐츠로 그리는 자손**뿐이다(`rendersInsideParent` —
  `appendControlBlocks`의 흐름 억제 분기 둘과 같은 술어). 컨테이너가 소비하지 않아
  흐름으로 나가는 중첩 컨트롤(OLE·수식·`oleArray` 품은 도형)은 마지막 조각 뒤에
  그려지므로 그 쪽(`flowPage`)으로 보고한다 — 부모의 쪽을 물려주면 진단이 블록 없는
  쪽을 가리킨다. 방출과 진단이 같은 `containerContext(of:)`를 봐야 두 축이 갈리지 않는다.
  **안에 각주·미주를 품은 개체(`containsNotes`)도 조각에서 놓지 않는다** — 그
  노트는 조각 단위 각주 귀속이 마지막 조각에서 걷어 그 쪽에 싣도록 미루므로
  (`deferNestedNotes`), 개체만 앞 쪽에 두면 참조와 각주가 다른 쪽에 갈린다.
  줄은 문단이 처음 놓인 단의 폭으로 측정되므로, **폭이 다른 단으로 이월된 조각**
  (비등폭 단 — 다단 캐시 run·흐름 분할 둘 다)은 렌더가 그 단 폭으로 다시 줄바꿈하는
  것과 같게 조각 문자열을 목적 단 폭으로 다시 조판한 줄을 앵커 문맥으로 쓴다
  (`fragmentAnchorLines`) — 첫 단 폭의 줄로 앵커를 잡으면 마커가 다른 줄·다른 x에
  놓여 개체가 글자를 덮는다 (PR 리뷰: 134.16→268.37pt 단에서 x 327.53 대신 241.87).
  **"폭이 다르다"는 허용 오차 없는 정확 비교다** (#166 PR 리뷰): 처음엔 0.5pt 안이면
  같은 폭으로 봤는데, 측정 줄 조각 표식이 붙은 조각은 렌더러가 목적 단 폭의 줄바꿈으로
  그리므로 0.4pt 좁은 단에서 30자 + 도형 / `끝`으로 나뉜 조각의 도형이 잰 폭의 줄(첫 줄
  끝)에 남았다. 같은 단·등폭 단의 폭은 같은 기하에서 온 같은 값이라 정확 비교로도
  재조판이 없고, 비등폭 단은 HWPUNIT 단위로 저작돼 0.5pt 안의 차이도 실제 차이다 —
  예약 재해석(`placedFragment`)도 같은 비교다.
  **줄뿐 아니라 개체의 예약 폭도 첫 단에 묶여 있다** (PR 리뷰): 폭 기준이 '단'·'문단'인
  개체(표 70)는 예약이 단 폭의 함수인데 문자열은 문단당 한 번 지어지고, paint 쪽
  (`objectSize`·`layoutTable`)은 개체가 **놓이는** 단으로 다시 푼다 — 134.16→268.37pt
  이월에서 단 너비 50% 개체가 67.08pt만 예약하고 134.19pt로 그려져 뒤 글자를 67pt
  덮었다. 그래서 재조판 **전에** 조각 문자열의 예약을 목적 단으로 다시 풀고
  (`HwpInlineObjectReservation.rescaledForColumn` — 마커가 저장값·기준을
  `inlineObjectWidthRaw`/`inlineObjectWidthBasis`로 나른다), 렌더 문자열과 앵커 문맥에
  **같은 사본**을 준다 (`placedFragment`). 다시 풀 때는 **마커 한 글자씩** 훑는다 —
  `enumerateAttribute`는 값이 같은 이웃 run을 한 범위로 합치므로 크기 기준이 같은 개체가
  잇달아 있으면 한 범위로 오고, 범위 첫 마커의 치수를 통째로 얹으면 뒤 개체의 예약
  폭·높이가 덮인다 (PR 리뷰: 50%·75% 개체가 둘 다 첫 개체 치수로). 마커는 U+FFFC 한
  글자라는 부착 시점의 성질이 그 되짚기의 근거다. 높이는 안 푼다 — 높이 기준엔 '단'이 없다
  (종이·쪽·절대). **글자처럼 취급 표는 예외다** (#214): 예약이 그려지는 높이라 단 폭의 함수다
  (폭 기준이 단·문단이면 표 폭이 그 기준 폭 100%를 따라 셀 줄바꿈이 달라진다 — 절대 폭 표는
  #254부터 단 폭으로 잘리지 않으므로 단과 무관하다) — `placedFragment`가 폭을
  다시 푼 뒤 조각에 든 표 마커의 예약 높이·폭을 놓이는 단에서 조판한 바깥 상자로 다시 잡는다
  (`HwpPaginator.rescaledInlineTableHeights` → `HwpInlineObjectReservation.withReservedHeights` —
  폭도 고치는 것은 다시 푼 기준 폭 100%가 칸이 1pt 하한에 걸린 표가 그려지는 폭보다 좁아서다,
  #254 PR 리뷰. 예약 없는 마커는 새로 만들지 않는다). 각주 해석기(`forFootnoteArea`)처럼 기준을
  **고정**하는 처방은 여기
  못 쓴다: 본문 조각은 단이 실제로 바뀌는 것이 옳고 틀린 쪽은 옛 단 값을 실은 예약이다.
  실물 코퍼스는 개체 크기를 전부 절대값으로 저장하므로 오라클은 합성뿐이다 —
  HWPX(`widthRelTo="COLUMN"/"PARA"`)는 이 값을 실을 수 있다.
  마지막 조각은 종전대로 문단 단위 방출이 맡는다 — 단일 run 문단의 블록 순서가
  불변이다. 같은 리뷰가 잡은
  인접 결함 셋도 함께 고쳤다: ① 줄 안 배치 경로(`appendInlineAnchoredTable`)는
  **셀 각주를 담지 않았다** — 문단 단위 수집이 표 셀을 건너뛰므로(`includeTableCells:
  false`) 그 각주가 통째로 빠졌고, 조각 문맥이 생기자 마지막 조각의 표가 흐름
  폴백(담았다) 대신 이 경로로 오게 됐다 → 띠·세그먼트 경로처럼 담는다 (코퍼스의
  글자처럼 취급 표·개체엔 셀/글상자 각주가 0건). ② 흐름 분할 조각의 **첫 줄
  ascent 초과분**(`ascentExcess`, 당시): 전진량이 CT baseline 간격이라 줄 k의 ascent가
  줄 k−1의 전진량에 실려 앞 조각이 가져가는데 조각은 독립 프레임이라 첫 줄 ascent를
  자기 상단에서 내린다 — 첫 줄이 큰 개체 줄인 조각이 짧게 재어져 뒤 문단이 개체
  위에 놓였다. 그 몫을 앞 조각에서 빼고 뒤 조각에 더했다. **#180 뒤로는 줄 프레임
  원점이 줄 상자 상단이라 이 보정 자체가 없다** (조각 높이 = 전진량 합).
  ③ 렌더러가 조각을 slight-overflow **한 줄로 접으면**(`HwpDrawnTextLayout.
  slightOverflowLineMetrics` — 문단에서는 다음 줄로 넘어간 좁은 마커가 조각
  혼자서는 한 줄에 든다) 앵커도 그 한 줄에서 찾는다(`fragmentLineFramesAsDrawn`,
  `inlineAnchors(in:)`를 측정과 공유). 그 한 줄의 원점 x는 렌더러가 가운데·오른쪽
  정렬에 주는 가로 오프셋(`slightOverflowAlignmentOffset` — 오른쪽 정렬은 음수)이다
  (PR 리뷰: 0으로 두면 오른쪽 정렬 조각의 앵커가 초과분만큼 오른쪽에 놓인다).
  **재조판된 조각이 이미 한 줄이어도 같은 오프셋을 얹는다** (PR 리뷰) — `layout`의 한 줄
  분기가 낸 원점 0을 그대로 두면 앵커가 그려진 글자보다 초과분만큼 오른쪽에 놓여 표가
  단 오른쪽 경계를 넘는다 (오른쪽 정렬 268.37pt 단에서 x 458.12 대신 450.24). 접기 술어가
  nil이면 (넉넉한 줄) 원본을 그대로 돌려주므로 한 줄 조각도 같은 술어에 태우면 된다.
  **측정의 한 줄 분기(`layout`)는 원점 0 그대로다** — 같은 오프셋을 얹어 보니 단 폭과
  같은 글자처럼 취급 표(noori 1쪽, 마커 폭이 단 폭을 0.4pt 넘는다)가 가운데 정렬
  오프셋 0.2pt만큼 단 왼쪽 밖으로 밀렸다(한글은 단 왼쪽 끝). **#254부터 그 noori 줄은
  이 분기에 오지 않는다** — 개체 예약 폭(합)만으로 줄의 가용 폭을 넘는 줄은
  `slightOverflowLineMetrics`가 nil이라 공유 코어가 맡고, 한글처럼 정렬과 무관하게 줄 시작에
  둔다(`overflowStartAligned`, 위 앵커 규칙의 "넓은 표·흐름 표의 가로 자리"). 그 축은
  별건이다 — 온전 문단은 `anchorLines`가 비어 접기 자체에 닿지 않는다. 조각이 보장하는 것은
  "앵커 = 우리 렌더러의 잉크"라는 **내부 정합**뿐이고, **살짝 넘치는 글줄**(글꼴 차)의 오른쪽·
  가운데 정렬에 대한 한글 실측은 아직 없다 — 실측 없이 클램프를 얹지 말 것. `HwpTableSplitter.paragraphFragment`는 원점을 되돌리지 않는데
  (`lineAdvances`는 델타만 읽는다) 앵커 산식은 절댓값이라 여기서는 되돌려야 한다.
  절대 캐시 모드의 조각 텍스트 분할은 CT 줄을 캐시 세그먼트 수에 비례해 나누는
  근사이므로, 앵커를 보존해도 표의 줄 위치는 CT 줄 피치를 따른다 (헌법주석
  s24/p490 실측: 결정론 폰트 −14.7pt·한컴 폰트 +3.6pt — 줄 피치 축, #180)
- 그림 효과 중 PATTERN8x8 (효과 4)은 미지원 — 원본으로 렌더
- 글자 장식: 밑줄/취소선/음영/그림자/외곽선/양각·음각/강조점/첨자 렌더.
  양각·음각은 밝은/어두운 오프셋 사본 3-pass 근사, 강조점은 항상 채운 점
  (속 빈 동그라미/곡절 모양 미세분화). 이탤릭 페이스 없는 한글 폰트는
  기울임 매트릭스 근사 (`HwpTextRunBuilder.copy(_:adding:)`)
- 장식 선의 세로 위치와 **두께**는 **한글 문서에서는 글꼴 지표가 아니라 글자 크기
  비례**다 (한글.app 12.30 PDF 내보내기 실측 — #136: 취소선 5~100pt·세 글꼴, 글자 위
  밑줄 10/40/100pt·두 글꼴; #176: 글자 아래 밑줄과 두께 5~100pt 13개 크기·함초롬바탕/돋움·
  Apple SD·HY울릉도M 네 글꼴에서 같은 값; #187: 13개 글꼴 전부 같은 값). 취소선 +0.35em ·
  글자 위 밑줄 +0.87em · 글자 아래 밑줄 −0.17em은 **한 크기만 있는 줄**의 근사값이고, 두께는
  기준 크기에서 푼 장치 단위 획이다(#252 — 아래 "글자선의 획과 여러 줄·물결" 항목; 10pt 0.36pt·
  5pt 0.24pt, 1.41pt 이하도 하한 0.12pt — #176의 0.04em·`round(크기/3)`u는 13개 크기에서만 맞았다).
  밑줄 종류 raw 2(글자 가운데)는 취소선과 같은 선으로 합류시킨다. 산식은
  `HwpDecorationLineGeometry` 한 곳이고 렌더러(`HwpPageLayerDecorations`)는 그 값을 그린다.
- **밑줄(글자 아래·글자 위·변경 추적 삽입)은 줄 단위, 취소선은 run 단위다** (#226, 한글
  12.30 PDF·줄 캐시 실측 2026-09-22·25 — 합성 HWPX 40여 표본 + `mixed-size-decorations` 쌍).
  한글 문서·한글 2007 호환 문서에서 밑줄의 **위 가장자리는 줄 상자 바닥**(베이스라인 아래
  0.15L), 글자 위 밑줄의 **아래 가장자리는 줄 상자 상단**(위 0.85L)이다 — L은 세로 배치가 쓰는
  줄 상자 높이(한글 캐시 `vertsize`, `LineMetrics.boxHeight`: 줄의 글자·문단 끝 글자(마지막
  줄)·한 줄 끝·높이 0 마커의 기본 크기와 글자처럼 취급 개체의 바깥 상자 높이 가운데 최댓값)이라
  같은 값을 `HwpDrawnTextLayout.underlineReference(of:endsParagraph:)`가 싣는다. 두께와 선 모양
  축척은 줄 **글자**의 기본 크기 최댓값 T(`LineMetrics.textFontSize` — 마커 run·한 줄 끝·빈 줄
  앵커·결합 구분자·문단 끝 글자는 세지 않는다)에서 푼다 — 두께는 T의 장치 단위 획 s(#252)다.
  중심은 −(0.15L + s/2)·+(0.85L + s/2)이고 한 크기 줄(L = T)이면 약 −0.17em·+0.87em(10pt
  −1.68·+8.68pt)이다. 한글 실측(10pt 밑줄 run과 한
  줄에 놓인 것): 40pt 무장식 글자·40pt 공백 −6.84·1.56, 40pt 문단 끝 글자·한 줄 끝·책갈피·
  그림·표 −6.12~−6.24·0.36(위 밑줄 +34.20), 20pt 무장식 + 40pt 문단 끝 글자 −6.36·0.84,
  바깥 여백 위 7·아래 3pt의 20pt 그림(L 30) −4.68·+25.68, 40pt 마커의 8pt 그림 + 20pt 글자
  (L 20, 마커 제외 #217) −3.36·0.84, 여러 줄 문단은 줄마다 따로(10pt만 있는 줄 −1.68). 크기는
  전부 **글자 모양 기본 크기**(`hwp.baseFontSize`, 슬롯 상대 크기 전)라 기본 40pt·상대 크기 50%
  run의 밑줄은 −6.84·1.56·취소선 +14.04, 기본 10pt·200%는 −1.68·+3.48이다. 취소선은 run
  자신의 기본 크기 × 0.35이고 첨자 run이면 그 높이의 89/140배(#258 — 기본 20pt·상대 크기 50% 위
  첨자: 옮겨진 베이스라인 위 0.35 × 20 × 0.6357 = 4.45, 한글 4.44, 두께 0.84)다. 한글 2007 호환 문서는 같은 가장자리에 고정 0.36pt, MS 워드 호환 문서는
  글꼴 줄 상자(`msWordLineBox`, #187·#223)다. 선 모양 축척은 한글 문서만 T이고, 한글 2007 호환
  문서는 크기와 무관한 고정 축척(`Scale.hwp200XCharacterLine`, #227), MS 워드 호환 문서는 밑줄이
  줄 글자 상자의 높이(`cellHeight` × 1.3), 취소선이 글자 모양 기본 크기다 (#244 — 아래 원형 점선
  항목의 MS 워드 문단).
- **선 모양(표 25)은 `HwpLineShapeGeometry` 한 곳이 채우기 경로로 푼다** (#191, 한글 12.30
  PDF 실측 — 글자선 13종 × 5·10·20·40·80pt × 밑줄/취소선/위 밑줄, 테두리 13종 × 굵기 16단,
  단 구분선 13종 × 4단; 상수는 `HwpRenderTuning.LineShape`). 로컬 좌표는 x = 선 방향,
  y = 가로지르는 축(0 = 단선 중심, 양수 = 아래)이고 호출자가 아핀 변환으로 옮긴다 —
  글자선은 렌더러(`HwpPageLayerLineShapes`, y-위 텍스트 공간이라 뒤집는다), 테두리는
  `HwpBorderSet.edges`, 단 구분선은 `HwpColumnBandController.columnDividerBlocks`.
  **축척이 세 갈래다**(크기는 갈래마다 다른 입력에서 풀지만 한글 2007 호환 문서를 빼면 모두 장치 단위 정수다
  — 아래 #239·#245·#252·#253): 글자선은 글자 크기(대시 단위 ≈ 0.057em), 테두리·구분선은 표 26 굵기의
  무늬 두께 t(대시 단위 ≈ 22/15 t, 여러 줄·물결 띠 = 실선 획 round(t ÷ 12)u)다.
  대시의 모양 표(긴 점선 5·3, 점선 1·1.5, 일점쇄선 10·3·1·3, 이점쇄선 10·3·1·3·1·3, 긴 파선 10·3 — 장치
  단위 식의 뼈대다, 아래 #245)는 두 축이 같다. 여러 줄·물결도 두 축이 같은 정수 규칙(아래 "글자선의
  획과 여러 줄·물결" 항목)이고 띠만 갈린다 — 한글 문서·MS 워드 호환 문서의 글자선은 0.113em·0.198em을
  HWPUNIT·장치 단위로 차례로 반올림한 값(#252), 표 셀 테두리·단 구분선은 같은 굵기 실선의 획(#253 —
  아래 "테두리·단 구분선의 여러 줄·물결" 항목)이다. 비율 표(가는+굵은 [8/35·8/35·19/35] 등)는 고정 pt인
  한글 2007 호환 문서 글자선에만 남는다.
  **한글 2007 호환 문서의 글자선은 셋째 갈래 `hwp200XCharacterLine`이다**
  (#227, 2026-09-26 한글 12.30 PDF 실측 — 16개 모양 × 5~100pt × 아래·위·가운데 밑줄·취소선,
  크기가 섞인 줄·상대 크기·첨자·글꼴 넷 표본 493개가 전부 0.13pt 안, `hwp2007-decorations` 쌍):
  글자 크기를 입력으로 받지 않는 **고정 pt**다 — 대시 단위 0.48pt(배수 표는 같다), 원 지름
  1.32pt·간격 3.0pt(중심이 띠가 자라는 쪽으로 0.24pt — 아래 밑줄 아래·위 밑줄 위·취소선 0),
  2중선 띠 1.44pt([1/4·1/2·1/4]), 굵은 여러 줄 띠 4.2pt(가는+굵은 [8/35·8/35·19/35]와 그 거울,
  3중선 [1/7·1/7·3/7·1/7·1/7] — 비율부터 한글 문서와 다르다), 물결 진폭 2.88pt·획 0.72pt·
  꼭짓점 = 단선 중심 위 0.12 + 1.2 × 종류(pt), 2중 물결 진폭 1.44pt·획 0.36pt·둘째 파 1.08pt
  아래·꼭짓점 0.18 + 0.54 × 종류(단일 물결과 다른 꼭짓점 — 한글 문서는 둘이 같고 위 평탄이 띠
  가운데에서 ⌊r/2⌋ + ⌈3w/2⌉u 위다, #252). 두께가 고정 0.36pt인 것(#210)과 같은 갈래라 첨자·상대 크기·줄 크기
  어느 것도 무늬를 바꾸지 않는다. 무늬의 run 단위 재시작·슬롯 전환 이어짐·run 끝 규칙(#235)·
  3D 넷 무표시(우리는 실선 대체)는 한글 문서와 같다. 한글은 OWPML 이름과 반대로 `DOT`(`longDotLine`)를 긴 점선, `DASH`
  (`dotLine`)를 점선으로 그린다 (#177). 띠의 자리는 `Placement`: 아래 밑줄은 줄 상자 바닥
  근처에서 아래로, 취소선·테두리는 가운데, 위 밑줄은 줄 상자 상단 근처에서 위로 — 한글 문서·MS
  워드 호환 문서의 글자선은 띠 가운데가 줄 상자 가장자리에서 띠 절반 안쪽인 장치 단위 기하이고
  물결은 그 가운데에서 위로 올라간다(#252 — 아래 "글자선의 획과 여러 줄·물결" 항목). 한글 2007 호환
  문서의 물결은 단선 중심에서 고정 기점 + 고정 계단 × (밑줄 종류: 아래 1·가운데 2·위 3)만큼 위에서
  시작해 진폭만큼 내려오고, 테두리·구분선은 글자선 취소선과 같은 장치 단위 식이라 물결이 선 중심보다
  −y/−x 쪽(2중선의 위·왼 줄 자리 — 위·아래·왼·오른 변·구분선 모두 같은 방향, 바깥쪽이 아니다)에 놓인다
  (#253). 2중 물결은 같은 파를 획의 3배 아래에 겹치고, 선 방향 자리는 글자선·단 구분선이 같은 x
  위상이고 표 셀 테두리는 모서리 맥락으로 파마다 정한다(`Line.waveSpans` — 아래 #253 항목: 1×1 표의 위
  변은 첫 파 −2w·둘째 파 +w라 둘째 파의 내려가는 획이 첫 파의 것과 한 직선이다).
  물결은 45° 지그재그이고 꼭짓점 사이 0.12pt 평탄(`waveVertexFlat`)은 한글의 600dpi 정수
  좌표 부산물인데 주기를 맞추려 둔다. 대각선 평행사변형과 평탄 띠는 겹치므로 **부분 경로의
  회전 방향을 `addRect`와 같게** 둔다 — 반대면 nonzero 채우기에서 겹친 자리가 상쇄돼 꼭짓점에
  구멍이 난다(PR 리뷰, `testWaveSubpathsShareWindingSoJunctionsStayFilled`). **원형 점선·물결은
  자리(원 중심·대각선 시작)가 `length` 앞인 요소를 끝을 넘어도 온전히 그리고, 끝과 같은 자리의
  요소는 그리지 않는다**(`patternElementCount(span:period:)` — 물결은 #191 실측: 40pt 밑줄
  51.03반주기 → 대각선 52개, 원은 #235에서 바로잡았다: 종전에는 원이 끝 안에 온전히 들 때만
  그렸다) — `alongExtent(of:)`가 그 넘침(원은 반지름, 물결은 + 45° 획의 butt cap 모서리 획
  반폭/√2)을 보고하고 구분선 블록 프레임과 테두리 히트 띠가 그만큼 넓다(셀 테두리는 이은 선의
  끝에서 같은 규칙이다 — 아래 #238). 규칙의 근거는 한글 12.30 PDF에서 '가' run의 자간을 1%씩 바꾼 표본
  4,242개(한글 2007 호환 7·12·20pt·한글 문서 7·12·16pt × 원형 점선·물결·2중 물결 × 밑줄·취소선,
  한글 문서 20·40pt는 밑줄만 — 12pt에서 1% = 0.12pt = 600dpi 한 단위)가 **전부** 요소 자리 < run
  진행 폭일 때만 그린 것이다 — 원 반지름·획과 무관하다. 한글 2007 호환 표본 1,818개는 한글의 진행
  폭을 이 기하에 그대로 넣은 요소 수도 한글과 전부 같다(무늬가 고정 pt라 간격이 같다 — 종전 규칙은
  원 표본 606개 중 124개가 달랐다). 한글 문서 표본도 #239로 원 간격이 한글과 같아진 뒤로는 원 개수가
  같다(`probes/239` 글자선 434표본 — 한글·우리 모두 개수 = 중심 < run 진행 폭인 원 수이고, 두 렌더의
  개수 차는 글꼴 진행 폭 차뿐이다). 단 구분선(0.4·1·2mm)도 줄 상자 길이 기준으로 같다(물결은
  정확히, 원형 점선은 #239 간격으로 110표본 모두 정확 — 종전 간격 2t로는 16개만 맞았다; 실선 기준선
  길이로 재면 108개 정확·둘은 장치 한 단위 안). **표 셀 테두리의 대시·원형 점선은 이웃 칸과 한 선으로
  잇는다**(#238 — `HwpBorderChaining`): 한글은 같은 격자선에서 모양·굵기·색이 같은 이웃 칸의 긴
  점선·점선·일점쇄선·이점쇄선·파선·원형 점선 변을 칸 경계에서 다시 시작하지 않고 한 무늬로 그린다.
  그래서 조각(칸 변)은 사슬 전체를 `length`로 받고 제 몫의 요소 자리(`Line.elementRange`)에 드는
  원·대시만 그리며, 원형 점선의 끝 규칙은 **이은 선의 끝**에서 쓴다 — 칸 경계에 걸친 원·대시는 자리를
  맡은 조각 하나가 통째로 그리므로 칸 경계에서 원이 포개지거나 대시가 끊기지 않는다(종전에는 칸마다
  다시 시작해 1mm 22.8pt 칸에서 원 중심이 0.12pt까지 붙었고(당시 간격 2t = 5.67pt), #235는 그 겹침을 줄이려 셀 테두리의 원만
  변 끝 안까지 그렸다 — 이제 그 예외는 없다). 물결·2중 물결은 한글도 칸마다 다시 시작해 다음 칸으로
  넘치므로 잇지 않는다. 사슬 끝의 끝 규칙은 한글 12.30 스윕(칸 1·2·3개 × 가로·세로 × 이웃 변 없음·
  파랑 1mm, 0.12pt씩)에서 이웃 세로 변이 없는 가로 사슬은 정확히 맞고, 이웃 세로 변이 굵으면 한글이
  3–4u, 세로 사슬은 9–10u(짧은 표만 — 쪽 조각 끝은 3u 앞 원도 그렸다) 더 엄격하다 — ±1원 경계의 격차로
  남긴다. 1×1 표도 같다: 한글은 가로 변에서 끝 규칙을 장치 한두 단위 안에서 따르고, 세로
  변은 원이 2–4단위·물결이 두께 절반쯤 먼저 끝난다. **한글 PDF에서 run 길이를 실선으로 재지 말
  것** — 한글은 실선을 진행 폭 + 0.12pt(장치 한 단위의 포함 끝)까지 그어, 실선 길이를 run 길이로
  읽으면 요소가 0.12pt 더 앞이어야 그려지는 것처럼 보인다(#235 이슈 본문의 "자리 + 0.12 < L"이
  그 착시다 — 진행 폭으로 옮기면 물결은 종전 규칙 그대로였다). 대시·여러 줄은 `length`에서
  잘린다(이은 셀 테두리는 사슬 끝에서). 유한하지 않은 입력은 경로가
  없고 패턴 반복이 10만을 넘는 길이·축척은 실선 띠로 떨어진다(`maxPatternRepeats` — 물결은 `length`가 아니라
  긋는 파의 범위(`Line.waveSpans`)로 세고 띠도 그 범위를 합친 곳이라, 긋는 파가 없으면 띠도 없다; #253 PR 리뷰).
  원형 점선은 채운 원이고 첫 원 중심은 run(선) 시작이다(이은 테두리는 사슬의 무늬 원점) — 지름·간격은
  아래 #239 장치 단위 모델. **3D 넷은 한글 macOS가 글자선·테두리 모두
  아무것도 그리지 않는다**(PDF 벡터 0건, PrvImage에도 없음) — 여기서는 실선으로 대체한다
  (사라지는 것보다 낫고 윈도 한글은 그린다). **원형 점선과 대시는 한글처럼 장치 단위(u = 0.12pt, `HwpRenderTuning.LineShape.deviceUnit`)
  정수로 그린다**(원 #239, `HwpLineShapeGeometry+Circles.swift`; 대시 #245 — 바로 아래 항목) — 원 간격을 비례로 두면 원마다 차가 쌓여
  (12pt 1.71pt vs 한글 1.80pt, 1mm 셀 테두리 5.67pt vs 5.76pt) 긴 run·사슬의 원 개수가 한글과 갈렸다.
  갈래는 둘이다. **점 무늬**(한글 문서·MS 워드 호환 문서의 글자선, 단 구분선): 점선 1·1.5의 점을 원으로
  그린다 — 두께 T(HWPUNIT; 글자선은 글자 크기 S(HWPUNIT) × 39/1000을 반올림, 구분선은 표 26 굵기마다의
  무늬 두께 — #245 항목의 표, 원형 점선은 명목 두께를 반올림한 값과 결과가 같다)에서 점 단위 q = T × 22/15 ÷ 12를 반올림(u), 간격 = max(q, 3) + max(1.5q 반올림, 2)(u — q ≥ 3이면
  2.5q 반올림), 원 경로 지름 = q를 짝수로 올림(최소 2u) — 셀 간격이 있는 표의 셀 테두리도 이 갈래다
  (#243, `Line.inSpacedTable` — 아래 셀 간격 문장). **격자**(셀 간격이 없는 표의 셀 테두리,
  `Placement.border`):
  r = T ÷ 12 반올림(최소 1u)이 단위라 간격 2r, 경로 지름 = r을 짝수로 올림. 어느 갈래든 한글은 경로를
  채우고 1u 윤곽을 둘러 그려 **칠 지름 = 경로 + 1u**다(한글 2007 호환 문서의 1.32 = 1.20 + 0.12와 같은
  구성 — 그쪽은 고정 pt라 이 모델 밖). 반올림은 0.5를 올리고 곱·나눗셈을 정수 분수 차례로 둔다 — 22/15를
  이진 소수 상수로 곱하면 T = 315HWPUNIT의 q = 38.5가 38.4999…로 내려가 80.65pt에서 간격이 98u가 아니라
  95u가 된다(두께 0~200만HWPUNIT 중 6,809곳; 한글 실측 80.64→80.65pt 95→98u, 149.87→149.88pt(T = 585)
  178→180u — 이 동점을 한글도 올린다). 근거는 한글 12.30 PDF의 벡터 좌표(`probes/239`): 원형 점선 취소선 1~100pt
  1,010개(1~12pt 0.1pt, 전환점 둘레 0.01~0.02pt 간격 — 점 단위가 바뀌는 크기 7.30→7.31pt·9.35→9.36·
  11.41→11.42·13.71→13.72·15.76→15.77·21.92→21.93·24.23→24.24·47.30→47.32·66.02→66.04·87.04→87.06;
  두께를 HWPUNIT으로 먼저 반올림하지 않는 한 번 반올림한 비례식으로는 이 전환점을 한 비율로 설명할
  수 없다), 밑줄 217개(줄 글자 기본 크기 — 태그 7pt가 한 줄에 있으면 7pt 몫), 상대 크기 50·70·200%·위
  첨자·크기가 섞인 줄(#226 기준 크기 그대로), MS 워드 호환 문서 취소선 5~80pt, 단 구분선·셀 테두리의 표
  26 굵기 16단(0.1~5mm; 셀 4mm = 1134HWPUNIT = 94.5u → 95u라 두께를 곧장 u로 반올림하면 틀린다)이 전부
  식과 같다. 5pt 간격 6u(q = 2 → 5u가 아니다)는 점 몫의 하한 3u다(1~3.20pt 5u, 3.22~5.24pt 6u). 원 중심의
  세로 자리는 선 중심 ±1u라 모델에 넣지 않았다. 거대한 입력(두께 ≥ 1e12pt)은 반올림 전 비율로 셈해 곱이
  넘치지 않고(`deviceRoundingLimit`), 아주 작은 입력도 칠 지름 3u·간격 5u(점 무늬)·2u(격자) 밑으로
  내려가지 않는다. MS 워드 호환 문서의 밑줄은 위 두께 T의 입력이 글자 크기가 아니라 **줄 글자 상자의
  높이**다(#244 — 바로 아래 항목). 칸 간격이 있는 표의 셀 테두리 원은 이제 점 무늬다(#243 — 아래 셀
  간격 문장).
  - **MS 워드 호환 문서의 밑줄 무늬는 줄 글자 상자의 높이 X로 잰다** (#244, 한글 12.30 PDF 실측
    2026-09-30 `probes/244`): 원·대시·여러 줄 띠·물결의 축척(`Scale.characterLine(fontSize:)`)에 글자
    크기 대신 X = `HwpMsWordLineBox.cellHeight` × 1.3(글자 run 상자들의 합 — CJK 글꼴 1.3 × win 상자,
    그 밖 win 상자 + lineGap)를 넣는다. 문단 끝 글자·개체가 쌓이지 않은 줄에서는 한글 줄 캐시의
    `vertsize`가 곧 X이고, 그것을 #239 식에 넣으면
    글꼴 10종(함초롬바탕·Apple SD 산돌고딕 Neo·HY울릉도M·Menlo·Baskerville·Times New Roman·Helvetica·
    Courier New·Georgia·Arial) × 8~100pt 원형 점선 아래·위 밑줄 732표본의 간격·경로 지름이 전부 맞는다
    (함초롬바탕 10pt 1692 → 20u, HY울릉도M 10pt 1301 → 15u, Times New Roman 10pt 1152 → 15u — 이슈의
    "글자 크기의 약 1.7배"는 함초롬바탕 상자 1.69em이었다). **줄 단위**다 — 크기가 섞인 줄은 가장 큰 글자
    run의 상자(10pt 밑줄 + 40pt 무장식 글자 → 40pt 상자 몫, 글꼴이 달라도 그 글꼴의 상자), 글자 모양
    기본 크기로 잰 상자(상대 크기·첨자 run도 기본 크기 몫)이고, **문단 끝 글자·글자처럼 취급 개체는
    줄 상자를 쌓아 키워도 X에 들지 않는다**(40pt 끝 글자·30pt 표와 한 줄인 10pt 밑줄은 10pt 상자 몫 —
    그래서 쌓인 `lineHeight`가 아니라 글자 상자의 `cellHeight`에서 푼다). 대시·여러 줄 띠·물결 진폭도 같은
    X다(글꼴 5종 × 10·20·40·80pt × 선 모양 12종 — 함초롬바탕 40pt 긴 점선 161/96u = [⌊L/2⌋, G], 무늬
    두께 t = round(6766 × 0.039) = 264의 #245 장치 단위 식). 한 가지가 더 다르다 — **여러 줄 띠·물결은 아래·위 밑줄 모두 취소선 자리**(단선 중심에
    가운데)다(`underlineShapePlacement`; 2중선 −3.84~+3.84pt가 실선 밑줄 중심을 가운데로 둔다). 실선·
    대시의 획과 여러 줄·물결도 같은 X의 장치 단위 기하다(#252 — 아래 "글자선의 획과 여러 줄·물결" 항목:
    Menlo 20pt 밑줄 X = 3027 → 획 10u, 2중선 7u 두 줄, 물결 대각선 29u·획 7u·위 평탄 중심 위 25u; 80pt
    글꼴 5종의 물결 위 꼭짓점도 이 식으로 나온다 — 종전 0.05 cell 두께·0.04 × 축척 계단은 근사였다). **MS 워드 호환
    문서의 취소선 무늬**는 한글 문서와 같은 글자 모양 기본 크기다(원형 점선 180표본이 글자 크기 몫;
    기본 20pt·상대 크기 50% run은 20pt 몫 25u — 종전의 첨자 축소 전 run 크기는 상대 크기를 곱해
    13u였다). 위상은 한 글자 모양 안에서 슬롯 상대 크기·글꼴이 달라도 이어진다(`sameLineShapeGroup`).
    **남은 격차**: 우리 상자는 한글 줄 캐시의 글꼴별 반올림(±0.1%, #194)을 재현하지 않아 732표본 중
    10개(함초롬바탕 75·80·85·90pt, Menlo 16pt, Times New Roman 50·83pt)의 점 단위 q가 1u 작고 원 간격이
    2~3u(0.24~0.36pt) 좁다(간격 = q + round(1.5q) — 함초롬바탕 80pt 163/160u, Menlo 16pt 30/28u;
    함초롬바탕 75~90pt는 경로 지름도 2u 작다 — 대시도 같은 상자 몫이라 그 표본은 1u쯤 갈린다). 대시는
    한글처럼 장치 단위 식이다(아래 #245 항목 — Menlo 20pt 밑줄 점선 14/21u·긴 점선 72/44u, 글꼴 5종 ×
    4크기 × 대시 5종 × 아래·위 밑줄·취소선 300표본과 취소선 580표본이 전부 같다). (#248에서 해소) MS 워드
    호환 문서의 첨자 취소선 자리가 한글과 0.4pt 갈렸다(기본 20pt 위·아래 첨자, 무늬 크기는 맞았다 — 선
    자리의 별건, 아래 취소선 항목).
  - **대시 무늬와 테두리 획은 장치 단위 정수다** (#245, `HwpLineShapeGeometry+Dashes.swift`, 한글 12.30
    PDF 실측 2026-10-01 `probes/245`) — 한글은 선·공백 길이를 u의 정수로 먼저 정한 뒤 되풀이해, 비례
    무늬(1mm 점선 주기 86.61u)로는 긴 선에서 한 주기마다 0.4~1.4u씩 밀렸다. **무늬 두께** t(HWPUNIT
    정수)에서 단위 b = t × 22/15 ÷ 12(u)를 두고 점 q = round(b)(최소 1u), 긴 선 L = round(10b)(최소 10u),
    공백 G = 2·round(1.5b)(최소 2u)다. **점 무늬**(한글 문서·MS 워드 호환 문서의 글자선, 셀 간격이 있는
    표의 셀 테두리, 단 구분선 — 원형 점선과 같은 갈래, `usesCellGrid(_:)`): 점선 [q, round(1.5q)](공백
    최소 4u), 긴 점선 [⌊L/2⌋, G], 긴 파선 [L, G], 일점쇄선 [L, G, q, G], 이점쇄선 [L, G, q, G, q, G].
    **격자**(셀 간격이 없는 표의 셀 테두리): 점선 [q, ⌊1.5q⌋], 긴 점선 [⌈L/2⌉, 3q − (L mod 2)], 긴 파선
    [L, 3q], 쇄선은 같은 짜임에 공백 3q. 반올림은 0.5를 올리고 b의 배수를 정수 두께 × (22 × 배수) ÷
    180 한 번의 나눗셈으로 셈해 동점(T 30의 1.5b = 5.5u, T 45의 b = 5.5u — 둘 다 한글 실측)을 정확히
    가른다. 글자선의 t는 원형 점선과 같은 round(기준 크기 HU × 39/1000)이다(밑줄은 줄 글자 기본 크기, MS
    워드 호환 문서 밑줄은 줄 글자 상자의 높이, 취소선은 run 기본 크기 — #226·#244). **테두리·단 구분선의
    t는 표 26 굵기마다 한글이 쓰는 값**이다(`HwpRenderTuning.LineShape.borderPatternHwpUnits` — 28·33·42·
    56·70·84·113·141·169·198·283·424·567·850·1134·1417): 굵기를 HWPUNIT으로 반올림한 값보다 여덟 굵기에서
    1 작고(0.12mm 긴 선 40u가 반올림 두께 34의 41.6u로는 안 나온다), mm·pt·HWPUNIT·장치 단위의 곱과
    내림·반올림·올림 어느 조합으로도 재현되지 않아 실측 표로 둔다(표 밖 두께 — 테두리 정보 없는 표의
    0.5pt 등 — 는 HWPUNIT 반올림). 같은 t로 원형 점선과 획 두께도 셈하는데 두 값은 반올림 두께와 같다.
    **획 두께**: 표 셀 테두리·단 구분선의 실선·대시(3D 넷 대체 포함)는 round(t ÷ 12)u(최소 1u — 16단
    2·3·4·5·6·7·9·12·14·17·24·35·47·71·95·118u, `strokeThickness(for:)`)이고 모서리에서 이웃 변이 나가거나
    물러나는 길이도 이웃 변 굵기를 반올림한 그 획의 절반이다(`HwpBorderSet.reachWidth` — 이웃 모양은 보지 않아
    원형 점선·여러 줄·물결 이웃도 같은 굵기의 획 몫이다; 무늬 이음 `HwpBorderChaining`도 같다; 한글 2mm
    파랑 세로 변 사이 위 변이 23u·24u 나간다). 여러 줄 부속선·물결 파가 모서리에서 멈추는
    자리는 이웃이 다른 모양이면 이웃 획을 장치 단위 행으로 나눈 `framedReach`, 같은 모양이면 부속선 행
    `Stripe.slot`의 `nestedStripeOffset`이다(아래 #253 항목 — `drawnWidth`가 아니다). 히트 띠만 이웃이
    **그리는** 폭(`drawnWidth` — 단선은 반올림한 획, 여러 줄·물결은 그 모양이 칠하는 가로지르는 범위
    전체(#253), 원형 점선은 명목 폭)의 절반만큼 넓어진다. 여러 줄·물결의 띠도 이 획이다(아래 #253 항목).
    근거(전부 요소마다 일치): 표 셀 테두리 대시 5종 × 굵기 16단 × 셀 간격 0·283의 가로·세로 변 317표본,
    단 구분선 68표본, 한글 문서 취소선 대시 5종 × 무늬 두께 4~390 991표본·아래 밑줄 90표본, MS 워드 호환
    문서 취소선 580표본(+ #244의 밑줄·취소선 300표본); 우리 PDF를 한글 PDF와 첫 대시에 맞춰 대면 200pt
    넘게 겹치는 선 1,907개(표 셀 테두리 가로 160·세로 90, 글자선 1,657)가 모두 장치 한 칸 안이다(수정 전
    가로 표 셀 테두리 18/160·한글 문서 취소선 31/980 — 이 전수 대조는 로컬 프로브이고, 저장소의 회귀 핀은
    픽스처 쌍 `dash-patterns`(표 셀 테두리 대시 5종 × 셀 간격 0·283, 단 구분선, 취소선 5종 —
    `FixtureDashPatternTests`)다). 한글 2007
    호환 문서의 고정 무늬(0.48pt = 4u)는 이 식에 b = 4를 넣은 값과 같아 그대로다. **남은 격차**: 한글은
    표 원점을 장치 격자에 맞춰 첫 대시가 0.06~0.08pt 앞에서 시작하고 선 끝은 장치 한 칸을 더 그린다
    (#235의 포함 끝) — 무늬 자리는 같다. (#252에서 해소) 글자선의 획 두께는 한글이 round(t ÷ 12)u로
    그리는데(10pt 3u = 0.36pt) 우리는 0.04em(0.4pt)이었다. (#253에서 해소) 테두리·단 구분선의 물결과 여러
    줄 띠도 한글은 장치 단위로 그리는데(0.4·1·2mm 물결 대각선 9·24·47u = `borderStrokeThickness`, 반주기
    1.20·3.00·5.76pt; 2중선 띠 0.96·2.88·5.76pt) 우리는 명목 두께 비례였다. (#254에서 해소) 우리 배치는 본문보다 넓은 표의
    칸을 좁혀(450pt 표 → 시험 칸 378pt, 셀 간격 283이면 368pt) 그런 표의 선 길이가 한글과 갈렸다.
  - **글자선의 획과 여러 줄·물결은 장치 단위 정수다** (#252, 한글 12.30 PDF 실측 build 6446 재집계 +
    build 6523 2026-10-03 `probes/252`). 한글 문서·MS 워드 호환 문서의 글자선(아래·위 밑줄, 취소선·가운데
    밑줄, 변경 추적 삽입 밑줄·삭제선)은 기준 크기 X(HWPUNIT 정수 — 밑줄은 줄 글자 기본 크기 최댓값,
    MS 워드 호환 밑줄은 줄 글자 상자 높이, 취소선은 run 기본 크기; 무늬와 같다)에서 모두 정수로 푼다.
    반올림은 0.5를 올린다.
    - **실선·대시 획** = max(1, round(t ÷ 12))u, t = round(X × 39/1000)(대시·원형 점선의 무늬 두께와 같은
      t) — `HwpDecorationLineGeometry.strokeThickness(referenceSize:)`가 소유하고 렌더러 실선(`fillLine`이
      `Line.thickness`를 그대로 채운다)과 대시 띠(`solidBand` → `strokeThickness(for:)`가 글자선 두께를
      그대로 넘긴다)가 같은 값을 쓴다. 근거: build 6446 한글 문서 1,275·MS 워드 호환 972표본, build 6523
      한글 문서 실선 아래·위 밑줄·취소선 237표본(t가 12k+5·12k+6으로 갈리는 0.01pt 이웃 쌍 34개씩 —
      k ≥ 1인 33쌍은 1u 갈린다) + 점선·긴 점선 158 + 기준 크기 갈래 32(크기가 섞인 줄·문단 끝 글자·상대 크기·
      첨자) + MS 워드 호환 글꼴 11종 383표본이 전부 같다. `round(크기/3)`u(#176)는 경계 쌍 237표본 중
      138개, t를 HWPUNIT으로 반올림하지 않으면 138개, 짝수 반올림은 189개, 하한 없음은 225개만 맞는다.
    - **2중선·물결·2중 물결** — 띠 P = round(X × 113/1000)HWPUNIT, r = round(P ÷ 12)u, 획 w = round(r ÷
      4)u. 2중선은 w 두 줄이 중심 사이 3w(w = 0인 1.54pt 이하는 1u 한 줄). 물결은 대각선 가로·세로 r,
      반주기 r + 1(대각선 뒤 1u 평탄), 두 평탄 높이 사이 2⌊r/2⌋(홀수 r이면 대각선이 평탄을 1u 넘는다),
      획 max(1, w)(⌊r/2⌋ = 0이면 1u 가로 선), 2중 물결은 같은 물결을 3w 아래에 한 번 더(단일 물결 = 2중
      물결의 위 파 = 2중선의 위 줄 자리).
    - **가는+굵은 선·굵은+가는 선·3중선** — 띠 H = round(X × 198/1000)HWPUNIT, E = round(H ÷ 12)u.
      가는+굵은 선은 가는 선·공백 ⌊E/4⌋(최소 1u)·굵은 선 E − 2⌊E/4⌋(최소 3u, E ≤ 2u면 max(E, 1) 한
      줄), 3중선은 가는 선·공백 max(1, ⌊E/6⌋)·굵은 선 E − 4 × 그 값(E ≤ 5u면 min(E − 2, 2)u — 0이면 공백
      둘이 남은 가는 선 둘, E ≤ 1u인 0.2~0.8pt는 1u 한 줄).
    - **자리**: 띠 가운데 M은 단선과 같은 규칙에 두께 대신 띠(P·H)를 넣은 자리다 — 글자 아래 밑줄은 줄
      상자 바닥 + ⌊띠/2⌋HWPUNIT, 글자 위 밑줄은 줄 상자 상단 − ⌊띠/2⌋, 취소선·가운데 밑줄·MS 워드 호환
      밑줄은 단선 중심. 부속선 띠는 M − ⌊전체/2⌋u에서 시작하고(행 [a, a + w)의 획 중심 a + ⌊w/2⌋), 물결의
      위 평탄은 M − ⌊r/2⌋ − ⌈3w/2⌉u다 (`HwpLineShapeGeometry+DeviceBands.swift`). 한글은 이 행을 **쪽
      절대 600dpi 격자**(D(y) = ⌊(y + 10) / 12⌋, y = 쪽 위에서 HWPUNIT)에서 세어 같은 X라도 줄마다
      베이스라인 기준 자리가 ±1u 흔들린다 — 우리는 M을 연속값으로 두어 그 1u 안에서 갈린다(평균 편향 0).
    - 근거: 6모양 × 아래 밑줄 1~100pt 600표본 + 취소선·위 밑줄 3~99pt 300표본(분석 에이전트 8개가 두
      접근으로 각자 찾고 검증 에이전트 8개가 독립 재구현해 모두 정확 — 자리는 줄 캐시로 복원한 쪽 절대
      베이스라인을 넣었을 때), 1~4pt 0.1pt 간격·계수/반올림 갈림 크기 447표본, 0.2~1pt 0.1pt 간격 취소선
      54표본(HWPX로만 저작되는 크기 — 한글이 그대로 열고 그린다), MS 워드 호환 글꼴 4종 ×
      4크기 × 6모양 × 세 종류 288표본, build 6446 #227 표본 100(가운데 밑줄 포함). 우리 PDF를 한글 PDF와
      대면 한글 문서 900표본의 부속선 두께·물결 모양이 모두 같고 자리가 1u 안이다 (종전 비례 모델 —
      2중선 띠 0.12em, 그 밖 0.2em, 물결 진폭 0.112em·획 0.03em — 은 부속선 두께가 600표본 중 15개,
      물결 모양이 300표본 중 0개만 맞았다). 회귀 핀은 `HwpDecorationLineStrokeTests`·
      `HwpLineShapeGeometryTests+CharacterBands`(한글 값 표)다.
    - **남은 격차**: MS 워드 호환 밑줄의 X는 우리 글꼴 상자(cell × 1.3)라 한글 줄 캐시의 반올림(±0.1%,
      #194)과 갈리는 7표본(810 중 — 함초롬 90pt·Times New Roman/Arial 36pt·Courier New 80pt)이 획 1u
      다르고, 그 문서의 여러 줄·물결 자리는 단선 자리 모델(#187·#248)의 오차를 그대로 물려받는다(첨자
      없는 288표본에서 최대 2.8u ≈ 0.33pt — 단선 자체의 오차는 글꼴·크기에 따라 그보다 크다). 물결 마지막 대각선 뒤의 평탄(한글은 따로 긋는 요소라 시작이 run 끝 앞이면 그리기도 한다)은
      좇지 않는다 (테두리·단 구분선은 좇는다 — 아래 #253 항목).
  - **테두리·단 구분선의 여러 줄·물결도 장치 단위 정수다** (#253, 한글 12.30 build 6523 PDF 2026-10-04
    `probes/253`). 위 글자선 항목의 규칙(2중선·물결 r, 굵은 선이 섞인 여러 줄 E)에 r = E = **B** — 같은 굵기
    실선의 획 round(t ÷ 12)u(`borderStrokeUnits(_:)`, 표 26 16단 2·3·4·5·6·7·9·12·14·17·24·35·47·71·95·118)를
    넣고 띠 가운데를 선 중심(셀 모서리·단 사이 간격 가운데)에 둔다 (`borderBand(for:)`). 그래서 2중선 획은
    w = round(B ÷ 4)다 — round(t ÷ 48)(이슈의 후보)은 0.25mm(t 70, B 6)에서 1u라 한글 2u와 갈린다. 0.12~0.2mm
    가는+굵은은 1/1/3u(띠 5u — B 3·4u인 0.12·0.15mm에서는 띠가 B보다 넓다)이고, 0.1mm 가는+굵은은 2u 한
    줄이다.
    - **맞물린 모서리**(같은 모양·굵기 이웃)의 여러 줄 끝은 #246 `nestedStripeOffset`이되 두 가지를 바꿨다.
      ① 끝 자리는 획이 아니라 **정수 행** `Stripe.slot`([a, a + w) — 획 중심은 a + ⌊w/2⌋라 홀수 폭이면 반
      칸 위로 치우친다; 2mm 3중선 바깥 행 [−23, −16)u의 이웃 변은 획의 −23.5가 아니라 −23에서 시작).
      ② 부속선의 쪽은 자리가 아니라 **차례**로 가른다(셋의 가운데가 중심을 걸친 것, 그 밖은 첫째 −쪽·끝 +쪽)
      — 띠가 −⌊전체/2⌋에서 시작해 2mm 가는+굵은의 굵은 선 [−1, 24)u가 중심을 1u 넘기 때문이다(자리로
      가르면 그 선이 "걸친 선"이 되어 1×1 표 위 변의 끝 모서리에서 한글처럼 −12u에서 멈추지 않고 24u까지
      나간다). 부속선이 하나면(0.1mm
      가는+굵은) 모서리에서 모서리까지다.
    - **물결은 파마다 2중선의 부속선처럼 물린다**: 첫 파는 2중선의 위·왼 줄 행 [−2w, −w), 둘째 파는 아래·
      오른 줄 행 [w, 2w)로 보고 맞물린 시작 모서리에서 `nestedStripeOffset`의 시작 자리로 옮긴다(수직
      격자선이 그 파 쪽에 그려져 있으면 +w, 아니면 −2w — 1×1 표의 위·왼 변 −2w/+w, 아래·오른 변 +w/−2w,
      다칸 표의 안쪽 격자선 +w/+w). #246의 "굵기 획의 1/4 뒤·절반 앞"은 B가 4의 배수인
      0.15·0.5·1mm(B 4·12·24u)에서만 w·2w와 같았던 근사다.
      끝은 칸 변 끝을 같은 몫만큼 옮긴 자리(끝 모서리 맥락은 보지 않는다)이고, 끝 이웃이 다른 모양이면
      거기에 `framedReach`를 더한다. **시작 이웃이 다른 모양이면 옮기지 않는다** — 두 파가 함께
      `framedReach` 자리에서 시작하고 끝도 그 몫이 없다(`so253-mixed`: 시작 실선 2mm·끝 같은 물결이면 끝이
      칸 끝 그대로; #246 코드는 끝을 시작 모서리 맥락의 몫만큼 옮겨 1mm에서 12u(1.44pt) 어긋났다). 단 구분선은
      두 파가 함께 구분선 시작에서 시작한다. 파마다의 범위는 `HwpLineShapeGeometry.Line.waveSpans`가 싣고
      (`HwpBorderSet.Edge.waveRanges` — 경로·두 축 범위·반복 상한의 실선 띠 모두 긋는 파만 센다), 표 셀 테두리·단 구분선의 물결은 **마지막 대각선 뒤 평탄도** 시작이
      범위 끝 앞이면 긋는다(`drawsTrailingFlat` — 한글은 평탄을 따로 긋는 요소다; 셀 간격 표 0.1mm 세로 변
      666u에서 대각선 222개 뒤 평탄 222개).
    - **다른 모양 이웃 쪽 끝**(`framedReach`)은 이웃 획 B_O를 모서리에 놓인 장치 단위 행 [−⌊B_O/2⌋, ⌈B_O/2⌉)로
      본다: 가로 변이 덮으면 시작 ⌊B_O/2⌋ 앞·끝 ⌈B_O/2⌉ − 1 뒤(한글은 끝을 행의 마지막 칸에서 멈춘다 — 2mm
      실선 이웃 23·23u, 0.5mm 6·5u, 선 없음 0.1mm 1·0u), 물러나면 시작 ⌈B_O/2⌉ 뒤·끝 ⌊B_O/2⌋ 앞(24·23u, 6·6u,
      1·1u). 여러 줄 부속선과 물결 파 모두 같다(`so253-ends` 300표본 — 1mm 물결 × 이웃 5종 + 1mm 2중 물결 × 실선
      2mm 이웃, 가로·세로 × 칸 길이 1u씩 25단계(반주기 하나); `so246-multi` 여러 줄 변). 종전 ±B_O/2(23.5u)는
      0.5u, 짝수 B_O의 가로 끝은 1u 갈렸다. 가로 변이 수직 격자선이 지나가는 모서리에서 물러날 때도 세로 변과
      같다 — `so246-junction` #24·#26의 1mm 2중선이 실선 2mm(47u) 세로 격자선 사이에서 시작 24u 뒤·끝 23u
      앞이다.
    - 근거: `so253-tables` 1×1 표 6모양 × 16단 × 셀 간격 0·283의 네 변 768개와 `so253-divider` 단 구분선
      96개의 선분이 이 모델과 다중집합으로 같고(구분선은 길이만 맞춰), `so253-grid` 1×2·2×1·2×2·3×3 표
      104개(물결·2중 물결 0.4·0.5·1.5·2·5mm, 여러 줄 0.12·0.5·1.5·5mm)가 쪽마다 같다. `so253-ends`·
      `so253-mixed`(한쪽만 맞물린 1·2mm 물결·2중 물결 264표본 — 1mm는 1u씩, 2mm는 6u씩)는 요소가 느는
      자리가 모두 이 끝 규칙이다.
      우리 PDF를 한글 PDF와 변 로컬 좌표로 대면 1×1 표의 물결은 0.001u, 여러 줄은 칸 길이의 분수 차(한글은
      칸 경계를 장치 격자 D(h) = ⌊(h + 10) ÷ 12⌋로 반올림하고 우리는 HWPUNIT 그대로 — 200pt 칸이 1667u 대
      1666.67u)인 0.67u 안이고, 그 차가 문턱에 걸린 표본만 끝 요소 하나가 갈린다(1×1 768변 중 셀 간격 283
      표본의 물결 14변, 칸 길이를 바꾼 564변(1mm 1u씩, `so253-mixed` 2mm 6u씩) 중 37변 — 모두 우리 쪽 요소가 많고 파마다
      많아야 하나다). `so246-multi`·`multi283`은 여러 줄·물결 시험 변 324개가 모두 같다(수정 전 0개).
      단 구분선 길이는 우리 단 균형·쪽 나눔이 한글과 갈리는 표본이 있어(조판의 별건) 길이 밖만 대조했다.
      저장소의 회귀 핀은 `HwpBorderBandsTests`(한글 값 표 — 부속선 64·물결 16·1×1 표 42 × 네 변·끝 규칙
      52·한쪽 맞물림 55, 1×1 표는 한글 칸 1667u × 667u 그대로라 요소마다 정확)와 `FixtureTableBorderCornerTests`
      (`table-border-corners` 쌍 — 가로지르는 자리 장치 한 칸 안, 초록 물결 변의 대각선 수·마지막 끝)다.
  - 조판은 실선이 아닐 때만 `hwp.underlineShape`·`hwp.strikethroughShape`(`HwpBorderType.
    rawValue`, 글자 모양 4비트 값 + 1 = `HwpBorderType(characterLineShape:)`)를 싣고, 취소선과
    합류한 '글자 가운데' 밑줄은 밑줄 모양을 따른다(한글은 취소선만 켠 글자 모양을 밑줄 종류
    2 + 밑줄 모양 자리에 취소선 모양 복사로 저장한다, #177). 변경 추적 표시선은 늘 실선 —
    삽입 밑줄은 렌더러가 `.line`으로 못박고, 삭제선은 `applyTrackChangeMark(17)`이 글자 모양의
    `strikethroughShape`를 지운다(PR 리뷰: 물결 취소선 글자를 지우면 삭제 표시도 물결이었다).
  - **테두리는 셀 모서리에 중심**(양쪽으로 t/2, 종전 셀 안쪽 띠가 아니다)이고 공유 모서리는
    양쪽 셀이 각자 그린다(한글도 그렇다 — 실선 아래 변 + 긴 점선 위 변이 한 모서리에 둘 다
    남는다). 모서리 끝 자리는 **선 모양의 두 갈래**와 모서리의 이웃으로 정한다(#246 — 한글 12.30 PDF
    실측 `probes/246`의 `so246-*` 8문서 — 1×1 표 534표본(그리는 차례 98 포함)·다칸 표 66표본·물결 끝
    스윕 260표본; 우리 PDF를 한글 PDF와 대면 1×1 시험 변 436개와 #243의 같은 표본 172개(HWP·HWPX
    저장본)의 시작·끝(물결은 첫 대각선)이 모두 0.2pt 안, 다칸 표의 선 요소도 모두 0.2pt 안, 겹친 다른 색
    선의 위아래 305쌍이 모두 같고, 물결 스윕의 첫 대각선 1,872개가 모두 0.2pt 안이다 — 수정 전 main은
    1×1 시험 변 158/436·물결 520/1,872; 저장소 회귀 핀은 픽스처 쌍 `table-border-corners`).
    **선 없음(NONE)도 저장된 굵기**로 센다 — `HwpTableLayout.borders(from:)`가 굵기를 싣고
    `HwpBorderSet`이 모양으로 그리지 않을 뿐이다(선 없음 0.1·0.5·2·5mm 이웃 옆 실선 위 변이 0.12·
    0.68·2.72·7.04pt 나간다; 기본 굵기 0.1mm라 선 없는 세로 변 옆 가로 변은 늘 0.12pt 나간다). 나가고
    물러나는 길이는 이웃 굵기의 장치 단위 반올림 획의 절반이다(`HwpBorderSet.reachWidth`, #245).
    - **단선**(실선·대시·원형 점선 — 3D 넷은 실선 대체): 셀 간격이 없는 표에서 격자선을 따라 잇는다
      (`HwpBorderChaining` — #238의 대시·원에 더해 **실선도**, `so246-solidchain`: 같은 원점·끝·끊김
      규칙이고 안쪽 모서리의 2중선·물결·선 없음과 무관하게 한 선이다). 격자선(가로 변은 같은 y,
      세로 변은 같은 x)마다 **선 모양마다 "지금 사슬" 하나**를 두고, 조각을 선 방향 시작 순으로 —
      같은 시작이면 **위(왼) 칸의 아래(오른) 변 먼저** — 본다. 조각이 지금 사슬과 모양·굵기·색이 같고
      맞닿거나 겹치면(병합 칸·같은 구간 두 쪽) 사슬에 들고, 아니면 새 사슬이 지금 사슬이 된다. 그래서
      같은 모양의 다른 색·굵기 조각은 **다른 쪽에 있어도** 사슬을 끊고(위 [초록 ×3]·아래 [초록, 파랑,
      초록] → 셋째 칸 초록 다시 시작, 거울은 둘째 칸에서 다시 시작 — 실선도 `so246-solidchain` #4에서
      같다), 모양이 다른 조각과 없는 쪽은 끊지 않는다(다른 쪽 조각이 잇는다). 사슬의 원점은 **첫 조각의
      모서리 자리**(`singleLineReach`)이고 뒤에 든 조각의 자리는 원점을 바꾸지 않는다. 끝은 반대로
      든 조각의 끝 자리 가운데 **가장 먼 것**이다(리뷰가 한글로 잰 `probes/238/review`·`so246-solidchain`
      #0·#1). 모서리 자리: 이웃 변(같은 칸)이 **여러 줄·물결이면 가로·세로 모두 이웃 반폭만큼
      물러나고**(`so246-single` 56표본 — 이웃 모양·굵기·색과 무관; 그 모서리는 양쪽이 다 물러나 비어
      있을 수 있다 — 한글도 그렇다), 그 밖이면 가로 변은 이웃 반폭만큼 나가고 세로 변은 모서리에서다.
      대시·원형 점선 사슬은 조각마다 제 몫의 요소만 그리고(`HwpTableCellFrame.borderContext`의 자리,
      칸 모서리 기준이라 옮겨도 같다), 실선은 자리 0의 요소 하나라 **자리 0을 담은 조각이 사슬 전체를 한
      번에 긋는다**(보통 첫 조각 — 첫 칸이 제 물러남보다 좁으면 뒤 조각;
      `HwpLineShapeGeometry.Line.elementRange` — 나머지 조각은 칠하지 않고 띠만 낸다; 같은 시작의 두
      쪽은 둘 다 긋는다). 쪽 조각(`segmentFrame`)마다 새로 셈하므로 세로 사슬은 쪽 조각 위 모서리에서
      다시 시작하고(한글도 그렇다), 반복 제목 행 사본은 그 아래 본문 행과 잇는다(한글도 그렇다).
      격자선·맞닿음 허용 오차는 1e-6pt다(병합 칸 모서리의 합 순서 잡음 ≈ 1e-12만 흡수하고 1 HWPUNIT 칸
      간격은 가른다). **셀 간격(표 76 `cellSpacing`)이 있는 표는 칸마다 네 변의 상자**다(#243,
      `HwpBorderSet.cellSpacing` — `HwpTableLayout.borders(from:cellSpacing:)`가 싣는다; 칸 간격을 실은
      칸은 맞닿은 배치로 옮겨 와도 사슬 조각을 내지 않는다; 한글 12.30 PDF 실측 `probes/243`: 선 모양
      17종 × 0.4·1·2mm × 셀 간격 0·1·283HWPUNIT, 이웃 변 12종 × 가로·세로 × 셀 간격 0·1·283, 원형 점선
      굵기 16단 × 셀 간격 283·1, 끝 규칙 스윕 1u씩 264표본, `table-cell-spacing` 픽스처 쌍). 원형 점선의
      원은 단 구분선의 점 무늬다(`Line.inSpacedTable`). 모서리는 **모서리마다** 만나는 두 변으로
      정한다(`HwpBorderSet.singleLineReach`): 모양·굵기가 같으면(색은 보지 않는다) 맞물린 모서리라
      실선·대시는 가로·세로 변 모두 굵기의 절반만큼 나가고 원형 점선은 두 변 모두 모서리에서 시작·
      끝난다. 다르면(여러 줄·물결·다른 굵기의 원형 점선·선 없음 이웃 포함 — `so246-single` s283) 가로
      변이 이웃 반폭만큼 나가 모서리를 덮고 세로 변은 그만큼 **물러난다**. 끝 규칙은 그대로 중심 < 선
      끝이다 — 가로 변은 스윕 264표본에서 격자 한 단위 안에서 맞고, **남은 격차**는 한 원 경계다:
      중심이 변 끝과 정확히 같은 가로 변 원을 한글은 그리고(굵기 16단 표본 4개 — 우리는 #235의 엄격
      규칙), 세로 변은 끝 1~2u 앞 원을 한글이 그리지 않는다(#238의 세로 사슬과 같은 부류). 대시 무늬는
      셀 간격 0과 있음의 식이 다르다(1mm 점선 주기 87u vs 88u, #245 항목). 획 두께와 굵은 이웃의 반폭
      연장·물림은 장치 단위로 반올림한 획이다(2mm 5.67 → 5.64pt, 반폭 2.82 — 한글은 연장 47u를
      23u·24u로 격자에 맞춰 가르고 우리는 양쪽 23.5u라 양 끝이 0.06pt씩 갈린다).
    - **여러 줄·물결**(2중선 셋·3중선·물결·2중 물결)은 셀 간격과 무관하다(`so246-multi283` = `multi`,
      84표본). 같은 칸의 이웃 변과 **모양·굵기가 같으면**(색 무관 — 초록·파랑 2중선이 맞물린다) 맞물린
      모서리다: 여러 줄은 **부속선마다** 끝 자리를 정한다(`HwpBorderSet.nestedStripeOffset`) — 선 중심을
      걸친 부속선(3중선 가운데)은 이웃 가운데 부속선의 먼 가장자리까지 가고(교차점에서도 엇갈려
      지난다), 한쪽 부속선은 모서리의 수직 격자선이 **그 쪽에** 그린 변을 가지면 이웃 부속선 가운데
      다가오는 쪽에서 가장 가까운 것의 먼 가장자리에서 멈추고, 아니면 이웃 띠의 먼 가장자리까지
      나간다. 1×1 모서리에서는 종전 겹상자와 같고(비대칭 2중선의 끝 모서리만 달라진다 — 안쪽 부속선
      끝이 가는+굵은은 굵은 선 199.36, 굵은+가는은 가는 선 200.08), 2×2·3×3 같은 모양 격자의 T·+
      교차점에서는 칸마다 닫힌 모서리가 생겨 **╬·╦·╠** 꼴이 된다(`so246-junction` #0·#1·#2·#30·#32 —
      종전은 바깥 부속선이 교차점을 #처럼 가로질렀다). 물결은
      **파마다 선 전체를 옮긴다**(길이는 칸 변 그대로, `HwpBorderSet.Edge.waveRanges`): 시작 모서리의 수직
      격자선이 그 파 쪽에 그린 변을 가지면 +w 뒤로, 아니면 −2w 앞으로 — 끝 모서리의 맥락은 보지 않는다
      (`so246-wave` 1×1·1×2·2×1·2×2 표의 칸 폭·높이를 1u씩 늘린 물결 156표본에서 대각선이 느는 자리가 모두
      끝 모서리 + 이 길이; 종전은 끝도 절반 앞으로 나가 대각선이 하나 더 그려졌다. #246은 이 몫을 굵기 획의
      1/4·1/2로 적었는데 B가 4의 배수인 0.15·0.5·1mm(B 4·12·24u)에서만 같은 값이었다 — 파마다의 규칙과
      시작 이웃이 다른 모양일 때는 위 #253
      항목). **모양·굵기가 다르면** 겹상자 없이 부속선 모두 같은 자리이고
      (`framedReach`), 표 격자의 맥락(`HwpBorderCornerContext` — `HwpBorderGrid`가 그린 변만으로
      셈해 여러 줄·물결 변이 있는 칸에 싣는다; 격자선마다 구간 색인 `Coverage`를 이분 탐색해 표 하나가
      O(n log n)이다 — 격자선의 조각을 훑으면 2중선 테두리의 긴 표에서 칸 수 × 행 수가 된다, #246
      리뷰)으로 갈린다: **가로 변**은 같은 격자선이 모서리 너머로 같은 모양·굵기 변으로 이어지면
      모서리에서(색 무관 — `junction` #12 vs #8~#11·#13), 아니면 세로
      격자선이 모서리 위아래로 그려져 지나가면 이웃 반폭만큼 물러나고(`cells` #3, `junction` #24·#26), 아니면
      나간다(1×1 모서리 — 선 없음 이웃도 그 굵기만큼, `junction` #7). **세로 변**은 가로 격자선이 좌우로
      지나가면 물러나고(`cells` #4 x=80, `junction` #22·#28·#31), 아니면 같은 격자선이 같은 모양·굵기로
      이어지면 모서리에서(`junction` #18), 아니면 물러난다. 지나감은 선 없음을 세지 않는다(`junction` #7:
      바깥 세로 변이 선 없음이면 머리 행 2중선이 0.12pt 나간다). 나가고 물러나는 길이는 이웃 획을 장치
      단위 행으로 본 정수다(위 #253 항목). (#253에서 해소) 여러 줄·물결의 띠와 반주기는 명목 두께 비례라
      1mm 물결 반주기가 2.955pt(한글 3.00pt)였고, 2중 물결의 둘째 파는 아래·오른 변에서 한글과 반대로
      옮겨 1mm 기준 4.3pt 달랐다.
    - **그리는 차례**(`HwpBorderPaintOrder` — 표가 칸에 싣고 `HwpTableCommandBuffer`가 표 단위로 다시
      늘어놓는다): 셀 간격이 있는 표는 칸마다 왼·오른·위·아래(`so246-order` s283 49/49, `so243-grid`).
      셀 간격이 없는 표는 ① 여러 줄·물결 변을 칸 차례로(칸마다 왼·오른·위·아래) ② 단선 세로 무리(한
      격자선의 같은 모양 사슬들)를 모양(표 25 값) 차례·x 차례로 ③ 단선 가로 무리를 모양·y 차례로 —
      무리 안은 사슬을 만든 차례 — 그린 뒤 ④ **바깥 테두리를 덧긋는다**: 세로에서 마지막으로 그린 무리,
      처음 그린 무리(사슬 거꾸로), 가로에서 마지막 무리, 처음 무리(사슬 거꾸로) — 보통 표에서 그 넷이
      바깥 오른·왼·아래·위 테두리라 바깥 테두리가 안쪽 선 위에 온다(한글 PDF는 실제로 두 번 긋는다;
      같은 경로라 마지막 차례 하나로 같은 결과다). 여러 줄 변은 ④에 들지 않는다(`junction` #1·#5). 실측은
      `so246-order` s0 49/49, `cells` #0~#4, `solidchain` #12~#15(모양 섞인 2×2), `junction` 전부.
    히트 띠(`EdgeGeometry.band` =
    `bands(around:context:)`, 경로 없이 만든다)는 점선·물결의 빈 자리·겹상자 연장·물결 넘침까지
    든다 (원형 점선은 첫·끝 원의 반지름만큼, `alongExtent` — 이은 변은 제 몫이 이웃 칸으로 넘친
    대시·원까지 담고, 제 몫의 요소가 없는 이은 변도 칠하지는 않지만 제 모서리 구간의 띠는 낸다 —
    그래서 `bands`는 칠하는 변의 띠(`edges`)를 포함하며 그보다 많을 수 있다; 페인터·히트·
    `paintedBounds`가 같은 `context`를 받아야 `자격 ⊇ 칠`이 선다). 페인트는 변마다 `.drawPath`
    하나 — 조각이 많은 모양도 명령 하나다 — 그리고 **표 단위로 채움 → 테두리 → 내용**으로
    묶어 낸다(`HwpTableCommandBuffer`, `tableCommands`·`footnoteCommands`): 셀 순서대로 섞어
    내면 나중 셀의 채움이 앞 셀 테두리의 바깥 절반을 덮는다. 히트(`tableHit`)도 같은 두
    단계다 — **모든 셀의 내용을 셀 역순으로** 본 뒤에야 어느 셀의 채움 ∪ 칸막이든 가림으로
    치는데, 셀마다 내용 → 칠을 섞어 보면 앞 셀에서 뒤 셀 자리로 넘친 개체(R44 #2)가 뒤 셀
    채움 위에 그려졌는데 히트는 뒤 셀 채움에서 멈춘다(PR 리뷰). 중첩 표는 자기 덩어리로
    부모 셀 내용의 제 자리(walker `onNestedTable`~`onNestedTableEnd`)에 들어 각주의 글 뒤로
    표(R47 #1)도 그대로 텍스트 뒤에 남는다. 히트 자격 영역(`HwpHitCoverage.paintedRects`,
    텍스트 포함 갈래)은 셀 rect에 `paintedBounds(around:context:)`(테두리 바깥 절반)을 더해 R54
    `자격 ⊇ 칠`을 지키고, 프레임 밖 그 띠(중첩 표 칸막이 포함, `HwpTableFrame.paints`)의
    탭은 표 블록이 claim한다(`HwpHitTester.hit`; 글상자 블록 자신의 테두리 바깥 절반은 아직
    안 한다 — #191 밖의 기존 격차); 그 탭의 (행, 열)은 이은 실선의 사슬 자리를 뺀 **제 변** 띠로
    먼저 고른다(`paintsWithOwnEdges` — 사슬 전체를 그은 조각의 띠로 고르면 바깥 테두리 위 탭이 사슬
    첫 칸으로 간다, #246 리뷰); 배치 하한 `paintedObjectBounds`는 종전대로 셀 rect다
    (한글이 표 아래 각주 자리를 선 바깥 절반까지 재는지 미실측 — 그림·글상자 획 절반은 세고
    셀 테두리 절반은 안 세는 비대칭이 남는다).
  - 단 구분선은 밴드가 닫힐 때(`closeColumnBand`·`cacheCurrentPage`, `dividersEmitted`로 한
    번) 단 사이 간격 중앙(단 프레임을 x 순으로 짝지어 오른쪽부터 채우는 단도 같다)에
    `.shape`(`.pageChrome`) 블록으로 낸다. 세로 범위는 밴드 첫 줄 위에서 가장 긴 단의 마지막
    줄 **글상자 아래**까지 — 밴드 바닥에 **본문 텍스트 블록**이 닿았으면(자리 차지·글 앞뒤
    개체·쪽 장식은 안 센다; 닿았는지는 블록 아래와 그 줄 상자 아래 중 낮은 쪽으로 잰다 — 고정 줄
    간격이 상자보다 작아 상자가 블록 아래로 나가면 다른 단의 표가 그 사이에서 끝나도 닿은 것이다,
    #222 PR 리뷰) 본문 텍스트 블록마다 (블록 아래 − 그 블록 마지막 줄의 줄 간격) 중 가장 낮은
    자리, 표면 사용량 그대로 — 이고 둘째 단이 비어도 그린다. 줄 간격은
    **블록마다** 낸다(`columnDividerBlocks(trailingSpacing:)`): 흐름 배치가 기록한 마지막 줄 상자
    아래 몫(`trailingSpacesBelowLineBox`, #222 — 줄 간격 여분 + 문단 아래 간격)이 있으면 그 값
    (한글 12.30 실측 `probes/222` DA: 단 끝 문단의 아래 간격 20pt는 구분선에 들지 않고 구분선은 그
    줄 상자 바닥에서 끝난다 — 쪽 끝 적합이 줄 상자까지라 그 간격이 본문 아래로 넘친 단에서도 같다),
    블록 문자열에 `hwp.cachedTrailingLineSpacing`이 있으면 그 값, 없으면 블록 문자열을 그 블록이 그려지는 폭으로
    조판한 **마지막 줄**의 전진량 − 줄 상자(`measuredTrailingSpacing(of:lineWidth:)` — 렌더와 같은
    줄바꿈·`LineMetrics`라 그 줄의 크기가 섞인 글자·개체 마커·문단 끝 글자(#206)·MS 워드 호환 글꼴
    상자(#194)가 모두 든다; 종전의 마지막 글자 근사는 #217 PR 리뷰에서 걷어냈다)다. 그 표식은 **배치가 실제로 캐시 높이를
    골랐을 때만** 붙는다 — `placeFlowParagraph`가 `height(for:fallback:)`의 선택
    (`cacheHeightUsed`: 유효한 캐시이고 페이지를 넘는 1줄 폴백이 아님)을 `cachedTrailingSpacing`
    값으로 `appendBlock`·`HwpFragmentPlacement`에 넘기고, `appendBlock`은 문단을 끝내는
    (`continuedParagraphFragment` 없음) 블록에만 단다(`markedWithCachedTrailingSpacing`); 단별
    캐시 run 조각은 `placeCachedColumnRuns`가 그 run 마지막 줄 값을 먼저 단다(정상 다단 캐시는
    단 경계마다 `lineLocation`이 0으로 돌아가 문단 단조 증가 검사에 걸린다). 수치 일치
    (`heightIsMeasured`, #166)로 가르면 안 된다 — 캐시 총높이와 CT 총높이가 우연히 같아도 마지막
    줄 간격은 다르다(PR 리뷰). 출처 문단 캐시를 구분선에서 다시 조회하면 안 되는 이유(PR
    리뷰): 캐시가 유효해도 페이지를 넘는 1줄 문단은 CT 측정 높이로 폴백하므로 그 블록에서
    캐시 간격을 빼면 구분선이 짧아지고, 이어지는 조각은 문단 마지막 줄을 담지 않는다. 단 균형
    재배치(`rebalancedFragment`)가 블록을 다시 자르면 앞 조각(그 값은 원래 블록 마지막 줄의
    것)과 폭이 다른 단으로 옮겨 CT로 다시 잰 조각(높이가 더는 캐시가 아니다)은 물려받은
    표식을 벗기고(`strippingCachedTrailingLineSpacing`), 흐름 분할의 나머지도 목적 단 폭으로
    다시 쟀으면(`HwpFragmentRemainder.remeasureCount > 0`) 최초 placement의 캐시 간격을 조각에
    싣지 않는다(`cachedTrailingSpacing(from:)`, PR 리뷰). 저장
    상태(`bandTrailingLineSpacing`)
    를 안 쓰는 이유: 쪽에 걸친 문단은 배치 도중 쪽이 닫혀 문단 뒤 기록값이 아직 없고 다른 단
    뒤 문단 값이 샐 수 있다(PR 리뷰). 문단 아래 간격이 있는 마지막 문단은 실측했다 — 쪽 끝 단
    (`so222d` DA)과 쪽 중간에서 균형 배분된 밴드(`so222r`) 모두 아래 간격과 무관하게 줄 상자
    바닥에서 끝난다(#222). 미실측: 캐시 없는 문단의 마지막 줄에 더 큰 글자(줄 경계를 모른다),
    캐시 없는 문서의 밴드 사이 간격(0으로 둔다 — 한글은 줄 간격만큼).
  - PrvImage fidelity는 이 변화를 **거꾸로** 본다 — 한글 화면 렌더는 0.12mm 선을 최소 1px로
    굵히므로 0.085pt 부속선(2중선)·모서리 중심 띠는 724px 축소본에서 옅어져 `line-shapes`
    MAE가 0.0055 → 0.0061로 오른다(임계 0.007; #239에서 원형 점선이 한글 크기·간격이 되며 0.0059). 선 모양 판정은 `FixtureLineShapeRenderTests`
    (4px/pt 픽셀 핀)·`HwpLineShapeGeometryTests`·`HwpBorderSetEdgeTests`·`HwpColumnDividerTests`,
    테두리 이어 그리기는 `HwpBorderChainingTests`(규칙)·`HwpLineShapeGeometryTests+ElementRange`
    (조각을 합치면 선 전체)·`FixtureTableBorderChainTests`(`table-border-chains` 쌍, 한글 PDF의
    사슬 시작 자리), 모서리 끝 자리와 그리는 차례는 `HwpBorderCornerTests`(규칙)·
    `FixtureTableBorderCornerTests`(`table-border-corners` 쌍 — 한글 PDF의 선 요소 시작·끝, 겹친 다른 색
    선의 위아래, 물결 첫 대각선).
- **변경 추적 표시선은 일반 선과 같은 기하다** (#187 실측: 한글 문서 13개 글꼴·MS 워드
  호환 문서 32개 글꼴 전부 삽입 밑줄 = 글자 아래 밑줄, 삭제선 = 취소선 — 같은 줄에서
  장치 좌표까지 같다, `track-changes-native` 픽스처). 종전(#176)의 전용 상수(삭제선
  +0.29em·삽입 밑줄 −0.26em·두께 0.064em)는 `track-changes` 픽스처가 MS 워드 호환
  문서라서 나온 함초롬돋움의 호환 문서 값이었고 지웠다. 삽입 표식은 색만
  `hwp.trackInsertUnderline`으로 나르고 삭제 표식은 취소선 키 그대로다.
- **MS 워드 호환 문서(호환 문서 대상 프로그램 2, `HwpCompatibleDocumentTarget.msWord`)
  에서는 밑줄·취소선이 글꼴 지표에서 나온다** (#187, 2026-09-15 한글 12.30 실측: 글꼴
  32종 + OS/2 비트를 바꾼 합성 글꼴 7종 × 10·40·80pt, 혼합 줄 12조합, `compat-decorations`
  쌍). `HwpIndex.compatibleDocumentTarget`을 조판이 모든 run에
  `hwp.compatibleDocumentTarget`으로 싣고 렌더러가 `msWord`와 `hwp200X`를 가른다 —
  훈민정음(4)만 한글 문서 기하다 (실측 일치). **한글 2007 호환(1)은 두께가 크기와 무관한
  고정 0.36pt이고 밑줄은 한글 문서와 같은 가장자리(아래 0.15em·위 0.85em — 크기가 섞인 줄에서는
  줄 상자 바닥·상단, #226)에 그 얇은 선을 얹는다** (#210, 2026-09-22 한글 12.30 실측: 9개 글꼴 × 5~100pt 22개 크기에서 두께가 전부
  0.36pt, 중심은 40pt에서 −6.12·+34.20·+14.04pt, `hwp2007-decorations` 쌍) — 취소선 중심은
  한글 문서와 같고 기준 크기는 글자 모양 기본 크기다. 실선이 아닌 선 모양의 무늬도 크기와
  무관한 고정 pt다 (#227 — 위 선 모양 항목의 셋째 축척). 레이아웃 호환성 플래그(표 56)는 관여하지
  않는다 (35개 전부/없음·개별 `useInnerUnderline`·`useLowercaseStrikeout` 모두 같은 값).
  - **글꼴 줄 상자**(`HwpMsWordLineBox`, em): OS/2 `ulUnicodeRange2`에 CJK 블록 비트
    (48–59·61 — CJK 기호부터 CJK 통합 한자까지와 CJK 획/CJK 호환 한자; 60 사용자 영역·
    62 알파벳 표현형·63 아랍 표현형 A는 아님)가 있는 글꼴은 줄 상자 1.3 × (winAscent +
    winDescent)·베이스라인 winAscent + 0.15 × 그 상자, 없는 글꼴은 winAscent + winDescent
    + hhea lineGap·베이스라인 winAscent + lineGap. **비트이지 글리프가 아니다** — Menlo·
    Baskerville은 CJK 글리프 없이 비트 57(비평면 0)만으로 CJK 갈래, Courier New·Times
    New Roman·Arial은 비트 62·63만 있어 그 밖(같은 Courier New에 57을 켠 사본은 CJK
    갈래로, Menlo에서 57·63을 끈 사본은 그 밖으로 옮겨 갔고, Georgia 사본에 48·49·50·
    51·53·56·58·59·61을 하나씩 켠 것은 전부 CJK, 60·62·63은 그 밖 — 합성 글꼴 15종).
    OS/2가 없으면(AppleMyungjo) hhea가 win 자리이고 그 밖 갈래.
    장식선 기준 상자는 줄 상자에서 되푼다: cell = 줄 상자 / 1.3, ascent = 베이스라인 −
    0.15 cell, descent = cell − ascent (CJK 갈래는 win 지표 그대로, Helvetica는 win
    0.9502/0.2251 → 0.8146/0.0895). 이 되풀이는 글꼴 하나의 상자와 그 합의 것이다 — 줄 끝
    글자·개체가 키운 줄 상자는 글자 상자의 cell을 따로 싣고 ascent·descent가 그 줄 상자의
    가장자리에서 0.15 cell 안쪽이다 (descent = 줄 상자 − 베이스라인 − 0.15 cell, #223).
  - **밑줄(글자 아래·글자 위·삽입)은 줄 단위**: 줄의 run 상자(글자 크기 × 글꼴 상자)를
    **축별 최댓값**으로 합친 줄 상자에서 아래 밑줄 중심 −(descent + 0.021 cell)·위 밑줄
    ascent + 0.021 cell·두께는 글자 상자 높이(cell × 1.3)의 장치 단위 획(#252, 약 0.05 cell) — 곧
    **줄 상자 가장자리에서 0.129 cell 안쪽**이다
    (descent·ascent는 가장자리에서 0.15 cell 안쪽). 문단 끝 글자·개체가 줄 상자를 키운 줄
    (#223, 아래 "줄 끝 글자와 개체는 쌓인다")은 그 **키운 줄 상자의 가장자리**에 **글자
    상자의 cell**로 선다 (`HwpMsWordLineBox.cellHeight`를 따로 싣는다) — 한글 12.30 PDF:
    함초롬돋움 10pt 밑줄 + 16pt 문단 끝 글자 줄(31.32/20.25)의 밑줄이 베이스라인 아래
    9.36pt(상자 바닥에서 1.71 위 — 산식 0.129 × 16.92 / 1.3 = 1.68)·두께 0.72(글자 상자 높이
    16.92pt의 획 6u — 끝 상자의 cell이면 9u = 1.08), 30pt 표 줄의 10pt 위
    밑줄이 베이스라인 위 28.32pt(표 윗변에서 1.68 아래), 20pt 글 + 32pt 표 줄(33.83/32)의
    밑줄은 베이스라인 **위** 1.56pt다(글자 상자 안쪽 개체가 베이스라인을 상자 바닥 가까이
    내린다 — 산식 1.52). 밑줄 없는 run·대체 글꼴 run도 후보이고, **문단
    끝 글자(CR)** 도 마지막 글자 모양의 **라틴 슬롯** 글꼴로 마지막 줄에 든다 (Apple SD
    20pt 한글 문단이 세 줄이면 앞 두 줄 베이스라인 2160·마지막 줄만 Menlo의 2207). 조판이
    문단 조판 문자열 **전체**에 `hwp.msWordParagraphEndBox`로 그 상자를 싣고(마지막 글자
    하나에만 얹으면 속성 경계가 이모지 서로게이트 쌍을 가르고 결합 문자·아랍어 합자에서는
    CoreText가 속성을 버리며, 마지막 속성 run에만 얹어도 글자 모양 id만 다른 `لا` 합자가
    앞 run에 흡수돼 상자를 잃는다 — PR 리뷰 재현), 렌더러가 문단의 마지막 줄
    (`HwpDrawnLine.endsParagraph`: 문자열 끝에 닿고 이어짐 표식 `continuedParagraphFragment`가
    없는 줄, 또는 문자열 안에서 한 줄 끝 표식이 아닌 문단 구분자로 끝나는 줄 — 컨테이너의
    결합 문자열·공개 `drawText`의 여러 문단 문자열은 앞 문단들이 이 갈래로 끝난다, #194 PR
    리뷰)에만 합친다. 그래서 이어짐 표식은 **모든** 분할 경로(쪽 흐름 `appendLineSliceBlock`·
    절대 캐시 run `runAttributedSlice`·다단 균형 `rebalancedFragment`·표 행·각주)가 조각 전체에
    단다 — 표식이 빠진 경로에서는 앞 조각 끝 줄이 문단 끝으로 오인돼 밑줄이 CR 상자만큼
    옮겨지고(Apple SD 10pt −3.252 → −3.024pt) 양쪽 정렬도 풀린다.
  - **상자에 곱하는 크기는 글자 모양 기본 크기**(`hwp.baseFontSize`)다 — 슬롯 상대 크기를
    50%로 줄여도 밑줄·취소선 자리·두께가 100%와 같다 (2026-09-16 실측 `cm-word-relsz`:
    함초롬 20pt `가나` + Helvetica 40pt `Ag`의 밑줄 −10.3pt·2.64pt, 취소선 첫 글리프 글꼴 ×
    40pt). run 글꼴 크기로 곱하면 슬롯이 갈린 글자 모양 안에서 취소선이 계단이 진다 (PR
    리뷰). 첨자 run은 취소선에만 따로 배율을 곱한다 — 아래 첨자 취소선 항목.
  - **취소선(가운데 밑줄·삭제선 포함)은 run 단위**: run 글꼴 줄 상자의 **베이스라인 높이**(줄 상자
    윗변 → 베이스라인, `HwpMsWordLineBox.baseline` — CJK 갈래 winAscent + 0.15 × win 상자, 그 밖
    winAscent + lineGap) × 0.23, 두께는 한글 문서와 같은 기본 크기의 장치 단위 획(#252 — 80pt 26u =
    3.12pt). 장식 기준 상자의 `ascent`(베이스라인 − 0.15 cell)가 아니다 (#257, 2026-10-07 한글 12.30.0
    (6523) PDF 실측: 글꼴 이름 62개(한글이 PDF에 실은 글꼴 59종) × 10–100pt 9단 558표본이 0.23 ×
    베이스라인 높이와 전부 장치 단위 한 칸 안 — 최대 0.115pt. 한글은 다시 저장한 줄 배치 캐시의
    베이스라인(HWPUNIT) × 23/100을 HWPUNIT으로 반올림해 그리고, 이 이산 규칙은 558표본 전부 장치
    좌표와 같다 — 0.2299·0.2301이면 22·19표본이 어긋난다. 글꼴마다 맞춘 연속 배율 0.2290–0.2306의
    흩어짐은 반올림 몫이다. 종전 #187의 `ascent` × 0.273은 글꼴마다 맞는 배율이 0.267–0.282(Zapfino
    0.334)로 갈려 100pt에서 Palatino Linotype 0.65pt·Arial 0.50pt 높고 Trattatello 0.83pt·
    Baskerville 0.41pt 낮았으며 `descent`가 큰 Zapfino는 7.9pt 낮았다 — #187은 10·40·80pt 표본에서 본
    0.267–0.278의 흩어짐을 장치 양자화로 읽었다). 한글은 글자 모양 run의 첫 글리프 글꼴을 run 전체에 쓰므로
    조판이 모든 run에 싣는 글자 모양 id(`hwp.charShapeId`)로 슬롯·대체 글꼴에 쪼개진
    잇닿은 run을 되묶어 첫 글꼴을 쓴다 (속성 사전 비교는 양쪽 정렬 자간·문단 끝 상자에
    갈리고 글꼴만 다른 별개 글자 모양을 합친다 — #187 리뷰).
  - **위·아래 첨자 run의 취소선은 첨자로 옮겨진 베이스라인 위, 보통 run 취소선 높이의 0.696배다**
    (#248, `HwpRenderTuning.Text.msWordScriptStrikethroughScale`) — #187 때는 호환 문서 첨자 표본이
    없어 한글 문서(#179)처럼 첨자 글리프 축소 비율 0.64를 곱했고, 함초롬바탕 40pt 위·아래 첨자 선이
    한글보다 0.7pt 낮았다. 2026-10-02 한글 12.30.0(6523) PDF 실측: 글꼴 10종 × 8–100pt × 위·아래
    첨자 360표본에서 한글 자신의 보통 글자 선 높이에 대한 비율이 글꼴마다 0.694–0.699(장식 상자
    `descent`/`ascent`가 0.10인 Times New Roman과 0.36인 Baskerville이 같다 — 상자 모양과 무관한
    순수 배율)이고 0.696에서 평균 잔차가 0이다. 글리프(0.64배·0.44em·0.12em)와 두께는 한글 문서와
    같고, 글자 가운데 밑줄·선 모양 8종·상대 크기(50–200%)·글자 위치(±30%)·슬롯 글꼴·한 줄
    섞임에서 같은 배율이다. 보통 글자 선이 #257에서 베이스라인 높이 모형으로 바뀌어 첨자 선도 함께
    맞았다 — #248 스윕 540표본(보통·위·아래 첨자)이 전부 0.12pt 안(최대 0.117pt; 종전 보통 선 모형은
    118표본이 0.12pt를 넘고 최대 0.43pt — Arial 80pt). 한글 문서·한글 2007 호환 문서의 첨자 배율은
    따로 둔 89/140 ≈ 0.6357이다 (#258에서 해소, 아래 #179 항목 — 종전 0.64(첨자 글리프 축소 비율)는 큰
    글자일수록 높아 80pt 0.12pt·100pt 0.15pt, 장치 반올림이 겹친 실측 차는 100pt 이하에서 최대 0.2pt였다). 첨자 판정
    (run 글꼴 크기 ÷ 축소 전 크기 < 0.99)은 세 갈래가 같다. 각주·미주 참조 번호의 0.75배 축소는 첨자 판정에
    들지 않는다 — 렌더러가 무른다 (#256, 아래 "참조 번호의 장식선" 항목).
  - 실측 상수는 `HwpRenderTuning.Text`의 `msWord*` 5종(1.3·0.15·0.021·취소선 0.23·첨자 0.696 — 밑줄
    두께의 0.05 cell은 #252에서 장치 단위 획으로 바뀌어 없앴다). 이슈
    #187의 근사 −(winDescent + 두께/2)는 0.025라 함초롬 40pt에서 0.15pt 낮았다.
  - **줄 상자·베이스라인·전진량도 같은 글꼴 줄 상자다** (#194, 2026-09-20 한글 12.30 실측:
    `targetProgram="MS_WORD"` 합성 HWPX 6종 — 줄 간격 종류 × 값 17문단·글꼴/크기 혼합
    27문단·글자처럼 취급 표 10문단·쪽에 걸친 3문단·마커 7문단·크기 스윕 93문단 — 을 한글이
    다시 저장한 줄 캐시 `vertsize`·`baseline`·`spacing`과 PDF 베이스라인).
    `HwpDrawnTextLayout.LineMetrics`가 줄의 글자 run 상자를 `HwpMsWordLineBox.union`으로
    합친 글자 상자 `msWordTextBox`에 줄 끝 글자·개체를 들인 줄 상자 `msWordLineBox`(아래
    "줄 끝 글자와 개체는 글자 상자에 쌓인다", #223)를 들고, 앵커(`baselineAnchor`)는 그
    `baseline`(함초롬돋움 10pt 12.66pt — 0.85 × 10 = 8.5가 아니다), 상자(`boxHeight`)는 그
    `lineHeight`다.
    측정(`HwpParagraphLayout.makeLineFrames`)·렌더(`lineGeometries`)·전진량
    (`HwpLineAdvance`)·장식선(`msWordLineBox(of:endsParagraph:)`)·컨테이너 내용 범위
    (`HwpLineFrame.boxHeight`)·쪽 번호 상자·히트 잉크 상한이 전부 이 한 벌을 읽는다.
    - 줄 간격 종류별 규칙은 한글 문서와 같다 — 상자만 글꼴 상자로 바뀐다 (Apple SD 산돌고딕
      Neo 10pt 상자 1559: 고정 5·16·30 → 500·1600·3000, 여백만 0·3·10 → +0·300·1000, 최소
      5·16·30 → 1559·1600·3000, 비율 160·200·300·80 → +932·1556·3112·−312). 문단 위/아래
      간격도 같다 (앞 문단 아래 + 뒤 문단 위, 쪽 첫 줄은 상자 상단이 쪽 상단).
    - **비율 여분은 4 HWPUNIT 양자다** — 글자 상자를 4 단위로 내림한 뒤 (p − 100)%를 곱해
      반올림한다 (`HwpLineSpacingRule.percentShare`: 1559 → 389 × 0.6 = 233.4 → 932, Menlo
      1515 → 908, 함초롬 1692 → 1016). 한글 문서의 실물 캐시도 같은 규칙이다(`CCL`·`noori`
      15pt 170% `spacing` 1052 = 4 × 263, 262.5의 반올림; 헌법주석 각주 9pt 130% 6,920줄
      전부 272 = 4 × 68, 67.5의 반올림 — 270이 아니다; 10.5pt 160% 628 — 상자 262.5도
      내림; `noori` 13pt 130% 392). 상자가 4의 배수인 보통 크기에서는 산술과 같다. 이
      규칙으로 헌법주석 각주 줄 피치가 11.70 → 11.72pt, `noori` 15pt 본문이 25.50 →
      25.52pt로 캐시와 같아져 렌더 해시 기준선 23쪽(헌법주석 21·noori 2)을 다시 기록했다.
    - **글자처럼 취급 개체 줄**: 베이스라인 = max(글꼴 상자 베이스라인, 개체 높이), 상자 =
      개체가 **글자 상자보다 높으면** 개체 + 글자 상자의 베이스라인 아래 몫 — 10pt 줄(1559/1104)에
      30pt 표를 넣으면 `vertsize` 3455 = 3000 + 455·`baseline` 3000(개체 바닥이 베이스라인), 셀
      내용으로 18.41pt가 된 표는 2296·1841. 개체가 글자 상자보다 **낮으면** 베이스라인만 내리고 상자는
      글자 상자 그대로다 (#223: Apple SD 20pt 줄 + 25pt 표 3119/2500, 함초롬 10+20pt 줄 + 30pt 표
      3383/3000 — 종전 산식은 34.12·38.53로 부풀렸다). 비율 여분은 한글 문서처럼 글자 상자
      기준(932)이고 고정·여백만·최소는 그 상자에 적용한다 (3455 + 300, max(3455, 1600)). 밑줄은
      이 글꼴 줄 상자의 가장자리에서 잰다 (`underlineReference`가 `msWordLineBox`를 싣는다 — 한글
      문서의 줄 상자 바닥 규칙(#226)은 호환 문서에 걸리지 않는다; 개체만 있는 줄도 같다).
    - **줄 끝 글자와 개체는 글자 상자에 쌓인다** (#223, 한글 12.30 실측 2026-09-25: 합성 HWPX 7종
      ~200줄 — 함초롬돋움·Apple SD·Menlo·Helvetica·Times New Roman과 교차 조합, 10~40pt, 줄 간격
      종류, 한 줄 끝, 개체, 밑줄 — 을 다시 저장한 줄 캐시와 PDF, `ms-word-paragraph-end-box` 쌍).
      `LineMetrics.msWordLineBox`가 글자 상자 T(글자 run들의 축별 최댓값)에 **줄 끝 글자 상자**
      C(문단의 마지막 줄이면 CR 상자 `hwp.msWordParagraphEndBox`, 한 줄 끝으로 끝나는 줄이면 그
      `hwp.lineBreak` run의 상자)와 개체 높이 O를 들인다:
      높이 = T. 다만 **C가 T보다 높으면** C + T의 아래 몫(T.h − T.b), **O가 T보다 높으면** O + T의
      아래 몫과 견줘 큰 것 — 베이스라인 = max(T, C, O). 함초롬돋움 10pt 글 + 12·16·20·40pt CR은
      2456·3132·3809·7192 = CR 상자 + 426, 16pt 글 + 10pt CR은 2706(쌓이지 않음). 가르는 것은
      **상자 높이**다 — 크기도 베이스라인도 아니다: Menlo 10pt 글(1515)에 함초롬 10pt CR(1692)은
      2103으로 쌓이고 함초롬 10pt 글에 Menlo 11pt CR(1666)은 1692 그대로, Apple SD 20pt 글에 Menlo
      20pt CR(베이스라인은 더 깊고 상자는 낮다)은 축별 최댓값 3119/2207, Menlo 10pt 글에 Apple SD
      10pt CR(상자는 높고 베이스라인은 얕다)은 1970/1104. 아래 몫은 **합친 T**의 것이다 (Apple SD
      20pt 한글 + Menlo 20pt 라틴 + 함초롬 30pt CR = 5986 = 한글의 함초롬 30pt 상자 5074 + T의 아래
      몫 912(3119 − 2207), Apple SD 혼자의 959가 아니다; 한글 빈칸이 라틴 슬롯이라 Apple SD/Menlo
      글자 모양의 한글 줄 T는 보통 1559/1104다). 비율 여분은 종전대로 max(T, C) 기준(3132 줄의
      160% `spacing` 1624 = 0.6 × 2706, 200% 2704)이고 고정·여백만·최소는 쌓인 상자에
      걸린다(여백만 5 → 3632, 최소 30 → 3132). 한 줄 끝도 같다 — 10pt 글 + 20pt 한 줄 끝 줄
      `textheight` 3809, MS 워드 호환 문서의 한 줄 끝은 **라틴 슬롯** 글꼴이다
      (`HwpTextRunBuilder.appendLineBreak`: 한글 슬롯 Apple SD·라틴 슬롯 함초롬의 한글 글 뒤 한 줄
      끝 줄 2171 = 1692 + 479, 직전 슬롯이면 1559). 그 줄의 캐시 `vertsize`는 이상치이고
      `textheight`가 배치다(#206의 한 줄 끝 줄과 같은 꼴). 한 줄 끝 뒤 빈 마지막 줄은 **C뿐**이다 —
      빈 줄 앵커(`hwp.emptyLineAnchor`)와 결합 문자열의 문단 구분자
      (`HwpAttributedStringKey.combinedParagraphSeparator`)는 줄 끝 글자의 대역이라 C가 있으면 T에서
      빠진다 (10pt 한 줄 끝 + 16pt CR의 빈 줄 2706/2025, 16pt 한 줄 끝 + 10pt CR은 1692/1266; 구분자를
      글자로 세면 개체로 끝나는 문단이 홀로 잰 상자와 결합 문자열에서 잰 상자가 갈린다). T가 없는
      줄(개체와 CR뿐)은 max(C, O)다(30pt 표 + 10pt CR 3000/3000, 40pt CR 6766/5063). 글자도 줄 끝
      글자도 없이 개체만 있는 줄(넓은 개체가 자동 줄바꿈으로 한 줄에 하나씩 놓인 문단의 앞 줄)은
      O 그대로이고 비율 여분은 개체 마커의 기본 크기 기준이다 — 개체 마커 글꼴은 T로 떨어지지 않는다
      (PR 리뷰 실측: 함초롬돋움 10pt 마커의 30pt 표 줄 3000/3000·160% `spacing` 600, 16pt 마커 960,
      Apple SD/Menlo 마커도 같다; 셀 내용으로 16.92pt가 된 표 1692/1692·600; 그 줄에 구역 첫 문단의
      구역·단 정의나 10·16pt 책갈피가 함께 있어도 3000/3000·600 — 폭·높이 0인 마커의 글꼴도 T가
      되지 않는다. 마커 글꼴 상자를 T로
      삼으면 그 줄만 3426·1016이 되어 같은 문단의 마지막 줄 3000과 규칙이 갈렸다 — 다시 조판한
      뒤 문단이 한글 PDF보다 그런 줄마다 8.3pt 안팎씩 아래에 놓였다). 같은 글꼴·크기의
      C는 T와 정확히 같은 값이라 부동소수 문턱(`LineMetrics.stackingTolerance` 0.001pt)을 넘어야
      쌓는다 — `compat-decorations`의 절반이 그 등호 위에 있다. 이 규칙이 없던 동안(#194의 축별
      최댓값) 끝 글자가 큰 줄은 T의 아래 몫만큼 짧아 뒤 문단이 위로 당겨졌다(함초롬돋움 10pt +
      16pt CR 뒤 4.26pt씩). 히트 판정의 잉크 상한(`msWordVerticalInkReach`)은 개체를 예약한 문자열에서
      descent 전체를 아래 여유로 둔다 — 글자 상자 안쪽 개체가 줄 상자의 베이스라인 아래 몫을 0 가까이
      줄일 수 있다.
      **남은 격차**: MS 워드 호환 문서의 **고정** 줄 간격 줄은 글자를 줄 높이의 0.8 자리에, **최소** 줄
      간격이 상자보다 큰 줄은 줄 바닥에 맞춰 그린다(한글 PDF: 고정 5·16·30pt 줄의 베이스라인이 줄
      상단에서 3.93·12.73·23.97, 최소 30pt 줄은 30 − 상자 아래 몫 — 줄 캐시의 `baseline`과 다르다).
      줄 상자·전진량은 맞고 그 줄의 글자 자리만 다르다 — 이 축 밖(#194 실측은 캐시만 대조했다).
    - **마커 run(run delegate)의 글꼴은 줄 상자에 들지 않는다** — 글자 모양이 함초롬돋움
      10·20pt인 표 마커나 책갈피 컨트롤을 Apple SD/Menlo 10pt 줄에 넣어도 1559·1104
      그대로다. 다만 줄 공간을 **예약한** 마커(글자처럼 취급 개체)의 기본 크기는 비율 여분의
      기준에 든다 (20pt 글자 모양 표 마커가 든 10pt 줄의 160% `spacing` 1200 = 0.6 × 2000,
      20pt 책갈피는 932 그대로 — `LineMetrics.msWordSpacingBase`). 글자 run도 줄 끝 글자도
      개체도 없는 줄만 줄 공간을 **예약하지 않은** 마커(구역·단 정의, 책갈피, 자리 차지 개체
      앵커)의 글꼴로 떨어진다 — 개체가 있는 줄은 상자가 개체다(위 "줄 끝 글자와 개체는 글자
      상자에 쌓인다"). 전진량의 상자와 여분 기준은 독립이다
      (`advance(lineBoxHeight:textBoxHeight:)` — 상자 1559에 기준 2000).
    - **빈 문단·빈 줄 앵커는 라틴 슬롯 글꼴이다** — 그 줄은 문단 끝 글자(CR)뿐이고 한글은
      CR을 라틴 슬롯으로 세운다 (Apple SD/Menlo 10pt 글자 모양의 빈 문단 `vertsize` 1515·
      `baseline` 1104 = Menlo, 20pt 3029·2207; 함초롬돋움 1692·1266). 조판이
      `emptyParagraphAnchor`를 `.english` 슬롯으로 내고 `finishEmptyLastLineAnchor`가 앵커
      글꼴을 `msWordParagraphEndFont`로 바꾼다 (한글 문서는 종전대로 한글 슬롯 — 상자가
      글꼴과 무관하다).
    - 상대 크기는 상자에 들지 않는다 (한글 슬롯 50%·200%도 1559·1104 — 글리프가 상자를
      넘친다). 글꼴 대체 run은 대체 글꼴의 상자로 든다 — 한글은 Times New Roman·Helvetica
      글자 모양의 한글을 함초롬돋움으로 대체해 그 줄이 1692/1266이 되는데, 우리 resolver는
      AppleMyungjo·Apple SD로 대체하므로 그런 줄은 한글과 1.9~3.3pt 어긋난다 (글꼴 대체
      정책의 격차, 이 축 밖).
    - **남은 격차**: ① 한글은 글꼴 상자를 글꼴마다 ±0.1% 다르게 반올림한다 — Apple SD
      10·20·30·80pt 1559·3119·4678·12477(산식 1560·3120·4680·12480), Menlo 1515·3029(1513·
      3027), 함초롬 1692·3383·13531(1690·3380·13520), 크기 7~100pt 스윕 90줄로 어떤 단순
      반올림 모델(ppem 정수·26.6·HWPUNIT ceil/floor)도 전수 일치하지 않았다. 산식 그대로
      두었고 줄마다 ≤ 0.03pt(80pt 0.11pt), 비율 여분의 4 단위 내림이 이를 최대 0.05pt/줄로
      키운다 (Apple SD 10pt 160%: 2496 vs 2491). ② (해결, #223) 마지막 run이 글자보다 큰 글자
      모양의 표 마커인 줄(10pt 글자 + 30pt 글자 모양 마커, 셀 10.62pt)의 `vertsize` 4999·`baseline`
      3311은 줄 끝 글자 쌓기다 — 한글의 Menlo 30 CR 상자 4544 + Apple SD/Menlo 10pt 글자 상자의
      아래 몫 455 (우리 산식은 Menlo 30 상자 4540 + 글자 상자 아래 몫 457(15.60 − 11.03) = 4997 —
      ①의 글꼴 상자 반올림 격차 안).
      ③ (해결, #223) 한 줄 끝(코드 10) run의 글꼴 슬롯은 라틴 슬롯이다 — 위 "줄 끝
      글자와 개체는 글자 상자에 쌓인다".
    - 히트 판정의 조판 없는 잉크 상한(`HwpHitTester.msWordVerticalInkReach`)은 줄 상자가 높이와
      베이스라인을 **다른 run**에서 고르는 것을 감안한다 — 위는 run마다 (ascent − 자기 상자
      베이스라인)의 최댓값, 아래는 (가장 큰 descent − 후보 상자 아래 몫의 최솟값). run 자신의
      아래 몫으로 재면 Papyrus 10pt(15.43/9.40, descent 6.03) + Menlo 10pt(15.13/11.03) 줄에서
      `j`가 상자 아래로 1.63pt 새는데 0이 되어 그 글자 위의 탭이 뒤 블록의 링크를 열었다 (PR
      리뷰 재현). 문단 끝 상자는 문단마다 다르므로 결합 문자열의 **모든** `msWordParagraphEndBox`
      범위를 훑는다 — 첫 문단 것만 보면 마지막 문단의 끝 글꼴만 Menlo인 Papyrus 두 문단에서
      같은 1.63pt를 놓친다 (두 번째 리뷰).
    - 이제 호환 문서 픽스처의 베이스라인을 쪽 좌표로 핀한다 (`FixtureBaselineAnchorTests`
      `compat-decorations` 11문단 0.03pt·`track-changes` 84.66/111.74pt — 함초롬돋움이 있는
      기기에서만).
  - 덤: 변경 내용 추적 문서의 PDF 내보내기는 쪽 전체를 ~0.8배로 줄인다(왼쪽 변경 막대
    여백) — 글리프가 7.92·31.68pt로 찍혀도 상대 크기가 아니라 쪽 축소이며 em 비율은
    그대로다
- **글자 위치(표 33)는 `glyphBaselineOffset` 한 키로만 나른다** — 조판 문자열에
  `kCTBaselineOffset`은 싣지 않는다. 두 가지가 실측이다: ① 한글은 줄 상자를 키우지
  않는다 (`CharShape` 픽스처 10pt·글자 위치 30을 한글 12.30 PDF로 내보내 24배 래스터로
  재면 그 줄의 잉크만 격자에서 2.92pt 내려가고 위아래 줄의 16.0pt 격자는 정확히
  연속이다) 는데 CT는 그 속성을 만나면 줄 슬롯을 |오프셋|만큼 키우고, ② 부호가 반대다
  (CT 양수 = 위, HWP 원시 양수 = 아래). 종전에는 두 키를 함께 실어 CT의 시프트와
  렌더러의 시프트가 **정확히 상쇄돼 글자 위치가 화면에 전혀 반영되지 않았다** — 같은
  픽스처를 우리 렌더러로 그리면 그 줄이 0.000pt 움직이지 않았고, CT 키를 뺀 뒤 3.000pt
  내려가 한글과 0.08pt 안에서 만난다. 그 근거였던 "CTFramesetter는 kCTBaselineOffset을
  무시한다"는 macOS 27.0에서 거짓이다. 첨자(`superscriptBaselineRatio`·
  `noteReferenceBaselineRatio`)는 처음부터 이 커스텀 키만 쓰므로 영향이 없다. 첨자 몫은
  `hwp.scriptBaselineOffset`에도 따로 실린다 (#179, 아래 장식 선 항목).
- **첨자 글리프의 배율과 이동은 두 규칙이다** (#204, 한글 12.30 PDF 실측 — 함초롬바탕·
  Apple SD 산돌고딕 Neo·함초롬돋움, 8~100pt 스윕, 상대 크기 50·150% 조합):
  - 글자 모양의 위/아래 첨자(표 33, `applySuperscript`·`applySubscript`): 글꼴 크기의
    **0.64배**, 위 첨자는 설정 크기의 **0.44배 위**, 아래 첨자는 **0.12배 아래**
    (`superscriptScale`·`superscriptBaselineRatio`·`subscriptBaselineRatio`; 10pt →
    6.36pt·4.32~4.44 위·1.20 아래, 100pt → 63.96·44.04·12.00). 상대 크기는 축소에는 들고
    이동에는 안 든다 — 20pt 상대 50% 위 첨자는 6.36pt로 8.88pt 위, 150%는 19.20pt로 8.76 위.
  - 각주·미주 참조 번호(본문 마커와 각주 내용의 위 첨자 번호,
    `applyNoteReferenceSuperscript`): 글꼴 크기의 **0.75배**, 설정 크기의 **0.21배 위**
    (`noteReferenceScale`·`noteReferenceBaselineRatio`; 10pt → 7.56pt·2.16 위, 20pt →
    15.00·4.20, 100pt → 75.00·21.00; 상대 50%·150%의 20pt 본문도 7.56·22.56pt에 4.20 위).
    글자 모양 첨자 규칙으로 그리면 10pt 본문의 번호가 1.2pt 작고 2.3pt 높다.
  - **참조 번호의 장식선은 번호를 따라가지 않는다** (#256). 한글은 번호의 취소선·글자 가운데
    밑줄을 번호가 놓인 글자 모양의 자리·두께에 그린다 — 2026-10-06 한글 12.30.0(6523) PDF 실측
    (합성 HWPX: 한글 문서·한글 2007 호환·MS 워드 호환 × 함초롬바탕·함초롬돋움 10·20·40·80pt 본문 +
    미주·글자 가운데 밑줄·상대 크기 50%·위 첨자 글자 모양 안의 각주·긴 점선·슬롯 글꼴 섞임, 각주
    내용의 위 첨자 번호): 번호 선이 같은 글자 모양·같은 글꼴 본문 선과 높이·두께가 같고(한글 문서
    20pt 6.96pt, MS 워드 호환 5.88pt, 한글 2007 호환 6.96pt·0.36pt — 차 0.00), 위 첨자 run 안 번호의
    선은 그 첨자의 선(40pt +26.52pt). MS 워드 호환 문서의 슬롯 글꼴 섞임 표본만 번호 선이 이웃 한글
    글자 선과 1.68pt 다르다 — 번호는 자기 글꼴(라틴 Apple SD) 자리다(아래 글꼴 규칙). 그래서 `applyNoteReferenceSuperscript`는 올림을 합산 키
    (`glyphBaselineOffset`)에만 더하고 첨자 몫 키에는 싣지 않으며, 축소 배율을
    `hwp.noteReferenceScale`로 알린다 — 렌더러(`strikethroughRunFontSize`)가 run 글꼴 크기에서 그
    축소를 무르고 남은 비율(글자 모양 첨자면 0.64)로 첨자 판정을 한다. 종전에는 번호를 첨자로 읽어
    선이 번호를 따라 올라가고 줄었다 (한글 문서 20pt 9.45pt, MS 워드 호환 8.27pt — 이슈 표). 한편
    한글은 번호를 **따로 된 글자 모양 run**으로 그린다: 긴 점선 무늬가 번호 시작·번호 뒤 글자
    시작에서 다시 시작하고(세 갈래 모두), MS 워드 호환 문서의 취소선 글꼴은 번호 = 자기 글꼴,
    번호 뒤 글자 = 자기 첫 글리프 글꼴이다 (한글 함초롬바탕·라틴 Apple SD 40pt `가나L` + 각주 +
    `AB`: `가나L` +11.64, 번호·`AB` +9.96). 렌더러의 두 묶음(`sameLineShapeGroup`·
    `msWordStrikethroughFonts`)이 번호 run을 컨트롤 순번으로 가른다
    (`HwpRunDecorationLines.noteReferenceRunIdentity`). 픽스처 핀은 `note-reference-strikethrough` 쌍
    (`FixtureDecorationLineRenderTests+NoteReference`). **남은 격차**: 첨자 글자 모양 안 번호의
    **글리프** 올림은 우리가 두 몫의 합(위 첨자 40pt 0.44 + 0.21 = 0.65 × 설정 크기 = 26.0pt)인데
    한글은 `0.21 × 설정 크기 + 0.75 × 첨자 이동량`이다(40pt 21.6pt, 아래 첨자 40pt 4.8pt — 위·아래 첨자
    10~80pt 8표본과 상대 크기 50% 1표본, #270). 장식선은 첨자 몫 키를 쓰므로 이 격차와 무관하다.
    측정 중 확인한 MS 워드 호환 문서의 각주 사이 간격(#268)과 번호 바로 뒤 빈칸 폭(#269)도 별건이다.
  - 각주 내용의 번호는 **구역 각주 모양의 위 첨자 플래그**(표 134 bit 12)를 따른다 —
    합성 HWPX에서 `hp:autoNum`의 `supscript="1"`만 켜고 구역은 0으로 두면 한글은 번호를
    보통 크기로 그리고 재저장 HWP의 표 143 bit 12도 0으로 적는다(우리 HWPX 매퍼는
    `autoNum`의 값을 그대로 옮기므로 그런 합성 입력에서만 갈린다 — 실물은 둘이 같다).
  - 종전 값(0.67배·0.33em·0.30em, `CharShapeProperty` 실물 육안 추정)은 10pt에서 위 첨자가
    1.1pt 낮고 아래 첨자가 1.8pt 낮았으며, 참조 번호는 첨자 규칙을 그대로 써 0.9pt 작고
    (6.7 vs 7.56) 1.2pt 높았다(3.3 vs 2.16). 픽스처 핀은 `script-decorations`(첨자 취소선·
    가운데 밑줄 절대 좌표)와 `footnote-endnote`(참조 번호 글꼴 7.5pt·베이스라인 105.6pt,
    `FixtureNoteReferenceTests`).
  - **헌법주석(`legacy-common-control-property`)도 같은 규칙이다** — 한글 12.30이 내보낸
    1,030쪽 PDF에서 본문 10.56pt의 참조 번호가 7.92pt(0.75배)·2.16~2.28 위(0.205~0.217em),
    12pt 본문은 9.00pt·2.52 위. 다만 한글은 그 번호를 문서 글꼴(FZSY 대체)로 그려 `4)`가
    1.0em 폭인데 우리 HCRBatang은 0.87em이라(글꼴 대체 정책의 격차, 이 축 밖) 번호가 넓어져
    옮겨진 줄바꿈이 한글과 더 맞아지지는 않는다 — 한글 PDF 줄 시작 31,874개 중 우리 줄
    시작과 일치하는 수가 10,665 → 10,573(33.5 → 33.2%, 110쪽 감소·55쪽 증가). 나머지 2/3의
    불일치는 글꼴 대체와 압축(자간) 미모델 같은 기존 축이다. 렌더 해시는 877/1,030쪽이
    바뀌었고(참조 번호가 있는 875쪽 + 앞 쪽 줄바꿈이 넘어온 p126·p934) 그중 348쪽은 줄바꿈이
    옮겨진 쪽이며, 블록 스냅샷은 조각 경계가 1~2자 옮겨진 p721~723·p894 네 쪽의 블록 다섯
    곳이다(프레임 불변).
- **그 이동은 기하 질의에도 반영한다 — 단 넓히는 것이지 옮기는 것이 아니다** (#197 리뷰).
  글리프가 실제로 움직이므로 줄 상자만 보는 rect는 **그려진 글자를 놓친다**: Helvetica
  10pt 링크에 글자 위치 30이면 잉크 하단 3.000pt가 줄 상자 밖이라 하단 클릭이 `.text`로
  떨어지고, 위치 100에서는 겹침이 **0%**가 된다(실측). 그래서 `HwpDrawnLine.paintedRects`
  (= 줄 상자 + 옮겨진 run마다 **그 run의 잉크 가로 범위만** 가진 밴드)를 두고
  `textLineRegions`(claim)와 `hyperlinkRegions`(방출 ≡ 히트)의 밴드가 그것을 쓴다 (링크의 줄
  rect는 #233부터 한글의 줄 클릭 띠다 — "링크 클릭 띠" 절).
  `hitEligibleFrame`도 payload 없이 프레임에 직접 그리는 문자열(`plainText`)이면 가로만
  넓히던 것을 `textBounds`로 바꿔 세로 여유를 함께 준다 — 안 그러면 그 글리프 위의 탭이
  rect 판정에 닿기도 전에 블록 단계에서 기각된다.
  - **평행이동이 아니라 합집합**이다: 한 줄에 오프셋이 다른 run이 섞이므로 밴드를 통째로
    옮기면 오프셋 없는 이웃 run의 잉크가 오히려 밖으로 나간다. 링크 스팬은 **그 스팬
    자신의** 오프셋으로 넓힌다.
  - **하나의 rect로 합치지도 않는다** (리뷰 2·3차): 줄 전체 폭에 최대 오프셋을 걸면 안
    옮겨진 run 아래의 **빈 띠까지 claim**해 그 자리의 탭이 뒤 층의 보이는 링크를 막는다
    ('ABBBBBBBBBB'에서 A만 10pt 내리면 B 아래가 그렇다). claim은 정밀 커버리지여야 한다는
    R54 그대로다. 가로 범위는 run의 **잉크 경계**(`CTRunGetImageBounds`)에서 낸다 — 문자열
    인덱스로 되짚으면 재조판된 부분 복사본에서 어긋나고 RTL은 논리 순서와 x 순서가 반대다
    (진행 폭이 아니라 잉크인 이유는 아래 항목).
    **`hyperlinkRegions`도 같다**: 스팬 전체 폭에 최대 오프셋을 걸면 같은 URL의 안 옮겨진
    글자 위·아래 빈 자리를 그 링크가 가져가 **뒤에 있는 링크가 진다**. 줄 rect(스팬
    가로 범위 — 세로는 #233부터 클릭 띠)를 그대로 내고, **그 스팬에 속한** 옮겨진 run마다 밴드를 하나씩 더 낸다 —
    한 스팬이 여러 rect를 내도 소비처는 `first { contains }`·`isEmpty`뿐이라 무해하고,
    `.hyperlink` 커맨드는 아무것도 그리지 않아 시각 격차도 없다. 소속을 **가로 클립으로
    가르려던 첫 형태는 양방향 줄에서 틀렸다** — 바로 아래 항목.
  - **밴드는 그 스팬의 run 것만 가져간다 — 가로 클립으로는 못 가른다** (리뷰 4차, 위 항목의
    **회귀 수정**이다: 밴드를 처음 넣은 48d7fa1은 스팬 rect를 **그 스팬 자신의** 오프셋으로
    넓혀 옳았고, run별로 쪼갠 553f5b1이 "줄의 모든 밴드를 가로 클립"으로 바꾸면서 깨졌다).
    당시 스팬 rect는 양끝
    오프셋을 min/max로 정규화해 냈으므로(#1, #201에서 run별 구간으로 교체) **양방향 줄에서 그
    상자가 다른 링크의 글자를 덮었다**.
    실측(`abc אבג`에 `abc א`·`בג` 두 링크, Helvetica 10pt): 앞 스팬 상자 0…28.313이 뒤 스팬 글자
    18.903…28.313을 통째로 덮고, 앞 스팬 **자기** 글자 א는 상자 **밖** 28.313…33.943에 있다. 그래서
    가로로만 자르면 두 가지가 한꺼번에 어긋난다 — 남의 옮겨진 잉크를 가져가고(뒤 링크만 10pt 올리면
    올라간 잉크 위의 탭이 **앞** URL을 열었다), 자기 옮겨진 잉크는 잘려 나간다(앞 링크만 올리면 올라간
    א 위의 탭이 아무것도 안 열었다). 밴드에 run의 **CTLine 문자열 범위**를 실어 자기 스팬의 run만
    고르고, 고른 뒤에는 **자르지 않는다**. 당시에는 run 전부가 스팬에 드는 **포함**으로 물었다 — CT가
    속성 경계마다 run을 끊는다고 봤기 때문이다 (실측: 그 줄의 run이 ct[0,3)·[3,4)·[5,7)·[4,5)로
    정확히 갈린다 — 폰트 폴백이 한 스팬을 여러 run으로 쪼개도 전부 그 스팬 안이다). 그러나 CT는
    자소 묶음·글리프 없는 문자를 속성이 달라도 앞 run에 합치므로(#201 리뷰) 포함은 자기 밴드를
    버렸고, **#201에서 밴드 소속도 "묶음의 첫 run의 첫 글자가 든 스팬"으로 바꿨다** — 줄 상자 구간
    `RunExtent.belongs(to:)`와 같은 규칙이다. 남의 run은 첫 글자가 남의 스팬에 있으니 그 규칙으로도
    **남의 잉크를 안 가져간다**. 단방향 줄은 run이 늘 스팬 상자 안이라 한 자리도 안 바뀐다 (13케이스
    대조: 단일·다중 스팬, 오프셋 혼합, 줄 넘김, 폰트 폴백, 꼬리 공백, 순수 RTL 전부 동일). 고친 뒤
    혼합 방향 줄의 링크 밴드는 **칠 커버리지(`textLineRegions`)와 rect 단위로 일치**한다 —
    방출 ≡ 히트 ≡ 칠. 줄 상자 rect 자체의 bidi 오귀속(상자 **안** 탭은 앞 URL이 열린다)은
    밴드와 무관하게 min/max 정규화가 만든 별개의 결함이었고 #201에서 스팬 rect를 run별로 내
    고쳤다 — 바로 아래 항목.
  - **스팬의 줄 상자 rect는 양끝 오프셋이 아니라 run별 진행 폭 범위를 화면에서 잇닿은 구간별로
    합쳐 낸다** (#201, `RunExtent`·`visualSegments`). 양방향 줄에서는 논리 순서와 화면 순서가 달라
    한 스팬이 화면에서 **떨어진 여러 구간**을 차지하고, 방향 경계 인덱스의
    `CTLineGetOffsetForStringIndex`는 반대쪽 run의 가장자리를 가리킨다 (실측 `abc אבג`, Helvetica
    10pt: 인덱스 4 → 18.901·7 → 18.901인데 א는 28.804…35.254). 그래서 종전 상자(0…28.804)는 뒤
    링크 `בג`(18.901…28.804)를 덮고 자기 글자 א를 빠뜨렸으며, **스팬 하나로 전체를 걸어도**
    히브리 글자 셋이 통째로 빠졌다(0…18.901). run은 화면 순서로 놓이고 자기 자리를 안다:
    **기저 글리프** 위치에 run 텍스트 매트릭스를 건 값과 `CTRunGetTypographicBounds` 폭 —
    positions는 매트릭스 **적용 전** 좌표라(장평 50% run: 266.797인데 실제 133.398) 렌더러
    (`drawRun`)처럼 매트릭스를 걸어야 하고, 폭·advances는 적용 후 값이다. **기준 글리프는 방향에
    따라 다르다** (PR 리뷰 실측): run 안 글리프는 시각 순서인데 결합 부호가 LTR run에서는 기저
    뒤, RTL run에서는 기저 **앞**에 오므로, LTR은 첫 글리프 위치가 왼쪽 끝이지만 RTL의 첫 글리프는
    논리 마지막 글자의 부호일 수 있고 그 x는 기저 + GPOS 오프셋이다(GeezaPro `شَّ` 3.71pt·함초롬바탕
    아랍 1.26pt 오른쪽, Times New Roman 홀람 1.59pt **왼쪽**; Lucida Grande 폴백 히브리·함초롬
    히브리는 부호 x = 기저 x라 안 보인다). 첫 글리프로 잡은 첫 형태는 그런 run의 rect가 줄 상자
    밖으로 나가고(잉크 왼쪽이 어느 링크도 아님) 홀람은 이웃 링크 글자 1.6pt를 덮었다 — RTL run은
    마지막 글리프(논리 첫 글자의 기저) 위치 + advance(run 끝까지의 델타)를 오른쪽 끝으로 잡고 폭을
    뺀다(`testRTLRunEndingWithCombiningMarkIsMeasuredFromItsBaseGlyph`). 남은 사각지대는 링크
    경계가 기저|부호 사이에 떨어져 run이 부호로 **시작**하는 경우뿐이다. `CTLineEnumerateCaretOffsets`·양끝 오프셋의 secondary 값도 검토했으나 클러스터 짝짓기·
    경계 쪽 선택이 문서화되지 않은 규칙에 기대 run이 낫다. 인접 run의 끝과 다음 run의 시작은
    CT가 같은 누적값을 줘 비트 단위로 같고(프레임 안 줄의 개행 run은 폭 0) 잇닿음 판정 여유는
    0.001pt다(실측 글꼴에서는 비트 동일이지만 폴백 글꼴에 따라 1e-15 수준 오차가 날 수 있다 —
    리뷰 실측). **스팬 소속은 run의 첫 글자로 정한다** — 글자 위치 밴드(`GlyphOffsetBand.belongs`)
    도 같은 규칙이다(#197 리뷰 4차의 포함 판정을 함께 바꿨다): CT는 속성 경계마다 run을 끊지만
    **자소 묶음은 예외**라 첫가끝 자모(U+1112 U+1161 U+11AB)·ZWJ 이모지
    열·아랍 lam-alef는 링크 경계가 묶음 안에 떨어져도 한 run으로 나오고(결합 부호 U+0301·서로게이트
    쌍은 갈린다) 그 run의 속성 사전은 첫 글자 것이다. 포함이면 그 run이 양쪽 스팬에서 버려져 클릭
    구멍이 나고(리뷰 지적), 렌더러는 그 run을 첫 글자의 링크로 그리므로 소속도 첫 글자여야 방출 ≡
    칠이다(종전 산식은 캐럿이 묶음 안에서 0폭이라 **뒤** 스팬이 통째로 가져갔다 — 그려진 링크와
    어긋났다). 잇닿은 run을 합친 구간마다 rect 하나 — 단방향 줄에서는 구간이 늘 하나라 자간이 없으면
    종전 상자와 같다(프로브 대조 21케이스 비트 동일: 단일·다중 스팬·글꼴 폴백·꼬리 공백·장평·기울임
    근사·줄 넘김·양쪽 정렬·글자 위치 밴드·한 줄 끝 표식·여러 문단·탭·폭 0 마커; 저장소 테스트
    `testUnidirectionalSpansKeepTheLegacySpanBox`는 그중 6케이스를 종전 산식 복제본과 0.001pt로
    대조한다). **자간(`kCTKern`)이 있으면 다르다**: 종전 캐럿은 글자 사이 kern을 반씩 나누고 줄
    끝에서 kern을 통째로 뺐는데(실측 kern +2: 경계 14.123 vs run 끝 15.123, 줄 끝 27.685 vs 줄 폭
    29.685; kern −1은 줄 끝 캐럿 18.685가 줄 상자 17.685 **밖**), 새 구간은 줄 상자
    (`CTLineGetTypographicBounds`·`selectionRect`)와 같은 진행 폭 정의라 경계가 kern/2, 줄 끝이
    kern만큼 옮겨지고 링크 rect 끝 = 줄 상자 끝이 된다 — HWP 자간은 `HwpTextRunBuilder`가 모든
    run에 싣고 양쪽 정렬 재조판은 빈칸에 kern을 얹으므로 그 경계에 닿는 스팬이 대상이다
    (`testKernedSpansMeetAtRunBoundariesAndEndAtTheLineBox`). **진행 폭은 음수일 수 있다** (PR
    리뷰): 좁은 글리프에 큰 음수 자간이 걸리면(Helvetica 10pt `í`에 kern −3 → run 폭 −0.222pt,
    HWP 자간 −30%로 닿는다) run 끝이 시작보다 왼쪽이고, 그대로 `ClosedRange`를 만들면 프로세스가
    종료된다 — `RunExtent`가 `minX ≤ maxX`로 정규화한다. 다만 접힌 진행 폭 [시작 + 폭, 시작]만 담으면
    원점 **오른쪽**에 그려지는 글리프(잉크 0.3…2.5)가 어느 링크도 아니게 되므로(리뷰 2차; 종전 캐럿
    산식은 줄 끝에서 kern을 빼 [0, 2.78]을 냈다) 진행 폭이 **0 이하**인 run은 **잉크 경계**
    (`CTRunGetImageBounds`)까지 넓힌다 — 단일 글리프 `i`·`.`의 kern은 CT가 폭 0으로 클램프하지만
    잉크(0.65…1.54)는 그대로 그리므로 폭 0도 같은 경우다(리뷰 3차). 잉크 없는 폭 0 run(공백·U+200B·
    폭 0 개체 마커·프레임 안 개행 run — 실측 전부 잉크 empty)은 그대로 버려지고, 렌더러가 글리프를
    안 그리는 run(개체 마커 run delegate·한 줄 끝 표식)은 잉크가 보고돼도 넓히지 않는다
    (`drawsGlyphs`, `glyphOffsetBands`와 같은 술어). 양수 폭 run은 넓히지 않는다(기울임 오버행이
    이웃 링크 상자에 들어 단방향 줄이 종전과 달라진다) (`testNegativeRunWidthKeepsTheVisibleGlyphHittable`). run 범위는 줄 캐시 옆
    `SpanLineGeometry`에 두되 **스팬이 닿는 줄만** 처음 닿는 스팬이 걷는다. 비용은 오히려 준다 — 스팬 × 줄마다
    `CTLineGetOffsetForStringIndex` 두 번보다 캐시된 run 범위 한 번 훑기가 싸다 (릴리스 빌드,
    Helvetica 10pt, median, 종전 산식 → 새 산식: 40스팬 ~15줄 1.00 → 0.82ms, 120스팬 ~46줄
    3.81 → 3.28ms, 양방향 40스팬 2.08 → 1.72ms·120스팬 6.95 → 6.27ms, 글자 위치 혼합 120스팬
    3.87 → 3.73ms, 표 셀 스팬 1개 0.029 → 0.023ms; 링크 하나뿐인 89줄 문단은 6.40 → 6.30ms로
    같다 — 조판이 다다). **디버그 빌드로 재면 반대로 20% 느리게 보인다** — 프로브는 `-O`인데
    라이브러리가 `-Onone`이라 비교가 기울어서다. 벤치는 `swift build -c release`의
    `.build/out/Products/Release/*.o`에 링크할 것.
    **한글 12.30 실측** (합성 HWPX → 한글 저장 HWP·PDF, 함초롬바탕 24pt): 한글도 히브리·아랍
    글자를 CT와 같은 시각 순서로 놓고 글리프 x가 0.1pt 안에서 같다(ג 138.2 vs 138.27 — 합성
    HWPX 생성기·한글 저장본·PDF·클릭 도구는 `~/.claude/projects/-Users-sboh-Repos-hwp-swift/probes/201/`,
    픽스처 쌍으로는 안 올렸다: HWPX 매퍼가 `fieldBegin type="HYPERLINK"`를 아직 강등하므로 등가
    스윕이 갈린다). 그러나
    **한글의 PDF 링크 주석은 종전 우리 산식과 같은 결함**이다 — `abc א`(A)+`בג`(B)에서 A 주석이
    `abc ` 폭(85.08…138.24)뿐이고 B·א 주석은 없으며, 아랍 `x مر`(P)+`حبا y`(Q)는 P 주석이 Q의 글자
    위에 서고, 순수 RTL 두 링크는 주석이 하나도 없다. 그래서 링크 영역의 정답은 한글 PDF가 아니라
    **글리프 소속**(run의 링크 속성)이며, 한글 PDF 글리프 중심 25곳 전부가 우리 히트에서 자기 링크로
    열린다. **한글 편집 화면의 클릭은 글자마다 자기 링크를 연다** (2026-09-21 실측, 한글 저장
    HWP를 다시 열어 CGEvent 클릭 → 보안 대화상자 "한 번 허용" → 로컬 HTTP 서버 로그): `abc א`(A)
    +`בג`(B)에서 abc → A, ג → B, ב → B, א → A이고 스팬 하나로 전체를 건 줄은 abc·ג·א 모두 그
    링크다 — 수정 후 우리 판정과 같다. 다만 커서 스윕(`screencapture -C`로 손/I빔 판독, 2pt
    간격)에서 א의 **왼쪽 약 4pt는 I빔**(어느 링크도 아님)이고 그 오른쪽부터 손이다 — 한글
    자체의 작은 사각지대라 따르지 않는다(우리는 א 전체가 A). 한글 12.30 macOS는 링크를 누르면
    "보안 위험으로 인해 확인되지 않은 외부 개체 또는 링크 실행이 기본적으로 차단" 대화상자
    (`window "한컴오피스 한글"`의 `button "한 번 허용"`)가 먼저 뜬다 — 대화상자가 떠 있으면 다음
    클릭이 전부 먹히지 않으니 클릭마다 AX로 확인한다. 클릭은 `CGEventSetIntegerValueField(…,
    kCGMouseEventClickState, 1)`을 실은 CGEvent(venv pyobjc)로, 창은 두 번째 디스플레이라 전역
    좌표(x ≈ 2000+)를 쓴다.
  - **밴드는 줄마다 한 번만 걷는다** (R55의 탭 지연과 같은 축, 리뷰 후속): `hyperlinkRegions`는
    링크 스팬마다 문단의 모든 줄을 도는데 밴드를 그 자리에서 걷으면 (스팬 × 줄)만큼
    `CTRunGetAttributes` 브리징을 치른다 — **옮겨진 run이 하나도 없어도** 그렇다. 줄 캐시
    (`cachedLines`) 옆에 줄별 밴드를 같이 두고, 글자 위치 run이 없는 문단(대다수)은 속성 run
    한 번 훑기로 **CTRun 전수 순회 자체를 건너뛴다**(`glyphOffsetBands(ofLines:in:)`). 실측
    (Helvetica 10pt, median): `hyperlinkRegions` 40스팬 ~13줄 1.16 → 0.74ms, 120스팬 ~40줄
    4.02 → 2.91ms, 오프셋이 섞이면 1.39 → 0.89 / 4.79 → 3.39ms; `textLineRegions`도
    ~13줄 0.61 → 0.52ms, ~40줄 2.11 → 1.86ms. 스팬 1개짜리 표 셀은 걷는 횟수가 같아
    변화가 없다(0.034ms 그대로) — 이 비용은 **본문 문단**에서 난다. 건너뛰기 판정과 밴드
    수집은 `offset != 0`이라는 **같은 술어**를 써야 한 쪽만 0을 옮겨진 run으로 세지 않는다.
  - **자격을 넓혔으면 블록 링크 폴백도 같이 좁힌다** (R63의 `.text` 축, 리뷰 2차):
    `blockLevelURL`이 `.text`에서 위치를 안 보고 URL을 돌려주면 넓어진 세로 띠가 이웃
    블록과 겹치면서 **위쪽 글자 위의 탭이 아래쪽 블록의 링크를 연다**(실측: 10pt 링크 블록
    y=100·116에서 y=107 탭이 아래쪽 URL). 프레임 **밖**에서는 `textPaints`로 실제 칠을
    확인한 뒤에만 폴백한다 — 프레임 안은 종전대로 조판 없이 통과시켜 R55의 탭당
    framesetting을 되살리지 않는다. **컨테이너가 아닌 종류 전부가 같은 게이트를 탄다**:
    글자가 없는 `.image`·`.shape`는 프레임에서 멈춘다(자격은 테두리 stroke 띠까지 넓지만
    방출은 `block.frame` 하나뿐이다 — 그 띠에서 폴백하면 방출된 적 없는 URL이 열린다).
  - **선택 하이라이트(`selectionRect`)는 그대로 둔다** — 한글도 안 옮긴다 (2026-09-14
    실측: `CharShape` 픽스처의 '글자위치 30' 줄만 선택하면 하이라이트 상단이 이웃 줄들과
    **같은 격자**(81px 간격)에 있고 글리프만 그 안에서 7px 내려간다). 그래서 "선택
    하이라이트와 같은 정의"였던 `textLineRegions`가 여기서 갈린다 — 보이는 상자는 줄
    상자, 칠 커버리지는 잉크다.
  - **밴드의 가로 범위는 잉크다 — 진행 폭이 아니다** (#200 리뷰 — `CTRunGetImageBounds(run,
    nil, 전체)`, nil 컨텍스트면 줄 원점 기준). 진행 폭(`CTRunGetPositions` min/max +
    `CTRunGetTypographicBounds`)은 두 가지로 틀렸다 (2026-09-14 실측, Helvetica 10pt):
    ① **잉크 없는 진행 폭을 덮는다** — 꼬리 공백은 줄 상자(`selectionRect`)가 빼는데
    밴드는 품어 `LINK   `의 밴드가 22.2가 아니라 30.6까지 갔고, 공백뿐인 run(줄 상자 폭
    0)이 8.3 폭의 밴드를 냈으며, 탭(글자 모양 속성으로 방출되므로 글자 위치도 실린다)의
    21.3 진행 폭도 들어갔다 — 그 빈 띠가 링크로 눌리고 전경 글자가 뒤 층의 보이는 링크를
    거짓으로 가린다(R54). ② **장평(글꼴 매트릭스)이 빠진다** — `CTRunGetPositions`는 매트릭스
    **적용 전** 좌표(0…22.2), `CTRunGetTypographicBounds`는 적용 후 폭(12.5), 이미지 경계는
    적용 후 잉크(0.4…11.1)를 주므로 장평 50% run의 밴드가 줄 머리에서는 잉크의 두 배였고
    **줄 중간에서는 엉뚱한 열 위에 섰다** (40자 뒤 `LINK`: 잉크 266.8…277.9인데 밴드
    533.6…549.2 — 실제 x = a × position). 렌더러가 `ctx.textMatrix = CTRunGetTextMatrix(run)`
    으로 positions를 run 공간에서 쓰는 것과 같은 사실이다. 기울임 근사 매트릭스의 오버행은
    반대로 이미지 경계만 품는다. **낱말 사이는 줄 상자와 같은 기준으로 덮는다**: 시각 순서로
    잇닿은 같은 오프셋·같은 링크의 run을 한 밴드로 묶고 사이에 낀 잉크 없는 run(공백·탭)은
    진행 폭(`CTLineGetOffsetForStringIndex`, 매트릭스 적용 후)으로 다리를 놓는다 — run 하나
    안의 공백만 품으면 폰트 폴백·글자 모양·스크립트 슬롯이 run을 가르는 자리(`홈페이지
    바로가기`는 세 run, `CharShape` 픽스처 '글자위치 30' 줄도 HCRBatang 세 run)마다 옮겨진
    링크의 낱말 사이가 히트 불가가 되고 claim에 7.24pt 구멍이 나 뒤 층 링크가 열린다(#200
    리뷰 검증). 묶음 앞뒤의 잉크 없는 run은 버린다(꼬리·머리 공백, 공백뿐인 묶음은 밴드
    없음). 링크가 다른 run은 묶지 않는다 — 양방향 줄에서 남의 잉크를 가져가지 않으려면
    `belongs(to:)`가 묶음의 run 범위 **전부**를 스팬에 대야 한다. 개체 run(run delegate)은
    `drawRun`이 아니라 개체 명령이 그려 오프셋으로 옮겨지지 않으므로 묶음을 끊는다. 밴드의
    세로는 종전대로 줄 상자 높이를 오프셋만큼 옮긴 것이다.
  - **자격의 세로 여유는 줄 높이 + 최대 |오프셋|이다** (#200 리뷰, `textBounds`): 밴드는
    줄 상자를 오프셋만큼 옮긴 것이고 줄 상자 자체가 프레임 아래로 줄 높이만큼 샐 수 있으니
    **합**이 상위집합이다. 줄 높이만 주면 오프셋이 그보다 큰 글리프 위의 탭이 rect 판정에
    닿기도 전에 블록 단계에서 기각된다 (#200 리뷰 실측, 당시 첨자 상수 0.67배·0.33em 기준:
    Helvetica 10pt·줄 높이 10에서 오프셋 12부터 `hit`이 nil; 6.7pt 글꼴에 13.3이면 밴드 y
    87.2…93.9가 자격 93.3…116.7 밖 — #204 뒤의 같은 조합은 6.4pt 글꼴에 14.4). 파싱 문서에서
    닿는 조합이다 — 첨자(`applySuperscript`, 0.64배 글꼴·+0.44em)는 기존
    `glyphBaselineOffset`에 **누적**하고 글자 위치는 ±1.0×크기까지다(`faceLocation`은 Int8).
    조판 없이 속성 run을 키별로 한 번씩(`enumerateAttribute` 두 번, `longestEffectiveRange
    NotRequired`) 훑어 줄 높이와 |오프셋|을 구해 R55의 탭당 framesetting을 되살리지 않는다 —
    `enumerateAttributes` 한 번으로 합치면 run마다 사전을 브리징해 2~4배 느리다(600셀 × 3run
    0.95 → 2.07ms). 옮겨진 run이 있으면 **가로 여유도** 글꼴 줄 높이로 준다: 밴드가 잉크
    경계라 기울임 근사(`matrix.c += 0.22`)·이탤릭 `f`의 오버행이 진행 폭(rect 폭 × 1.06) 밖으로
    나가는데(Times 10pt `fff` 자연 폭 프레임: 잉크 110.645 vs 자격 110.207) 그 몫은 줄 높이
    안이다. `textBounds`는 `hitEligibleFrame`·컨테이너 자격(`paintedRects(for:)`의 텍스트
    항목)·`textPaints` 게이트 셋이 공유하므로 셋이 함께 넓어진다 — 자격은 넓어도 되고 claim은
    여전히 정밀하다.
  - **자격은 종류가 아니라 방출 술어로 가른다** (#200 리뷰, `HwpBlockContentWalker.plainText`):
    payload 없는 `.text`·`.table`·`.textbox`·`.footnote` 블록은 `plainCommands`가 모두
    `block.attributedString`을 텍스트로 그리는데, 자격은 `.text`에만 `textBounds`를 주고
    나머지는 `paintedRects(for:)`가 payload 없이 프레임으로 접혀 프레임 밖으로 옮겨진 링크
    글리프가 스팬 기하 확인 전에 기각됐다. 방출(`plainCommands`)·선택(`walkText`의 nil
    분기)·자격·블록 링크 폴백(`nonContainerBlockLevelURL`)이 그 술어 하나를 공유한다. 현재 파지네이터는 payload 없는 `.table`·`.footnote`를 만들지
    않고 payload 없는 `.textbox`는 수식(eqed) 블록뿐이지만(링크 없음), `HwpHitTester`
    주석·`walkText`가 "분할된 표/글상자 조각"을 계약으로 두므로 자격도 같은 계약을 따른다.
  - **프레임 밖 칠해진 글자는 링크가 없어도 그 블록이 claim한다** (R53의 텍스트 축, #200 리뷰
    2차): `hit(page:point:)`의 프레임 밖 경로가 링크만 확인하고 없으면 아래 블록으로 내려가면,
    글자 위치·slight-overflow로 프레임 밖에 그려진 **보이는 전경 글자 위의 탭이 그 밑에 숨은 뒤
    블록의 링크를 연다**(실측: 링크 없는 문단의 −10pt 글리프가 아래 링크 블록 프레임 안에
    놓이면 어느 페인트 순서에서든 뒤 URL이 열렸다). 각주가 `paintsContent`로 claim하듯 텍스트
    블록(`plainText` 술어)은 `textPaints`로 칠을 확인한 뒤 프레임 안과 같은 종류별 답
    (`ownHit`)을 돌려준다 — 자격 영역의 빈 띠는 종전대로 아래 블록 몫이다. payload가 있는
    표·글상자의 프레임 밖 자손 칠은 여전히 claim하지 않는다(별도 격차). **게이트는 조판
    없이 좁힌다** (`mayPaintOutsideFrame`, R55): 텍스트 블록의 자격 영역이 곧 `textBounds`라
    `textPaints`의 rect 게이트가 이 경로에서는 공허하고, 그대로 두면 탭마다 자격 안 프레임
    밖의 링크 없는 모든 이웃 문단을 framesetting한다 (헌법주석 5쪽 격자 탭 17,750건 실측:
    p90 0.21 → 1.41ms, 총 7.4 → 13.9s; 800자 문단 framesetting 13~15ms). 잉크가 프레임 밖에
    놓이는 상한을 축마다 속성만으로 낸다 — **위·아래**는 첫 줄 baseline이 프레임 상단 +
    0.85 × 기본 글자 크기(`baselineAnchor`)라 잉크가 `글꼴 ascent − 0.85 × 기본 크기`만큼
    위로(상대 크기 170%의 Helvetica는 4.0pt, 10/10은 0), `descent − 0.15 × 기본 크기`만큼
    아래로(10/10은 0.8pt) 새고 거기에 글자 위치가 옮긴 몫(`glyphOffsetReach`, 위·아래 따로 —
    각주 참조 번호만 있는 10pt 본문은 위 2.1pt)을 더한다(`verticalInkReach`); **옆**은
    slight-overflow **한 줄**일 때만(`slightOverflowLineMetrics`, CTLine 하나 ~2ms) 또는
    옮겨진 run의 기울임 오버행 여유(글꼴 줄 높이) 안일 때만. 캐시 높이가 짧아 **줄 상자**가
    새는 몫은 잉크가 아니라 종전처럼 claim하지 않는다. 게이트 뒤 실측 p90 0.27ms·총 8.6s로
    claim 없던 때(7.4s)에 가깝고, 첨자가 빽빽하고 링크는 없는 쪽(300~304)에서도 p99 0.30 →
    1.10ms·max 4.6 → 6.9ms(리뷰 검증 실측)라 한 프레임 안이다. 남은 작은 격차 둘: 첨자 밴드는
    줄 상자를 옮긴 것이라 프레임 위로 나간 몫에 잉크가 없어도 claim한다(줄 간격 100%에서 첨자
    폭 × ≤2.7pt가 앞 문단 링크를 가린다 — 줄 상자 기준 claim(R54)의 값), 위/아래 띠의 탭은
    첨자가 어느 줄에 있든 문단 전체를 framesetting한다.
  - **렌더러가 안 그리는 run은 밴드를 내지 않는다** (#200 리뷰 2차): 개체 run(delegate)에 더해
    한 줄 끝 표식 run(`hwp.lineBreak`)도 묶음을 끊는다 — `drawRun`이 그 글리프를 건너뛰므로
    (#146) 공개 키를 함께 실은 입력에서 HY 계열 폰트의 U+000A 잉크가 보이지 않는 밴드가 되면
    안 된다. 조판 자체는 표식 run에 오프셋을 안 싣는다(`lineBreakAttributes` 허용 목록).
  - **문단 높이(줄 상자)는 키우지 않는다**. 넓히는 것은 자격·커버리지 영역뿐이다.
- 장식 선은 글리프가 아니라 **줄 원점** 기준이다 — `glyphBaselineOffset`(글자 위치·
  첨자 합산)이 글리프만 옮겨도 선은 제자리다. 글자 위치는 한글도 같다(2026-09-09 실측:
  `hh:offset` 50으로 글리프가 5pt 내려가도 세 선 모두 같은 y). **첨자만 예외이고
  선마다 다르다** (#179, 2026-09-15 한글 12.30 PDF 실측 — 함초롬바탕·Apple SD 두 글꼴,
  10·20pt, 위/아래 첨자 × 취소선·가운데·아래·위 밑줄 × 글자 위치 50 동반):
  - 취소선·글자 가운데 밑줄은 **첨자로 옮겨진 베이스라인 + 보통 글자 취소선 높이(0.35 × 기본
    크기) × 89/140** (`HwpRenderTuning.Text.scriptStrikethroughScale`, #258 — 10pt 위 첨자: 4.32 위 +
    2.28 = 6.60 위, 장치 0.12pt 양자화, 첨자 단독 표본은 4.44 — 아래 첨자: 1.20 아래 + 2.28 = 1.08 위).
    #179 때는 10·20pt 표본이라 이것을 줄어든 크기 × 0.35(곧 0.64배)로 읽었고, 두 배율의 차(10pt
    0.015pt)는 장치 좌표 안이었다. #258이 한글 12.30.0(6523) PDF를 8–250pt로 넓혀 다시 쟀다 —
    `targetProgram`만 `HWP201X`·`HWP200X`로 바꾼 합성 문서의 글꼴 10종 × 22단 위·아래 첨자 실선
    취소선·글자 가운데 밑줄·상대 크기 50·200%·글자 위치 ±30%·한 줄 섞임·슬롯 섞임 1,324표본에서,
    한글이 다시 저장한 줄 캐시 베이스라인 Y0(HWPUNIT)로 선 중심의 장치 행이
    ⌊(Y0 ∓ 첨자 이동 − ⌊89B/400⌋ + 10) ÷ 12⌋(B = 기본 크기 HWPUNIT, 쪽 절대 격자 #252)와 전부 같다
    (보통 선은 같은 문서에서 정확히 0.35B). 89/400 = 0.64 × 89/256 — 첨자 글자 크기에 0.35를 8비트
    고정소수점으로 곱한 값으로 읽힌다. 연속 배율 0.636이면 262표본, 0.64면 802표본이 어긋난다.
    선 모양 5종은 같은 중심 둘레에 보통 글자와 같은 무늬로 놓이고, 변경 추적 삭제선(60–250pt)·위 첨자
    안의 각주 참조 번호(40·100·200pt)도 같은 자리다. 우리는 버림 없이 0.2225 × 기본 크기를 쓴다.
    글자 위치 몫은 따라가지 않는다 — 첨자 + 위치 50 run에서도 첨자만 준 자리 그대로다.
  - 글자 아래 밑줄·글자 위 밑줄은 첨자에도 **원래 베이스라인**에, 크기는 **첨자 축소 전
    값**(−0.17 × 10 / +0.87 × 10)으로 그린다 — 밑줄은 줄 단위(#226)라 첨자 run의 기본 크기가
    줄 상자·줄 글자 크기에 드는 것으로 성립한다 (기본 40pt 위 첨자 무장식 run이 든 줄은 40pt
    상자·1.56pt).
  - **선 두께는 네 선 모두 축소 전 기본 크기의 장치 단위 획**이다 (#252 — 첨자 run의 선도 10pt
    3u = 0.36pt = 본문; 축소 크기 6.36pt로 재면 2u).
  그래서 첨자 이동량은 합산 키와 별도로 `hwp.scriptBaselineOffset`(첨자 몫만, 양수 = 위)
  에도 실린다 (`applySuperscript`·`applySubscript`가 둘 다 누적) — 합산 키에서 두 몫을
  되돌려 가를 수 없어서다. 각주·미주 참조 번호의 올림은 이 키에 싣지 않는다 (#256 — 한글은
  번호의 선을 번호가 놓인 글자 모양 자리에 그린다). 렌더러는 취소선 경로만 이 키를 더하고, 크기는 선마다 글자 모양
  기본 크기(`hwp.baseFontSize` — 상대 크기·첨자 축소 전, #226)에서 잰다 (종전 `spaceTargetSize`
  는 슬롯 상대 크기를 반영해 기본 40pt·50% run의 선을 20pt 자리에 그렸다). 글리프·기하 질의·서식 복사는
  종전대로 합산 키만 본다(`HwpSelectionRTF`는 `hwp.*` 일괄 제거로 첨자 키를 버리므로
  이중 적용이 없다). 실물 근거는 `script-decorations` 픽스처 쌍 + PDF 좌표 핀
  (`FixtureDecorationLineRenderTests+Script` — 첨자 취소선·가운데 밑줄도 한글 좌표
  117.12·138.72·149.16·170.76·261.12에 0.3pt 안으로 핀, #204에서 첨자 글리프 자체를
  0.64배·0.44em·0.12em으로 맞춘 뒤)과, 두 배율을 가르는 50–160pt의 `script-strikethrough-large` 쌍
  (`+ScriptLarge` — 우리 렌더의 12선이 한글 쪽 좌표와 0.12pt 안(최대 0.105pt), 0.64배면 0.12–0.30pt)이다.
- 키 큰 인라인 개체 줄에서 글자 아래 밑줄이 개체 하단(= 줄 상자 바닥)에 남는 실물(공공누리)은
  별도 보정이 아니라 **줄 단위 밑줄 규칙의 한 경우**다 (#226) — 개체가 줄 상자를 정한 줄의 상자
  바닥이 곧 개체 하단이다. 종전에는 원점을 `0.15 × 개체 높이`만큼 되돌리는 보정
  (`underlineReturnDrop`, 삭제됨)을 두고 그 원점에서 다시 run 크기 × 0.17을 내려 상자 바닥 몫을
  두 번 셌다 (10pt 글자 + 40pt 개체 줄: 한글 −6.12~−6.24pt, 종전 −7.70pt). 개체가 상자를 정한
  줄의 상자는 개체 **바깥 상자**(개체 + 바깥 여백)라 바깥 여백이 있으면 밑줄은 개체 아래로 그
  여백만큼 떨어진다 (위 7·아래 3pt의 20pt 그림: 밑줄 −4.68·위 밑줄 +25.68pt). 글자 위 밑줄은 반대쪽
  가장자리(상자 상단)에 붙는다 — 한글 12.30: 10pt 위 밑줄 + 40pt 그림·표 줄 +34.20pt(종전
  +8.70pt). 옛 보정에서 얻은 교훈 둘은 규칙에 그대로 녹아 있다: 아래쪽 보정을
  위쪽 밑줄에 걸면 글자 아래로 떨어지고(PR #175 리뷰 — 이제 두 선이 각자 상자의 반대
  가장자리를 쓴다), 개체가 글자보다 낮은 줄(10pt 글자 + 4·8·9·9.9pt 개체)은 상자가 글자 크기라
  밑줄이 글자 줄 자리다(PR #197 리뷰 — 상자 높이 `max(기본 크기, 개체 높이)`가 그대로 판정이다).
  가드는 `HwpBaselineAnchorTests.testUnderlineReferenceIsTheAnchorLineBox`·
  `HwpUnderlineReferenceTests`·`HwpDecorationLineGeometryTests+LineWide`.
- 변경 내용 추적: 삭제된 텍스트는 BodyText가 아니라 **ViewText 스토리지**
  (표시용 본문)에 있다 — `HwpFile.displaySectionArray`가 ViewText 우선으로
  렌더 본문을 고른다 (한글.app 동작). 표식은 PARA_RANGE_TAG (kind 16 삽입 /
  17 삭제)로 오고 `HwpTextRunBuilder`가 빨강 밑줄/취소선으로, 문단 왼쪽 변경
  막대는 `emitTrackChangeBars`가 페이지 캐시 직전에 조각마다 그린다. 두 경로가
  쓰는 빨강은 `CGColor.hwpTrackChange` 하나다 (위 "컨벤션"). 작성자별 색 구분은
  없음 (항상 빨강)
- 머리말/꼬리말 밴드 텍스트가 밴드 높이를 넘으면 본문과 겹칠 수 있다 (클립 없음)
- 각주의 표 134 bits 8-9 (한 페이지 안 다단 배열 방식) 미적용 — 항상 전체 폭 하단
- 표 셀/글상자 안 본문 문단의 각주 참조 (ext17) 위 첨자 번호는 미표시
  (각주 텍스트와 번호 자체는 정상 — HwpTableLayout 셀 조판이 마커 치환을
  받지 않는다). 표 134 번호 모양 0x80 (문자 반복)/0x81 (사용자 지정)과 쪽 번호
  userSymbol은 아라비아 폴백
- 단 나누기 (문단 헤더 columnType bit 3)와 홀/짝수 조정 (pageCT, 표 146) 미구현
  (쪽 나누기 bit 2는 구현). 구역 정의의 홀수·짝수 시작 (표 130 bits 20-21,
  `HwpSectionDefProperty.pageStartsOn`)은 **번호만** 건너뛴다 (#185) — 한글 12.30은
  빈 쪽을 끼우지 않고 새 구역 첫 쪽의 번호만 홀수/짝수로 옮기므로
  (`section-page-number-skip` 쌍: 물리 7쪽에 쪽 번호 1·3·4·6·7·9·10, PDF도 7쪽)
  `applySectionDef`가 `HwpSectionDef.firstPageNumber(continuing:)`로 이어지는 번호의
  홀짝이 어긋날 때만 1을 더하고 쪽은 추가하지 않는다. 사용자 지정 시작 번호
  (`pageStartNumber` > 0)는 종류를 보지 않고 그대로다 (한글 실측: `ODD` + 4 → 4).
  문서 첫 구역도 같은 규칙이라 짝수 시작 첫 쪽은 2다. 새 번호 지정 (nwno)의 보류
  리셋은 문단 배치 때 이 값을 덮는다 (컨트롤이 구역보다 늦다). 인쇄 시 빈 쪽 삽입
  여부는 확인 범위 밖이다. 각주 numberingMode == 2 (쪽마다 새로)에서 문단이
  페이지 경계 재시도로 밀리면 본문 위 첨자 번호가 재계산 전 값일 수 있다
- 쪽 번호 위치 (표 148)의 상/하 밴드 프레임이 없으면 (여백 0) 아래·위 여백의 가운데에
  붙인다 (#193, 위 쪽 번호 방출 항목) — 위로 제책의 제본 여백은 기하가 위 인셋 안으로
  클램프한 값(`HwpPageGeometry.topGutter`)이라 제본 여백이 쪽 높이를 넘는 잘못된
  문서에서도 그 가운데가 쪽 안이다 (PR 리뷰; 머리말 자리의 위 여백·꼬리말 여백은 아직
  안 접는다). 감추기 (표 145 pghd·표 130 구역 정의)의 머리말/꼬리말/쪽 번호
  비트만 적용되고, 바탕쪽/테두리/배경 비트는 해당 렌더가 없어 무시된다.
  용지 방향은 세로 저장 + 넓게 선언일 때만 축을 바꾼다 — 가로 픽스처를 확보하면
  한글 저장 규약을 실측해 확정할 것
- 단 종류 (일반/배분/평행)와 맞쪽 방향은 미세분화 — 밴드가 닫힐 때 항상 배분,
  방향은 왼쪽/오른쪽만; 다단 캐시 run(`placeCachedColumnRuns`)으로 단에 걸친 문단의
  각주는 여전히 마지막 조각의 쪽에 귀속된다 (흐름 분할은 #207부터 조각 단위 — 위
  "페이지/단 경계로 분할된 문단의 컨트롤" 항목; 줄 앵커가 있는 treatAsChar 개체는 세
  경로 모두 조각과 함께 간다, #164). 쪽 나눔 보호 규칙(`HwpParagraphSplitPolicy`)은
  1단 쪽 경계 실측이고 다단의 단 경계에도 같은 규칙을 적용하지만(미실측), 밴드를
  닫으며 첫 단 텍스트를 균등 재배치하는 `rebalanceColumnBand`는 규칙을 보지 않는다.
- `HwpPaginator`는 재진입 actor다 (base부터): `page(at:)`를 병렬로 직접 부르면
  같은 문단이 중복 배치될 수 있다 — `HwpDocumentActor.buildDocument`처럼
  순차 호출을 유지할 것
