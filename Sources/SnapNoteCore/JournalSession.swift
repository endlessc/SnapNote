import Foundation
import Combine

public enum JournalPage: Equatable, Sendable {
    case day, review, search
}

public struct JournalGroup: Identifiable, Sendable {
    public let id: String
    public let entries: [JournalEntry]
}

public struct FocusedTaskItem: Identifiable, Equatable, Sendable {
    public var entry: JournalEntry
    public var focusingStep: Bool
    public var problem: String?

    public var id: String { entry.id }

    public var isCompleted: Bool {
        focusingStep ? entry.stepDone : entry.kind == .done
    }

    public init(entry: JournalEntry, focusingStep: Bool, problem: String? = nil) {
        self.entry = entry
        self.focusingStep = focusingStep
        self.problem = problem
    }
}

private enum CaptureError: LocalizedError {
    case expired, busy

    var errorDescription: String? {
        switch self {
        case .expired: return "请选择今天或之后的日期。"
        case .busy: return "正在保存上一条任务，请稍后再试。"
        }
    }
}

private struct JournalSnapshot: Sendable {
    var markdown = ""
    var groups: [JournalGroup] = []
    var days: Set<String> = []
    var unreadable = 0
}

extension JournalFiles {
    // Reads and Markdown parsing run on the file actor. Opening today never loads the whole archive.
    fileprivate func snapshot(day: String, page: JournalPage, today: String) throws -> JournalSnapshot {
        try Task.checkCancellation()
        let keys = try days()
        var result = JournalSnapshot(days: Set(keys))
        let scope = page == .day ? [day] : keys
        for key in scope {
            try Task.checkCancellation()
            if page == .review && key > today { continue }
            do {
                let raw = try load(key)
                if key == day { result.markdown = raw }
                let entries = JournalMarkdown.entries(in: raw, day: key)
                let visible = page == .review ? entries.filter { $0.kind == .task } : entries
                if !visible.isEmpty { result.groups.append(JournalGroup(id: key, entries: visible)) }
            } catch {
                if page == .day { throw error }
                result.unreadable += 1
            }
        }
        return result
    }
}

private struct JournalDraft {
    var text = ""
    var kind = JournalKind.task
    var editing: JournalEntry?
    var savedText = ""
    var savedKind = JournalKind.task
    var explicitKind = false
    var literal = false

    var restored: JournalDraft {
        JournalDraft(text: savedText, kind: savedKind, explicitKind: explicitKind, literal: literal)
    }

    var hasUnsavedEdit: Bool {
        guard let editing else { return false }
        return text != editing.text || kind != editing.kind
    }
}

private struct StepDraft {
    let entry: JournalEntry
    var text: String
}

private struct PreviewKey: Equatable {
    let text: String
    let kind: JournalKind
    let selectedDay: String
    let today: String
    let explicit: Bool
}

@MainActor
public final class JournalSession: ObservableObject {
    @Published public private(set) var day: String
    @Published public private(set) var today: String
    @Published public private(set) var page = JournalPage.day
    @Published public private(set) var isLoading = false
    @Published public private(set) var isWriting = false
    @Published public private(set) var message: String?
    @Published public private(set) var problem: String?
    @Published public private(set) var focusRevision = 0
    @Published public private(set) var appendRevision = 0
    @Published public var query = ""
    @Published public private(set) var pickingDate = false
    @Published public private(set) var moving: JournalEntry?
    public static let maxFocusedItems = 3

    @Published public private(set) var requestedEntryID: String?
    @Published public private(set) var focusedItems: [FocusedTaskItem] = []
    @Published public private(set) var activeFocusIndex: Int = 0
    @Published public var smartInput = true

    public var activeFocusedItem: FocusedTaskItem? {
        guard focusedItems.indices.contains(activeFocusIndex) else { return focusedItems.first }
        return focusedItems[activeFocusIndex]
    }
    public var focusedEntry: JournalEntry? { activeFocusedItem?.entry }
    public var focusProblem: String? { activeFocusedItem?.problem }
    public var focusingStep: Bool { activeFocusedItem?.focusingStep ?? false }
    public var isFocusing: Bool { !focusedItems.isEmpty }
    public func isFocused(_ entry: JournalEntry) -> Bool {
        focusedItems.contains { $0.entry.id == entry.id }
    }
    @Published public private(set) var messageDay: String?
    @Published public private(set) var stepPrompt: JournalEntry?
    @Published private var stepDrafts: [URL: StepDraft] = [:]
    private var cachedPreview: (PreviewKey, RapidInput?)?
    @Published private var moves: [JournalMoveReceipt] = []
    @Published private var snapshot = JournalSnapshot()
    private var revealAfterLoading: JournalEntry?
    public var canUndoMove: Bool { !moves.isEmpty && !isWriting && !pickingDate && stepEditor == nil }
    @Published private var drafts: [URL: JournalDraft] = [:]

