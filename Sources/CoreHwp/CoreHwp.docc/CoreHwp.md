# ``CoreHwp``

HWP 5.0 바이너리 문서(.hwp)와 HWPX 문서(.hwpx)를 읽는 Swift 파서입니다.

## Overview

CoreHwp는 OLE 컨테이너의 FileHeader·DocInfo·BodyText 등 주요 스트림을
해석해, 한컴이 공개한 ‘한글 문서 파일 형식 5.0’의 레코드 구조를 바탕으로
모델 트리를 구성하는 파서입니다. HWPX(OWPML, ZIP+XML) 문서는 같은
진입점이 선두 바이트로 자동 감지해 동일한 모델로 변환 파싱하므로, 호출 측은
두 포맷을 구분할 필요가 없습니다. Apple 플랫폼뿐 아니라 Linux에서도
동작하므로 CLI·서버에서도 쓸 수 있습니다.

이 모듈의 공개 API는 읽기만 합니다. 문서를 고쳐 저장하려면 HwpKitCore의
`HwpDocumentEditor`나 HwpKit의 `HwpDocumentEditorView`를 사용하십시오. 모델 값을 바꿔
파일로 내보내는 기능은 없습니다 — 모델이 담지 못하는 내용을 잃기 때문입니다.

모든 읽기는 ``HwpFile``에서 시작합니다. 파싱 오류가 발생하면
``HwpError``를 던지고, 아직 완전히 해석하지 못한 레코드는 원본
페이로드를 보존합니다.

```swift
import CoreHwp

let hwp = try HwpFile(fromPath: "sample.hwp")
print(hwp.fileHeader.version)      // 파일 버전
print(hwp.docInfo.idMappings)      // 글꼴·글자 모양·문단 모양 정의
for section in hwp.displaySectionArray {
    for paragraph in section.paragraph {
        // 구역(HwpSection) → 문단(HwpParagraph) 순회
    }
}
```

메모리 사용을 줄일 때는 ``HwpLoadOptions``의 `.viewer` 프리셋을 사용하고,
적대적 입력에 대한 자원 한도는 ``HwpReadLimits``로 설정합니다. 화면 렌더링이
필요하면 뷰어 타깃 `HwpKit`을 참고하십시오.

## Topics

### 시작하기

- ``HwpFile``
- ``HwpError``
- ``HwpUnsupportedFeature``
- ``HwpLoadOptions``
- ``HwpReadLimits``
- ``HwpParseDiagnostic``

### 문서 스트림

- ``HwpFileHeader``
- ``HwpDocInfo``
- ``HwpSection``
- ``HwpSummary``
- ``HwpPreviewText``
- ``HwpPreviewImage``
- ``HwpBinaryData``

### DocInfo — 문서 공통 속성

- ``HwpDocumentProperties``
- ``HwpIdMappings``
- ``HwpCompatibleDocument``
- ``HwpCompatibleDocumentTarget``
- ``HwpLayoutCompatibility``

### DocInfo — 글꼴·모양·스타일 정의

- ``HwpFaceName``
- ``HwpCharShape``
- ``HwpParaShape``
- ``HwpStyle``
- ``HwpBorderFill``
- ``HwpBullet``
- ``HwpNumbering``
- ``HwpTabDef``
- ``HwpBinData``

### 본문 — 문단

- ``HwpParagraph``
- ``HwpParaHeader``
- ``HwpParaText``
- ``HwpChar``
- ``HwpParaCharShape``
- ``HwpParaLineSeg``
- ``HwpListHeader``

### 본문 — 컨트롤·구역 설정

- ``HwpCtrlHeader``
- ``HwpSectionDef``
- ``HwpPageDef``
- ``HwpTable``
- ``HwpCaption``
- ``HwpShapeControl``
- ``HwpListControl``
- ``HwpFieldControl``
- ``HwpHyperlink``
- ``HwpColumn``
- ``HwpOtherControl``

### 스트림·컨트롤 식별자

- ``HwpStreamName``
- ``HwpCtrlId``

### 공통 값 타입

- ``HwpVersion``
- ``HwpColor``
