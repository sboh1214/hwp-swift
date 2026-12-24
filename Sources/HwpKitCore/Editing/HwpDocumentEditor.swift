import CoreHwp
import Foundation
import Observation

/// `.hwp`와 `.hwpx` 문서를 열어 고치고 같은 포맷으로 저장하는 편집기로, 호스트가 소유한다.
///
/// 화면은 HwpKit의 `HwpDocumentEditorView`가 맡고, 서식 버튼은 `HwpEditorToolbar`가 맡는다.
/// 둘에 **같은 인스턴스**를 넘긴다. 화면 없이도 모든 명령을 부를 수 있어 자동화와 테스트에
/// 쓸 수 있다.
///
/// 저장은 처음 연 파일의 바이트를 고쳐 쓰는 방식이라, 편집하지 않은 부분은 이 라이브러리가
/// 해석하지 못하는 내용까지 그대로 남는다. 원본을 잃지 않고는 고칠 수 없는 문서는 읽기
/// 전용으로 열리며 `readOnlyReason`이 까닭을 알려 준다.
///
/// 명령은 던지지 않는다. 문서가 바뀌었으면 `true`를 돌려주고, 거절되면 문서를 그대로 둔 채
/// `lastError`에 까닭을 남긴다.
///
/// 표 구조·그림·글상자·각주·머리말은 고치지 않고 원본대로 보존한다. 미리 보기 글과
/// 그림(`PrvText`·`PrvImage`)은 다시 만들지 않으므로 한글에서 저장하기 전까지 처음 내용이 남는다.
@MainActor
@Observable
public final class HwpDocumentEditor {
    /// 화면에 그리는 조판 결과. 첫 쪽부터 차례로 채워지며, 편집하면 고친 쪽부터 바뀐다.
    public internal(set) var document: HwpDocument
    /// 캐럿 또는 선택 구간. 바꾸려면 `select(_:)`를 쓴다.
    public internal(set) var selection: HwpEditorSelection
    /// 되돌릴 편집이 있는가.
    public private(set) var canUndo = false
    /// 되돌린 편집을 다시 할 수 있는가.
    public private(set) var canRedo = false
    /// 마지막으로 저장한(또는 연) 내용과 지금 내용이 다른가. 실행 취소로 저장한 내용에
    /// 돌아오면 다시 `false`다.
    public private(set) var hasUnsavedChanges = false
    /// 마지막으로 거절된 명령의 까닭. 화면에 알린 뒤 `nil`로 지운다.
    public var lastError: HwpEditorError?

    /// 연 파일의 포맷. 저장할 때도 이 포맷으로 쓴다.
    public let fileFormat: HwpEditorFileFormat
    /// 읽기 전용으로 열린 까닭. 편집할 수 있으면 `nil`이다.
    public let readOnlyReason: HwpEditorReadOnlyReason?

    /// 편집할 수 있는 문서인가.
    public var isEditable: Bool {
        readOnlyReason == nil
    }

    /// 문서 내용의 번호. 내용이 바뀔 때마다 달라져, 내용에서 계산하는 값의 갱신을 이끈다.
    var contentRevision = 0
    /// 캐럿에서 켠 글자 모양. 다음에 넣는 글자에 쓰고, 캐럿을 옮기면 버린다.
    var typingFormat: HwpEditorCharacterFormat?
    /// 캐럿 자리에서 방금 지운 글자. 다시 넣는 글자가 그 모양을 잇는다.
    var deletedText: HwpDeletedText?

    @ObservationIgnored var engine: HwpEditableDocument
    @ObservationIgnored var anchor: HwpEditPosition
    @ObservationIgnored var focus: HwpEditPosition
    /// 접힌 줄의 경계에서 캐럿을 앞줄 끝에 그릴지, 뒷줄 처음에 그릴지.
    @ObservationIgnored var focusAffinity = HwpCaretAffinity.downstream
    /// 위아래로 움직이는 동안 지킬 가로 자리.
    @ObservationIgnored var preferredX: CGFloat?
    /// 끌기를 시작할 때 고른 구간과 단위.
    @ObservationIgnored var selectionOrigin: HwpEditRange?
    @ObservationIgnored var selectionUnit = HwpEditorSelectionUnit.character
    /// 확정만 하면 내용은 그대로이므로 이것이 ``markedSelection``의 갱신을 이끈다.
    var composition: Composition?
    /// 입력기가 고쳐 쓰려고 구간을 고르기 전의 캐럿.
    @ObservationIgnored var rewriteCaret: HwpEditPosition?
    @ObservationIgnored var observers = HwpEditorObserverList()
    @ObservationIgnored let layout: HwpEditorLayoutModel
    @ObservationIgnored private var savedState: Int
    @ObservationIgnored var formatCache: FormatCache?

    init(engine: HwpEditableDocument, fontResolver: HwpFontResolver) {
        self.engine = engine
        fileFormat = HwpEditorFileFormat(engine.format)
        readOnlyReason = engine.readOnlyReason.map(HwpEditorReadOnlyReason.init)
        savedState = engine.state
        let start = engine.startPosition
        anchor = start
        focus = start
        selection = HwpEditorSelection(caret: engine.editorPosition(for: start))
        layout = HwpEditorLayoutModel(file: engine.file, fontResolver: fontResolver)
        document = layout.document
        layout.onUpdate = { [weak self] changedPages in
            self?.layoutDidUpdate(changedPages)
        }
        layout.start()
    }