    private var root: URL?
    private var files: JournalFiles?
    private var scrollAfterLoading: URL?
    private var readTask: Task<Void, Never>?
    private var messageTask: Task<Void, Never>?
    private let clock: () -> Date

    public init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        let initialDay = JournalDay.key(clock())
        today = initialDay
        day = initialDay
    }

    public var fileURL: URL? {
        root?.appendingPathComponent("子弹笔记", isDirectory: true).appendingPathComponent(day + ".md")
    }
    public var markdown: String { snapshot.markdown }
    public var days: Set<String> { snapshot.days }
    public var entries: [JournalEntry] { page == .day ? (snapshot.groups.first?.entries ?? []) : [] }
    public var progress: JournalProgress { JournalProgress(entries: entries) }
    public var groups: [JournalGroup] {
        guard page == .search else { return snapshot.groups }
        let words = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return snapshot.groups }
        return snapshot.groups.compactMap { group in
            let entries = group.entries.filter { item in
                words.allSatisfy {
                    item.text.localizedCaseInsensitiveContains($0) || item.day.contains($0)
                        || item.step?.localizedCaseInsensitiveContains($0) == true
                }
            }
            return entries.isEmpty ? nil : JournalGroup(id: group.id, entries: entries)
        }
    }

    // Unsubmitted input stays in memory, isolated by directory and day, even if the panel closes.
    private var draft: JournalDraft {
        get { fileURL.flatMap { drafts[$0] } ?? JournalDraft() }
        set { if let url = fileURL { drafts[url] = newValue } }
    }
    public var text: String {
        get { draft.text }
        set {
            var next = draft
            next.text = newValue
            if newValue.isEmpty && next.editing == nil { next.literal = false }
            draft = next
        }
    }
    public var kind: JournalKind {
        get { draft.kind }
        set { draft.kind = newValue }
    }
    public var isEditing: Bool { draft.editing != nil }
    public var editingID: String? { draft.editing?.id }
    public var hasDrafts: Bool {
        stepDrafts.values.contains { $0.text != ($0.entry.step ?? "") } ||
        drafts.values.contains { $0.hasUnsavedEdit || !$0.savedText.isEmpty || ($0.editing == nil && !$0.text.isEmpty) }
    }

    /// Resolve exactly what the preview displays, using the same local day as the composer.
    public var smartPreview: RapidInput? {
        let value = draft
        guard smartInput, !value.literal, value.editing == nil, !value.text.isEmpty else { return nil }
        let key = PreviewKey(text: value.text, kind: value.kind, selectedDay: day, today: today, explicit: value.explicitKind)
        if let (oldKey, result) = cachedPreview, oldKey == key { return result }
        let parsed = RapidInput.parse(value.text, fallback: value.kind, selectedDay: day,
                                      today: today, explicitKind: value.explicitKind)
        let preview = parsed?.recognized == true ? parsed : nil
        cachedPreview = (key, preview)
        return preview
    }

    public var usingLiteralInput: Bool { smartInput && !isEditing && draft.literal && !text.isEmpty }

    public func useLiteralInput(_ enabled: Bool = true) {
        guard !isWriting, !isEditing else { return }
        draft.literal = enabled
        focusRevision += 1
    }

    public var input: (kind: JournalKind, text: String)? {
        if let preview = smartPreview { return (preview.kind, preview.text) }
        if !isEditing { return JournalMarkdown.rapid(text, fallback: kind) }
        // A prefix in the body of an existing entry is literal, even if it looks like a shortcut.
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : (kind, body)
    }

    public func connect(to directory: URL) {
        bind(to: directory)
        reappear()
    }

    public func open(in directory: URL, page: JournalPage, query: String = "") {
        bind(to: directory)
        today = JournalDay.key(clock())
        show(page, on: today)
        if page == .search { self.query = query }
    }

    private func bind(to directory: URL) {
        let path = directory.standardizedFileURL
        if root != path {
            let changed = root != nil
            readTask?.cancel()
            moves = []
            stepPrompt = nil
            cachedPreview = nil
            endFocus()
            revealAfterLoading = nil
            requestedEntryID = nil
            scrollAfterLoading = nil
            root = path
            files = JournalFiles(root: path)
            snapshot = JournalSnapshot()
            problem = nil
            clearMessage()
            cancelPicker()
            if changed { page = .day; day = JournalDay.key(clock()); query = "" }
        }
    }

    public func reappear() {
        if today == JournalDay.key(clock()) { reload() }
        else { checkDay() }
        focusRevision += 1
    }

    public func checkDay() {
        let key = JournalDay.key(clock())
        guard key != today else { return }
        let followsToday = day == today && !isEditing && text.isEmpty && !pickingDate && stepEditor == nil
        today = key
        if followsToday { day = today; snapshot = JournalSnapshot() }
        reload()
    }

    public func showToday(review: Bool = false) {
        today = JournalDay.key(clock())
        show(review ? .review : .day, on: today)
    }

    public func show(_ page: JournalPage, on date: String? = nil) {
        let selected = date ?? day
        guard JournalMarkdown.isValidDay(selected) else { return }
        cancelPicker()
        requestedEntryID = nil
        revealAfterLoading = nil
        if page != self.page || day != selected {
            stepPrompt = nil
            snapshot.groups = []
            snapshot.markdown = ""
            clearMessage()
            problem = nil
            query = ""
        }
        self.page = page
        day = selected
        reload()
        focusRevision += 1
    }

    public func reload() {
        readTask?.cancel()
        guard let files else { return }
        isLoading = true
        readTask = Task { [weak self, day, page, today] in
            do {
                let result = try await files.snapshot(day: day, page: page, today: today)
                guard !Task.isCancelled, let self else { return }
                self.snapshot = result
                self.reconcileFocusedItems(with: result)
                if let target = self.revealAfterLoading {
                    self.revealAfterLoading = nil
                    let items = self.entries
                    if let match = items.first(where: { $0 == target }) {
                        self.requestedEntryID = match.id
                    } else {
                        // An external edit may have shifted the line. Never select an unrelated row.
                        let matches = items.filter { $0.rawLine == target.rawLine ||
                            (target.source != nil && $0.source == target.source && $0.kind != .migrated) }
                        if matches.count == 1 { self.requestedEntryID = matches[0].id }
                        else { self.announce("记录已变动，请在当天日记里核对") }
                    }
                }
                if let url = self.scrollAfterLoading {
                    self.scrollAfterLoading = nil
                    if page == .day && self.fileURL == url { self.appendRevision += 1 }
                }
                self.problem = result.unreadable > 0 ? "有 \(result.unreadable) 天的记录暂时无法读取" : nil
                self.isLoading = false
            } catch {
                guard !Task.isCancelled else { return }
                self?.isLoading = false
                self?.problem = error.localizedDescription
            }
        }
    }

    public func showEntry(_ entry: JournalEntry, in directory: URL) {
        bind(to: directory)
        today = JournalDay.key(clock())
        show(.day, on: entry.day)
        revealAfterLoading = entry
    }

    public func didRevealEntry() { requestedEntryID = nil }

    /// Capture without opening the journal, navigating away from the editor, or changing a day draft.
    public func capture(_ source: JournalSource, in directory: URL, on day: String? = nil,
                        sourceText: String? = nil, completion: @escaping (Result<JournalEntry, Error>) -> Void) {
        bind(to: directory)
        let now = JournalDay.key(clock())
        let target = day ?? now
        guard JournalMarkdown.isValidDay(target), target >= now else {
            completion(.failure(CaptureError.expired))
            return
        }
        guard !isWriting, let files else {
            completion(.failure(CaptureError.busy))
            return
        }
        isWriting = true
        Task {
            let result: Result<JournalEntry, Error>
            do { result = .success(try await files.capture(source, on: target, sourceText: sourceText)) }
            catch { result = .failure(error) }
            isWriting = false
            if self.files === files { completion(result) }
        }
    }

    @discardableResult
    public func beginFocus(_ entry: JournalEntry) -> Bool {
        guard entry.kind == .task, !pickingDate, !isLoading, stepEditor == nil,
              snapshot.groups.contains(where: { $0.entries.contains(entry) }),
              canChange(entry) else { return false }

        let shouldFocusStep = entry.step != nil && !entry.stepDone
        if let idx = focusedItems.firstIndex(where: { $0.entry.id == entry.id }) {
            focusedItems[idx] = FocusedTaskItem(entry: entry, focusingStep: shouldFocusStep, problem: nil)
            activeFocusIndex = idx
            return true
        }

        if focusedItems.count >= Self.maxFocusedItems {
            // Auto-evict the oldest completed item in the queue before enforcing the cap
            if let doneIdx = focusedItems.firstIndex(where: { $0.isCompleted }) {
                focusedItems.remove(at: doneIdx)
                if activeFocusIndex >= focusedItems.count {
                    activeFocusIndex = max(0, focusedItems.count - 1)
                }
            } else {
                announce("专注胶囊最多并行 \(Self.maxFocusedItems) 项任务，请先完成或移出 1 项")
                return false
            }
        }

        focusedItems.append(FocusedTaskItem(entry: entry, focusingStep: shouldFocusStep, problem: nil))
        activeFocusIndex = focusedItems.count - 1
        return true
    }

    public func selectFocusedTask(id: String) {
        guard let idx = focusedItems.firstIndex(where: { $0.id == id }) else { return }
        activeFocusIndex = idx
    }

    public func cycleFocusedTask(delta: Int = 1) {
        guard focusedItems.count > 1 else { return }
        let count = focusedItems.count
        activeFocusIndex = (activeFocusIndex + delta % count + count) % count
    }

    public func removeFocusedTask(id: String) {
        guard let idx = focusedItems.firstIndex(where: { $0.id == id }) else { return }
        focusedItems.remove(at: idx)
        if focusedItems.isEmpty {
            activeFocusIndex = 0
        } else if activeFocusIndex >= focusedItems.count {
            activeFocusIndex = focusedItems.count - 1
        } else if idx < activeFocusIndex {
            activeFocusIndex -= 1
        }
    }

    public func removeActiveFocusedTask() {
        guard let current = activeFocusedItem else { return }
        removeFocusedTask(id: current.id)
    }

    public func endFocus() {
        focusedItems = []
        activeFocusIndex = 0
    }

    public func toggleFocusedTask(id: String? = nil) {
        guard !isWriting else { return }
        let target: FocusedTaskItem?
        if let id {
            target = focusedItems.first(where: { $0.id == id })
        } else {
            target = activeFocusedItem
        }
        guard let item = target, item.problem == nil else { return }
        if item.focusingStep { toggleStep(item.entry) }
        else { setStatus(item.entry, item.entry.kind == .task ? .done : .task) }
    }

    private func updateFocusedItem(matching oldEntry: JournalEntry, to newEntry: JournalEntry) {
        guard let idx = focusedItems.firstIndex(where: { $0.entry == oldEntry || $0.entry.id == oldEntry.id }) else { return }
        focusedItems[idx].entry = newEntry
        focusedItems[idx].problem = nil
    }

    private func reconcileFocusedItems(with loaded: JournalSnapshot) {
        guard !focusedItems.isEmpty else { return }
        let byDay = Dictionary(uniqueKeysWithValues: loaded.groups.map { ($0.id, $0.entries) })
        for idx in focusedItems.indices {
            let item = focusedItems[idx]
            guard let dayEntries = byDay[item.entry.day] else { continue }
            if let exact = dayEntries.first(where: { $0.id == item.entry.id }) {
                if exact != item.entry {
                    focusedItems[idx].entry = exact
                    if item.focusingStep && exact.step == nil {
                        focusedItems[idx].focusingStep = false
                    }
                }
            }
        }
    }

    public func pickDate(for entry: JournalEntry? = nil) {
        moving = entry
        pickingDate = true
    }

    public func cancelPicker() {
        moving = nil
        pickingDate = false
    }

    public func selectDate(_ key: String) {
        let task = moving
        cancelPicker()
        if let task { move(task, to: key) }
        else { show(.day, on: key) }
    }

    public func choose(_ kind: JournalKind) {
        guard !isWriting else { return }
        var current = draft
        current.kind = kind
        if current.editing == nil { current.explicitKind = true }
        draft = current
        focusRevision += 1
    }

    public func beginEditing(_ entry: JournalEntry) {
        guard !isWriting, entry.kind != .migrated, entry.day == day else { return }
        var next = draft
        if next.hasUnsavedEdit {
            if next.editing?.id != entry.id { announce("请先保存或取消当前编辑") }
            focusRevision += 1
            return
        }
        if next.editing == nil { next.savedText = next.text; next.savedKind = next.kind }
        next.editing = entry
        next.text = entry.text
        next.kind = entry.kind
        draft = next
        focusRevision += 1
    }

    public func cancelEditing() {
        guard isEditing else { return }
        draft = draft.restored
        focusRevision += 1
    }

    public func submit() {
        guard page == .day, !pickingDate, stepEditor == nil, let input, let url = fileURL else { return }
        let captured = draft
        let key = smartPreview?.day ?? day
        let scheduled = key != day
        let editing = captured.editing
        write(success: editing == nil ? nil : "修改已保存", action: { files -> JournalEntry? in
            if let entry = editing {
                return try await files.change(entry, to: input.kind, text: input.text)
            } else {
                _ = try await files.append(input.text, kind: input.kind, to: key)
                return nil
            }
        }, onCommit: { session in
            if let editing, session.stepPrompt == editing { session.stepPrompt = nil }
            guard session.drafts[url]?.text == captured.text else { return }
            session.drafts[url] = editing == nil
                ? JournalDraft(kind: captured.kind)
                : captured.restored
            if session.fileURL == url && session.page == .day {
                if scheduled { session.announce("已记入 \(key)", openDay: key) }
                else if editing == nil { session.scrollAfterLoading = url }
                session.focusRevision += 1
            }
        }, after: { session, updated in
            if let editing, let updated {
                session.updateFocusedItem(matching: editing, to: updated)
            }
        })
    }

    private func canChange(_ entry: JournalEntry) -> Bool {
        guard !isWriting, let root else { return false }
        let url = root.appendingPathComponent("子弹笔记", isDirectory: true).appendingPathComponent(entry.day + ".md")
        guard let existing = drafts[url], existing.editing?.id == entry.id else { return true }
        if existing.hasUnsavedEdit {
            show(.day, on: entry.day)
            announce("请先保存或取消当前编辑")
            return false
        }
        drafts[url] = existing.restored
        return true
    }

    public func setStatus(_ entry: JournalEntry, _ kind: JournalKind) {
        guard canChange(entry) else { return }
        let label = kind == .done ? "已完成" : kind == .cancelled ? "已放弃，可在原日期恢复" : "已恢复为待办"
        let fromFocus = isFocused(entry)
        write(success: fromFocus ? nil : label, focusedTargetID: fromFocus ? entry.id : nil, action: { files in
            try await files.change(entry, to: kind, text: entry.text)
        }, after: { session, updated in
            if session.stepPrompt == entry { session.stepPrompt = nil }
            session.updateFocusedItem(matching: entry, to: updated)
            if kind == .cancelled { session.removeFocusedTask(id: updated.id) }
            if session.revealAfterLoading == entry { session.revealAfterLoading = updated }
        })
    }

    public func move(_ entry: JournalEntry, to key: String, follow: Bool = false) {
        guard key != entry.day, key >= today, JournalMarkdown.isValidDay(key) else {
            problem = "请选择今天或之后的其他日期"
            return
        }
        guard canChange(entry) else { return }
        let shouldFollow = follow && page == .day && day == entry.day
        stepPrompt = nil
        write(success: nil, action: { files in
            try await files.migrateWithUndo(entry, to: key)
        }, after: { session, receipt in
            guard let root = session.root else { return }
            session.moves.append(receipt)
            if session.moves.count > 16 { session.moves.removeFirst() }
            session.updateFocusedItem(matching: entry, to: receipt.destination)
            if shouldFollow && session.page == .day && session.day == entry.day {
                session.showEntry(receipt.destination, in: root)
            }
            if receipt.destination.isStepSuggested && receipt.destination.deferrals == 2 {
                session.stepPrompt = receipt.destination
            } else {
                session.announce("已移至 \(key)")
            }
        })
    }

    public func undoLastMove() {
        guard canUndoMove, let receipt = moves.last, canChange(receipt.destination) else { return }
        write(success: "已撤销改期", action: { files in
            try await files.undoMove(receipt)
        }, after: { session, _ in
            _ = session.moves.popLast()
            session.stepPrompt = nil
            session.updateFocusedItem(matching: receipt.destination, to: receipt.original)
            if let root = session.root, session.page == .day,
               [receipt.destination.day, receipt.original.day].contains(session.day) {
                session.showEntry(receipt.original, in: root)
            }
        })
    }

    // A next step belongs to its parent, even when the prompt appears over a different day.
    public var stepEditor: JournalEntry? { root.flatMap { stepDrafts[$0]?.entry } }
    public var stepText: String {
        get { root.flatMap { stepDrafts[$0]?.text } ?? "" }
        set { if let root { stepDrafts[root]?.text = newValue } }
    }

    public var canSaveStep: Bool {
        guard let item = stepEditor, !isWriting else { return false }
        let body = stepText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !body.isEmpty && body != item.text && !body.contains(where: \.isNewline)
    }

    public func startStep(_ entry: JournalEntry) {
        guard let root, entry.kind == .task, !pickingDate, stepEditor == nil,
              (entry == stepPrompt || snapshot.groups.contains(where: { $0.entries.contains(entry) })),
              canChange(entry) else { return }
        stepDrafts[root] = StepDraft(entry: entry, text: entry.step ?? "")
        stepPrompt = nil
        clearMessage()
        focusRevision += 1
    }

    public func cancelStep() {
        guard let root, !isWriting, stepEditor != nil else { return }
        stepDrafts[root] = nil
        focusRevision += 1
    }

    public func saveStep() {
        guard canSaveStep, let item = stepEditor else { return }
        let value = stepText.trimmingCharacters(in: .whitespacesAndNewlines)
        let changed = value != item.step
        updateStep(item, value, done: changed ? false : item.stepDone, notice: "下一步已保存")
    }

    public func skipStep() {
        guard let entry = stepPrompt, entry.step == nil, canChange(entry) else { return }
        updateStep(entry, nil, done: false, notice: nil)
    }

    public func toggleStep(_ entry: JournalEntry) {
        guard entry.kind == .task, let step = entry.step, canChange(entry) else { return }
        let title = entry.stepDone ? "已恢复下一步" : "这一步已完成，原任务仍保留"
        updateStep(entry, step, done: !entry.stepDone, notice: isFocused(entry) ? nil : title)
    }

    private func updateStep(_ entry: JournalEntry, _ value: String?, done: Bool, notice: String?) {
        guard let directory = root else { return }
        let fromEditor = stepEditor == entry
        let focusedTarget = isFocused(entry) ? entry.id : nil
        write(success: nil, focusedTargetID: focusedTarget, action: { files in
            try await files.updateStep(entry, text: value, done: done)
        }, onCommit: { session in
            if fromEditor { session.stepDrafts[directory] = nil }
        }, after: { session, updated in
            session.updateFocusedItem(matching: entry, to: updated)
            if session.revealAfterLoading == entry { session.revealAfterLoading = updated }
            if session.stepPrompt == entry { session.stepPrompt = nil }
            if value == nil, let revised = session.moves.last?.acceptingSkip(of: entry, updated: updated) {
                session.moves[session.moves.count - 1] = revised
            }
            if let notice {
                let showLink = fromEditor && (session.page != .day || session.day != entry.day)
                session.announce(notice, openDay: showLink ? entry.day : nil)
            }
            if fromEditor {
                session.focusRevision += 1
                if session.page == .day && session.day == entry.day {
                    session.revealAfterLoading = updated
                }
            }
        })
    }

    private func write<Value>(success: String?, focusedTargetID: String? = nil,
                              action: @escaping (JournalFiles) async throws -> Value,
                              onCommit: @escaping (JournalSession) -> Void = { _ in },
                              after: @escaping (JournalSession, Value) -> Void = { _, _ in }) {
        guard !isWriting, let files else { return }
        isWriting = true
        problem = nil
        clearMessage()
        readTask?.cancel()
        Task {
            do {
                let value = try await action(files)
                onCommit(self)
                if self.files === files {
                    // showEntry() starts its own refresh. Otherwise supersede any earlier read.
                    let previousRead = readTask
                    after(self, value)
                    if previousRead == readTask { reload() }
                    if let success { announce(success) }
                }
            } catch {
                if self.files === files {
                    if error is JournalUndoConflict { _ = moves.popLast() }
                    isLoading = false
                    problem = error.localizedDescription
                    if let focusedTargetID, let idx = focusedItems.firstIndex(where: { $0.id == focusedTargetID }) {
                        focusedItems[idx].problem = error.localizedDescription
                    } else if focusedItems.indices.contains(activeFocusIndex) {
                        focusedItems[activeFocusIndex].problem = error.localizedDescription
                    }
                }
            }
            isWriting = false
        }
    }

    private func clearMessage() {
        messageTask?.cancel()
        message = nil
        messageDay = nil
    }

    private func announce(_ text: String, openDay: String? = nil) {
        messageTask?.cancel()
        messageDay = openDay
        message = text
        messageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(openDay == nil ? 2 : 4))
            guard !Task.isCancelled else { return }
            self?.message = nil
            self?.messageDay = nil
        }
    }
}
