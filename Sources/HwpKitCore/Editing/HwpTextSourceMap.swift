import CoreHwp
import Foundation

/// 문단 조판 문자열(UTF-16)과 모델 WCHAR 스트림의 자리 대응.
///
/// 둘은 길이가 다르다 — 번호 라벨은 모델에 없고, 8 WCHAR짜리 제어 문자는 글자 하나(또는
/// 번호 텍스트)로 나오며, 문단 끝(13)·하이픈(24)은 조판 문자열에 없다. 줄 끝에서 보이는 하이픈의
/// "-"도 그릴 때만 붙으므로 자리를 차지하지 않는다. 대응표는
/// `HwpTextRunBuilder.build`가 쓰는 방출 함수를 같은 순서로 불러 만든다 — 규칙을 따로 적으면
/// 조판이 바뀔 때 캐럿만 조용히 어긋난다. 길이가 `build`의 결과와 같다는 것은 픽스처 전 문단
/// 대조(`HwpTextSourceMapFixtureTests`)가 지킨다.
package struct HwpTextSourceMap: Sendable {
    /// 한 가지 규칙으로 대응하는 구간. 구간들은 두 축 모두에서 빈틈없이 이어진다.
    package struct Segment: Hashable, Sendable {
        package enum Kind: Hashable, Sendable {
            /// 문단 번호 라벨·글머리표와 뒤 빈칸 — 모델 글자가 없다
            case heading
            /// WCHAR 하나가 글자 하나인 구간 (한 줄 끝·묶음 빈칸·짝 없는 대리 문자 포함)
            case text
            /// 대리 쌍 — 폭은 같지만 가운데에 캐럿을 둘 수 없다
            case surrogatePair
            case tab
            /// U+FFFC 하나 또는 치환 텍스트로 나온 제어 문자. 서수는 extended만 있다
            case control(ordinal: Int?)
            /// 조판 문자열에 없는 글자 (문단 끝 13, 하이픈 24)
            case dropped
            /// 빈 줄·빈 문단을 세우려고 조판이 넣은 빈칸
            case anchor
        }

        package let kind: Kind
        package let output: Range<Int>
        package let wchar: Range<Int>
    }

    package let segments: [Segment]
    /// 조판 문자열 — 화면의 조각이 정말 이 문단에서 나왔는지 대조하는 데 쓴다.
    package let outputText: String
    package let outputLength: Int
    package let wcharLength: Int
    /// 캐럿의 첫 자리 — 맨 앞 구역·단 정의 뒤. 폭이 0이라 화면에서는 문단 처음과 같은
    /// 자리인데, 그 앞에 넣은 글자는 구역 정의보다 앞서게 된다.
    package let firstCaretOffset: Int
    /// 캐럿의 마지막 자리 — 문단 끝(13) 앞.
    package let lastCaretOffset: Int

    package init(
        paragraph: CoreHwp.HwpParagraph,
        builder: HwpTextRunBuilder,
        controlReplacements: [Int: HwpControlMarkerReplacement] = [:],
        number: HwpParagraphNumber? = nil
    ) {
        let chars = paragraph.paraText?.charArray ?? []
        var assembler = Assembler()
        assembler.appendHeading(of: paragraph, number: number, builder: builder)
        assembler.append(
            chars, of: paragraph, controlReplacements: controlReplacements, builder: builder
        )
        segments = assembler.segments
        outputText = assembler.text
        outputLength = assembler.output
        wcharLength = assembler.wchar
        let endsWithParagraphEnd = chars.last.map { $0.type == .char && $0.value == 13 } ?? false
        let last = max(0, assembler.wchar - (endsWithParagraphEnd ? 1 : 0))
        let definitions = chars.prefix { $0.type == .extended && $0.value == 2 }
        lastCaretOffset = last
        firstCaretOffset = min(
            definitions.reduce(0) { $0 + Int(builder.wcharLength(of: $1)) }, last
        )
    }

    // MARK: 자리 변환

    /// 조판 문자열 자리 → 캐럿을 둘 수 있는 WCHAR 자리. 라벨·대리 쌍·제어 문자 안쪽은 그
    /// 구간의 앞 가장자리로, 조판에 나오지 않는 글자 둘레는 그 글자 앞으로 붙는다.
    package func wcharOffset(forOutput output: Int) -> Int {
        clampedCaret(rawWcharOffset(forOutput: output))
    }

    /// WCHAR 자리 → 조판 문자열 자리. 제어 문자 안쪽은 그 앞, 문단 끝 뒤는 마지막 자리로
    /// 붙는다.
    package func outputOffset(forWchar wchar: Int) -> Int {
        let target = clampedCaret(wchar)
        guard let segment = firstSegment(where: { $0.wchar.upperBound > target }) else {
            // 스트림이 문단 끝(13) 없이 끝났다 — 뒤에 합성 앵커가 있으면 그 앞이다.
            if let last = segments.last, last.kind == .anchor {
                return last.output.lowerBound
            }
            return outputLength
        }
        guard segment.kind == .text else { return segment.output.lowerBound }
        return segment.output.lowerBound + max(0, target - segment.wchar.lowerBound)
    }

    /// `ordinal`번째 extended 제어 문자가 조판 문자열에서 차지한 범위.
    package func outputRange(ofControl ordinal: Int) -> Range<Int>? {
        segments.first { $0.kind == .control(ordinal: ordinal) }?.output
    }

    private func clampedCaret(_ offset: Int) -> Int {
        min(max(offset, firstCaretOffset), lastCaretOffset)
    }

    private func rawWcharOffset(forOutput output: Int) -> Int {
        // 경계에 걸친 자리는 앞 구간의 끝으로 읽는다 — 그 사이의 안 보이는 글자보다 앞이다.
        guard output > 0, let segment = lastSegment(startingBefore: output) else { return 0 }
        switch segment.kind {
        case .anchor, .heading:
            return segment.wchar.lowerBound
        case .text:
            return segment.wchar.lowerBound
                + min(output - segment.output.lowerBound, segment.wchar.count)
        case .surrogatePair, .tab, .control, .dropped:
            return output >= segment.output.upperBound
                ? segment.wchar.upperBound : segment.wchar.lowerBound
        }
    }

    /// 앞쪽 구간이 모두 거짓이고 뒤쪽이 모두 참인 조건의 첫 구간 (이진 탐색).
    private func firstSegment(where predicate: (Segment) -> Bool) -> Segment? {
        var low = 0
        var high = segments.count
        while low < high {
            let middle = (low + high) / 2
            if predicate(segments[middle]) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return segments.indices.contains(low) ? segments[low] : nil
    }

    /// `output`보다 앞에서 시작하는, 글자를 낸 마지막 구간. 그 구간은 `output`까지 닿으므로
    /// 끝이 `output` 이상인 첫 구간과 같다.
    private func lastSegment(startingBefore output: Int) -> Segment? {
        firstSegment { $0.output.upperBound >= min(output, outputLength) }
    }
}

// MARK: - 만들기

private extension HwpTextSourceMap {
    struct Assembler {
        var segments: [Segment] = []
        var text = ""
        var output = 0
        var wchar = 0

        mutating func appendHeading(
            of paragraph: CoreHwp.HwpParagraph,
            number: HwpParagraphNumber?,
            builder: HwpTextRunBuilder
        ) {
            let heading = NSMutableAttributedString()
            let length = builder.appendParagraphHeading(
                for: paragraph, number: number, to: heading
            )
            if length > 0 {
                append(.heading, heading.string, wchar: 0)
            }
        }

        mutating func append(
            _ chars: [CoreHwp.HwpChar],
            of paragraph: CoreHwp.HwpParagraph,
            controlReplacements: [Int: HwpControlMarkerReplacement],
            builder: HwpTextRunBuilder
        ) {
            let shapeId = paragraph.paraCharShape.shapeId.first ?? 0
            var pendingHighSurrogate: UInt16?
            var followsLineBreak = false
            var emittedAnchor = false
            var ordinal = 0
            for hwpChar in chars {
                let hadPendingHighSurrogate = pendingHighSurrogate != nil
                var emitted = builder.emittedText(
                    of: hwpChar, pendingHighSurrogate: &pendingHighSurrogate,
                    followsLineBreak: &followsLineBreak, emittedAnchor: &emittedAnchor
                )
                if hadPendingHighSurrogate {
                    if hwpChar.type == .char, UTF16.isTrailSurrogate(hwpChar.value) {
                        append(.surrogatePair, emitted, wchar: 2)
                        continue
                    }
                    // 짝을 못 만난 앞 글자(U+FFFD)가 이 글자의 텍스트 앞에 붙어 나왔다.
                    let scalars = emitted.unicodeScalars
                    append(.text, String(scalars.prefix(1)), wchar: 1)
                    emitted = String(scalars.dropFirst())
                }
                // 상위 대리는 다음 글자까지 봐야 무엇이 나올지 정해진다.
                guard pendingHighSurrogate == nil else { continue }
                guard hwpChar.type != .char else {
                    append(kind(of: emitted, isAnchor: emittedAnchor), emitted, wchar: 1)
                    emittedAnchor = false
                    continue
                }
                let control = NSMutableAttributedString()
                let controlOrdinal = hwpChar.type == .extended ? ordinal : nil
                builder.emitControl(
                    hwpChar, shapeId: shapeId, paragraph: paragraph,
                    controlReplacements: controlReplacements,
                    extendedOrdinal: &ordinal, to: control
                )
                let isTab = hwpChar.type == .inline && hwpChar.value == 9
                append(
                    isTab ? .tab : .control(ordinal: controlOrdinal), control.string,
                    wchar: Int(builder.wcharLength(of: hwpChar))
                )
            }
            if let lone = pendingHighSurrogate {
                append(.text, String(decoding: [lone], as: UTF16.self), wchar: 1)
            }
            if output == 0 {
                // 아무 글자도 내지 않은 문단은 `finishBuild`가 빈칸 하나로 세운다.
                append(.anchor, " ", wchar: 0)
            }
        }

        private func kind(of emitted: String, isAnchor: Bool) -> Segment.Kind {
            if isAnchor {
                return .anchor
            }
            return emitted.isEmpty ? .dropped : .text
        }

        private mutating func append(_ kind: Segment.Kind, _ piece: String, wchar width: Int) {
            let length = piece.utf16.count
            defer {
                text += piece
                output += length
                wchar += width
            }
            if kind == .text, let last = segments.last, last.kind == .text {
                segments[segments.count - 1] = Segment(
                    kind: .text,
                    output: last.output.lowerBound ..< output + length,
                    wchar: last.wchar.lowerBound ..< wchar + width
                )
                return
            }
            segments.append(Segment(
                kind: kind, output: output ..< output + length, wchar: wchar ..< wchar + width
            ))
        }
    }
}
