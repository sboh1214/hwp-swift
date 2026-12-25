import HwpKitCore
import SwiftUI

/// 실행 취소와 글자·문단 서식 버튼을 모은 막대로, `HwpDocumentEditorView`와 같은 편집기를 넘긴다.
///
/// 캐럿이나 선택 구간의 지금 서식을 보여 주고, 누르면 그 자리에 적용한다. 어디에 둘지는 호스트가
/// 정한다 — 폭이 모자라면 옆으로 넘겨 본다. 저장 버튼은 없다. 어디에 저장할지는 앱이 정하므로
/// `HwpDocumentEditor.save(to:)`나 `fileForSaving()`을 부르는 버튼을 앱이 둔다.
public struct HwpEditorToolbar: View {
    private let editor: HwpDocumentEditor

    public init(editor: HwpDocumentEditor) {
        self.editor = editor
    }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    historyButtons
                    Divider()
                    characterButtons
                    Divider()
                    sizeMenu
                    colorMenu
                    Divider()
                    alignmentMenu
                }
                .fixedSize(horizontal: false, vertical: true)
                .buttonStyle(.borderless)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .background(.regularMaterial)
            Divider()
        }
    }

    // MARK: 버튼

    private var historyButtons: some View {
        HStack(spacing: 12) {
            button(undoAccessibilityLabel, systemImage: "arrow.uturn.backward") { editor.undo() }
                .disabled(!editor.canUndo)
            button(redoAccessibilityLabel, systemImage: "arrow.uturn.forward") { editor.redo() }
                .disabled(!editor.canRedo)
        }
    }

    private var characterButtons: some View {
        let format = editor.characterFormat
        return HStack(spacing: 6) {
            toggle(boldAccessibilityLabel, systemImage: "bold", isOn: format.isBold) {
                editor.toggleBold()
            }
            toggle(italicAccessibilityLabel, systemImage: "italic", isOn: format.isItalic) {
                editor.toggleItalic()
            }
            toggle(underlineAccessibilityLabel, systemImage: "underline", isOn: format.isUnderlined) {
                editor.toggleUnderline()
            }
            toggle(
                strikethroughAccessibilityLabel, systemImage: "strikethrough",
                isOn: format.isStruckThrough
            ) {
                editor.toggleStrikethrough()
            }
        }
        .disabled(!editor.isEditable)
    }

    private var sizeMenu: some View {
        Menu {
            ForEach(Self.fontSizes, id: \.self) { size in
                Button(Self.sizeText(size)) {
                    editor.applyCharacterFormat(HwpEditorCharacterFormat(fontSize: size))
                }
            }
        } label: {
            Text(verbatim: sizeText)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!editor.isEditable)
        .accessibilityLabel(sizeAccessibilityLabel)
    }

    private var colorMenu: some View {
        Menu {
            ForEach(HwpEditorPaletteColor.allCases, id: \.self) { item in
                Button {
                    editor.applyCharacterFormat(HwpEditorCharacterFormat(textColor: item.color))
                } label: {
                    Label {
                        Text(verbatim: item.name)
                    } icon: {
                        Image(systemName: editor.characterFormat.textColor == item.color
                            ? "checkmark.circle.fill" : "circle.fill")
                            .foregroundStyle(item.color.swiftUIColor)
                    }
                }
            }
        } label: {
            Image(systemName: "paintpalette")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!editor.isEditable)
        .accessibilityLabel(colorAccessibilityLabel)
    }

    private var alignmentMenu: some View {
        Menu {
            ForEach(HwpEditorAlignment.allCases, id: \.self) { alignment in
                Button {
                    editor.setAlignment(alignment)
                } label: {
                    Label(alignment.name, systemImage: alignment.symbolName)
                }
            }
        } label: {
            // 문단마다 다르면 글자 크기처럼 줄표를 보인다.
            if let alignment = editor.alignment {
                Image(systemName: alignment.symbolName)
            } else {
                Text(verbatim: "—")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!editor.isEditable)
        .accessibilityLabel(alignmentAccessibilityLabel)
    }

    private func button(
        _ name: String, systemImage: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .accessibilityLabel(name)
        .help(name)
    }

    private func toggle(
        _ name: String, systemImage: String, isOn: Bool?, action: @escaping () -> Void
    ) -> some View {
        button(name, systemImage: systemImage, action: action)
            // 색을 직접 정하면 비활성 표시가 사라지므로 그것도 직접 한다.
            .foregroundStyle(!editor.isEditable ? AnyShapeStyle(.tertiary)
                : isOn == true ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            // 색만으로는 켜졌는지 알기 어렵다 — 옆의 실행 취소 버튼도 같은 색이다.
            .padding(4)
            .background {
                if isOn == true {
                    RoundedRectangle(cornerRadius: 5).fill(.tint.opacity(0.18))
                }
            }
            .accessibilityAddTraits(isOn == true ? .isSelected : [])
    }

    // MARK: VoiceOver 라벨

    var undoAccessibilityLabel: String {
        "실행 취소"
    }

    var redoAccessibilityLabel: String {
        "다시 실행"
    }

    var boldAccessibilityLabel: String {
        "굵게"
    }

    var italicAccessibilityLabel: String {
        "기울임"
    }

    var underlineAccessibilityLabel: String {
        "밑줄"
    }

    var strikethroughAccessibilityLabel: String {
        "취소선"
    }

    var sizeAccessibilityLabel: String {
        "글자 크기 \(editor.characterFormat.fontSize.map(Self.sizeText) ?? "여러 가지")"
    }

    var colorAccessibilityLabel: String {
        "글자 색"
    }

    var alignmentAccessibilityLabel: String {
        "문단 정렬 \(editor.alignment?.name ?? "여러 가지")"
    }

    // MARK: 값

    static let fontSizes: [Double] = [
        8, 9, 10, 11, 12, 13, 14, 16, 18, 20, 24, 28, 32, 36, 48, 60, 72,
    ]

    /// 고른 구간에 크기가 섞여 있으면 줄표를 보인다.
    var sizeText: String {
        editor.characterFormat.fontSize.map(Self.sizeText) ?? "—"
    }

    static func sizeText(_ size: Double) -> String {
        size.formatted(.number.precision(.fractionLength(0 ... 1)).locale(.init(identifier: "ko")))
            + "pt"
    }
}

/// 막대가 권하는 글자 색. 다른 색은 `applyCharacterFormat(_:)`으로 넣는다.
enum HwpEditorPaletteColor: CaseIterable {
    case black, gray, red, orange, green, blue, purple

    var color: HwpEditorColor {
        switch self {
        case .black: HwpEditorColor(red: 0, green: 0, blue: 0)
        case .gray: HwpEditorColor(red: 128, green: 128, blue: 128)
        case .red: HwpEditorColor(red: 218, green: 30, blue: 40)
        case .orange: HwpEditorColor(red: 230, green: 110, blue: 0)
        case .green: HwpEditorColor(red: 20, green: 130, blue: 60)
        case .blue: HwpEditorColor(red: 0, green: 80, blue: 200)
        case .purple: HwpEditorColor(red: 120, green: 50, blue: 180)
        }
    }

    var name: String {
        switch self {
        case .black: "검정"
        case .gray: "회색"
        case .red: "빨강"
        case .orange: "주황"
        case .green: "초록"
        case .blue: "파랑"
        case .purple: "보라"
        }
    }
}

extension HwpEditorColor {
    var swiftUIColor: Color {
        Color(
            .sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255
        )
    }
}

extension HwpEditorAlignment {
    var name: String {
        switch self {
        case .justified: "양쪽 정렬"
        case .left: "왼쪽 정렬"
        case .right: "오른쪽 정렬"
        case .center: "가운데 정렬"
        case .distributed: "배분 정렬"
        case .distributedWords: "나눔 정렬"
        }
    }

    var symbolName: String {
        switch self {
        case .justified, .distributed, .distributedWords: "text.justify"
        case .left: "text.alignleft"
        case .right: "text.alignright"
        case .center: "text.aligncenter"
        }
    }
}