    /// 파일 내용을 편집기로 연다. 포맷은 확장자가 아니라 내용으로 판정한다.
    ///
    /// 큰 문서도 주 스레드를 막지 않도록 다른 스레드에서 해석한다. 돌아온 직후에는 `document`에
    /// 쪽이 없을 수 있다 — 첫 쪽이 조판되는 대로 채워진다.
    ///
    /// - Throws: 열 수 없는 파일이면 CoreHwp의 `HwpError`
    public static func open(
        _ data: Data, fontResolver: HwpFontResolver = HwpFontResolver()
    ) async throws -> HwpDocumentEditor {
        let task = Task.detached(priority: .userInitiated) {
            try HwpEditableDocument(data: data)
        }
        let engine = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        return HwpDocumentEditor(engine: engine, fontResolver: fontResolver)
    }

    /// 빈 문서를 새로 만든다.
    public convenience init(
        newDocument fileFormat: HwpEditorFileFormat,
        fontResolver: HwpFontResolver = HwpFontResolver()
    ) throws {
        try self.init(
            engine: HwpEditableDocument(blank: fileFormat.documentFormat),
            fontResolver: fontResolver
        )
    }

    // MARK: 실행 취소

    /// 마지막 편집을 되돌린다. 이어서 친 글자는 한 번에 되돌아간다.
    @discardableResult
    public func undo() -> Bool {
        commitMarkedText()
        return perform { $0.undo() }
    }

    /// 되돌린 편집을 다시 한다.
    @discardableResult
    public func redo() -> Bool {
        commitMarkedText()
        return perform { $0.redo() }
    }

    // MARK: 저장

    /// 지금 내용을 원본과 같은 포맷의 파일로 만든다. 파일을 쓰지는 않는다.
    ///
    /// 만든 바이트는 돌려주기 전에 다시 열어 확인한다. 만드는 동안에도 편집할 수 있다.
    /// - Throws: `HwpEditorError`
    public func fileForSaving() async throws -> HwpEditorFile {
        engine.endCoalescing()
        let snapshot = engine
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                try snapshot.verifiedFileData()
            }.value
            return HwpEditorFile(data: data, fileFormat: fileFormat, state: snapshot.state)
        } catch {
            throw HwpEditorError(saving: error)
        }
    }

    /// `fileForSaving()`으로 만든 파일을 호스트가 쓰는 데 성공했음을 알린다.
    public func markSaved(_ file: HwpEditorFile) {
        savedState = file.state
        publishHistory()
    }

    /// 지금 내용을 `url`에 원자적으로 쓰고 저장된 것으로 표시한다.
    ///
    /// 보안 범위 URL이면 호출자가 접근을 열어 두어야 한다.
    /// - Throws: `HwpEditorError`
    public func save(to url: URL) async throws {
        let file = try await fileForSaving()
        do {
            try await Task.detached(priority: .userInitiated) {
                try file.data.write(to: url, options: .atomic)
            }.value
        } catch {
            throw HwpEditorError(saving: error)
        }
        markSaved(file)
    }

    // MARK: 명령 적용

    /// 엔진 명령 하나를 적용하고 화면과 상태를 맞춘다. 실패하면 문서는 그대로다.
    @discardableResult
    func perform(
        _ edit: (inout HwpEditableDocument) throws -> HwpEditOutcome?
    ) -> Bool {
        do {
            guard let outcome = try edit(&engine) else {
                return false
            }
            finish(outcome, changes: outcome.changes)
            return true
        } catch {
            lastError = HwpEditorError(editing: error)
            return false
        }
    }

    /// - Parameter changes: 화면이 아는 마지막 내용부터 지금까지 바뀐 문단. 조합 중에는 앞서
    ///   보인 글자를 되돌린 것까지 들어간다.
    func finish(_ outcome: HwpEditOutcome, changes: [HwpParagraphChange]) {
        typingFormat = nil
        deletedText = nil
        contentRevision += 1
        publishHistory()
        // 화면이 캐럿의 쪽을 이미 낡은 것으로 알아야, 다시 조판된 뒤 캐럿을 따라간다.
        layout.update(
            file: engine.file, changes: changes, changesShapes: outcome.changesShapes
        )
        setSelection(anchor: outcome.selection.start, focus: outcome.selection.end)
    }

    private func publishHistory() {
        let values = (engine.canUndo, engine.canRedo, engine.state != savedState)
        // 같은 값을 다시 넣어도 관찰자는 갱신되므로, 바뀐 것만 넣는다.
        if canUndo != values.0 {
            canUndo = values.0
        }
        if canRedo != values.1 {
            canRedo = values.1
        }
        if hasUnsavedChanges != values.2 {
            hasUnsavedChanges = values.2
        }
    }

    /// 지금까지의 편집이 모두 조판될 때까지 기다린다.
    ///
    /// 평소에는 부를 일이 없다. PDF로 내보내기나 자동화처럼 완성된 `document`가 필요할 때 쓴다.
    public func waitForLayout() async {
        await layout.waitUntilComplete()
    }

    private func layoutDidUpdate(_ changedPages: IndexSet) {
        document = layout.document
        observers.forEach { $0.editor(self, didUpdatePages: changedPages) }
    }
}
