# Hwp-Swift

> [hwp-swift.sboh.dev](https://hwp-swift.sboh.dev) · 문서:
> [CoreHwp (파서)](https://hwp-swift.sboh.dev/documentation/corehwp/) ·
> [HwpKit (뷰어·편집기)](https://hwp-swift.sboh.dev/documentation/hwpkit/)

> 본 제품은 한글과컴퓨터의 한글 문서 파일(.hwp) 공개 문서를 참고하여 개발하였습니다.

[![CI](https://github.com/sboh1214/hwp-swift/actions/workflows/ci.yml/badge.svg)](https://github.com/sboh1214/hwp-swift/actions/workflows/ci.yml)
[![CD](https://github.com/sboh1214/hwp-swift/actions/workflows/cd.yml/badge.svg)](https://github.com/sboh1214/hwp-swift/actions/workflows/cd.yml)

한글 문서 파일(.hwp·.hwpx)을 읽고 화면에 그리고 편집하는 Swift 패키지

## 설치

### 요구 사항

Apple 플랫폼(macOS 14+ / iOS 17+ / tvOS 17+ / watchOS 10+)은 추가 설치가
필요 없습니다 — 압축 해제에 SDK 내장 `Compression`을 씁니다.

Linux 등 그 외 플랫폼에서는 **zlib**이 필요합니다. 빌드에는 개발 헤더
(`apt install zlib1g-dev`, rpm 계열은 `dnf install zlib-devel`), 실행에는 zlib
런타임이 있어야 합니다. 공식 Swift 도커 이미지에는 이미 포함되어 있습니다.

### 스위프트 패키지 관리자

Xcode에서 ```File``` > ```Swift Packages``` > ```Add Package Dependency...``` 메뉴를 선택하세요.

또는 의존성을 아래와 같이 수동으로 추가합니다.

```swift
dependencies: [
    .package(url: "https://github.com/sboh1214/hwp-swift.git", .upToNextMinor(from: "0.19.0")),
],
```

> 이 저장소는 1.0 전까지 파괴 변경을 minor 버전에 싣습니다.
> `.upToNextMinor(from: "0.19.0")`은 `0.19.0..<0.20.0`만 허용하므로, minor 버전은
> [릴리스 노트](https://github.com/sboh1214/hwp-swift/releases)를 확인한 뒤 올리는 것을 권장합니다.

## 라이브러리 구조

![Structure](https://github.com/sboh1214/hwp-swift/blob/main/.github/structure/Structure.png)

## 지원 범위와 테스트 자료

CoreHwp는 binary HWP를 해석합니다. 파싱 실패는 `HwpError`로 반환하고, 아직 완전히
해석하지 못한 record/control은 raw payload를 보존합니다.

HWPX(OWPML, `.hwpx`)도 읽습니다 — 같은 `HwpFile` 진입점이 파일 선두 바이트로
HWP(OLE)/HWPX(ZIP)를 자동 감지해 동일한 문서 모델로 변환하므로, 뷰어 타깃은
두 포맷을 구분 없이 렌더합니다. 1차 지원 범위는 본문 텍스트·글자/문단 모양·
스타일·구역/쪽 설정·단·표·그림·쪽 번호 위치·머리말/꼬리말·각주/미주·
새 번호/쪽 감추기/책갈피/찾아보기 표식·OLE 개체(내장 차트)·글머리표·문단 번호와
개요 번호이고, 그 밖의 요소(도형·수식·글상자·홀/짝수 조정 등)는 진단
(`HwpFile.parseDiagnostics()`)에 남기고 건너뜁니다.

자세한 reader 지원 범위는 [Sources/CoreHwp/AGENTS.md](Sources/CoreHwp/AGENTS.md),
fixture 기준과 확보 현황은
[Tests/CoreHwpTests/Fixtures/README.md](Tests/CoreHwpTests/Fixtures/README.md)와
[Tests/CoreHwpTests/HwpxFixtures/README.md](Tests/CoreHwpTests/HwpxFixtures/README.md)를
참고하세요.

뷰어 타깃(`HwpKitCore` / `HwpKitNative` / `HwpKit`)은 SwiftUI 문서 뷰, 문서 내
검색(`HwpSearchController` + `HwpSearchBar`), 개요·책갈피 탐색 목록
(`HwpDocumentMetadata.outline`), PDF 내보내기(`HwpPDFExporter`), 쪽 축소판
(`HwpPageThumbnails`)을 제공합니다. PDF·축소판·검색 하이라이트 모두 화면 렌더와
같은 조판을 씁니다.

### 편집

`HwpKit`의 `HwpDocumentEditorView`는 `.hwp`와 `.hwpx`를 화면에서 고치고 같은 포맷으로
저장합니다. 편집기(`HwpDocumentEditor`)는 앱이 소유하고, 화면과 서식 막대에 같은 것을
넘깁니다.

```swift
import HwpKit
import HwpKitCore
import SwiftUI

struct EditorScreen: View {
    let url: URL
    @State private var editor: HwpDocumentEditor?
    @State private var saveError: String?

    var body: some View {
        VStack(spacing: 0) {
            if let editor {
                HwpEditorToolbar(editor: editor)
                HwpDocumentEditorView(editor: editor)
                Button("저장") {
                    Task {
                        do {
                            try await editor.save(to: url)
                            saveError = nil
                        } catch {
                            saveError = error.localizedDescription
                        }
                    }
                }
                .disabled(!editor.hasUnsavedChanges)
                if let saveError {
                    Text(saveError)
                }
            }
        }
        .task {
            editor = try? await HwpDocumentLoader().loadEditor(from: url)
        }
    }
}
```

| 됩니다 | 아직 안 됩니다 (원본대로 보존) |
|---|---|
| 본문과 표 셀의 글자 입력·삭제, 한글 조합 입력 | 표 만들기·행과 열 바꾸기 |
| 문단 나누기·합치기, 여러 문단 선택 삭제·교체 | 그림 넣기 |
| 복사·잘라내기·평문 붙여넣기 | 글상자·각주·머리말 안의 글자 |
| 굵게·기울임·밑줄·취소선·크기·색, 문단 정렬 | 변경 추적 |
| 실행 취소·다시 실행, 새 빈 문서 | `.hwp` ↔ `.hwpx` 변환 저장 |

한 셀 안에서는 글자를 골라 고칩니다. 선택이 셀을 넘으면 표를 통째로 고른 것이 되어, 서식은 모든
셀에 적용되고 지우면 표가 지워집니다. 실행 취소로 되돌릴 수 있습니다.

저장은 원본 파일에서 고친 문단만 바꿔 씁니다. 라이브러리가 해석하지 못하는 내용도 그대로
남고, 편집하지 않고 저장하면 내용이 원본과 같습니다. 표시용 본문(ViewText)이 따로 있거나
손상돼 일부 문단을 읽지 못한 문서는 저장하면 내용을 잃을 수 있어 이유를 알리고 읽기 전용으로 엽니다.

파일 안의 미리 보기 글과 그림은 새로 만들지 않습니다. 한글에서 다시 저장하기 전까지 파일
탐색기의 미리 보기에는 편집 전 모습이 보일 수 있습니다.

### 라이브러리와 앱의 경계

경계는 **바이트와 컴포넌트는 라이브러리, 호스트 chrome과 정책은 앱**입니다 —
검색 바처럼 호스트가 놓은 자리만 차지하는 컴포넌트는 제공하지만, 저장 패널·
인쇄·공유 UI와 Cmd+F 같은 전역 단축키는 앱이 정합니다. 문서 뷰가 포커스를 가진
동안의 PageUp/Down·Home/End 쪽 이동은 뷰가 직접 해석하지만, 전역 단축키가 아니라
first responder 한정이라 같은 경계 안입니다
(`HwpDocumentView(isKeyboardPageNavigationEnabled:)`로 끕니다). 개요 목록·축소판
그리드처럼 행 레이아웃과 플랫폼 chrome 분기가 붙는 목록 UI도 앱 몫입니다 —
재료(탐색 목록·비트맵)까지가 라이브러리입니다. 배선 예시는
[Sample/README.md](Sample/README.md)에 있습니다.

## 폰트

본 라이브러리는 **폰트를 동봉하지 않습니다.** HWP 문서가 지정한 글꼴은 실행 기기에
설치된 폰트로 해석하고, 없으면 명조/고딕 계열 시스템 폰트로 폴백합니다.

재현도를 높이려면 한글과컴퓨터가 무료 배포하는 **함초롬체**를 사용자가 정식 경로로
직접 설치하십시오. 시스템 폰트 디렉터리에 설치된 함초롬체는 별도 설정 없이 사용됩니다.

한컴오피스 앱 번들 안의 폰트(`Contents/Resources/Hnc/Shared/TTF/`)는 **기본적으로
사용하지 않습니다.** 그 디렉터리에는 한컴이 자사 오피스 안에서 쓰도록 라이선스받은
타사 폰트(Monotype·한양정보통신·윤디자인 등)가 섞여 있어, 제3자 앱이 아무 선택 없이
로드하는 것이 라이선스 범위 밖일 수 있기 때문입니다. 한글.app과의 실물 대조처럼
필요한 경우에만 opt-in 합니다.

```bash
HWP_HANCOM_FONTS=1 swift test
```

코드에서 직접 켜려면 `HwpFontResolver(usesInstalledHancomFonts: true)`를 씁니다.
켠 뒤 해당 폰트들의 라이선스 준수는 켠 쪽 책임입니다.

## 기여

[CONTRIBUTING.md](https://github.com/sboh1214/hwp-swift/blob/main/CONTRIBUTING.md)를 방문하세요.

## Special Thanks to

### edwardkim/rhwp

[edwardkim/rhwp](https://github.com/edwardkim/rhwp)의
[`hwp_spec_errata.md`](https://github.com/edwardkim/rhwp/blob/devel/mydocs/tech/hwp_spec_errata.md)는
공식 HWP 5.0 공개 문서와 실제 binary 동작이 다른 지점을 확인하는 데 큰 도움을 주었습니다.
CoreHwp는 이 정오표와 sample 분석을 보조 근거로 삼아 record layout, control payload,
bit field 해석을 검토하되, XCTest fixture는 실제 한글과컴퓨터 프로그램으로 생성하거나
재저장한 `.hwp`를 기준으로 유지합니다. 세부 대조 기록은
[Documentation/ErrataAudit.md](Documentation/ErrataAudit.md)에 정리했습니다.

## Trademark

"한글", "한컴", "HWP", "HWPX"는 주식회사 한글과컴퓨터의 등록 상표입니다. 본 프로젝트는 한글과컴퓨터와 제휴, 후원, 승인 관계가 없는 독립적인 오픈소스 프로젝트입니다.

"Hangul", "Hancom", "HWP", and "HWPX" are registered trademarks of Hancom Inc. This project is an independent open-source project with no affiliation, sponsorship, or endorsement by Hancom Inc.

## 라이센스

본 라이브러리는 LGPL 라이센스를 따릅니다.

본 라이브러리의 이름, 주소, 그리고 저작자를 표기하여 주십시오.

스위프트 패키지 매니저와 같이 본 라이브러리를 일체의 변경 없이 의존성으로서 사용한다면 코드 공개의 의무가 없습니다.

![GitHub](https://img.shields.io/github/license/sboh1214/hwp-swift)
