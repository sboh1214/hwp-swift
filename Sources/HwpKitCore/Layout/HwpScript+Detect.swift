import Foundation

public extension HwpScript {
    /// 한글의 글자 모양 언어 항목 — Unicode의 Script 속성과는 다르다.
    /// 한글 12.30 PDF 실측 (#261, 2026-10-13): 언어별 상대 크기를 달리한 문서를
    /// 한글·MS 워드 호환 모드로 내보내 글자 크기를 비교했다. 기호에는 그리스·키릴·
    /// 인도계 문자·태국 문자와 전각/반각 문자도 들어간다. 뒤 빈칸의 배정은 별도 규칙이다.
    static func detect(from scalar: Unicode.Scalar) -> HwpScript {
        switch scalar.value {
        case 0xAC00 ... 0xD7AF,
             0x1100 ... 0x11FF,
             0x3130 ... 0x318F,
             // 한글 자모 확장 A/B (반각 자모는 아래 기호 슬롯)
             0xA960 ... 0xA97F,
             0xD7B0 ... 0xD7FF:
            .korean
        case 0x4E00 ... 0x9FFF,
             0x3400 ... 0x4DBF,
             // CJK 호환 한자·비-BMP 확장 (R33 #2)
             0xF900 ... 0xFAFF,
             0x20000 ... 0x2FA1F:
            .chinese
        case 0x3040 ... 0x309F,
             0x30A0 ... 0x30FF,
             // CJK 기호·호환 문자 중 한글이 일어 항목으로 그리는 예외 (#261).
             0x3005 ... 0x3006,
             0x3012 ... 0x3013,
             0x301E ... 0x301F,
             0x3231 ... 0x3232,
             0x3239,
             0x32A4 ... 0x32A8,
             0x32D0 ... 0x337F,
             0x33CD:
            .japanese
        // 히브리·아랍은 외국어지만 시리아·타나·인도계 등은 아래 기호 항목이다.
        case 0x0590 ... 0x06FF,
             0xFB1D ... 0xFDFF,
             0xFE70 ... 0xFEFF:
            .etc
        // 인용부호는 한글도 라틴 폭으로 조판한다 (noori 실물: '…부호'+')' 밀착)
        case 0x2018 ... 0x201F:
            .english
        case 0x0300 ... 0x04FF,
             0x0700 ... 0x0E7F,
             0x2000 ... 0x20CF,
             0x2100 ... 0x23FF,
             0x2460 ... 0x27BF,
             0x3000 ... 0x303F,
             0x3200 ... 0x33FF,
             0xFF00 ... 0xFFEF:
            // □도 기호다. noori PrvImage의 폭만으로 라틴이라고 추정했던 주석은
            // 언어별 크기가 같은 문서의 폰트 대체를 분류와 혼동했다 (#261).
            .symbol
        // 사설 영역(BMP·보충 플레인 15-16)은 사용자 정의 글자 슬롯이다 —
        // 문서의 사용자 글꼴/장평/자간이 적용돼야 한다 (R35 #3)
        case 0xE000 ... 0xF8FF,
             0xF0000 ... 0xFFFFD,
             0x100000 ... 0x10FFFD:
            .user
        default:
            .english
        }
    }
}
